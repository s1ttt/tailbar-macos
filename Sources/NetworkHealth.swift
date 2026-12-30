import AppKit
import CoreWLAN

// MARK: - network health and repair
//
// Moving between networks (a phone hotspot at one place, home Wi-Fi at
// another) or switching an exit node off can leave the Mac with Wi-Fi
// connected but no working internet: the unscoped default route is gone
// (both clients and Tailscale's exit-node teardown remove the shared /0), a
// route still points at a dead tunnel, or DNS still points at a resolver that
// has gone away. The manual cure was "quit everything, toggle Wi-Fi". Detect
// those states and apply the same cure automatically, or on demand via Repair
// Network: stop Tailscale, restart Wi-Fi, then restore Tailscale.

enum NetworkProblem: Equatable {
    case noPrimaryRoute
    case deadTunnelRoute(String)
    case staleTailscaleDNS
    case missingExitNodeDNS
    case conflictingTailscale(String)
    case competingTailscaleDaemon(String)
    case exitNodeUnreachable
    case noInternet

    var summary: String {
        switch self {
        case .noPrimaryRoute: return "Wi-Fi is up but there is no default route"
        case .deadTunnelRoute(let iface): return "Traffic is routed into a dead tunnel (\(iface))"
        case .staleTailscaleDNS: return "DNS still points at Tailscale, which is stopped"
        case .missingExitNodeDNS: return "Exit node is active, but macOS DNS is not using Tailscale (100.100.100.100)"
        case .conflictingTailscale(let iface): return "Another Tailscale client is active on \(iface)"
        case .competingTailscaleDaemon(let label): return "Competing Homebrew daemon (\(label)) is running alongside Tailbar"
        case .exitNodeUnreachable: return "The exit node does not answer"
        case .noInternet: return "No internet although Wi-Fi is up"
        }
    }
}

enum AutoRepairAction: Equatable {
    case none
    case reconnectTailscale
    case repairNetwork
}

/// Decides what automatic repair is safe to run without dropping a mobile
/// hotspot on transient stalls.
/// - `.noInternet` alone and `.conflictingTailscale` are diagnostic warnings
///   only: bouncing Wi-Fi on a whitelisted mobile hotspot when `captive.apple.com`
///   times out creates a reconnect race.
/// - `.exitNodeUnreachable` reconnects Tailscale only (never toggles Wi-Fi).
/// - Broken local routes/DNS trigger a full Wi-Fi repair only when the built-in
///   Xray tunnel is not currently active.
func autoRepairAction(for problems: [NetworkProblem], xrayTunnelActive: Bool) -> AutoRepairAction {
    let brokenLocal = problems.contains { problem in
        switch problem {
        case .noPrimaryRoute, .deadTunnelRoute, .staleTailscaleDNS:
            return true
        case .missingExitNodeDNS, .conflictingTailscale, .competingTailscaleDaemon, .exitNodeUnreachable, .noInternet:
            return false
        }
    }
    if brokenLocal {
        return xrayTunnelActive ? .none : .repairNetwork
    }
    if problems.contains(.exitNodeUnreachable) || problems.contains(.missingExitNodeDNS) {
        return .reconnectTailscale
    }
    return .none
}

struct NetworkHealthReport {
    var problems: [NetworkProblem] = []
    var uplink = false
    var xrayTunnelActive = false
    var checked = false
    var probed = false

    var line: String {
        guard checked else { return "Network not checked yet" }
        guard uplink else { return "No Wi-Fi / Ethernet connection" }
        return problems.isEmpty ? "Network OK" : "⚠ " + problems.map(\.summary).joined(separator: "; ")
    }
}

func routeRows(_ netstat: String) -> [[Substring]] {
    let lines: [Substring] = netstat.split(separator: "\n")
    let rows: [[Substring]] = lines.map { (line: Substring) -> [Substring] in line.split(whereSeparator: { $0.isWhitespace }) }
    return rows.filter { (row: [Substring]) -> Bool in row.count >= 4 }
}

/// Netif of every default route, scoped or not.
func defaultRouteInterfaces(netstat: String) -> [String] {
    var result: [String] = []
    for row in routeRows(netstat) where row[0] == "default" { result.append(String(row[3])) }
    return result
}

