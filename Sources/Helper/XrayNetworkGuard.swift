import Darwin
import Foundation

/// Root-owned network guard for Xray TUN mode.
///
/// Responsibilities:
/// - atomically maintains state.json / routes-ready.json under the Xray config
///   directory (0700 dir, 0600 files);
/// - owns the managed pf anchor `com.apple/tailbar-xray-failclosed` for the
///   whole enabled Xray session, allowing TUN traffic, LAN, DHCP, loopback,
///   system DNS and the Xray server endpoints while dropping all other direct
///   egress;
/// - re-checks the anchor/pf state on every tick and refreshes Xray endpoint
///   addresses/DNS allow rules periodically (no route-dependent blocking, so
///   DHCP/tailscaled route churn cannot bypass fail-closed);
/// - cleans stale state/anchor on helper startup, explicit stop and shutdown.
final class XrayNetworkGuard {
    static let stateFileName = "state.json"
    static let markerFileName = "routes-ready.json"
    static let rulesFileName = "pf-rules.conf"
    static let tokenFileName = "pf.token"
    static let staleStateFileName = "stale-state.json"

    let store: XrayConfigStore
    let log: AppendLog
    let binaryPath: String

    private(set) var networkState: XrayNetworkState?
    private(set) var decision: XrayNetworkDecision?
    private(set) var lastTunInterface: String?

    private var currentToken: String?
    private var currentRules: String?
    private var firewallEngaged = false
    private var lastPhase: XrayNetworkPhase?
    private var lastPfVerify = Date.distantPast
    private var lastInputRefresh = Date.distantPast
    private var lastBlockedLog = Date.distantPast
    private var lastPfErrorLog = Date.distantPast
    private var cachedDNSServers: [String] = []
    private var cachedUtunInterfaces: [String] = []
    private var lastMissingTunLog = Date.distantPast
    private var rootWarningLogged = false

    init(store: XrayConfigStore, log: AppendLog, binaryPath: String) {
        self.store = store
        self.log = log
        self.binaryPath = binaryPath
    }

    var directoryPath: String { store.directoryPath }
    var stateFilePath: String { directoryPath + "/" + XrayNetworkGuard.stateFileName }
    var markerFilePath: String { directoryPath + "/" + XrayNetworkGuard.markerFileName }
    var rulesFilePath: String { directoryPath + "/" + XrayNetworkGuard.rulesFileName }

    // MARK: - Supervisor-facing API

    @discardableResult
    func update(
        enabled: Bool,
        state: XrayState,
        configId: String?,
        pid: Int?,
        tun: XrayTunParameters
    ) -> XrayNetworkState {
        var parameters = tun.normalized()
        if enabled, !parameters.serverHosts.isEmpty, parameters.serverIPs.isEmpty {
            parameters.serverIPs = XrayNetworkConfigParser.resolveServerAddresses(parameters.serverHosts)
            lastInputRefresh = Date()
        }
        let snapshot = XrayNetworkState(
            enabled: enabled,
            state: state,
            configId: configId,
            pid: pid,
            updatedAt: Int(Date().timeIntervalSince1970),
            helperPid: Int(getpid()),
            failClosed: enabled,
            tun: parameters
        )
        networkState = snapshot
        writeState(snapshot)
        log.write("network state: enabled=\(enabled) state=\(state.rawValue) configId=\(configId ?? "<none>") pid=\(pid.map(String.init) ?? "-") failClosed=\(enabled)")
        if !enabled || state != .running {
            removeMarkerIfPresent()
        }
        if enabled {
            refreshNetworkInputs(force: true)
            engageFirewall(forceReload: true)
            evaluateCurrentState()
        } else {
            disengageFirewall()
            decision = XrayNetworkDecision(
                phase: .disabled,
                firewallRequired: false,
                failClosedBlockingDirect: false,
                routesReady: false
            )
            lastPhase = .disabled
            lastTunInterface = nil
        }
        return snapshot
    }

    func tick() {
        guard let snapshot = networkState, snapshot.enabled, snapshot.state != .disabled else { return }
        refreshNetworkInputs(force: false)
        evaluateCurrentState()
        let now = Date()
        if currentRules == nil {
            engageFirewall(forceReload: true)
        } else if now.timeIntervalSince(lastPfVerify) >= 2 {
            lastPfVerify = now
            verifyFirewall()
        }
    }

    func statusSnapshot() -> (failClosed: Bool, tunInterface: String?, routesReady: Bool) {
        guard let snapshot = networkState, snapshot.enabled, snapshot.state != .disabled else {
            return (false, nil, false)
        }
        return (
            decision?.failClosedBlockingDirect ?? true,
            lastTunInterface,
            decision?.routesReady ?? false
        )
    }

