import AppKit
import Foundation

let homebrewBin = "/opt/homebrew/bin/brew"

/// Strips Tailscale's commit suffix (e.g. "1.104.7-tcbc74fe48" -> "1.104.7").
func normalizedTailscaleVersion(_ raw: String?) -> String? {
    guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
    if text.hasPrefix("v") { text.removeFirst() }
    if let dash = text.firstIndex(of: "-") { text = String(text[..<dash]) }
    if let plus = text.firstIndex(of: "+") { text = String(text[..<plus]) }
    return text.isEmpty ? nil : text
}

struct BrewTailscaleInfo: Equatable {
    let installedVersion: String?
    let availableVersion: String?
    let outdated: Bool
}

private struct BrewInfoPayload: Decodable {
    struct Formula: Decodable {
        struct Versions: Decodable { let stable: String? }
        struct InstalledEntry: Decodable { let version: String? }
        let versions: Versions?
        let installed: [InstalledEntry]?
        let outdated: Bool?
    }
    let formulae: [Formula]?
}

func parseBrewTailscaleInfo(_ json: String) -> BrewTailscaleInfo? {
    guard let data = json.data(using: .utf8),
          let payload = try? JSONDecoder().decode(BrewInfoPayload.self, from: data),
          let formula = payload.formulae?.first else { return nil }
    let installed = normalizedTailscaleVersion(formula.installed?.last?.version)
    let available = normalizedTailscaleVersion(formula.versions?.stable)
    let outdated = formula.outdated ?? (installed != nil && available != nil && installed != available)
    return BrewTailscaleInfo(installedVersion: installed, availableVersion: available, outdated: outdated)
}

struct DaemonUpdateState: Equatable {
    var runningVersion: String?
    var installedVersion: String?
    var availableVersion: String?
    var outdated = false
    var checking = false
    var updating = false
    var progress = ""
    var lastError: String?
    var brewAvailable = FileManager.default.isExecutableFile(atPath: homebrewBin)

    var needsDaemonRestart: Bool {
        guard let running = runningVersion, let installed = installedVersion else { return false }
        return running != installed
    }

    var canUpdate: Bool {
        brewAvailable && !checking && !updating && (outdated || needsDaemonRestart)
    }

    var summaryLine: String {
        if updating { return progress.isEmpty ? "Updating tailscaled…" : progress }
        if checking { return "Checking Homebrew for updates…" }
        if let err = lastError, !err.isEmpty { return "⚠ \(err)" }
        if !brewAvailable {
            if let running = runningVersion { return "v\(running) · Homebrew not found at \(homebrewBin)" }
            return "Homebrew not found at \(homebrewBin)"
        }
        if outdated, let avail = availableVersion {
            let cur = runningVersion ?? installedVersion ?? "?"
            return "v\(cur) → v\(avail) available via Homebrew"
        }
        if needsDaemonRestart, let installed = installedVersion, let running = runningVersion {
            return "v\(installed) installed (daemon still running v\(running))"
        }
        if let ver = runningVersion ?? installedVersion {
            return "v\(ver) · Up to date"
        }
        return "Version not checked yet"
    }

    var actionButtonTitle: String {
        if updating { return "Updating…" }
        if needsDaemonRestart && !outdated, let installed = installedVersion {
            return "Restart daemon (v\(installed))"
        }
        if outdated, let avail = availableVersion {
            return "Update tailscaled to v\(avail)"
        }
        return "Update tailscaled"
    }

    var menuUpdateTitle: String? {
        if updating { return progress.isEmpty ? "Updating tailscaled…" : progress }
        if outdated, let avail = availableVersion {
            let cur = runningVersion ?? installedVersion ?? "?"
            return "Update tailscaled (\(cur) → \(avail))…"
        }
        if needsDaemonRestart, let installed = installedVersion {
            return "Restart tailscaled to apply v\(installed)…"
        }
        return nil
    }
}

