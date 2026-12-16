import AppKit
import Foundation

func appBundleShortVersion() -> String {
    (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.0.0"
}

struct AppUpdateState: Equatable {
    var installedVersion: String
    var latestVersion: String?
    var releasePageURL: URL?
    var checking = false
    var updating = false
    var progress = ""
    var lastError: String?

    init(installedVersion: String = appBundleShortVersion()) {
        self.installedVersion = installedVersion
    }

    var updateAvailable: Bool {
        isNewerAppVersion(latestVersion, than: installedVersion)
    }

    var canInstall: Bool {
        updateAvailable && !checking && !updating
    }

    var summaryLine: String {
        if updating { return progress.isEmpty ? "Updating Tailbar…" : progress }
        if checking { return "Checking GitHub for releases…" }
        if let error = lastError, !error.isEmpty { return "⚠ \(error)" }
        if let latest = latestVersion {
            if updateAvailable { return "v\(installedVersion) → v\(latest) available" }
            return "v\(installedVersion) · Up to date"
        }
        return "v\(installedVersion) · Check GitHub for updates"
    }

    var checkButtonTitle: String {
        checking ? "Checking…" : "Check for updates"
    }

    var installButtonTitle: String {
        if updating { return "Updating…" }
        if let latest = latestVersion, updateAvailable { return "Update to v\(latest)" }
        return "Update Tailbar"
    }
}

extension AppDelegate {
    func checkAppUpdate() {
        guard !appUpdate.checking, !appUpdate.updating, !terminating, !relaunchingForUpdate else { return }
        appUpdate.checking = true
        appUpdate.latestVersion = nil
        appUpdate.releasePageURL = nil
        appUpdate.lastError = nil
        updateDashboard()

        var request = URLRequest(url: TailbarUpdateConstants.latestReleaseAPI)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Tailbar/\(appUpdate.installedVersion)", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self, !self.terminating else { return }
                self.appUpdate.checking = false
                defer { self.updateDashboard() }
                if let error {
                    self.appUpdate.lastError = "Could not reach GitHub: \(error.localizedDescription)"
                    return
                }
                guard let http = response as? HTTPURLResponse else {
                    self.appUpdate.lastError = "GitHub returned an invalid response"
                    return
                }
                guard (200..<300).contains(http.statusCode) else {
                    self.appUpdate.lastError = http.statusCode == 403
                        ? "GitHub API rate limit reached; try again later"
                        : "GitHub returned HTTP \(http.statusCode)"
                    return
                }
                guard let data else {
                    self.appUpdate.lastError = "GitHub returned an empty response"
                    return
                }
                do {
                    let release = try parseTailbarLatestRelease(data)
                    guard let version = release.version else {
                        throw TailbarUpdateSupportError.invalidReleaseTag(release.tagName)
                    }
                    let zipName = expectedReleaseZipName(for: version)
                    guard release.containsAsset(named: zipName) else {
                        throw TailbarUpdateSupportError.missingReleaseAsset(zipName)
                    }
                    self.appUpdate.latestVersion = version
                    self.appUpdate.releasePageURL = release.htmlURL.flatMap { URL(string: $0) }
                    self.appUpdate.lastError = nil
                } catch {
                    self.appUpdate.lastError = error.localizedDescription
                }
            }
        }.resume()
    }

    /// Queries the helper for an update that was already running when the app
    /// launched/refreshed, so progress is adopted instead of starting a second
    /// install or losing the state after a crash/relaunch.
    func syncAppUpdateWithHelper() {
        guard !terminating, !relaunchingForUpdate,
              !appUpdate.updating, !appUpdatePolling,
              !appUpdateStatusSyncInFlight else { return }
        appUpdateStatusSyncInFlight = true
        let client = XrayHelperClient(
            socketPath: XrayHelperConstants.socketPath,
            connectTimeout: 1,
            responseTimeout: 3
        )
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let status = try? client.updateStatus(timeout: 3)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.appUpdateStatusSyncInFlight = false
                guard let status, !self.terminating, !self.relaunchingForUpdate,
                      !self.appUpdate.updating, !self.appUpdatePolling else { return }
                let decision = classifyAppUpdateStatus(status, installedVersion: self.appUpdate.installedVersion)
                guard case .ignore = decision else {
                    _ = self.handleHelperUpdateStatus(status, fallbackTarget: nil, client: client)
                    return
                }
            }
        }
    }

    func installAppUpdate() {
        guard !appUpdate.updating, !appUpdate.checking, !terminating, !relaunchingForUpdate,
              !appUpdatePolling, !networkBusy, !commandInProgress, !loginInProgress,
              !repairingNetwork, !daemonUpdate.updating,
              appUpdate.updateAvailable, let target = appUpdate.latestVersion else { return }
        guard Bundle.main.bundlePath == TailbarUpdateConstants.appBundlePath else {
            appUpdate.lastError = "In-app updates require Tailbar installed at /Applications/Tailbar.app"
            updateDashboard()
            return
        }
        appUpdate.updating = true
        appUpdate.progress = "Starting update…"
        appUpdate.lastError = nil
        updateDashboard()

        let client = XrayHelperClient(
            socketPath: XrayHelperConstants.socketPath,
            connectTimeout: 2,
            responseTimeout: 10
        )
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let initial = try client.installUpdate(timeout: 10)
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.terminating, !self.relaunchingForUpdate else { return }
                    _ = self.handleHelperUpdateStatus(initial, fallbackTarget: target, client: client)
                }
            } catch {
                // The helper may already be running an update (e.g. the app was
                // restarted mid-update). Adopt that status instead of failing.
                let existing = try? client.updateStatus(timeout: 5)
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.terminating, !self.relaunchingForUpdate else { return }
                    if let existing,
                       case .adoptActive = classifyAppUpdateStatus(existing, installedVersion: self.appUpdate.installedVersion) {
                        _ = self.handleHelperUpdateStatus(existing, fallbackTarget: target, client: client)
                    } else {
                        self.finishAppUpdateFailure(error)
                    }
                }
            }
        }
    }

    private func startAppUpdatePolling(client: XrayHelperClient) {
        guard !appUpdatePolling else { return }
        appUpdatePolling = true
        appUpdatePollGeneration += 1
        let generation = appUpdatePollGeneration
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let deadline = Date().addingTimeInterval(TailbarUpdateConstants.updatePollDeadlineSeconds)
            var unreachableSince: Date?
            var reachedTerminal = false
            while Date() < deadline {
                var cancelled = false
                DispatchQueue.main.sync {
                    guard let self else { cancelled = true; return }
                    cancelled = self.terminating || self.relaunchingForUpdate
                        || !self.appUpdatePolling
                        || self.appUpdatePollGeneration != generation
                }
                if cancelled { reachedTerminal = true; break }
                do {
                    let status = try client.updateStatus(timeout: 5)
                    unreachableSince = nil
                    var terminal = false
                    DispatchQueue.main.sync {
                        guard let self, self.appUpdatePolling,
                              self.appUpdatePollGeneration == generation,
                              !self.terminating, !self.relaunchingForUpdate else {
                            terminal = true
                            return
                        }
                        terminal = self.handleHelperUpdateStatus(status, fallbackTarget: nil, client: nil)
                    }
                    if terminal {
                        reachedTerminal = true
                        break
                    }
                } catch {
                    if unreachableSince == nil { unreachableSince = Date() }
                    if let since = unreachableSince,
                       Date().timeIntervalSince(since) > TailbarUpdateConstants.helperUnreachableTimeoutSeconds {
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.appUpdatePolling,
                                  self.appUpdatePollGeneration == generation,
                                  self.appUpdate.updating, !self.relaunchingForUpdate else { return }
                            self.appUpdatePolling = false
                            self.finishAppUpdateFailure("Tailbar helper stopped responding during the update")
                        }
                        reachedTerminal = true
                        break
                    }
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.appUpdatePolling,
                              self.appUpdatePollGeneration == generation,
                              self.appUpdate.updating, !self.relaunchingForUpdate else { return }
                        let message = "Restarting Tailbar helper…"
                        if self.appUpdate.progress != message {
                            self.appUpdate.progress = message
                            self.updateDashboard()
                        }
                    }
                }
                Thread.sleep(forTimeInterval: 0.7)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.appUpdatePollGeneration == generation else { return }
                if self.appUpdatePolling {
                    self.appUpdatePolling = false
                    if !reachedTerminal && self.appUpdate.updating && !self.relaunchingForUpdate && !self.terminating {
                        self.finishAppUpdateFailure(HelperAppUpdateError.timeout)
                    }
                }
            }
        }
    }

    /// Applies a status returned by installUpdate/updateStatus. Returns true
    /// when the status is terminal (installed/failed) for the polling loop.
    @discardableResult
    private func handleHelperUpdateStatus(_ status: AppUpdateStatus,
                                          fallbackTarget: String?,
                                          client: XrayHelperClient?) -> Bool {
        guard !terminating, !relaunchingForUpdate else { return true }
        switch classifyAppUpdateStatus(status, installedVersion: appUpdate.installedVersion) {
        case .ignore:
            return false
        case .adoptActive(let phase, let target, let message):
            appUpdate.updating = true
            if let message, !message.isEmpty {
                appUpdate.progress = message
            } else if appUpdate.progress.isEmpty {
                appUpdate.progress = Self.defaultProgressMessage(for: phase)
            }
            if let target, !target.isEmpty {
                appUpdate.latestVersion = target
            } else if let fallbackTarget, !fallbackTarget.isEmpty {
                appUpdate.latestVersion = fallbackTarget
            }
            appUpdate.lastError = nil
            updateDashboard()
            if let client { startAppUpdatePolling(client: client) }
            return false
        case .installedCurrent(let target):
            appUpdate.updating = false
            appUpdate.progress = ""
            appUpdate.lastError = nil
            if let target { appUpdate.latestVersion = target }
            updateDashboard()
            return true
        case .installedNeedsRelaunch(let target):
            appUpdate.updating = true
            appUpdate.progress = "Restarting Tailbar…"
            appUpdate.latestVersion = target
            appUpdate.lastError = nil
            updateDashboard()
            relaunchAfterAppUpdate()
            return true
        case .failed(let message):
            finishAppUpdateFailure(message)
            return true
        }
    }

    private static func defaultProgressMessage(for phase: AppUpdatePhase) -> String {
        switch phase {
        case .checking: return "Checking GitHub for the latest release…"
        case .downloading: return "Downloading Tailbar…"
        case .verifying: return "Verifying update…"
        case .installing: return "Installing Tailbar…"
        case .restartingHelper: return "Restarting Tailbar helper…"
        case .idle: return ""
        case .installed: return "Restarting Tailbar…"
        case .failed: return "Update failed"
        }
    }

    private func finishAppUpdateFailure(_ error: Error) {
        finishAppUpdateFailure(error.localizedDescription)
    }

    private func finishAppUpdateFailure(_ rawMessage: String) {
        guard !relaunchingForUpdate else { return }
        appUpdate.updating = false
        appUpdate.progress = ""
        let message = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        appUpdate.lastError = message.isEmpty ? "Update failed" : message
        updateDashboard()
    }

    private func relaunchAfterAppUpdate() {
        guard !relaunchingForUpdate else { return }
        guard Bundle.main.bundlePath == TailbarUpdateConstants.appBundlePath else {
            appUpdate.updating = false
            appUpdate.progress = ""
            appUpdate.lastError = "Update installed; restart Tailbar manually to apply it"
            updateDashboard()
            return
        }
        relaunchingForUpdate = true
        appUpdatePollGeneration += 1
        appUpdatePolling = false
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", makeAppRelaunchShellCommand(oldPID: getpid())]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            relaunchingForUpdate = false
            appUpdate.updating = false
            appUpdate.progress = ""
            appUpdate.lastError = "Could not relaunch Tailbar: \(error.localizedDescription)"
            updateDashboard()
            return
        }

        // Dismiss SwiftUI sheets (Settings/Diagnostics) and any AppKit
        // attached sheet before asking AppKit to terminate. A still-attached
        // modal sheet makes AppKit abort termination ("App termination blocked
        // by modal sheet"), leaving the old process alive so LaunchServices
        // cannot start the new app. Give SwiftUI/AppKit a runloop turn to
        // finish the dismissal, then re-scan and terminate. The external
        // watcher independently waits for this PID to exit and escalates if
        // termination is still blocked.
        dismissModalWindowsForUpdateRelaunch()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self else { return }
            self.dismissModalWindowsForUpdateRelaunch()
            NSApp.terminate(nil)
        }
    }
}

private enum HelperAppUpdateError: LocalizedError {
    case timeout

    var errorDescription: String? {
        switch self {
        case .timeout: return "Timed out waiting for the Tailbar update to finish"
        }
    }
}
