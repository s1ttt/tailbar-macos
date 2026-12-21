import AppKit
import Foundation
import UniformTypeIdentifiers

extension AppDelegate {
    // MARK: Setup / refresh hooks

    func configureXrayIntegration() {
        let manager = xrayManager
        manager.onUpdate = { [weak self] in
            let apply = {
                self?.updateDashboard()
                if let self, !self.trackingMenu {
                    self.rebuildMenu(status: self.currentStatus)
                }
            }
            if Thread.isMainThread {
                apply()
            } else {
                DispatchQueue.main.async(execute: apply)
            }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            manager.handleLaunch()
            manager.refreshDueSubscriptionsIfNeeded()
        }
    }

    /// Called from the regular refresh timer/menu refresh. Polls the helper and
    /// lets the manager refresh due subscriptions in the background.
    func xrayTick() {
        let manager = xrayManager
        DispatchQueue.global(qos: .utility).async {
            manager.refreshStatus()
            manager.refreshDueSubscriptionsIfNeeded()
        }
    }

    func updateXrayDashboardFields() {
        guard let dashboard else { return }
        dashboard.model.xrayData = xrayManager.data
        dashboard.model.xrayPresentation = xrayManager.presentation
        dashboard.model.xraySubscriptionErrors = xrayManager.subscriptionErrors
        dashboard.model.xrayPingResults = xrayManager.pingResults
        let pingSettings = xrayManager.data.pingSettings
        if dashboard.model.xrayPingSettingsSynced != pingSettings {
            dashboard.model.xrayPingSettingsSynced = pingSettings
            dashboard.model.xrayPingURLDraft = pingSettings.testURL
            dashboard.model.xrayPingConcurrencyDraft = "\(pingSettings.concurrency)"
        }
    }

    // MARK: Menu bar