@discardableResult
func runBrew(_ args: [String], noAutoUpdate: Bool = false, timeout: TimeInterval = 120) -> (output: String, exitCode: Int32) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: homebrewBin)
    process.arguments = args
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/bin:/bin:/usr/sbin:/sbin"
    env["HOMEBREW_NO_ENV_HINTS"] = "1"
    env["HOMEBREW_NO_COLOR"] = "1"
    if noAutoUpdate { env["HOMEBREW_NO_AUTO_UPDATE"] = "1" }
    process.environment = env
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do {
        try process.run()
    } catch {
        return (error.localizedDescription, -1)
    }
    let deadline = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
    deadline.schedule(deadline: .now() + timeout)
    deadline.setEventHandler { if process.isRunning { process.terminate() } }
    deadline.resume()
    defer { deadline.cancel() }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (String(data: data, encoding: .utf8) ?? "", process.terminationStatus)
}

/// Builds the privileged shell command used to restart the tailscaled daemon.
/// When Tailbar's single root helper (`app.tailbar.helperd`) is installed, we
/// kickstart it directly and NEVER fall through to `brew services restart
/// tailscale`, which would install a competing `sh.brew.tailscale` daemon.
func daemonRestartShellCommand(helperInstalled: Bool) -> String {
    if helperInstalled {
        return "launchctl kickstart -k system/\(TailbarHelperService.daemonLabel)"
    }
    return "launchctl kickstart -k system/sh.brew.tailscale 2>/dev/null || launchctl kickstart -k system/homebrew.mxcl.tailscale 2>/dev/null || /opt/homebrew/bin/brew services restart tailscale"
}

/// Fallback when the user runs plain `brew services` (or an older wrapper that
/// does not auto-reload on symlink change): asks macOS for administrator
/// authorization once to kickstart the root tailscaled LaunchDaemon.
@discardableResult
func restartDaemonWithAdminPrompt() -> (output: String, exitCode: Int32) {
    let helperInstalled = FileManager.default.fileExists(atPath: TailbarHelperService.daemonPlistPath)
    let shell = daemonRestartShellCommand(helperInstalled: helperInstalled)
    let script = "do shell script \"\(shell)\" with administrator privileges"
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    process.arguments = ["-e", script]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do {
        try process.run()
    } catch {
        return (error.localizedDescription, -1)
    }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (String(data: data, encoding: .utf8) ?? "", process.terminationStatus)
}

private func conciseError(_ raw: String, fallback: String) -> String {
    let lines = raw.split(separator: "\n")
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
    let picked = lines.last(where: { $0.hasPrefix("Error:") || $0.contains("error") }) ?? lines.last
    guard let picked = picked, !picked.isEmpty else { return fallback }
    return picked.count > 160 ? String(picked.prefix(160)) + "…" : picked
}

extension AppDelegate {
    func checkDaemonUpdate(refreshFormula: Bool) {
        guard !daemonUpdate.checking, !daemonUpdate.updating, !terminating else { return }
        guard FileManager.default.isExecutableFile(atPath: homebrewBin) else {
            daemonUpdate.brewAvailable = false
            updateDashboard()
            return
        }
        daemonUpdate.brewAvailable = true
        daemonUpdate.checking = true
        daemonUpdate.lastError = nil
        updateDashboard()
        DispatchQueue.global(qos: .utility).async {
            if refreshFormula {
                _ = runBrew(["update"], timeout: 90)
            }
            let running = normalizedTailscaleVersion(fetchStatus()?.version)
            let (json, code) = runBrew(["info", "--json=v2", "tailscale"], noAutoUpdate: true, timeout: 30)
            let parsed = code == 0 ? parseBrewTailscaleInfo(json) : nil
            DispatchQueue.main.async {
                self.daemonUpdate.checking = false
                self.daemonUpdate.runningVersion = running ?? self.daemonUpdate.runningVersion
                if let parsed = parsed {
                    self.daemonUpdate.installedVersion = parsed.installedVersion
                    self.daemonUpdate.availableVersion = parsed.availableVersion
                    self.daemonUpdate.outdated = parsed.outdated
                    self.daemonUpdate.lastError = nil
                } else if refreshFormula {
                    self.daemonUpdate.lastError = conciseError(json, fallback: "Couldn't read Homebrew formula info")
                }
                self.updateDashboard()
                if !self.trackingMenu { self.rebuildMenu(status: self.currentStatus) }
            }
        }
    }

