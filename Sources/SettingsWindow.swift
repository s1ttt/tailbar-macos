import AppKit
import SwiftUI
import ServiceManagement

enum SettingsTab: String, CaseIterable {
    case general
    case xray
    case updates
    case about

    var title: String {
        switch self {
        case .general: return "General"
        case .xray: return "Xray"
        case .updates: return "Updates"
        case .about: return "About"
        }
    }

    var symbolName: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .xray: return "network"
        case .updates: return "arrow.down.circle"
        case .about: return "info.circle"
        }
    }

    var toolbarIdentifier: NSToolbarItem.Identifier {
        NSToolbarItem.Identifier("settings.tab.\(rawValue)")
    }
}

/// Shared geometry for the Settings window. The form uses a compact width,
/// balanced 24 pt horizontal insets, a 124 pt right-aligned label column and
/// resizes its height to fit the active tab's measured content.
enum SettingsWindowLayout {
    static let contentWidth: CGFloat = 600
    static let initialContentHeight: CGFloat = 470
    static let minContentHeight: CGFloat = 260
    static let maxContentHeight: CGFloat = 720
    static let horizontalPadding: CGFloat = 24
    static let verticalPadding: CGFloat = 24
    static let labelColumnWidth: CGFloat = 124
    static let labelColumnSpacing: CGFloat = 12
    static let sectionSpacing: CGFloat = 18
    static var fieldColumnOffset: CGFloat { labelColumnWidth + labelColumnSpacing }

    static func clampedContentHeight(_ measured: CGFloat, maxHeight: CGFloat = maxContentHeight) -> CGFloat {
        min(max(measured, minContentHeight), max(maxHeight, minContentHeight))
    }

    /// Resizes height while keeping the window's top-left corner fixed.
    static func framePreservingTopLeft(from oldFrame: NSRect,
                                       contentHeight: CGFloat,
                                       chromeHeight: CGFloat) -> NSRect {
        let height = contentHeight + chromeHeight
        return NSRect(x: oldFrame.minX,
                      y: oldFrame.maxY - height,
                      width: oldFrame.width,
                      height: height)
    }
}

let tailbarRepositoryURL = URL(string: "https://github.com/\(TailbarUpdateConstants.repository)")!

func aboutVersionLine(shortVersion: String, build: String) -> String {
    let version = shortVersion.trimmingCharacters(in: .whitespacesAndNewlines)
    let buildNumber = build.trimmingCharacters(in: .whitespacesAndNewlines)
    if version.isEmpty && buildNumber.isEmpty { return "Version unknown" }
    if buildNumber.isEmpty { return "Version \(version)" }
    if version.isEmpty { return "Build \(buildNumber)" }
    return "Version \(version) (build \(buildNumber))"
}

final class SettingsSelection: ObservableObject {
    @Published var tab: SettingsTab = .general
}

final class SettingsWindowController: NSWindowController, NSToolbarDelegate, NSWindowDelegate {
    private let model: DashboardModel
    private let selection = SettingsSelection()
    private var settingsToolbar: NSToolbar?
    private var resizeGeneration = 0
    var onClose: (() -> Void)?