    func shutdown() {
        removeMarkerIfPresent()
        disengageFirewall()
        do {
            try store.removeManagedFile(name: XrayNetworkGuard.stateFileName)
            try store.removeManagedFile(name: XrayNetworkGuard.staleStateFileName)
        } catch {
            log.write("warning: could not remove Xray state file during shutdown: \(error.localizedDescription)")
        }
        networkState = nil
        decision = nil
        lastPhase = nil
        lastTunInterface = nil
    }

    /// Called once when the helper starts. A crash/kill can leave a stale
    /// state file, routes marker, pf anchor or orphaned xray child behind.
    func emergencyCleanup() {
        if let data = store.readManagedFile(name: XrayNetworkGuard.stateFileName),
           let old = try? JSONDecoder().decode(XrayNetworkState.self, from: data) {
            if let pid = old.pid, pid > 1, old.enabled || old.state != .disabled {
                stopStaleXray(pid: pid)
            }
            if old.enabled {
                try? store.writeManagedFile(name: XrayNetworkGuard.staleStateFileName, data: data)
                log.write("emergency cleanup: found stale enabled Xray state (configId=\(old.configId ?? "<none>"))")
            }
        }
        removeMarkerIfPresent()
        disengageFirewall()
        do {
            try store.removeManagedFile(name: XrayNetworkGuard.stateFileName)
        } catch {
            log.write("warning: could not remove stale Xray state file: \(error.localizedDescription)")
        }
        networkState = nil
        decision = nil
        lastPhase = nil
        lastTunInterface = nil
    }

    // MARK: - State / marker files