    @objc func upgradeDaemon(_ sender: Any?) {
        guard !daemonUpdate.updating, !networkBusy, !terminating else { return }
        guard FileManager.default.isExecutableFile(atPath: homebrewBin) else { return }
        let wasRunning = currentStatus?.backendState == "Running" && currentPrefs?.LoggedOut != true
        let snapshot = wasRunning ? makeReconnectSnapshot() : nil
        let restartOnly = daemonUpdate.needsDaemonRestart && !daemonUpdate.outdated
        daemonUpdate.updating = true
        daemonUpdate.lastError = nil
        daemonUpdate.progress = restartOnly ? "Restarting tailscaled…" : "Updating Homebrew…"
        commandInProgress = true
        updateDashboard()
        if !trackingMenu { rebuildMenu(status: currentStatus) }

        func setProgress(_ message: String) {
            DispatchQueue.main.async {
                self.daemonUpdate.progress = message
                self.updateDashboard()
                if !self.trackingMenu { self.rebuildMenu(status: self.currentStatus) }
            }
        }

        DispatchQueue.global(qos: .userInitiated).async {
            var failure: String?

            if !restartOnly {
                setProgress("Updating Homebrew…")
                _ = runBrew(["update"], timeout: 90)
                setProgress("Upgrading tailscale via Homebrew…")
                let (out, code) = runBrew(["upgrade", "tailscale"], noAutoUpdate: true, timeout: 240)
                if code != 0 && !out.contains("already installed") {
                    failure = conciseError(out, fallback: "brew upgrade tailscale failed (exit \(code))")
                }
            }

            let (infoJSON, infoCode) = runBrew(["info", "--json=v2", "tailscale"], noAutoUpdate: true, timeout: 30)
            let info = infoCode == 0 ? parseBrewTailscaleInfo(infoJSON) : nil
            let targetVersion = info?.installedVersion

            if failure == nil {
                if wasRunning {
                    setProgress("Disconnecting Tailscale…")
                    self.takeTailscaleDown()
                }
                setProgress("Restarting tailscaled daemon…")
                var restarted = false
                if let target = targetVersion {
                    // The Tailbar wrapper watches /opt/homebrew/opt/tailscale and
                    // automatically restarts tailscaled within ~5 s with no prompt.
                    for _ in 0..<10 {
                        if normalizedTailscaleVersion(fetchStatus()?.version) == target {
                            restarted = true
                            break
                        }
                        Thread.sleep(forTimeInterval: 1)
                    }
                    if !restarted {
                        setProgress("Administrator approval needed to restart tailscaled…")
                        let (adminOut, adminCode) = restartDaemonWithAdminPrompt()
                        if adminCode != 0 {
                            failure = conciseError(adminOut, fallback: "Daemon restart cancelled; restart tailscaled manually")
                        } else {
                            for _ in 0..<10 {
                                if normalizedTailscaleVersion(fetchStatus()?.version) == target {
                                    restarted = true
                                    break
                                }
                                Thread.sleep(forTimeInterval: 1)
                            }
                        }
                    }
                }
                if failure == nil, wasRunning, let snapshot = snapshot {
                    setProgress("Reconnecting Tailscale…")
                    _ = self.restoreTailscale(snapshot)
                }
                if failure == nil && targetVersion != nil && !restarted {
                    failure = "Upgraded on disk to v\(targetVersion!), but running daemon has not restarted yet"
                }
            }

            let finalRunning = normalizedTailscaleVersion(fetchStatus()?.version)
            DispatchQueue.main.async {
                self.commandInProgress = false
                self.daemonUpdate.updating = false
                self.daemonUpdate.progress = ""
                self.daemonUpdate.runningVersion = finalRunning ?? self.daemonUpdate.runningVersion
                if let info = info {
                    self.daemonUpdate.installedVersion = info.installedVersion
                    self.daemonUpdate.availableVersion = info.availableVersion
                    self.daemonUpdate.outdated = info.outdated
                }
                self.daemonUpdate.lastError = failure
                if let failure = failure {
                    self.postNotification(title: "tailscaled update incomplete", body: failure)
                } else if let ver = finalRunning ?? targetVersion {
                    self.postNotification(title: "tailscaled updated", body: "Now running Tailscale v\(ver)")
                }
                self.updateDashboard()
                self.refresh()
            }
        }
    }
}
