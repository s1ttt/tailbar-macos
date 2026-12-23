import AppKit
import Foundation

enum HelperRegistrationState: Equatable {
    case enabled
    case outdated
    case notRunning
    case notInstalled
    case error(String)
}

enum HelperAction: Equatable {
    case openLoginItems
    case copyInstallCommand
}

let tailbarHelperInstallCommand = "curl -fsSL https://raw.githubusercontent.com/s1ttt/tailbar-macos/main/install-release.sh | bash"

struct HelperPresentation: Equatable {
    let title: String
    let detail: String
    let action: HelperAction?
}

func helperActionTitle(_ action: HelperAction) -> String {
    switch action {
    case .openLoginItems: return "Open Login Items & Extensions"
    case .copyInstallCommand: return "Copy Update Command"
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
    case .outdated:
        return HelperPresentation(
            title: "Update required",
            detail: "This Tailbar.app is newer than the installed root helper and watchdog (for example after updating Tailbar from a DMG). Copy the update command and run it in Terminal to update the helper:\n\(tailbarHelperInstallCommand)",
            action: .copyInstallCommand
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

/// True when the installed root helper executable and watchdog script are
/// byte-for-byte identical to the copies embedded in the running app bundle.
/// `installedPath` is the helper directory
/// (`/Library/PrivilegedHelperTools/app.tailbar.helper`).
func installedHelperMatchesBundle(bundlePath: String, installedPath: String) -> Bool {
    func matches(_ bundleRelativePath: String, _ installedRelativePath: String) -> Bool {
        let bundleURL = URL(fileURLWithPath: bundlePath).appendingPathComponent(bundleRelativePath)
        let installedURL = URL(fileURLWithPath: installedPath).appendingPathComponent(installedRelativePath)
        guard let bundleData = try? Data(contentsOf: bundleURL),
              let installedData = try? Data(contentsOf: installedURL) else { return false }
        return bundleData == installedData
    }
    return matches("Contents/Library/HelperTools/TailbarHelper", "TailbarHelper") &&
        matches("Contents/Resources/Helper/tailscale-watchdog.sh", "Resources/tailscale-watchdog.sh")
}

enum TailbarHelperService {
    static let daemonLabel = "app.tailbar.helperd"
    static let daemonPlistPath = "/Library/LaunchDaemons/app.tailbar.helperd.plist"
    static let helperDirectoryPath = "/Library/PrivilegedHelperTools/app.tailbar.helper"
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
            guard process.terminationStatus == 0 else { return .notRunning }
            let bundlePath = Bundle.main.bundlePath
            let embeddedHelper = URL(fileURLWithPath: bundlePath)
                .appendingPathComponent("Contents/Library/HelperTools/TailbarHelper").path
            if files.fileExists(atPath: embeddedHelper),
               !installedHelperMatchesBundle(bundlePath: bundlePath, installedPath: helperDirectoryPath) {
                return .outdated
            }
            return .enabled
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

    func copyHelperInstallCommand() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(tailbarHelperInstallCommand, forType: .string)
        postNotification(title: "Update command copied",
                         body: "Paste it in Terminal to reinstall Tailbar's root helper.")
    }
}