    func buildXrayMenu() -> NSMenu {
        let manager = xrayManager
        let snapshot = manager.data
        let presentation = manager.presentation
        let submenu = NSMenu()
        submenu.autoenablesItems = false

        let status = NSMenuItem(title: "Status: \(presentation.statusSummary)", action: nil, keyEquivalent: "")
        status.isEnabled = false
        submenu.addItem(status)

        if !presentation.helperReachable {
            let helper = NSMenuItem(title: presentation.helperLine, action: nil, keyEquivalent: "")
            helper.isEnabled = false
            submenu.addItem(helper)
        }

        let toggle = NSMenuItem(title: presentation.isOn ? "Turn Xray Off" : "Turn Xray On",
                                action: #selector(toggleXrayMenuAction(_:)),
                                keyEquivalent: "")
        toggle.target = self
        toggle.state = presentation.isOn ? .on : .off
        toggle.isEnabled = !presentation.isBusy
        toggle.toolTip = presentation.isOn
            ? "Stop the Xray TUN tunnel; Tailscale runs directly"
            : "Start the Xray TUN tunnel and run Tailscale over it"
        submenu.addItem(toggle)

        let selectedName = snapshot.resolveConfig(id: snapshot.selectedProfileID)?.displayName ?? "None"
        let current = NSMenuItem(title: "Profile: \(selectedName)", action: nil, keyEquivalent: "")
        current.isEnabled = false
        current.toolTip = "Currently selected Xray profile"
        submenu.addItem(current)

        if let selectedID = snapshot.selectedProfileID,
           let pingResult = manager.pingResult(for: selectedID) {
            let ping = NSMenuItem(title: "Ping: \(XrayPingFormatting.label(for: pingResult))",
                                  action: nil,
                                  keyEquivalent: "")
            ping.isEnabled = false
            ping.toolTip = "Latest ping result for the selected profile"
            submenu.addItem(ping)
        }

        submenu.addItem(.separator())

        let choose = NSMenuItem(title: "Choose Profile", action: nil, keyEquivalent: "")
        let chooseMenu = NSMenu()
        let rows = xrayServerRows(from: snapshot, sort: .name)
        if rows.isEmpty {
            let empty = NSMenuItem(title: "No profiles available", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            chooseMenu.addItem(empty)
        }
        let favoriteIDs = Set(snapshot.favoriteProfileIDs)
        let favoriteRows = rows.filter { favoriteIDs.contains($0.id) }
        if !favoriteRows.isEmpty {
            let favoritesHeader = NSMenuItem(title: "Favorites", action: nil, keyEquivalent: "")
            favoritesHeader.isEnabled = false
            chooseMenu.addItem(favoritesHeader)
            for row in favoriteRows {
                chooseMenu.addItem(xrayChooseProfileMenuItem(row, selectedID: snapshot.selectedProfileID, starred: true))
            }
            chooseMenu.addItem(.separator())
        }
        for row in rows where !favoriteIDs.contains(row.id) {
            chooseMenu.addItem(xrayChooseProfileMenuItem(row, selectedID: snapshot.selectedProfileID, starred: false))
        }
        choose.submenu = chooseMenu
        choose.isEnabled = !rows.isEmpty && !presentation.isBusy
        submenu.addItem(choose)

        submenu.addItem(.separator())

        if let error = presentation.lastError, !error.isEmpty {
            let errorItem = NSMenuItem(title: "Error: \(error)", action: nil, keyEquivalent: "")
            errorItem.isEnabled = false
            errorItem.toolTip = error
            submenu.addItem(errorItem)
        }

        let manage = NSMenuItem(title: "Manage Xray…", action: #selector(showXrayDashboard(_:)), keyEquivalent: "")
        manage.target = self
        submenu.addItem(manage)

        return submenu
    }

    private func xrayChooseProfileMenuItem(_ row: XrayServerRow,
                                           selectedID: String?,
                                           starred: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: "\(row.name) — \(row.protocolLabel)",
                              action: #selector(selectXrayProfileFromMenu(_:)),
                              keyEquivalent: "")
        item.target = self
        item.representedObject = row.id
        item.state = selectedID == row.id ? .on : .off
        item.toolTip = "\(row.endpoint) · \(row.securityTransport) · \(row.subscriptionName)"
        if starred {
            item.image = NSImage(systemSymbolName: "star.fill", accessibilityDescription: "Favorite")
        }
        return item
    }

    // MARK: Dashboard callback wiring (called from AppLifecycle.showDashboard)

    func wireXrayCallbacks(on controller: DashboardController) {
        controller.onXrayToggle = { [weak self] in self?.xrayToggleAction() }
        controller.onXraySelectConfig = { [weak self] id in self?.xraySelectConfig(id: id) }
        controller.onXrayAddSubscription = { [weak self] url, name, interval in
            self?.xrayAddSubscription(url: url, name: name, interval: interval)
        }
        controller.onXrayRefreshSubscription = { [weak self] id in self?.xrayRefreshSubscription(id: id) }
        controller.onXrayRemoveSubscription = { [weak self] id in self?.xrayRemoveSubscription(id: id) }
        controller.onXraySetSubscriptionInterval = { [weak self] id, seconds in
            self?.xraySetSubscriptionInterval(id: id, seconds: seconds)
        }
        controller.onXraySetSubscriptionAutoUpdate = { [weak self] id, enabled in
            self?.xraySetSubscriptionAutoUpdate(id: id, enabled: enabled)
        }
        controller.onXrayToggleSubscriptionPin = { [weak self] id in
            self?.toggleXraySubscriptionPin(id: id)
        }
        controller.onXrayUpdateSubscription = { [weak self] id, name, url in
            self?.xrayUpdateSubscription(id: id, name: name, url: url)
        }
        controller.onXrayToggleFavorite = { [weak self] id in
            self?.toggleXrayFavorite(id: id)
        }
        controller.onXrayPingSubscription = { [weak self] id in
            self?.pingXraySubscription(id: id)
        }
        controller.onXrayImportText = { [weak self] text in self?.xrayImportText(text) }
        controller.onXrayImportFile = { [weak self] in self?.xrayImportFileAction() }
        controller.onXrayRemoveManualConfig = { [weak self] id in self?.xrayRemoveManualConfig(id: id) }
        controller.onXraySetAutoConnect = { [weak self] value in self?.xraySetAutoConnect(value) }
        controller.onXraySetSendHWID = { [weak self] value in self?.xraySetSendHWID(value) }
        controller.onXrayRefreshStatus = { [weak self] in self?.xrayTick() }
        controller.onXrayPingAll = { [weak self] in self?.xrayPingAll() }
        controller.onXrayPingConfig = { [weak self] id in self?.xrayPingConfig(id: id) }
        controller.onXrayCancelPing = { [weak self] in self?.xrayCancelPing() }
        controller.onXraySetPingSettings = { [weak self] url, concurrency in
            self?.xraySetPingSettings(url: url, concurrency: concurrency)
        }
    }

    // MARK: Actions

    func xrayToggleAction() {
        let manager = xrayManager
        performXrayWork { try manager.toggleXray(); return nil }
    }

    func xraySelectConfig(id: String) {
        let manager = xrayManager
        performXrayWork { try manager.selectConfig(id: id); return nil }
    }

    func xrayAddSubscription(url: String, name: String, interval: TimeInterval) {
        let manager = xrayManager
        performXrayWork { [weak self] in
            let subscription = try manager.addSubscription(url: url, name: name, updateInterval: interval)
            DispatchQueue.main.async {
                self?.dashboard?.model.xrayNewSubscriptionURL = ""
                self?.dashboard?.model.xrayNewSubscriptionName = ""
            }
            _ = try manager.refreshSubscription(id: subscription.id)
            return "Subscription added and updated"
        }
    }

    func xrayRefreshSubscription(id: String) {
        let manager = xrayManager
        performXrayWork {
            do {
                let updated = try manager.refreshSubscription(id: id)
                let count = updated.profiles.count + updated.importedConfigs.count
                return "Subscription updated (\(count) item\(count == 1 ? "" : "s"))"
            } catch {
                // The manager stores the message per subscription; the card shows it.
                return nil
            }
        }
    }

    func xrayRemoveSubscription(id: String) {
        let manager = xrayManager
        performXrayWork { try manager.removeSubscription(id: id); return "Subscription removed" }
    }

    func xraySetSubscriptionInterval(id: String, seconds: TimeInterval) {
        let manager = xrayManager
        performXrayWork {
            try manager.setSubscriptionInterval(id: id, seconds: seconds)
            return "Auto-update set to every \(XrayAutoUpdatePolicy.intervalLabel(seconds))"
        }
    }

    func xraySetSubscriptionAutoUpdate(id: String, enabled: Bool) {
        let manager = xrayManager
        performXrayWork {
            try manager.setSubscriptionAutoUpdate(id: id, enabled: enabled)
            return enabled ? "Auto-update enabled" : "Auto-update set to manual"
        }
    }

    func toggleXraySubscriptionPin(id: String) {
        let manager = xrayManager
        performXrayWork {
            let pinned = try manager.toggleSubscriptionPinned(id: id)
            return pinned ? "Pinned subscription to top" : "Unpinned subscription"
        }
    }

    func xrayUpdateSubscription(id: String, name: String, url: String) {
        let manager = xrayManager
        performXrayWork {
            try manager.updateSubscription(id: id, name: name, url: url)
            return "Subscription details updated"
        }
    }

    func toggleXrayFavorite(id: String) {
        let manager = xrayManager
        performXrayWork {
            let favorite = try manager.toggleFavorite(id: id)
            return favorite ? "Added to Favorites" : "Removed from Favorites"
        }
    }

    func pingXraySubscription(id: String) {
        xrayManager.pingSubscription(id: id)
        refreshPingDashboardFields()
    }

    func xrayImportText(_ text: String) {
        if let subscriptionURL = XraySubscriptionClient.detectSubscriptionURL(in: text) {
            DispatchQueue.main.async { self.dashboard?.model.xrayImportText = "" }
            xrayAddSubscription(url: subscriptionURL, name: "", interval: XrayAutoUpdatePolicy.defaultInterval)
            return
        }
        let manager = xrayManager
        performXrayWork { [weak self] in
            let result = try manager.importText(text)
            DispatchQueue.main.async { self?.dashboard?.model.xrayImportText = "" }
            return result.summary
        }
    }

    func xrayImportFileAction() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.title = "Import Xray Config"
        panel.prompt = "Import"
        panel.allowedContentTypes = [UTType.json, UTType.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let manager = xrayManager
        performXrayWork { try manager.importFile(at: url).summary }
    }

    func xrayRemoveManualConfig(id: String) {
        let manager = xrayManager
        performXrayWork {
            let removed = try manager.removeManualConfig(id: id)
            return removed ? "Removed imported config" : nil
        }
    }

    func xraySetAutoConnect(_ value: Bool) {
        let manager = xrayManager
        performXrayWork {
            try manager.setAutoConnect(value)
            return value ? "Xray will start automatically at launch" : "Xray auto-start disabled"
        }
    }

    func xraySetSendHWID(_ value: Bool) {
        let manager = xrayManager
        performXrayWork {
            try manager.setSendHWID(value)
            return value
                ? "HWID will be sent when refreshing subscriptions"
                : "HWID will not be sent when refreshing subscriptions"
        }
    }

    func xrayPingAll() {
        xrayManager.pingAllProfiles()
        refreshPingDashboardFields()
    }

    func xrayPingConfig(id: String) {
        xrayManager.pingProfiles(ids: [id])
        refreshPingDashboardFields()
    }

    func xrayCancelPing() {
        xrayManager.cancelPing()
        refreshPingDashboardFields()
    }

    private func refreshPingDashboardFields() {
        guard let dashboard else { return }
        dashboard.model.xrayPingResults = xrayManager.pingResults
        dashboard.model.xrayPresentation = xrayManager.presentation
        dashboard.model.xrayActionError = nil
        dashboard.model.xrayNotice = nil
    }

    func xraySetPingSettings(url: String, concurrency: Int) {
        let manager = xrayManager
        performXrayWork {
            var settings = manager.data.pingSettings
            settings.testURL = url
            settings.concurrency = concurrency
            try manager.updatePingSettings(settings)
            return "Ping settings saved"
        }
    }

    private func performXrayWork(_ work: @escaping () throws -> String?) {
        let manager = xrayManager
        if let dashboard {
            dashboard.model.xrayActionError = nil
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome: Result<String?, Error>
            do {
                outcome = .success(try work())
            } catch {
                outcome = .failure(error)
            }
            switch outcome {
            case .success(let notice):
                DispatchQueue.main.async {
                    self.dashboard?.model.xrayActionError = nil
                    self.dashboard?.model.xrayNotice = notice
                    self.updateDashboard()
                    if !self.trackingMenu { self.rebuildMenu(status: self.currentStatus) }
                }
            case .failure(let error):
                let message = xrayErrorMessage(error)
                let duplicate = manager.presentation.lastError == message
                DispatchQueue.main.async {
                    self.dashboard?.model.xrayActionError = duplicate ? nil : message
                    self.dashboard?.model.xrayNotice = nil
                    self.updateDashboard()
                    if !self.trackingMenu { self.rebuildMenu(status: self.currentStatus) }
                }
            }
        }
    }

    @objc func toggleXrayMenuAction(_ sender: NSMenuItem) {
        xrayToggleAction()
    }

    @objc func selectXrayProfileFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        xraySelectConfig(id: id)
    }

    @objc func showXrayDashboard(_ sender: Any?) {
        showDashboard(nil)
        dashboard?.model.chooseSection("Xray")
    }
}