/// Interfaces that carry an IPv4 address.
func liveInterfaces(ifconfig: String) -> Set<String> {
    var result = Set<String>()
    var iface = ""
    for line in ifconfig.split(separator: "\n") {
        if let first = line.first, !first.isWhitespace {
            iface = String(line.prefix { $0 != ":" })
            continue
        }
        let fields = line.split(whereSeparator: { $0.isWhitespace })
        if fields.first == "inet" { result.insert(iface) }
    }
    return result
}

/// The first resolver of the default (not scoped) configuration in `scutil --dns`.
func primaryNameserver(scutilDNS: String) -> String? {
    for line in scutilDNS.split(separator: "\n") {
        if line.contains("for scoped queries") { return nil }
        if line.contains("nameserver[0]"), let value = line.components(separatedBy: " : ").last {
            return value.trimmingCharacters(in: .whitespaces)
        }
    }
    return nil
}

/// True for Tailscale's CGNAT range 100.64.0.0/10 (100.64.0.0 – 100.127.255.255).
func isTailscaleCGNAT(_ address: String) -> Bool {
    let parts = address.split(separator: ".")
    guard parts.count == 4, parts[0] == "100", let second = Int(parts[1]) else { return false }
    return (64...127).contains(second)
}

/// Detects another active Tailscale tunnel (e.g. the official Tailscale.app
/// Network Extension) carrying a 100.64.0.0/10 address that does not belong to
/// our Homebrew tailscaled.
func conflictingTailscaleTunnel(ifconfig: String, selfIPs: [String], tailscaleState: String?) -> String? {
    guard let state = tailscaleState else { return nil }
    let ownIPs: Set<String>
    if state == "Stopped" {
        ownIPs = []
    } else if state == "Running", !selfIPs.isEmpty {
        ownIPs = Set(selfIPs)
    } else {
        return nil
    }
    var iface = ""
    for line in ifconfig.split(separator: "\n") {
        if let first = line.first, !first.isWhitespace {
            iface = String(line.prefix { $0 != ":" })
            continue
        }
        let fields = line.split(whereSeparator: { $0.isWhitespace })
        if iface.hasPrefix("utun"), fields.count > 1, fields[0] == "inet" {
            let ip = String(fields[1])
            if isTailscaleCGNAT(ip), !ownIPs.contains(ip) {
                return iface
            }
        }
    }
    return nil
}

let competingBrewTailscaleLabels = [
    "sh.brew.tailscale",
    "homebrew.mxcl.tailscale",
]

func competingTailscaleDaemonLabel(helperInstalled: Bool, activeBrewLabels: [String]) -> String? {
    guard helperInstalled else { return nil }
    return activeBrewLabels.first
}

private func activeCompetingBrewDaemonLabels() -> [String] {
    var active: [String] = []
    for label in competingBrewTailscaleLabels {
        let output = commandOutput("/bin/launchctl", ["print", "system/\(label)"])
        if output.contains("state = running") || output.contains("pid = ") {
            active.append(label)
        }
    }
    return active
}

/// Local, side-effect-free checks on routes and DNS. `tailscaleState` is nil
/// when the daemon could not be asked.
func diagnoseNetwork(netstat: String,
                     ifconfig: String,
                     dns: String,
                     tailscaleState: String?,
                     selfIPs: [String] = [],
                     exitNodeActive: Bool = false,
                     corpDNSEnabled: Bool = true,
                     competingBrewDaemon: String? = nil) -> [NetworkProblem] {
    let live = liveInterfaces(ifconfig: ifconfig)
    var problems: [NetworkProblem] = []

    var unscopedDefault = false
    var liveHalves = Set<String>()
    var routedInterfaces: [String] = []
    for row in routeRows(netstat) {
        let destination = String(row[0])
        let iface = String(row[3])
        if destination == "default" && !row[2].contains(Character("I")) {
            unscopedDefault = true
            routedInterfaces.append(iface)
        } else if destination == "0/1" || destination == "128.0/1" {
            routedInterfaces.append(iface)
            if live.contains(iface) { liveHalves.insert(destination) }
        }
    }
    if livePhysicalUplinkPresent(netstat: netstat, ifconfig: ifconfig), !unscopedDefault, liveHalves.count < 2 {
        problems.append(.noPrimaryRoute)
    }
    if let dead = routedInterfaces.first(where: { $0.hasPrefix("utun") && !live.contains($0) }) {
        problems.append(.deadTunnelRoute(dead))
    }

    let trimmedDNS = dns.trimmingCharacters(in: .whitespacesAndNewlines)
    let server = primaryNameserver(scutilDNS: dns)
    if let server = server {
        if server == "100.100.100.100", let state = tailscaleState, !["Running", "Starting"].contains(state) {
            problems.append(.staleTailscaleDNS)
        }
    }
    if tailscaleState == "Running", exitNodeActive, corpDNSEnabled, !trimmedDNS.isEmpty, server != "100.100.100.100" {
        problems.append(.missingExitNodeDNS)
    }
    if let conflict = conflictingTailscaleTunnel(ifconfig: ifconfig, selfIPs: selfIPs, tailscaleState: tailscaleState) {
        problems.append(.conflictingTailscale(conflict))
    }
    if let brewDaemon = competingBrewDaemon {
        problems.append(.competingTailscaleDaemon(brewDaemon))
    }
    return problems
}