    init(model: DashboardModel) {
        self.model = model
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0,
                                                  width: SettingsWindowLayout.contentWidth,
                                                  height: SettingsWindowLayout.initialContentHeight),
                              styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = "Tailbar Settings"
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.managed]
        super.init(window: window)
        window.delegate = self
        let content = SettingsContentView(model: model, selection: selection) { [weak self] height in
            self?.contentHeightDidChange(height)
        }
        window.contentView = NSHostingView(rootView: content)
        let toolbar = NSToolbar(identifier: "TailbarSettingsToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        toolbar.selectedItemIdentifier = SettingsTab.general.toolbarIdentifier
        window.toolbarStyle = .preference
        window.toolbar = toolbar
        settingsToolbar = toolbar
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func windowWillClose(_ notification: Notification) { onClose?() }

    /// Adjusts the window height to the measured SwiftUI content height of the
    /// active tab, preserving the top-left corner and animating tab switches.
    func contentHeightDidChange(_ measured: CGFloat) {
        guard let window else { return }
        let chromeHeight = max(0, window.frame.height - window.contentRect(forFrameRect: window.frame).height)
        let visibleHeight = window.screen?.visibleFrame.height ?? NSScreen.main?.visibleFrame.height ?? 800
        let availableMax = max(SettingsWindowLayout.minContentHeight, visibleHeight - chromeHeight - 80)
        let target = SettingsWindowLayout.clampedContentHeight(measured, maxHeight: availableMax)
        resizeGeneration += 1
        let generation = resizeGeneration
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.resizeGeneration == generation else { return }
            let oldFrame = window.frame
            let oldContentHeight = window.contentRect(forFrameRect: oldFrame).height
            guard abs(oldContentHeight - target) > 0.5 else { return }
            let chrome = max(0, oldFrame.height - oldContentHeight)
            var newFrame = SettingsWindowLayout.framePreservingTopLeft(from: oldFrame,
                                                                        contentHeight: target,
                                                                        chromeHeight: chrome)
            if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
                if newFrame.minY < visible.minY { newFrame.origin.y = visible.minY }
                if newFrame.maxY > visible.maxY { newFrame.origin.y = visible.maxY - newFrame.height }
            }
            window.setFrame(newFrame, display: true, animate: window.isVisible)
        }
    }

    func select(_ tab: SettingsTab) {
        selection.tab = tab
        settingsToolbar?.selectedItemIdentifier = tab.toolbarIdentifier
    }

    func show(tab: SettingsTab) {
        select(tab)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace] + SettingsTab.allCases.map(\.toolbarIdentifier)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace] + SettingsTab.allCases.map(\.toolbarIdentifier) + [.flexibleSpace]
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarIdentifier)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let tab = SettingsTab.allCases.first(where: { $0.toolbarIdentifier == itemIdentifier }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = tab.title
        item.paletteLabel = tab.title
        item.toolTip = tab.title
        item.image = NSImage(systemSymbolName: tab.symbolName, accessibilityDescription: tab.title)
        item.target = self
        item.action = #selector(tabSelected(_:))
        return item
    }

    @objc private func tabSelected(_ sender: NSToolbarItem) {
        guard let tab = SettingsTab.allCases.first(where: { $0.toolbarIdentifier == sender.itemIdentifier }) else { return }
        select(tab)
    }
}

private struct SettingsContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct SettingsContentView: View {
    @ObservedObject var model: DashboardModel
    @ObservedObject var selection: SettingsSelection
    var onContentHeightChange: ((CGFloat) -> Void)? = nil

