import AppKit

/// UserDefaults-backed app preferences with explicit defaults.
enum TailbarPreferences {
    static let hideDockWhenClosedKey = "hideDockWhenClosed"

    /// Hide the Dock icon once all Tailbar windows are closed. Defaults to
    /// `true`, matching official Tailscale: cold launch and closed windows
    /// stay in `.accessory` mode so status item clicks never pull the app out
    /// of a full-screen Space.
    static var hideDockWhenClosed: Bool {
        get { hideDockWhenClosed(in: .standard) }
        set { hideDockWhenClosedSet(newValue, in: .standard) }
    }

    static func hideDockWhenClosed(in defaults: UserDefaults) -> Bool {
        guard defaults.object(forKey: hideDockWhenClosedKey) != nil else { return true }
        return defaults.bool(forKey: hideDockWhenClosedKey)
    }

    static func hideDockWhenClosedSet(_ value: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: hideDockWhenClosedKey)
    }
}

/// Activation policy for the app. Keeping `.accessory` when `hideDockWhenClosed`
/// is enabled (the default) guarantees the native `NSStatusItem` menu opens
/// reliably over macOS full-screen Spaces even when Dashboard or Settings is
/// open on another Desktop Space. When a Tailbar window is actually visible on
/// the active Space, switch to `.regular` so the open Dashboard/Settings window
/// behaves like a real foreground macOS app (Dock dot, Cmd+Tab, app menu bar).
func desiredActivationPolicy(hideDockWhenClosed: Bool,
                             hasVisibleWindow: Bool,
                             hasWindowOnActiveSpace: Bool) -> NSApplication.ActivationPolicy {
    if !hideDockWhenClosed { return .regular }
    return (hasVisibleWindow && hasWindowOnActiveSpace) ? .regular : .accessory
}