/// Classifies a failed internet probe (both `captive.apple.com` attempts timed out)
/// after routes and DNS looked sane. With Tailscale Running and an exit node
/// active, the exit node's TCP/DNS path is considered wedged even when DISCO
/// (`tailscale ping`) still answers, so reconnect Tailscale instead of warning
/// only: the physical uplink is already proven up, and Wi-Fi is never bounced.
func classifyFailedInternetProbe(tailscaleState: String?, exitNodeTarget: String?) -> NetworkProblem {
    if tailscaleState == "Running", exitNodeTarget != nil { return .exitNodeUnreachable }
    return .noInternet
}

/// Any HTTP answer, a captive portal included, proves the path works; only a
/// timeout or connection failure counts. macOS probes the same URL itself.
func internetAnswers() -> Bool {
    let code = commandOutput("/usr/bin/curl", ["-s", "-m", "6", "-o", "/dev/null", "-w", "%{http_code}",
                                               "http://captive.apple.com/hotspot-detect.html"])
    return !code.isEmpty && code != "000"
}

extension AppDelegate {
    static let autoRepairNetworkKey = "autoRepairNetwork"

    var autoRepairNetwork: Bool {
        get { UserDefaults.standard.object(forKey: AppDelegate.autoRepairNetworkKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: AppDelegate.autoRepairNetworkKey) }
    }

    var networkBusy: Bool {
        commandInProgress || loginInProgress || pendingReconnect != nil || repairingNetwork
    }

    func startNetworkHealthMonitor() {
        let timer = Timer(timeInterval: 20, repeats: true) { [weak self] _ in self?.checkNetworkHealth() }
        RunLoop.main.add(timer, forMode: .common)
        healthTimer = timer
        scheduleHealthCheck(after: 10)
    }