    private func writeState(_ snapshot: XrayNetworkState) {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(snapshot)
            var copy = data
            copy.append(0x0A)
            try store.writeManagedFile(name: XrayNetworkGuard.stateFileName, data: copy)
        } catch {
            log.write("warning: could not write Xray state file: \(error.localizedDescription)")
        }
    }

    private func readMarker() -> XrayRoutesMarker? {
        guard let data = store.readManagedFile(name: XrayNetworkGuard.markerFileName),
              let marker = try? JSONDecoder().decode(XrayRoutesMarker.self, from: data) else {
            return nil
        }
        return marker
    }

    private func removeMarkerIfPresent() {
        if store.fileExistsManaged(name: XrayNetworkGuard.markerFileName) {
            try? store.removeManagedFile(name: XrayNetworkGuard.markerFileName)
        }
    }

    // MARK: - TUN detection / decision

    private func readIfconfig() -> String? {
        runProcess("/sbin/ifconfig", [])
    }

    private func detectCurrentTun(for parameters: XrayTunParameters, ifconfig: String?) -> String? {
        guard let ifconfig else { return nil }
        return XrayTunDetector.detect(ifconfig: ifconfig, parameters: parameters)
    }

    private func evaluateCurrentState() {
        guard let snapshot = networkState, snapshot.enabled, snapshot.state != .disabled else { return }
        let ifconfig = readIfconfig()
        let utuns = ifconfig.map { XrayTunDetector.utunInterfaceNames(ifconfig: $0) } ?? []
        if utuns != cachedUtunInterfaces {
            cachedUtunInterfaces = utuns
            currentRules = nil
        }
        let tun = detectCurrentTun(for: snapshot.tun, ifconfig: ifconfig)
        lastTunInterface = tun
        let marker = readMarker()
        let newDecision = XrayNetworkPolicy.evaluate(
            state: snapshot,
            tunInterface: tun,
            marker: marker,
            now: Int(Date().timeIntervalSince1970)
        )
        decision = newDecision
        if newDecision.phase != lastPhase {
            lastPhase = newDecision.phase
            switch newDecision.phase {
            case .disabled:
                log.write("network phase: disabled")
            case .failClosed(let reason, let tun):
                log.write("network phase: fail-closed (\(reason)); xrayTun=\(tun ?? "none"); direct egress blocked")
            case .tunnelUp(let interface, let routesReady):
                log.write("network phase: xray TUN up (\(interface)); routesReady=\(routesReady)")
            }
            if case .tunnelUp = newDecision.phase {
                lastMissingTunLog = Date.distantPast
            }
        }
        if case .tunnelUp = newDecision.phase {
            // keep marker; watchdog owns refreshes
        } else {
            // State failed/starting or TUN disappeared: drop a stale marker so
            // tailscaled-wrapper leaves Xray route mode promptly.
            removeMarkerIfPresent()
            if snapshot.state == .running, tun == nil,
               Date().timeIntervalSince(lastMissingTunLog) >= 15 {
                lastMissingTunLog = Date()
                log.write("xray is running but its TUN is not present; fail-closed remains engaged")
            }
        }
    }

    // MARK: - Endpoint/DNS allow inputs

    private func refreshNetworkInputs(force: Bool) {
        guard let snapshot = networkState, snapshot.enabled, snapshot.state != .disabled else { return }
        let now = Date()
        let interval: TimeInterval = snapshot.tun.serverIPs.isEmpty ? 5 : 30
        if !force, now.timeIntervalSince(lastInputRefresh) < interval { return }
        lastInputRefresh = now

        var changed = false
        var updated = snapshot
        if !snapshot.tun.serverHosts.isEmpty {
            let resolved = XrayNetworkConfigParser.resolveServerAddresses(snapshot.tun.serverHosts)
            if !resolved.isEmpty, resolved != snapshot.tun.serverIPs {
                updated.tun.serverIPs = resolved
                changed = true
            }
        }
        let dns = systemDNSServers()
        if dns != cachedDNSServers {
            cachedDNSServers = dns
            changed = true
        }
        if changed {
            networkState = updated
            writeState(updated)
            log.write("updated Xray guard inputs: serverIPs=\(updated.tun.serverIPs.joined(separator: ",")) dns=\(cachedDNSServers.joined(separator: ","))")
            // Force rule reload on next tick/engage.
            currentRules = nil
        }
    }

    private func systemDNSServers() -> [String] {
        guard let output = runProcess("/usr/sbin/scutil", ["--dns"]) else { return [] }
        var servers = Set<String>()
        for line in output.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let text = String(line)
            guard let range = text.range(of: "nameserver[") else { continue }
            let tail = text[range.lowerBound...]
            guard let colon = tail.firstIndex(of: ":") else { continue }
            var value = String(tail[tail.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let percent = value.firstIndex(of: "%") { value = String(value[..<percent]) }
            if XrayIPAddress.isIPv4(value) || XrayIPAddress.isIPv6(value) {
                servers.insert(value.lowercased())
            }
        }
        return servers.sorted()
    }

    // MARK: - pf anchor management

    private func buildRules() -> String {
        let snapshot = networkState
        return XrayFirewallRules.rules(
            serverIPs: snapshot?.tun.serverIPs ?? [],
            dnsServers: cachedDNSServers,
            utunInterfaces: cachedUtunInterfaces
        )
    }

    private func engageFirewall(forceReload: Bool) {
        guard networkState?.enabled == true, networkState?.state != .disabled else {
            disengageFirewall()
            return
        }
        guard ensureRoot() else { return }
        let rules = buildRules()
        let needsWrite = forceReload || currentRules != rules ||
            !store.fileExistsManaged(name: XrayNetworkGuard.rulesFileName)
        if needsWrite {
            do {
                try store.writeManagedFile(name: XrayNetworkGuard.rulesFileName, data: Data(rules.utf8))
                currentRules = rules
            } catch {
                logPfError("could not write pf rules: \(error.localizedDescription)")
                return
            }
        }
        ensurePfEnabled()
        guard let token = currentToken, !token.isEmpty else { return }
        _ = token
        let result = runPfctl(["-a", XrayFirewallRules.anchorName, "-f", rulesFilePath]) // token kept alive until cleanup
        if result.status == 0 {
            if !firewallEngaged || needsWrite {
                log.write("fail-closed pf anchor \(XrayFirewallRules.anchorName) loaded (serverIPs=\(networkState?.tun.serverIPs.count ?? 0), dns=\(cachedDNSServers.count))")
            }
            firewallEngaged = true
        } else {
            logPfError("pfctl load anchor failed (status \(result.status)): \(result.output.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    private func verifyFirewall() {
        guard networkState?.enabled == true, networkState?.state != .disabled else { return }
        guard ensureRoot() else { return }
        let rules = buildRules()
        if currentRules != rules {
            engageFirewall(forceReload: true)
            return
        }
        if !pfStatusEnabled() || currentToken == nil {
            ensurePfEnabled()
        }
        let anchorRules = runPfctl(["-a", XrayFirewallRules.anchorName, "-s", "rules"])
        let trimmed = anchorRules.output.trimmingCharacters(in: .whitespacesAndNewlines)
        if anchorRules.status != 0 || trimmed.isEmpty {
            log.write("fail-closed pf anchor missing or flushed; reloading")
            let result = runPfctl(["-a", XrayFirewallRules.anchorName, "-f", rulesFilePath])
            if result.status != 0 {
                logPfError("pfctl reload anchor failed: \(result.output.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
        }
    }

    private func ensurePfEnabled() {
        guard ensureRoot() else { return }
        if loadToken() == nil {
            currentToken = nil
        }
        if currentToken != nil, pfStatusEnabled() { return }
        let result = runPfctl(["-E"])
        let combined = result.output + "\n" + result.errorOutput
        if let token = parseToken(combined) {
            currentToken = token
            do {
                try store.writeManagedFile(name: XrayNetworkGuard.tokenFileName, data: Data((token + "\n").utf8))
            } catch {
                logPfError("could not persist pf token: \(error.localizedDescription)")
            }
            log.write("enabled pf reference (token \(token))")
        } else {
            logPfError("pfctl -E did not return a reference token (status \(result.status)): \(combined.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    private func disengageFirewall() {
        guard ensureRoot() else { return }
        let token = currentToken ?? loadToken()
        let hadToken = token != nil || firewallEngaged ||
            store.fileExistsManaged(name: XrayNetworkGuard.tokenFileName)
        _ = runPfctl(["-a", XrayFirewallRules.anchorName, "-F", "all"])
        if let token, isValidToken(token) {
            _ = runPfctl(["-X", token])
        }
        if hadToken {
            log.write("removed fail-closed pf anchor and released pf reference")
        }
        try? store.removeManagedFile(name: XrayNetworkGuard.tokenFileName)
        try? store.removeManagedFile(name: XrayNetworkGuard.rulesFileName)
        currentToken = nil
        currentRules = nil
        firewallEngaged = false
    }

    private func loadToken() -> String? {
        if let currentToken { return currentToken }
        guard let data = store.readManagedFile(name: XrayNetworkGuard.tokenFileName),
              let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              isValidToken(text) else {
            return nil
        }
        currentToken = text
        return text
    }

    private func pfStatusEnabled() -> Bool {
        let result = runPfctl(["-s", "info"])
        return result.status == 0 && result.output.contains("Status: Enabled")
    }

    private func parseToken(_ text: String) -> String? {
        for line in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let trimmed = String(line).trimmingCharacters(in: .whitespaces)
            guard let range = trimmed.range(of: "Token", options: .caseInsensitive) else { continue }
            let tail = trimmed[range.upperBound...]
            guard let colon = tail.firstIndex(of: ":") else { continue }
            let digits = String(tail[tail.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if isValidToken(digits) { return digits }
        }
        return nil
    }

    private func isValidToken(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 20 && value.allSatisfy { $0.isNumber }
    }

    private func ensureRoot() -> Bool {
        if geteuid() == 0 { return true }
        if !rootWarningLogged {
            rootWarningLogged = true
            log.write("warning: not running as root; pf fail-closed guard operations are skipped")
        }
        return false
    }

    private func logPfError(_ message: String) {
        let now = Date()
        guard now.timeIntervalSince(lastPfErrorLog) >= 10 else { return }
        lastPfErrorLog = now
        log.write("pf guard error: \(message)")
    }

    // MARK: - Process helpers

    private struct CommandResult {
        let status: Int32
        let output: String
        let errorOutput: String
    }

    private func runProcess(_ path: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": "/var/root"]
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8)
    }

    private func runPfctl(_ arguments: [String]) -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/sbin/pfctl")
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": "/var/root"]
        do { try process.run() } catch {
            return CommandResult(status: -1, output: "", errorOutput: error.localizedDescription)
        }
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return CommandResult(
            status: process.terminationStatus,
            output: String(data: outData, encoding: .utf8) ?? "",
            errorOutput: String(data: errData, encoding: .utf8) ?? ""
        )
    }

    private func stopStaleXray(pid: Int) {
        let pid32 = pid_t(pid)
        guard pid32 > 1, kill(pid32, 0) == 0 else { return }
        guard let output = runProcess("/bin/ps", ["-p", String(pid32), "-o", "comm="]) else { return }
        let command = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let expected = URL(fileURLWithPath: binaryPath).standardizedFileURL.path
        let resolved = URL(fileURLWithPath: command).resolvingSymlinksInPath().path
        guard command == expected || resolved == expected || command.hasSuffix("/xray") else {
            log.write("stale Xray pid \(pid) does not match \(expected); leaving it alone")
            return
        }
        log.write("emergency cleanup: stopping stale xray process (pid \(pid32))")
        kill(pid32, SIGTERM)
        let deadline = Date().addingTimeInterval(1.5)
        while kill(pid32, 0) == 0 && Date() < deadline {
            usleep(50_000)
        }
        if kill(pid32, 0) == 0 {
            kill(pid32, SIGKILL)
            log.write("stale xray (pid \(pid32)) did not exit after SIGTERM; sent SIGKILL")
        }
    }
}