    var body: some View {
        GeometryReader { proxy in
            ScrollView(.vertical) {
                Group {
                    switch selection.tab {
                    case .general:
                        GeneralSettingsView(model: model)
                    case .xray:
                        XraySettingsView(model: model)
                    case .updates:
                        UpdatesSettingsView(model: model)
                    case .about:
                        AboutSettingsView()
                    }
                }
                .padding(.horizontal, SettingsWindowLayout.horizontalPadding)
                .padding(.vertical, SettingsWindowLayout.verticalPadding)
                .frame(width: proxy.size.width, alignment: .topLeading)
                .background(
                    GeometryReader { contentProxy in
                        Color.clear.preference(key: SettingsContentHeightKey.self,
                                               value: contentProxy.size.height)
                    }
                )
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .frame(width: SettingsWindowLayout.contentWidth)
        .background(Color(nsColor: .windowBackgroundColor))
        .onPreferenceChange(SettingsContentHeightKey.self) { height in
            guard height > 0 else { return }
            onContentHeightChange?(height)
        }
    }
}

// MARK: - Preference grid building blocks

private struct PreferenceSection<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .top, spacing: SettingsWindowLayout.labelColumnSpacing) {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
                .frame(width: SettingsWindowLayout.labelColumnWidth, alignment: .trailing)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct PreferenceFootnote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct PreferenceInfoRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 92, alignment: .leading)
            Text(value)
                .font(.system(size: 12))
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - General

private struct GeneralSettingsView: View {
    @ObservedObject var model: DashboardModel

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsWindowLayout.sectionSpacing) {
            PreferenceSection("General:") {
                Toggle("Allow incoming connections", isOn: preferenceBinding("allow-incoming", value: model.prefs?.ShieldsUp == false))
                    .toggleStyle(.checkbox)
                    .disabled(networkControlsDisabled)
                Toggle("Use Tailscale DNS settings", isOn: preferenceBinding("accept-dns", value: model.prefs?.CorpDNS == true))
                    .toggleStyle(.checkbox)
                    .disabled(networkControlsDisabled)
                Toggle("Use Tailscale subnets", isOn: preferenceBinding("accept-routes", value: model.prefs?.RouteAll == true))
                    .toggleStyle(.checkbox)
                    .disabled(networkControlsDisabled)
                Toggle("Launch Tailbar at login", isOn: Binding(get: { SMAppService.mainApp.status == .enabled }, set: { _ in model.onLaunchAtLogin?() }))
                    .toggleStyle(.checkbox)
            }

            PreferenceSection("Window:") {
                Toggle("Hide Dock icon when all windows are closed", isOn: Binding(get: { model.hideDock }, set: {
                    model.hideDock = $0
                    model.onHideDock?($0)
                }))
                .toggleStyle(.checkbox)
            }

            PreferenceSection("Exit Nodes:") {
                Toggle("Run as exit node", isOn: Binding(get: { model.prefs?.AdvertiseRoutes?.contains("0.0.0.0/0") == true }, set: { _ in model.onAdvertiseExitNode?() }))
                    .toggleStyle(.checkbox)
                    .disabled(networkControlsDisabled)
                Toggle("Allow local network access", isOn: preferenceBinding("allow-lan", value: model.prefs?.ExitNodeAllowLANAccess == true))
                    .toggleStyle(.checkbox)
                    .disabled(networkControlsDisabled)
                PreferenceFootnote("Allow local network access lets traffic reach your local network while an exit node is active.")
            }

            PreferenceSection("Sleep & Repair:") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .center, spacing: 8) {
                        Toggle("Disconnect before sleep, reconnect after wake", isOn: Binding(get: { model.reconnectAcrossSleep }, set: {
                            model.reconnectAcrossSleep = $0
                            model.onReconnectAcrossSleep?($0)
                        }))
                        .toggleStyle(.checkbox)
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button("Reconnect") { model.onReconnect?() }
                            .controlSize(.small)
                            .fixedSize()
                            .disabled(!model.running || model.busy)
                    }
                    PreferenceFootnote("For INCY / Happ setups that keep the VPN on during sleep. Tailscale stops before sleep so its routes cannot trap the client's own connection, then starts again once Wi-Fi and INCY / Happ are back. The exit node is kept.")
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .center, spacing: 8) {
                        Toggle("Detect and repair a broken network automatically", isOn: Binding(get: { model.autoRepair }, set: {
                            model.autoRepair = $0
                            model.onAutoRepair?($0)
                        }))
                        .toggleStyle(.checkbox)
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button("Repair") { model.onRepairNetwork?() }
                            .controlSize(.small)
                            .fixedSize()
                            .disabled(model.busy)
                    }
                    PreferenceFootnote("Automatically repairs a missing default route, a dead tunnel route, or stale DNS when no INCY / Happ tunnel is active, and reconnects Tailscale if the exit node stops answering. Transient internet timeouts (captive.apple.com) are reported as warnings without restarting Wi-Fi.")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var networkControlsDisabled: Bool { model.busy || model.prefs == nil }

    private func preferenceBinding(_ key: String, value: Bool) -> Binding<Bool> {
        Binding(get: { value }, set: { _ in model.onPreference?(key) })
    }
}