    func scheduleHealthCheck(after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.checkNetworkHealth() }
    }

    /// Background thread only. Cheap local checks first; the internet probe
    /// and exit-node ping run only when routes and DNS look sane.
    func evaluateNetworkHealth(probe: Bool = true) -> NetworkHealthReport {
        let netstat = commandOutput("/usr/sbin/netstat", ["-rn", "-f", "inet"])
        let ifconfig = commandOutput("/sbin/ifconfig", [])
        let dns = commandOutput("/usr/sbin/scutil", ["--dns"])
        let status = fetchStatus()
        var report = NetworkHealthReport(checked: true)
        report.uplink = livePhysicalUplinkPresent(netstat: netstat, ifconfig: ifconfig)
        report.xrayTunnelActive = xrayTunnelPresent(ifconfig: ifconfig)
        guard report.uplink else { return report }
        let selfIPs = status?.selfNode?.TailscaleIPs ?? []
        let activeExitNode = status?.backendState == "Running" && exitNodeTarget(of: status) != nil
        let corpDNSEnabled = activeExitNode ? (fetchPrefs()?.CorpDNS ?? true) : true
        let helperInstalled = FileManager.default.fileExists(atPath: TailbarHelperService.daemonPlistPath)
        let competingBrew = competingTailscaleDaemonLabel(
            helperInstalled: helperInstalled,
            activeBrewLabels: helperInstalled ? activeCompetingBrewDaemonLabels() : []
        )
        report.problems = diagnoseNetwork(netstat: netstat,
                                          ifconfig: ifconfig,
                                          dns: dns,
                                          tailscaleState: status?.backendState,
                                          selfIPs: selfIPs,
                                          exitNodeActive: activeExitNode,
                                          corpDNSEnabled: corpDNSEnabled,
                                          competingBrewDaemon: competingBrew)
        report.probed = probe
        let localBroken = report.problems.contains {
            switch $0 {
            case .noPrimaryRoute, .deadTunnelRoute, .staleTailscaleDNS: return true
            default: return false
            }
        }
        if probe, !localBroken, !internetAnswers(), !internetAnswers() {
            let target = status?.backendState == "Running" ? exitNodeTarget(of: status) : nil
            report.problems.append(classifyFailedInternetProbe(tailscaleState: status?.backendState,
                                                               exitNodeTarget: target))
        }
        return report
    }

    func checkNetworkHealth() {
        guard !healthCheckRunning, !terminating, !networkBusy else { return }
        healthCheckRunning = true
        // Routes and DNS are checked every time; the internet probe at most once
        // a minute, unless it is confirming a problem already seen.
        let probe = problemSince != nil || Date().timeIntervalSince(lastInternetProbe) >= 60
        if probe { lastInternetProbe = Date() }
        DispatchQueue.global(qos: .utility).async {
            let report = self.evaluateNetworkHealth(probe: probe)
            DispatchQueue.main.async {
                self.healthCheckRunning = false
                self.handleHealthReport(report)
            }
        }
    }

    func handleHealthReport(_ fresh: NetworkHealthReport) {
        var report = fresh
        // A check that skipped the internet probe cannot clear a failed probe;
        // otherwise it would also reset the automatic-repair limit.
        if !report.probed, report.uplink, report.problems.isEmpty {
            report.problems = networkHealth.problems.filter { (problem: NetworkProblem) -> Bool in
                problem == .noInternet || problem == .exitNodeUnreachable
            }
        }
        let changed = report.line != networkHealth.line
        networkHealth = report
        if changed {
            updateDashboard()
            if !trackingMenu { rebuildMenu(status: currentStatus) }
        }
        guard !report.problems.isEmpty else {
            problemSince = nil
            autoRepairAttempts = 0
            repairGaveUpNotified = false
            return
        }
        let action = autoRepairAction(for: report.problems, xrayTunnelActive: report.xrayTunnelActive)
        guard action != .none else {
            problemSince = nil
            return
        }
        guard autoRepairNetwork, !networkBusy, !terminating else { return }
        // Routes and DNS settle for several seconds while the root route helper
        // restores /0: act only on a problem that is still there after 20 s.
        guard let since = problemSince else {
            problemSince = Date()
            scheduleHealthCheck(after: 20)
            return
        }
        guard Date().timeIntervalSince(since) >= 20 else { return }
        guard autoRepairAttempts < 2 else {
            if !repairGaveUpNotified {
                repairGaveUpNotified = true
                postNotification(title: "Network still broken",
                                 body: report.problems.map(\.summary).joined(separator: "\n") + "\nAutomatic repair stopped. Check the network and the exit node, then use Repair Network.")
            }
            return
        }
        if let last = lastAutoRepair, Date().timeIntervalSince(last) < 120 { return }
        autoRepairAttempts += 1
        lastAutoRepair = Date()
        switch action {
        case .reconnectTailscale:
            // Routes and DNS are fine; only the tunnel to the exit node is stuck.
            reconnectTailscale(nil)
        case .repairNetwork:
            startNetworkRepair(automatic: true)
        case .none:
            break
        }
    }

    @objc func repairNetwork(_ sender: Any?) {
        startNetworkRepair(automatic: false)
    }

    /// The manual cure, automated: stop Tailscale, restart Wi-Fi, wait for the
    /// uplink, then restore Tailscale as it was.
    func startNetworkRepair(automatic: Bool) {
        guard !networkBusy, !terminating else { return }
        let wasRunning = currentStatus?.backendState == "Running" && currentPrefs?.LoggedOut != true
        let before = wasRunning ? makeReconnectSnapshot() : nil
        repairingNetwork = true
        commandInProgress = true
        updateDashboard()
        if !trackingMenu { rebuildMenu(status: currentStatus) }
        DispatchQueue.global(qos: .userInitiated).async {
            var snapshot = before
            snapshot?.xrayTunnel = xrayTunnelPresent(ifconfig: commandOutput("/sbin/ifconfig", []))
            if wasRunning { self.takeTailscaleDown() }
            let cycled = self.restartWiFi()
            var uplink = false
            for _ in 0..<30 {
                if livePhysicalUplinkPresent(
                    netstat: commandOutput("/usr/sbin/netstat", ["-rn", "-f", "inet"]),
                    ifconfig: commandOutput("/sbin/ifconfig", [])
                ) { uplink = true; break }
                Thread.sleep(forTimeInterval: 2)
            }
            if !uplink {
                // E.g. a phone hotspot that macOS does not rejoin by itself:
                // hand over to the wake path, which waits for Wi-Fi indefinitely.
                DispatchQueue.main.async {
                    self.repairingNetwork = false
                    self.commandInProgress = false
                    self.postNotification(title: "Waiting for Wi-Fi", body: "Wi-Fi was restarted but has not reconnected. Join your network; Tailscale will follow.")
                    if let snapshot = snapshot {
                        self.pendingReconnect = snapshot
                        self.recoverAfterWake()
                    } else {
                        self.updateDashboard()
                        self.refresh()
                    }
                }
                return
            }
            var restored: (ok: Bool, outcome: String)?
            if let snapshot = snapshot {
                self.waitForXrayTunnel(snapshot, timeout: 45)
                Thread.sleep(forTimeInterval: 3)
                restored = self.restoreTailscale(snapshot)
            } else {
                Thread.sleep(forTimeInterval: 3)
            }
            let after = self.evaluateNetworkHealth()
            DispatchQueue.main.async {
                self.repairingNetwork = false
                self.commandInProgress = false
                self.previousBackendState = nil
                self.networkHealth = after
                if after.problems.isEmpty {
                    self.problemSince = nil
                    self.autoRepairAttempts = 0
                    var body = cycled ? "Wi-Fi restarted" : "Wi-Fi could not be restarted by the app"
                    if let restored = restored {
                        body += restored.ok ? "; Tailscale reconnected" : "; Tailscale did not come back: " + restored.outcome.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    self.postNotification(title: "Network repaired", body: body)
                } else if !automatic || self.autoRepairAttempts >= 2 {
                    self.repairGaveUpNotified = true
                    var body = after.problems.map(\.summary).joined(separator: "\n")
                    if !cycled { body += "\nThe app could not restart Wi-Fi; turn it off and on in Control Center." }
                    self.postNotification(title: "Network still broken", body: body)
                }
                self.updateDashboard()
                self.refresh()
            }
        }
    }

    /// Restarts Wi-Fi when it is the uplink (or no uplink is up at all).
    /// Background thread only. Returns false when Wi-Fi was not restarted.
    func restartWiFi() -> Bool {
        guard let wifi = CWWiFiClient.shared().interface(), let name = wifi.interfaceName, wifi.powerOn() else { return false }
        let uplinks = defaultRouteInterfaces(netstat: commandOutput("/usr/sbin/netstat", ["-rn", "-f", "inet"]))
            .filter { !$0.hasPrefix("utun") }
        // An Ethernet uplink is not ours to bounce; Wi-Fi is merely idle then.
        guard uplinks.isEmpty || uplinks.contains(name) else { return false }
        do {
            try wifi.setPower(false)
            Thread.sleep(forTimeInterval: 2)
            try wifi.setPower(true)
            return true
        } catch {
            // CoreWLAN refused (e.g. "Require administrator authorization" for
            // Wi-Fi power); try the command-line route once.
            _ = commandOutput("/usr/sbin/networksetup", ["-setairportpower", name, "off"])
            Thread.sleep(forTimeInterval: 2)
            let wentOff = !wifi.powerOn()
            _ = commandOutput("/usr/sbin/networksetup", ["-setairportpower", name, "on"])
            // Never leave Wi-Fi off, whatever failed above.
            if !wifi.powerOn() { try? wifi.setPower(true) }
            return wentOff && wifi.powerOn()
        }
    }
}
