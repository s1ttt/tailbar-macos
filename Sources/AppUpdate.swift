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
        guard !appUpdate.checking, !appUpdate.updating, !terminating else { return }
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

    func installAppUpdate() {
        guard !appUpdate.updating, !appUpdate.checking, !terminating,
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
            let initial: AppUpdateStatus
            do {
                initial = try client.installUpdate(timeout: 10)
            } catch {
                DispatchQueue.main.async { [weak self] in
                    self?.finishAppUpdateFailure(error)
                }
                return
            }
            DispatchQueue.main.async { [weak self] in
                self?.applyAppUpdateStatus(initial, target: target)
            }
            self?.pollAppUpdate(client: client, target: target)
        }
    }

    private func pollAppUpdate(client: XrayHelperClient, target: String) {
        let deadline = Date().addingTimeInterval(600)
        var unreachableSince: Date?
        while Date() < deadline {
            do {
                let status = try client.updateStatus(timeout: 5)
                unreachableSince = nil
                DispatchQueue.main.async { [weak self] in
                    self?.applyAppUpdateStatus(status, target: target)
                }
                if status.phase == .installed || status.phase == .failed { return }
            } catch {
                if unreachableSince == nil { unreachableSince = Date() }
                if let since = unreachableSince, Date().timeIntervalSince(since) > 60 {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.appUpdate.updating, !self.relaunchingForUpdate else { return }
                        self.appUpdate.updating = false
                        self.appUpdate.progress = ""
                        self.appUpdate.lastError = "Tailbar helper stopped responding during the update"
                        self.updateDashboard()
                    }
                    return
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.appUpdate.updating, !self.relaunchingForUpdate else { return }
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
            self?.finishAppUpdateFailure(HelperAppUpdateError.timeout)
        }
    }

    private func applyAppUpdateStatus(_ status: AppUpdateStatus, target: String) {
        guard appUpdate.updating, !relaunchingForUpdate else { return }
        if let message = status.message, !message.isEmpty {
            appUpdate.progress = message
        }
        if let version = status.targetVersion, !version.isEmpty {
            appUpdate.latestVersion = version
        }
        switch status.phase {
        case .failed:
            appUpdate.updating = false
            appUpdate.progress = ""
            appUpdate.lastError = status.error ?? "Update failed"
            updateDashboard()
        case .installed:
            appUpdate.progress = "Restarting Tailbar…"
            updateDashboard()
            relaunchAfterAppUpdate()
        default:
            updateDashboard()
        }
    }

    private func finishAppUpdateFailure(_ error: Error) {
        guard appUpdate.updating, !relaunchingForUpdate else { return }
        appUpdate.updating = false
        appUpdate.progress = ""
        let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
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
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 1; /usr/bin/open -a /Applications/Tailbar.app"]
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
        NSApp.terminate(nil)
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
