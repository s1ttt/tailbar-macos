import Darwin
import Foundation

/// Injectable side effects for the helper-side stale Tailbar.app recovery.
/// Production uses the defaults (real `ps`, `kill`, `/dev/console` owner and
/// `launchctl asuser ... open`); tests and mock runs supply pure closures so
/// they never touch live processes, `/Applications` or launchd.
struct HelperStaleAppRecoveryEnvironment {
    var startupDelay: TimeInterval
    var terminationGrace: TimeInterval
    var killGrace: TimeInterval
    var listProcesses: () -> [TailbarAppProcess]
    var isProcessAlive: (Int32) -> Bool
    var sendSignal: (Int32, Int32) -> Void
    var consoleUserUID: () -> UInt32?
    var launchApp: (_ appBundlePath: String, _ consoleUID: UInt32) -> Bool
    var sleep: (TimeInterval) -> Void

    init(
        startupDelay: TimeInterval = 5,
        terminationGrace: TimeInterval = 2.5,
        killGrace: TimeInterval = 1.5,
        listProcesses: @escaping () -> [TailbarAppProcess] = HelperStaleAppRecovery.listProcesses,
        isProcessAlive: @escaping (Int32) -> Bool = HelperStaleAppRecovery.isProcessAlive,
        sendSignal: @escaping (Int32, Int32) -> Void = HelperStaleAppRecovery.sendSignal,
        consoleUserUID: @escaping () -> UInt32? = HelperStaleAppRecovery.consoleUserUID,
        launchApp: @escaping (_ appBundlePath: String, _ consoleUID: UInt32) -> Bool = HelperStaleAppRecovery.launchApp,
        sleep: @escaping (TimeInterval) -> Void = { interval in
            let clamped = max(0, min(interval, 10))
            usleep(UInt32(clamped * 1_000_000))
        }
    ) {
        self.startupDelay = startupDelay
        self.terminationGrace = terminationGrace
        self.killGrace = killGrace
        self.listProcesses = listProcesses
        self.isProcessAlive = isProcessAlive
        self.sendSignal = sendSignal
        self.consoleUserUID = consoleUserUID
        self.launchApp = launchApp
        self.sleep = sleep
    }
}

enum HelperStaleAppRecovery {
    static func listProcesses() -> [TailbarAppProcess] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-axo", "pid=,uid=,lstart=,comm="]
        process.standardInput = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        environment["LC_ALL"] = "C"
        environment["LANG"] = "C"
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return []
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return [] }
        let output = String(data: data, encoding: .utf8) ?? ""
        return parseTailbarProcessList(output)
    }

    static func isProcessAlive(_ pid: Int32) -> Bool {
        guard pid > 1 else { return false }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    static func sendSignal(_ pid: Int32, _ signal: Int32) {
        guard pid > 1 else { return }
        _ = kill(pid, signal)
    }

    /// Returns the GUI console user's UID, or nil when the console is owned by
    /// root/loginwindow (no logged-in GUI session to launch the app in).
    static func consoleUserUID() -> UInt32? {
        var info = stat()
        guard lstat("/dev/console", &info) == 0,
              info.st_uid != 0,
              getpwuid(info.st_uid) != nil else { return nil }
        return UInt32(info.st_uid)
    }

    /// Launches the app only inside the console user's GUI session via
    /// `launchctl asuser`; never runs `open` as root outside that session.
    static func launchApp(appBundlePath: String, consoleUID: UInt32) -> Bool {
        guard consoleUID != 0 else { return false }
        if runLaunchctlOpen([ "asuser", String(consoleUID), "/usr/bin/open", "-a", appBundlePath ]) {
            return true
        }
        return runLaunchctlOpen([ "asuser", String(consoleUID), "/usr/bin/open", "-n", "-a", appBundlePath ])
    }

    private static func runLaunchctlOpen(_ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        process.environment = environment
        do {
            try process.run()
        } catch {
            return false
        }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
