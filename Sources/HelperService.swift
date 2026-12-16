import AppKit
import Foundation

enum HelperRegistrationState: Equatable {
    case enabled
    case notRunning
    case notInstalled
    case error(String)
}

enum HelperAction: Equatable {
    case openLoginItems
}

struct HelperPresentation: Equatable {
    let title: String
    let detail: String
    let action: HelperAction?
}

func helperActionTitle(_ action: HelperAction) -> String {
    switch action {
    case .openLoginItems: return "Open Login Items & Extensions"
    }
}

func helperPresentation(for state: HelperRegistrationState) -> HelperPresentation {
    switch state {
    case .enabled:
        return HelperPresentation(
            title: "Enabled",
            detail: "Tailbar's single root helper (app.tailbar.helperd) is installed and running. It supervises tailscaled and the route/DNS watchdog together under one background item.",
            action: .openLoginItems
        )
    case .notRunning:
        return HelperPresentation(
            title: "Installed, not running",
            detail: "The single root helper LaunchDaemon app.tailbar.helperd is installed, but launchd reports it is not running. Reinstall Tailbar with install.sh/install-release.sh or check Login Items & Extensions → Allow in Background.",
            action: .openLoginItems
        )
    case .notInstalled:
        return HelperPresentation(
            title: "Not installed",
            detail: "The single root helper LaunchDaemon app.tailbar.helperd is not installed (or needs an update). Run install.sh or install-release.sh to install or update Tailbar and its helper.",
            action: nil
        )
    case .error(let message):
        return HelperPresentation(
            title: "Error",
            detail: "\(message)\n\nRun install.sh or install-release.sh to reinstall Tailbar's single root helper.",
            action: nil
        )
    }
}

struct HelperStatusPresentation: Equatable {
    var state: HelperRegistrationState = .notInstalled

    var title: String { helperPresentation(for: state).title }
    var detail: String { helperPresentation(for: state).detail }
    var action: HelperAction? { helperPresentation(for: state).action }
}

enum TailbarHelperService {
    static let daemonLabel = "app.tailbar.helperd"
    static let daemonPlistPath = "/Library/LaunchDaemons/app.tailbar.helperd.plist"
    static let helperExecutablePath = "/Library/PrivilegedHelperTools/app.tailbar.helper/TailbarHelper"

    static func currentState() -> HelperRegistrationState {
        let files = FileManager.default
        guard files.fileExists(atPath: daemonPlistPath),
              files.isExecutableFile(atPath: helperExecutablePath) else {
            return .notInstalled
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["print", "system/\(daemonLabel)"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? .enabled : .notRunning
        } catch {
            return .error("Could not query launchd: \(error.localizedDescription)")
        }
    }

    static func openLoginItems() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}

extension AppDelegate {
    func refreshHelperStatus() {
        let observed = TailbarHelperService.currentState()
        if helperStatus.state != observed {
            helperStatus.state = observed
            updateDashboard()
        }
        syncAppUpdateWithHelper()
    }

    func openLoginItemsSettings() {
        TailbarHelperService.openLoginItems()
    }
}