// MARK: - Xray

private struct XraySettingsView: View {
    @ObservedObject var model: DashboardModel

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsWindowLayout.sectionSpacing) {
            PreferenceSection("Startup:") {
                Toggle("Start Xray automatically at launch", isOn: Binding(get: { model.xrayData.autoConnect }, set: {
                    model.onXraySetAutoConnect?($0)
                }))
                .toggleStyle(.checkbox)
                PreferenceFootnote("When Xray is off, Tailscale runs on its own as before.")
            }

            PreferenceSection("Subscription:") {
                Toggle("Send HWID to subscription server", isOn: Binding(get: { model.xrayData.sendHWID }, set: {
                    model.onXraySetSendHWID?($0)
                }))
                .toggleStyle(.checkbox)
                PreferenceFootnote("Sends a stable per-install device ID as X-HWID (plus macOS device headers) when fetching subscriptions. Disabled by default; enable this for panels with an HWID device limit, then refresh an existing subscription to apply the change.")
                if !model.xrayData.hwid.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Device ID")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Text(model.xrayData.hwid)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                }
                PreferenceFootnote("Auto-update checks each subscription on its interval while Tailbar is open. The minimum interval is 5 minutes.")
            }

            PreferenceSection("Ping:") {
                PreferenceInfoRow(title: "Ping type", value: XrayPingType.viaProxyGET.title)
                PreferenceInfoRow(title: "Mode", value: "\(XrayPingMode.keepalive.title) (2 GETs)")
                HStack(spacing: 10) {
                    Text("Test URL")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(width: 92, alignment: .leading)
                    TextField("https://www.gstatic.com/generate_204", text: $model.xrayPingURLDraft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { applyPingSettings() }
                }
                HStack(spacing: 10) {
                    Text("Concurrency")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(width: 92, alignment: .leading)
                    TextField("10", text: $model.xrayPingConcurrencyDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 56)
                        .onSubmit { applyPingSettings() }
                    Text("(\(XrayPingSettings.minimumConcurrency)–\(XrayPingSettings.maximumConcurrency))")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("Apply") { applyPingSettings() }
                        .controlSize(.small)
                }
                PreferenceFootnote("Ping result shows Time in ms; failures show Failed or Timeout with a short reason. Each server is tested with two HTTP GET requests through its own Xray outbound; best time wins.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func applyPingSettings() {
        let url = model.xrayPingURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let concurrency = Int(model.xrayPingConcurrencyDraft.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        model.onXraySetPingSettings?(url, concurrency)
    }
}

// MARK: - Updates

private struct UpdatesSettingsView: View {
    @ObservedObject var model: DashboardModel

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsWindowLayout.sectionSpacing) {
            PreferenceSection("Tailbar:") {
                Text(model.appUpdate.summaryLine)
                    .font(.system(size: 13))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button(model.appUpdate.checkButtonTitle) { model.onCheckAppUpdate?() }
                        .disabled(model.appUpdate.checking || model.appUpdate.updating)
                    if model.appUpdate.updateAvailable || model.appUpdate.updating {
                        Button(model.appUpdate.installButtonTitle) { model.onInstallAppUpdate?() }
                            .disabled(model.busy || !model.appUpdate.canInstall)
                    }
                    if let url = model.appUpdate.releasePageURL {
                        Button("Release notes") { NSWorkspace.shared.open(url) }
                            .disabled(model.appUpdate.updating)
                    }
                }
                .controlSize(.small)
                PreferenceFootnote("Downloads the latest official release from GitHub, verifies its SHA-256 checksum and code signature, and installs Tailbar plus its root helper through the existing helper. No Terminal or password prompt is needed; Tailscale reconnects briefly during the update.")
            }

            PreferenceSection("Tailscale daemon:") {
                Text(model.daemonUpdate.summaryLine)
                    .font(.system(size: 13))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button(model.daemonUpdate.checking ? "Checking…" : "Check") {
                        model.onCheckDaemonUpdate?()
                    }
                    .disabled(!model.daemonUpdate.brewAvailable || model.daemonUpdate.checking || model.daemonUpdate.updating)
                    if model.daemonUpdate.outdated || model.daemonUpdate.needsDaemonRestart || model.daemonUpdate.updating {
                        Button(model.daemonUpdate.actionButtonTitle) { model.onUpgradeDaemon?() }
                            .disabled(model.busy || !model.daemonUpdate.canUpdate)
                    }
                }
                .controlSize(.small)
                PreferenceFootnote("Upgrades Homebrew tailscale via brew (automatically using the INCY / Happ local proxy if open) and restarts tailscaled. With the embedded Tailbar helper, the daemon restarts automatically without a password prompt.")
            }

            PreferenceSection("Background Helper:") {
                HStack(alignment: .center, spacing: 8) {
                    Circle()
                        .fill(diagnosticsHelperTone(model.helper.state).color)
                        .frame(width: 8, height: 8)
                    Text(model.helper.title)
                        .font(.system(size: 13, weight: .medium))
                        .textSelection(.enabled)
                    Spacer(minLength: 8)
                    if let action = model.helper.action {
                        Button(helperActionTitle(action)) {
                            switch action {
                            case .openLoginItems: model.onOpenLoginItems?()
                            case .copyInstallCommand: model.onCopyHelperInstallCommand?()
                            }
                        }
                        .controlSize(.small)
                        .fixedSize()
                    }
                }
                PreferenceFootnote(model.helper.detail)
                PreferenceFootnote("One Tailbar helper LaunchDaemon (app.tailbar.helperd) replaces the old separate tailscaled-wrapper and route-watchdog LaunchDaemons.")
            }

            PreferenceFootnote("Closing this window keeps Tailbar in the menu bar. Quitting disconnects Tailscale and stops the background daemon when the Tailbar helper is active.")
                .padding(.leading, SettingsWindowLayout.fieldColumnOffset)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - About

private struct AboutSettingsView: View {
    private var versionLine: String {
        let short = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? appBundleShortVersion()
        let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? ""
        return aboutVersionLine(shortVersion: short, build: build)
    }

    var body: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 8)
            TailbarGlyphView(size: 64)
            VStack(spacing: 4) {
                Text("Tailbar")
                    .font(.system(size: 24, weight: .semibold))
                Text(versionLine)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Text("A native macOS menu bar controller for Tailscale with built-in Xray routing.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
                .fixedSize(horizontal: false, vertical: true)
            Text("Tailbar is open-source software released under the BSD-3-Clause License. Built with SwiftUI and SF Symbols; Tailscale and Xray are separate projects.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
                .fixedSize(horizontal: false, vertical: true)
            Button("GitHub Repository") {
                NSWorkspace.shared.open(tailbarRepositoryURL)
            }
            .padding(.top, 2)
            Spacer(minLength: 8)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Tailbar's own 9-dot bridge glyph, drawn in SwiftUI.
struct TailbarGlyphView: View {
    var size: CGFloat = 64
    var lit: Set<Int> = TailbarGlyph.bridge

    var body: some View {
        Canvas { context, canvasSize in
            let cell = canvasSize.width / 3
            let radius = cell * 0.30
            for index in 0..<9 {
                let column = CGFloat(index % 3)
                let row = CGFloat(index / 3)
                let center = CGPoint(x: (column + 0.5) * cell, y: (row + 0.5) * cell)
                let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                let color = lit.contains(index) ? Color.primary : Color.primary.opacity(0.20)
                context.fill(Path(ellipseIn: rect), with: .color(color))
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel("Tailbar")
    }
}
