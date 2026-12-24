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
                if let self {
                    self.applyIconUpdate(status: self.currentStatus)
                    if !self.trackingMenu {
                        self.rebuildMenu(status: self.currentStatus)
                    }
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
        return buildXrayMenu(snapshot: manager.data,
                             presentation: manager.presentation,
                             pingResults: manager.pingResults)
    }

    func buildXrayMenu(snapshot: XrayStoreData,
                       presentation: XrayPresentation,
                       pingResults: [String: XrayPingResult]) -> NSMenu {
        let submenu = NSMenu()
        submenu.autoenablesItems = false

        // 1. Status / error line (only when needed)
        if !presentation.helperReachable || presentation.lastError != nil {
            let warningTitle: String
            if !presentation.helperReachable {
                warningTitle = presentation.helperLine
            } else {
                let shortError = xrayMenuTruncatedText(presentation.lastError ?? "", maxLength: 40)
                warningTitle = shortError.isEmpty ? "Error" : "Error: \(shortError)"
            }
            let warning = NSMenuItem(title: warningTitle, action: nil, keyEquivalent: "")
            warning.isEnabled = false
            warning.toolTip = presentation.lastError
            submenu.addItem(warning)
        }

        let highlightedID = presentation.configId ?? snapshot.selectedProfileID
        let sections = xrayServerSections(from: snapshot, pingResults: pingResults)
        let favoriteRows = sections.first(where: { $0.isFavorites })?.rows ?? []

        // 2. Favorites section directly inside Xray >
        if !favoriteRows.isEmpty {
            submenu.addItem(NSMenuItem.sectionHeader(title: "Favorites"))
            for row in favoriteRows {
                submenu.addItem(xrayMenuServerItem(row,
                                                   selectedID: highlightedID,
                                                   starred: true,
                                                   busy: presentation.isBusy))
            }
            submenu.addItem(.separator())
        }

        // 3. Subscriptions & Servers, grouped by subscription (pinned first)
        for subscription in xrayOrderedSubscriptions(snapshot.subscriptions) {
            let rows = xrayMenuRows(for: subscription, pingResults: pingResults)
            let prefix = subscription.isPinned ? "📌 " : ""
            let subscriptionItem = NSMenuItem(title: "\(prefix)\(subscription.name) (\(rows.count))",
                                              action: nil,
                                              keyEquivalent: "")
            let subscriptionMenu = NSMenu()
            subscriptionMenu.autoenablesItems = false

            let update = NSMenuItem(title: "Update Subscription",
                                    action: #selector(refreshXraySubscriptionMenuAction(_:)),
                                    keyEquivalent: "")
            update.target = self
            update.representedObject = subscription.id
            update.isEnabled = !presentation.isBusy
            update.toolTip = "Refresh \(subscription.name)"
            subscriptionMenu.addItem(update)

            let pingSubscription = NSMenuItem(title: "Ping Subscription",
                                              action: #selector(pingXraySubscriptionMenuAction(_:)),
                                              keyEquivalent: "")
            pingSubscription.target = self
            pingSubscription.representedObject = subscription.id
            pingSubscription.isEnabled = !presentation.isPinging && !rows.isEmpty
            pingSubscription.toolTip = "Ping servers in \(subscription.name)"
            subscriptionMenu.addItem(pingSubscription)
            subscriptionMenu.addItem(.separator())

            if rows.isEmpty {
                let empty = NSMenuItem(title: "No servers", action: nil, keyEquivalent: "")
                empty.isEnabled = false
                subscriptionMenu.addItem(empty)
            } else {
                for row in rows {
                    subscriptionMenu.addItem(xrayMenuServerItem(row,
                                                                selectedID: highlightedID,
                                                                starred: snapshot.isFavorite(id: row.id),
                                                                busy: presentation.isBusy))
                }
            }
            subscriptionItem.submenu = subscriptionMenu
            subscriptionItem.isEnabled = true
            submenu.addItem(subscriptionItem)
        }

        let manualRows = xrayManualMenuRows(from: snapshot, pingResults: pingResults)
        if !manualRows.isEmpty {
            let importedItem = NSMenuItem(title: "Imported (\(manualRows.count))",
                                          action: nil,
                                          keyEquivalent: "")
            let importedMenu = NSMenu()
            importedMenu.autoenablesItems = false
            for row in manualRows {
                importedMenu.addItem(xrayMenuServerItem(row,
                                                        selectedID: highlightedID,
                                                        starred: snapshot.isFavorite(id: row.id),
                                                        busy: presentation.isBusy))
            }
            importedItem.submenu = importedMenu
            importedItem.isEnabled = true
            submenu.addItem(importedItem)
        }

        let hasAnyConfigs = !snapshot.allProfiles.isEmpty || !snapshot.allImportedConfigs.isEmpty
        if !hasAnyConfigs {
            let empty = NSMenuItem(title: "No servers imported", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            submenu.addItem(empty)
        }
        submenu.addItem(.separator())

        // 4. Quick Ping actions
        if presentation.isPinging {
            let cancel = NSMenuItem(title: "Cancel Ping…",
                                    action: #selector(cancelXrayPingMenuAction(_:)),
                                    keyEquivalent: "")
            cancel.target = self
            cancel.toolTip = "Stop the current ping batch"
            submenu.addItem(cancel)
        } else {
            let selectedID = snapshot.selectedProfileID
            var pingCurrentTitle = "Ping Current"
            if let selectedID,
               let result = pingResults[selectedID],
               result.state == .success,
               let latency = result.latencyMs {
                pingCurrentTitle += " (\(latency) ms)"
            }
            let pingCurrent = NSMenuItem(title: pingCurrentTitle,
                                         action: #selector(pingCurrentXrayMenuAction(_:)),
                                         keyEquivalent: "")
            pingCurrent.target = self
            pingCurrent.isEnabled = selectedID.flatMap { snapshot.resolveConfig(id: $0) } != nil
            pingCurrent.toolTip = "Ping the selected Xray server through its outbound"
            submenu.addItem(pingCurrent)

            let favoriteTargets = xrayFavoritePingTargets(from: snapshot)
            if !favoriteTargets.isEmpty {
                let pingFavorites = NSMenuItem(title: "Ping Favorites (\(favoriteTargets.count))",
                                               action: #selector(pingFavoritesXrayMenuAction(_:)),
                                               keyEquivalent: "")
                pingFavorites.target = self
                pingFavorites.isEnabled = true
                pingFavorites.toolTip = "Ping favorited Xray servers"
                submenu.addItem(pingFavorites)
            }

            let pingAll = NSMenuItem(title: "Ping All",
                                     action: #selector(pingAllXrayMenuAction(_:)),
                                     keyEquivalent: "")
            pingAll.target = self
            pingAll.isEnabled = hasAnyConfigs
            pingAll.toolTip = "Ping every Xray server"
            submenu.addItem(pingAll)
        }
        submenu.addItem(.separator())

        // 5. Quick Subscriptions & Import
        if !snapshot.subscriptions.isEmpty {
            let updateAll = NSMenuItem(title: "Update All Subscriptions",
                                       action: #selector(refreshAllXraySubscriptionsMenuAction(_:)),
                                       keyEquivalent: "")
            updateAll.target = self
            updateAll.isEnabled = !presentation.isBusy
            updateAll.toolTip = "Refresh every Xray subscription"
            submenu.addItem(updateAll)
        }
        let importItem = NSMenuItem(title: "Import from Clipboard",
                                    action: #selector(importXrayFromClipboardMenuAction(_:)),
                                    keyEquivalent: "")
        importItem.target = self
        importItem.toolTip = "Import a subscription URL, share URI or JSON config from the clipboard"
        submenu.addItem(importItem)
        submenu.addItem(.separator())

        // 6. Quick Xray Settings
        let autoConnect = NSMenuItem(title: "Auto-connect Xray",
                                     action: #selector(toggleXrayAutoConnectMenuAction(_:)),
                                     keyEquivalent: "")
        autoConnect.target = self
        autoConnect.state = snapshot.autoConnect ? .on : .off
        autoConnect.toolTip = "Start Xray automatically at launch"
        submenu.addItem(autoConnect)

        let sendHWID = NSMenuItem(title: "Send Device ID (HWID)",
                                  action: #selector(toggleXraySendHWIDMenuAction(_:)),
                                  keyEquivalent: "")
        sendHWID.target = self
        sendHWID.state = snapshot.sendHWID ? .on : .off
        sendHWID.toolTip = "Send the per-install device ID when refreshing subscriptions"
        submenu.addItem(sendHWID)
        submenu.addItem(.separator())

        // 7. Footer
        let manage = NSMenuItem(title: "Manage Xray…",
                                action: #selector(showXrayDashboard(_:)),
                                keyEquivalent: "")
        manage.target = self
        submenu.addItem(manage)

        return submenu
    }

    private func xrayMenuServerItem(_ row: XrayServerRow,
                                    selectedID: String?,
                                    starred: Bool,
                                    busy: Bool) -> NSMenuItem {
        var title = row.name
        if starred { title = "★ \(title)" }
        if let pingResult = row.pingResult {
            title += " · \(XrayPingFormatting.shortLabel(for: pingResult))"
        }
        let item = NSMenuItem(title: title,
                              action: #selector(selectXrayProfileFromMenu(_:)),
                              keyEquivalent: "")
        item.target = self
        item.representedObject = row.id
        item.state = selectedID == row.id ? .on : .off
        item.isEnabled = !busy
        item.toolTip = "\(row.endpoint) · \(row.securityTransport) · \(row.subscriptionName)"
        return item
    }

    private func xrayMenuRows(for subscription: XraySubscription,
                              pingResults: [String: XrayPingResult]) -> [XrayServerRow] {
        var rows = subscription.profiles.map {
            xrayProfileRow($0, subscriptionName: subscription.name, pingResults: pingResults)
        }
        rows += subscription.importedConfigs.map {
            xrayImportedConfigRow($0, subscriptionName: subscription.name, pingResults: pingResults)
        }
        return rows
    }

    private func xrayManualMenuRows(from snapshot: XrayStoreData,
                                    pingResults: [String: XrayPingResult]) -> [XrayServerRow] {
        var rows = snapshot.profiles.map {
            xrayProfileRow($0, subscriptionName: "Manual", pingResults: pingResults)
        }
        rows += snapshot.importedConfigs.map {
            xrayImportedConfigRow($0, subscriptionName: "Manual", pingResults: pingResults)
        }
        return rows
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
        controller.onXrayPingFavorites = { [weak self] in self?.pingXrayFavorites() }
        controller.onXrayPingConfig = { [weak self] id in self?.xrayPingConfig(id: id) }
        controller.onXrayConnectConfig = { [weak self] id in self?.xrayConnectConfig(id: id) }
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

    /// Selects a server and either switches the running tunnel to it or starts
    /// Xray with it. Runs as one manager operation so selection and start never race.
    func xrayConnectConfig(id: String) {
        let manager = xrayManager
        performXrayWork {
            try manager.selectConfig(id: id)
            if !manager.presentation.isOn {
                try manager.enableXray()
            }
            return nil
        }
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

    func refreshAllXraySubscriptions() {
        let manager = xrayManager
        performXrayWork {
            let ids = manager.data.subscriptions.map(\.id)
            guard !ids.isEmpty else { return nil }
            var updated = 0
            for id in ids {
                if (try? manager.refreshSubscription(id: id)) != nil { updated += 1 }
            }
            if updated == 0 { return nil }
            if updated == ids.count {
                return "Updated \(updated) subscription\(updated == 1 ? "" : "s")"
            }
            return "Updated \(updated) of \(ids.count) subscriptions"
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

    func pingXrayFavorites() {
        xrayManager.pingFavorites()
        refreshPingDashboardFields()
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
        if let dashboard {
            dashboard.model.xrayData = xrayManager.data
            dashboard.model.xrayPingResults = xrayManager.pingResults
            dashboard.model.xrayPresentation = xrayManager.presentation
            dashboard.model.xrayActionError = nil
            dashboard.model.xrayNotice = nil
        }
        if !trackingMenu { rebuildMenu(status: currentStatus) }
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

    @objc func refreshXraySubscriptionMenuAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        xrayRefreshSubscription(id: id)
    }

    @objc func pingXraySubscriptionMenuAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        pingXraySubscription(id: id)
    }

    @objc func pingCurrentXrayMenuAction(_ sender: NSMenuItem) {
        guard let id = xrayManager.data.selectedProfileID else { return }
        xrayPingConfig(id: id)
    }

    @objc func pingFavoritesXrayMenuAction(_ sender: NSMenuItem) {
        pingXrayFavorites()
    }

    @objc func pingAllXrayMenuAction(_ sender: NSMenuItem) {
        xrayPingAll()
    }

    @objc func cancelXrayPingMenuAction(_ sender: NSMenuItem) {
        xrayCancelPing()
    }

    @objc func refreshAllXraySubscriptionsMenuAction(_ sender: NSMenuItem) {
        refreshAllXraySubscriptions()
    }

    @objc func importXrayFromClipboardMenuAction(_ sender: NSMenuItem) {
        let text = NSPasteboard.general.string(forType: .string) ?? ""
        xrayImportText(text)
    }

    @objc func toggleXrayAutoConnectMenuAction(_ sender: NSMenuItem) {
        xraySetAutoConnect(!xrayManager.data.autoConnect)
    }

    @objc func toggleXraySendHWIDMenuAction(_ sender: NSMenuItem) {
        xraySetSendHWID(!xrayManager.data.sendHWID)
    }

    @objc func showXrayDashboard(_ sender: Any?) {
        showDashboard(nil)
        dashboard?.model.chooseSection("Xray")
    }
}