extension AppDelegate {
    func buildApplicationMenu() {
        let main = NSMenu()
        let application = NSMenuItem()
        let menu = NSMenu()
        for (title, action, key) in [
            ("Open Tailbar", #selector(showDashboard(_:)), "0"),
            ("Settings…", #selector(showSettingsWindow(_:)), ","),
            ("Hide Tailbar", #selector(NSApplication.hide(_:)), "h"),
            ("Quit", #selector(quitApp(_:)), "q")
        ] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = action == #selector(NSApplication.hide(_:)) ? NSApp : self
            menu.addItem(item)
        }
        application.submenu = menu
        let statusMenu = NSMenuItem(title: "Open Menu Bar", action: #selector(showStatusMenu(_:)), keyEquivalent: "m")
        statusMenu.keyEquivalentModifierMask = [.command, .shift]
        statusMenu.target = self
        menu.insertItem(statusMenu, at: 1)
        main.addItem(application)
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        main.addItem(editItem)
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.mainMenu = main
        NSApp.windowsMenu = windowMenu
    }

    /// Creates the main window controller (with every callback wired) without
    /// ordering its window on screen. Settings and Diagnostics can share the
    /// same model without forcing the main window open first.
    @discardableResult
    func ensureDashboardController() -> DashboardController {
        if let dashboard { return dashboard }
        let controller = DashboardController()
        controller.onConnect = { [weak self] in
            guard let self = self else { return }
            if self.currentPrefs?.LoggedOut == true || self.currentStatus?.backendState == "NeedsLogin" {
                self.startConnectOrLogin()
            } else { self.toggleConnection(NSMenuItem()) }
        }
        controller.onExit = { [weak self] target in
            let item = NSMenuItem()
            item.representedObject = target
            self?.selectExitNode(item)
        }
        controller.onHideDock = { [weak self] value in
            TailbarPreferences.hideDockWhenClosed = value
            self?.applyActivationPolicy()
        }
        controller.onPing = { [weak self] ip in
            let item = NSMenuItem(); item.representedObject = ip; self?.pingPeer(item)
        }
        controller.onPreference = { [weak self] key in
            let item = NSMenuItem(); item.representedObject = key; self?.togglePref(item)
        }
        controller.onLaunchAtLogin = { [weak self] in self?.toggleLaunchAtLogin(NSMenuItem()) }
        controller.onAdvertiseExitNode = { [weak self] in self?.toggleAdvertiseExitNode(NSMenuItem()) }
        controller.onReconnectAcrossSleep = { [weak self] value in self?.reconnectAcrossSleep = value }
        controller.onReconnect = { [weak self] in self?.reconnectTailscale(nil) }
        controller.model.reconnectAcrossSleep = reconnectAcrossSleep
        controller.onAutoRepair = { [weak self] value in
            self?.autoRepairNetwork = value
            if value { self?.checkNetworkHealth() }
        }
        controller.onRepairNetwork = { [weak self] in self?.repairNetwork(nil) }
        controller.model.autoRepair = autoRepairNetwork
        controller.onCheckDaemonUpdate = { [weak self] in self?.checkDaemonUpdate(refreshFormula: true) }
        controller.onUpgradeDaemon = { [weak self] in self?.upgradeDaemon(nil) }
        controller.onCheckAppUpdate = { [weak self] in self?.checkAppUpdate() }
        controller.onInstallAppUpdate = { [weak self] in self?.installAppUpdate() }
        controller.onOpenLoginItems = { [weak self] in self?.openLoginItemsSettings() }
        controller.onCopyHelperInstallCommand = { [weak self] in self?.copyHelperInstallCommand() }
        controller.onAccount = { [weak self] in
            self?.buildAccountMenu().popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
        controller.onOpenSettings = { [weak self] in self?.showSettingsWindow(nil) }
        controller.onClose = { [weak self, weak controller] in
            self?.restoreAccessoryPolicyIfNoWindowsVisible(closing: controller?.window)
        }
        wireXrayCallbacks(on: controller)
        dashboard = controller
        return controller
    }

    /// Visible Tailbar windows, optionally ignoring one that is in the process
    /// of closing (NSWindowDelegate's `windowWillClose` fires while AppKit
    /// still reports the closing window as visible).
    func visibleTailbarWindows(excluding excluded: NSWindow? = nil) -> [NSWindow] {
        var windows: [NSWindow] = []
        for window in [dashboard?.window, settingsWindow?.window] {
            guard let window, window !== excluded, window.isVisible else { continue }
            windows.append(window)
        }
        return windows
    }

    func applyActivationPolicy(excluding excluded: NSWindow? = nil) {
        let visible = visibleTailbarWindows(excluding: excluded)
        let target = desiredActivationPolicy(
            hideDockWhenClosed: TailbarPreferences.hideDockWhenClosed,
            hasVisibleWindow: !visible.isEmpty,
            hasWindowOnActiveSpace: visible.contains { $0.isOnActiveSpace || $0.isKeyWindow }
        )
        if NSApp.activationPolicy() != target {
            NSApp.setActivationPolicy(target)
        }
    }

    func restoreAccessoryPolicyIfNoWindowsVisible(closing closingWindow: NSWindow? = nil) {
        applyActivationPolicy(excluding: closingWindow)
        // Re-evaluate once AppKit finishes closing the window so a stale
        // `isVisible` never leaves an accessory app stuck on the Dock.
        DispatchQueue.main.async { [weak self] in
            self?.applyActivationPolicy()
        }
    }

    @objc func showDashboard(_ sender: Any?) {
        applyActivationPolicy()
        let controller = ensureDashboardController()
        updateDashboard()
        // Opening a window always opts into `.regular` immediately before
        // ordering front so cold launch or opening from a full-screen Space
        // creates a real foreground window with a live Dock dot.
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        controller.showWindow(nil)
        controller.window?.deminiaturize(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        controller.window?.makeFirstResponder(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showDashboard(nil)
        refresh()
        return false
    }

    @objc func showSettingsWindow(_ sender: Any?) {
        applyActivationPolicy()
        let controller = ensureDashboardController()
        updateDashboard()
        if settingsWindow == nil {
            let windowController = SettingsWindowController(model: controller.model)
            windowController.onClose = { [weak self, weak windowController] in
                self?.restoreAccessoryPolicyIfNoWindowsVisible(closing: windowController?.window)
            }
            settingsWindow = windowController
        }
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        settingsWindow?.showWindow(nil)
        settingsWindow?.window?.deminiaturize(nil)
        settingsWindow?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func showDiagnosticsFromMenu(_ sender: Any?) {
        showDashboard(nil)
        dashboard?.showDiagnostics()
    }

    @objc func showStatusMenu(_ sender: Any?) {
        statusItem?.button?.performClick(nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // The in-app updater replaces Tailbar.app and restarts the helper first;
        // exiting here must not disconnect Tailscale or stop Xray for the new app.
        if relaunchingForUpdate { return .terminateNow }
        if terminating { return .terminateNow }
        terminating = true
        pendingReconnect = nil
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceObservers.removeAll()
        timer?.invalidate()
        healthTimer?.invalidate()
        stopAnimating()
        eventRefresh?.cancel()
        eventPipe?.fileHandleForReading.readabilityHandler = nil
        if let process = eventProcess, process.isRunning { process.terminate() }

        let state = currentStatus?.backendState
        let shouldDisconnect = state == "Running" || state == "Starting"
        let manager = xrayManager

        DispatchQueue.global(qos: .userInitiated).async {
            // Stop Xray before/alongside Tailscale so the app never leaves the
            // helper's Xray TUN (and any fail-closed guard) behind on quit.
            manager.stopForTermination()
            if shouldDisconnect {
                self.takeTailscaleDown()
            }
            DispatchQueue.main.async {
                NSApp.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }

    /// Closes SwiftUI sheets (Settings/Diagnostics) and any AppKit attached
    /// sheet / modal session before an update relaunch terminates the app.
    /// AppKit refuses `NSApp.terminate(nil)` while a modal sheet is attached.
    func dismissModalWindowsForUpdateRelaunch() {
        dashboard?.model.sheet = nil
        for window in NSApp.windows {
            if let sheet = window.attachedSheet {
                window.endSheet(sheet)
                sheet.orderOut(nil)
            }
        }
        if let modal = NSApp.modalWindow {
            NSApp.abortModal()
            modal.orderOut(nil)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        terminating = true
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceObservers.removeAll()
        timer?.invalidate()
        healthTimer?.invalidate()
        stopAnimating()
        eventRefresh?.cancel()
        eventPipe?.fileHandleForReading.readabilityHandler = nil
        if let process = eventProcess, process.isRunning { process.terminate() }
    }

    func updateDashboard() {
        dashboard?.model.transport = clientTransport
        dashboard?.model.networkHealth = networkHealth.line
        dashboard?.model.daemonUpdate = daemonUpdate
        dashboard?.model.appUpdate = appUpdate
        dashboard?.model.helper = helperStatus
        dashboard?.model.startingService = currentStatus == nil && Date().timeIntervalSince(launchDate) < 15
        updateXrayDashboardFields()
        dashboard?.update(status: currentStatus, prefs: currentPrefs,
                          busy: loginInProgress || commandInProgress || repairingNetwork || daemonUpdate.updating || appUpdate.updating,
                          proxy: proxyStatus, route: routeStatus)
    }

    func startEventWatcher() {
        guard !terminating, eventProcess == nil else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tailscaleBin)
        process.arguments = ["--socket=\(tailscaleSocket)", "debug", "watch-ipn", "--initial", "--peer-changes=false", "--peer-patches=false"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        eventParser = JSONObjectStream()
        eventProcess = process
        eventPipe = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async {
                guard let self = self, self.eventProcess === process, !self.terminating else { return }
                let events = self.eventParser.feed(data)
                for event in events {
                    if let state = event["State"] as? Int {
                        let names = ["NoState", "InUseOtherUser", "NeedsLogin", "NeedsMachineAuth", "Stopped", "Starting", "Running"]
                        if names.indices.contains(state) {
                            self.stateRevision += 1
                            self.currentStatus?.backendState = names[state]
                            // Do not wait for the slower full snapshot to start/stop animation.
                            if state == 5 { self.startAnimatingIfNeeded() }
                            else { self.updateIcon(status: self.currentStatus) }
                            self.updateDashboard()
                        }
                    }
                }
                guard !events.isEmpty else { return }
                self.eventRefresh?.cancel()
                let work = DispatchWorkItem { [weak self] in self?.refresh() }
                self.eventRefresh = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
            }
        }
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self = self, self.eventProcess === process else { return }
                self.eventPipe?.fileHandleForReading.readabilityHandler = nil
                self.eventProcess = nil
                self.eventPipe = nil
                guard !self.terminating else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.startEventWatcher() }
            }
        }
        do { try process.run() }
        catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            eventProcess = nil
            eventPipe = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.startEventWatcher() }
        }
    }

    /// Local route lookup, not a reachability test and not a public-IP request.
    func readRouteStatus(_ status: TSStatus?) -> String {
        guard status?.backendState == "Running", status?.exitNodeStatus?.ID != nil else {
            return "Exit node not active"
        }
        func output(_ path: String, _ arguments: [String]) -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return "" }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(data: data, encoding: .utf8) ?? ""
        }
        let route = output("/sbin/route", ["-n", "get", "203.0.113.1"])
        guard let line = route.split(separator: "\n").first(where: { $0.contains("interface:") }),
              let iface = line.split(separator: ":").last?.trimmingCharacters(in: .whitespaces),
              iface.hasPrefix("utun") else {
            return "⚠ Exit node selected, but the test IPv4 route does not go through Tailscale"
        }
        let addresses = status?.selfNode?.TailscaleIPs ?? []
        let config = output("/sbin/ifconfig", [iface])
        let matches = config.split(separator: "\n").contains { line in
            let fields = line.split(whereSeparator: { $0.isWhitespace })
            return fields.count > 1 && fields[0] == "inet" && addresses.contains(String(fields[1]))
        }
        return matches ? "IPv4 route → Tailscale (\(iface)) · reachability not tested" : "⚠ Test IPv4 route goes through another VPN (\(iface))"
    }
}
