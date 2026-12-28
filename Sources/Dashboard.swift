import AppKit
import SwiftUI

func deviceAddressEntries(dns: String, ips: [String]) -> [(caption: String, value: String)] {
    var entries: [(caption: String, value: String)] = []
    let trimmedDNS = dns.hasSuffix(".") ? String(dns.dropLast()) : dns
    if !trimmedDNS.isEmpty {
        entries.append(("MagicDNS", trimmedDNS))
    }
    for ip in ips where !ip.contains(":") {
        entries.append(("IPv4", ip))
    }
    for ip in ips where ip.contains(":") {
        entries.append(("IPv6", ip))
    }
    return entries
}

func osDisplayName(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "Unknown" }
    switch trimmed.lowercased() {
    case "ios": return "iOS"
    case "ipados": return "iPadOS"
    case "android": return "Android"
    case "macos": return "macOS"
    case "windows": return "Windows"
    case "linux": return "Linux"
    default: return trimmed
    }
}

struct DeviceRow: Identifiable {
    let id: String
    let name: String
    let dns: String
    let ips: [String]
    let online: Bool
    let isSelf: Bool
    let exitNode: Bool
    let os: String
    let group: String
    var symbol: String {
        if os == "ios" { return "iphone" }
        if os == "android" { return "smartphone" }
        if os == "macOS" { return "laptopcomputer" }
        return "desktopcomputer"
    }
    var addressEntries: [(caption: String, value: String)] {
        deviceAddressEntries(dns: dns, ips: ips)
    }
}

/// Consistent spacing metrics shared by the dashboard, Xray panes and
/// diagnostics so every pane uses native macOS insets and alignment.
enum DashboardMetrics {
    static let listHorizontalPadding: CGFloat = 16
    static let listBottomPadding: CGFloat = 14
    static let headerTopPadding: CGFloat = 20
    static let detailsPadding: CGFloat = 20
    static let cardPadding: CGFloat = 14
    static let cardCornerRadius: CGFloat = 10
    static let listRowHorizontalPadding: CGFloat = 8
    static let listRowVerticalPadding: CGFloat = 6
    static let toolbarIconSize: CGFloat = 28
}

final class DashboardModel: ObservableObject {
    @Published var status: TSStatus?
    @Published var prefs: TSPrefs?
    @Published var busy = false
    @Published var route = "Not checked"
    @Published var section = "Devices"
    @Published var query = ""
    @Published var selected: String?
    @Published var sheet: String?
    @Published var xraySheet: String?
    @Published var hideDock = TailbarPreferences.hideDockWhenClosed
    @Published var reconnectAcrossSleep = true
    @Published var autoRepair = true
    @Published var networkHealth = "Network not checked yet"
    @Published var daemonUpdate = DaemonUpdateState()
    @Published var appUpdate = AppUpdateState()
    @Published var helper = HelperStatusPresentation()
    @Published var startingService = false
    @Published var xrayData = XrayStoreData()
    @Published var xrayPresentation = XrayPresentation()
    @Published var xraySubscriptionErrors: [String: String] = [:]
    @Published var xraySort: XraySortOrder = .defaultOrder
    @Published var xrayCollapsedSubscriptions: Set<String> = []
    @Published var xrayImportText = ""
    @Published var xrayNewSubscriptionURL = ""
    @Published var xrayNewSubscriptionName = ""
    @Published var xrayNewSubscriptionInterval: TimeInterval = XrayAutoUpdatePolicy.defaultInterval
    @Published var xrayEditingSubscriptionID: String?
    @Published var xrayEditSubscriptionName = ""
    @Published var xrayEditSubscriptionURL = ""
    @Published var xrayNotice: String?
    @Published var xrayActionError: String?
    @Published var xrayPingResults: [String: XrayPingResult] = [:]
    @Published var xrayPingURLDraft: String = XrayPingSettings.defaultTestURL
    @Published var xrayPingConcurrencyDraft: String = "\(XrayPingSettings.defaultConcurrency)"
    var xrayPingSettingsSynced: XrayPingSettings?
    var onConnect: (() -> Void)?
    var onExit: ((String) -> Void)?
    var onHideDock: ((Bool) -> Void)?
    var onPing: ((String) -> Void)?
    var onPreference: ((String) -> Void)?
    var onLaunchAtLogin: (() -> Void)?
    var onAdvertiseExitNode: (() -> Void)?
    var onAccount: (() -> Void)?
    var onReconnectAcrossSleep: ((Bool) -> Void)?
    var onReconnect: (() -> Void)?
    var onAutoRepair: ((Bool) -> Void)?
    var onRepairNetwork: (() -> Void)?
    var onCheckDaemonUpdate: (() -> Void)?
    var onUpgradeDaemon: (() -> Void)?
    var onCheckAppUpdate: (() -> Void)?
    var onInstallAppUpdate: (() -> Void)?
    var onOpenLoginItems: (() -> Void)?
    var onCopyHelperInstallCommand: (() -> Void)?
    var onXrayToggle: (() -> Void)?
    var onXraySelectConfig: ((String) -> Void)?
    var onXrayAddSubscription: ((String, String, TimeInterval) -> Void)?
    var onXrayRefreshSubscription: ((String) -> Void)?
    var onXrayRemoveSubscription: ((String) -> Void)?
    var onXraySetSubscriptionInterval: ((String, TimeInterval) -> Void)?
    var onXraySetSubscriptionAutoUpdate: ((String, Bool) -> Void)?
    var onXrayToggleSubscriptionPin: ((String) -> Void)?
    var onXrayUpdateSubscription: ((String, String, String) -> Void)?
    var onXrayToggleFavorite: ((String) -> Void)?
    var onXrayPingSubscription: ((String) -> Void)?
    var onXrayImportText: ((String) -> Void)?
    var onXrayImportFile: (() -> Void)?
    var onXrayRemoveManualConfig: ((String) -> Void)?
    var onXraySetAutoConnect: ((Bool) -> Void)?
    var onXraySetSendHWID: ((Bool) -> Void)?
    var onXrayRefreshStatus: (() -> Void)?
    var onXrayPingAll: (() -> Void)?
    var onXrayPingFavorites: (() -> Void)?
    var onXrayPingConfig: ((String) -> Void)?
    var onXrayConnectConfig: ((String) -> Void)?
    var onXrayCancelPing: (() -> Void)?
    var onXraySetPingSettings: ((String, Int) -> Void)?

    var running: Bool { status?.backendState == "Running" && prefs?.LoggedOut != true }
    var healthWarnings: [String] {
        status?.health ?? []
    }
    var transport: TransportStatus {
        let selectedID = xrayPresentation.configId ?? xrayData.selectedProfileID
        let name = xrayPresentation.activeConfigName ?? xrayData.resolveConfig(id: selectedID)?.displayName
        return TransportStatus(xrayState: xrayPresentation.state, activeServerName: name)
    }
    var showTransportStatus: Bool { xrayPresentation.state != .disabled }
    var canConnect: Bool { !busy && ["Running", "Stopped", "NeedsLogin"].contains(status?.backendState ?? "") }
    var stateTitle: String {
        if busy { return "Updating…" }
        if prefs?.LoggedOut == true { return "Needs login" }
        if status == nil && startingService { return "Starting service…" }
        return ["Running": "Connected", "Stopped": "Disconnected", "Starting": "Connecting…", "NeedsLogin": "Needs login", "NeedsMachineAuth": "Needs approval"][status?.backendState ?? ""] ?? "Service unavailable"
    }
    var account: String { status?.currentTailnet?.Name ?? "Tailbar" }
    var rows: [DeviceRow] {
        var result = (status?.peer?.values.map { peer in
            DeviceRow(id: peer.ID ?? peer.TailscaleIPs?.first ?? peer.DNSName ?? "unknown",
                      name: displayName(dnsName: peer.DNSName, fallback: peer.HostName ?? "Device"),
                      dns: peer.DNSName ?? "", ips: peer.TailscaleIPs ?? [], online: running && peer.Online == true,
                      isSelf: false, exitNode: peer.ExitNodeOption == true, os: peer.OS ?? "",
                      group: peer.Tags?.isEmpty == false ? "Tagged devices" : (status?.user?[String(peer.UserID ?? 0)]?.DisplayName ?? "Network devices"))
        } ?? [])
        if let me = status?.selfNode, let ip = me.TailscaleIPs?.first {
            result.append(DeviceRow(id: "self:\(ip)", name: displayName(dnsName: me.DNSName, fallback: "This Mac"),
                                    dns: me.DNSName ?? "", ips: me.TailscaleIPs ?? [], online: running,
                                    isSelf: true, exitNode: false, os: "macOS", group: status?.user?[String(me.UserID ?? 0)]?.DisplayName ?? "Network devices"))
        }
        return result.sorted { a, b in
            if a.isSelf != b.isSelf { return a.isSelf }
            if a.online != b.online { return a.online }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
    var filtered: [DeviceRow] {
        rows.filter {
            (section != "Exit Nodes" || $0.exitNode) &&
            (query.isEmpty || "\($0.name) \($0.dns) \($0.ips.joined(separator: " "))".localizedCaseInsensitiveContains(query))
        }
    }
    var selectedDevice: DeviceRow? { filtered.first { $0.id == selected } }
    var groups: [String] { Array(Set(filtered.map(\.group))).sorted() }
    var exitName: String {
        guard let id = status?.exitNodeStatus?.ID else { return "None" }
        return rows.first { $0.id == id }?.name ?? "Selected exit node"
    }
    var activeExitDevice: DeviceRow? {
        guard let id = status?.exitNodeStatus?.ID else { return nil }
        return rows.first { $0.id == id }
    }
    var recommendedExitDevice: DeviceRow? {
        guard status?.exitNodeStatus?.ID == nil else { return nil }
        return rows.first { $0.exitNode && $0.online }
    }
    var xrayRows: [XrayServerRow] {
        xrayServerRows(from: xrayData, query: query, sort: xraySort, pingResults: xrayPingResults)
    }
    var xraySections: [XrayServerSection] {
        xrayServerSections(from: xrayData, query: query, sort: xraySort, pingResults: xrayPingResults)
    }
    var xraySelectedTarget: XrayConfigTarget? { xrayData.resolveConfig(id: xrayData.selectedProfileID) }
    var xrayActiveConfigID: String? {
        guard xrayPresentation.state == .running || xrayPresentation.state == .starting else { return nil }
        return xrayPresentation.configId
    }
    func isFavorite(id: String) -> Bool { xrayData.isFavorite(id: id) }
    func toggleFavorite(id: String) { onXrayToggleFavorite?(id) }
    func pingXrayFavorites() { onXrayPingFavorites?() }
    /// Selects a server and makes it active: switches live when Xray is on,
    /// otherwise starts Xray with that server.
    func activateXrayServer(id: String) {
        if let onXrayConnectConfig {
            onXrayConnectConfig(id)
        } else {
            onXraySelectConfig?(id)
            if !xrayPresentation.isOn && xrayPresentation.state != .starting {
                onXrayToggle?()
            }
        }
    }
    @discardableResult
    func copySubscriptionURL(_ subscription: XraySubscription) -> Bool {
        guard let url = xraySubscriptionCopyText(subscription) else { return false }
        copy(url)
        return true
    }
    @discardableResult
    func copyServerShareLink(for target: XrayConfigTarget) -> Bool {
        guard let text = xrayServerShareText(target) else { return false }
        copy(text)
        return true
    }
    @discardableResult
    func copyServerEndpoint(for target: XrayConfigTarget) -> Bool {
        guard let text = xrayServerEndpointText(target) else { return false }
        copy(text)
        return true
    }
    @discardableResult
    func copyServerJSONConfig(for target: XrayConfigTarget) -> Bool {
        guard let text = xrayServerJSONConfigText(target) else { return false }
        copy(text)
        return true
    }
    func chooseSection(_ name: String) { section = name; query = ""; selected = nil }
    func copy(_ text: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }
}

private struct ConnectionSwitch: NSViewRepresentable {
    @ObservedObject var model: DashboardModel
    final class Coordinator: NSObject {
        var action: (() -> Void)?
        @objc func change() { action?() }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> ConnectionToggle {
        let control = ConnectionToggle()
        control.target = context.coordinator
        control.action = #selector(Coordinator.change)
        return control
    }
    func updateNSView(_ control: ConnectionToggle, context: Context) {
        control.state = model.running ? .on : .off
        control.isEnabled = model.canConnect
        context.coordinator.action = model.onConnect
    }
}

private struct ConnectionHeader: View {
    @ObservedObject var model: DashboardModel
    var body: some View {
        HStack(spacing: 14) {
            ConnectionSwitch(model: model).fixedSize().frame(width: 54, height: 24)
                .help("Connect or disconnect Tailscale")
            VStack(alignment: .leading, spacing: 2) {
                Text(model.account).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Text(model.stateTitle).font(.system(size: 13)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }.padding(.leading, 10).frame(width: 360, height: 54)
    }
}

private struct DashboardView: View {
    @ObservedObject var model: DashboardModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 220)
            Divider()
            if model.section == "Xray" {
                XrayListView(model: model).frame(minWidth: 290, idealWidth: 330, maxWidth: 410)
                Divider()
                XrayDetailsView(model: model).frame(minWidth: 270, maxWidth: .infinity, maxHeight: .infinity)
            } else {
                deviceList.frame(minWidth: 290, idealWidth: 330, maxWidth: 410)
                Divider()
                details.frame(minWidth: 270, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: Binding(get: { model.sheet == "Diagnostics" }, set: { if !$0 { model.sheet = nil } })) {
            DiagnosticsView(model: model)
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            exitNodeCard
                .padding(.bottom, 2)
            navigation("Devices", symbol: "laptopcomputer.and.iphone")
            navigation("Exit Nodes", symbol: "rectangle.portrait.and.arrow.right")
            navigation("Xray", symbol: "network")
            Spacer(minLength: 0)
            if !model.running {
                Text("Showing saved devices")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
            if model.running, !model.healthWarnings.isEmpty {
                warningBadge
            }
            if model.showTransportStatus {
                statusPill
            }
        }
        .padding(10)
        .background(.ultraThinMaterial)
        .background(colorScheme == .dark ? Color.white.opacity(0.085) : Color.black.opacity(0.035))
    }

    private var exitNodeCard: some View {
        let active = model.status?.exitNodeStatus?.ID != nil
        return Button { model.chooseSection("Exit Nodes") } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("Exit Node")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if active {
                        Circle().fill(Color.green).frame(width: 6, height: 6)
                    }
                }
                Text(model.exitName)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.primary.opacity(0.08)))
            .contentShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .help(active ? "Active exit node: \(model.exitName)" : "Choose an exit node")
    }

    private func navigation(_ title: String, symbol: String) -> some View {
        let selected = model.section == title
        return Button { model.chooseSection(title) } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .frame(width: 20)
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(selected ? Color.primary.opacity(0.10) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var statusPill: some View {
        Button { model.sheet = "Diagnostics" } label: {
            HStack(alignment: .top, spacing: 8) {
                Circle()
                    .fill(transportDotColor)
                    .frame(width: 7, height: 7)
                    .padding(.top, 4)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.transport.statusLine)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                    if model.transport.isXrayTunnel {
                        Text(model.transport.activeServerDisplay == "None"
                             ? "Built-in Xray"
                             : model.transport.activeServerDisplay)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.06)))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .help(model.transport.explanation)
        .accessibilityLabel("Open diagnostics")
    }

    private var transportDotColor: Color {
        switch model.xrayPresentation.state {
        case .running: return .green
        case .starting: return .orange
        case .failed: return .red
        case .disabled: return .secondary
        }
    }

    private var warningBadge: some View {
        Button { model.sheet = "Diagnostics" } label: {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                Text("\(model.healthWarnings.count) network warning\(model.healthWarnings.count == 1 ? "" : "s")")
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.orange)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
    }

    private var deviceList: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.section)
                .font(.system(size: 22, weight: .semibold))
                .padding(.top, DashboardMetrics.headerTopPadding)
            searchField
            if model.section == "Exit Nodes" {
                exitNodePill
                Text("Available Exit Nodes")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if model.filtered.isEmpty {
                        Text(model.query.isEmpty ? "No devices available" : "No matching devices")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 16)
                    }
                    ForEach(model.groups, id: \.self) { group in
                        let members = model.filtered.filter { $0.group == group }
                        if !members.isEmpty {
                            Text(group)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.top, 8)
                                .padding(.bottom, 4)
                                .padding(.leading, 6)
                            ForEach(members) { device in
                                DeviceListRow(device: device, selected: model.selected == device.id) {
                                    model.selected = device.id
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, DashboardMetrics.listHorizontalPadding)
        .padding(.bottom, DashboardMetrics.listBottomPadding)
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("Search…", text: $model.query)
                .textFieldStyle(.plain)
                .accessibilityLabel("Search devices")
            if !model.query.isEmpty {
                Button { model.query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.045), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.10)))
    }

    @ViewBuilder private var exitNodePill: some View {
        if let activeID = model.status?.exitNodeStatus?.ID {
            let name = model.activeExitDevice?.name ?? model.exitName
            exitNodeSummaryCard(
                eyebrow: "ACTIVE EXIT NODE",
                name: name,
                subtitle: "All traffic is routed through this device",
                isActive: true,
                actionTitle: "Stop",
                target: activeID
            )
        } else if let recommended = model.recommendedExitDevice {
            exitNodeSummaryCard(
                eyebrow: "RECOMMENDED EXIT NODE",
                name: recommended.name,
                subtitle: recommended.ips.first.map { "Online · \($0)" } ?? "Online",
                isActive: false,
                actionTitle: "Use",
                target: recommended.ips.first ?? recommended.id
            )
        }
    }

    private func exitNodeSummaryCard(eyebrow: String, name: String, subtitle: String,
                                     isActive: Bool, actionTitle: String, target: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(eyebrow)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 9) {
                Circle().fill(Color.green).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button(actionTitle) {
                    model.onExit?(isActive ? "" : target)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!model.running || model.busy)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.10)))
    }

    @ViewBuilder private var details: some View {
        if let device = model.selectedDevice {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    detailHeader(device)
                    addressesCard(device)
                    infoCard(device)
                }
                .padding(DashboardMetrics.detailsPadding)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "laptopcomputer.and.iphone")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(.tertiary)
                Text("Select a device")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func detailHeader(_ device: DeviceRow) -> some View {
        let activeExit = model.status?.exitNodeStatus?.ID == device.id
        let statusText: String
        if device.isSelf {
            statusText = "This device"
        } else if !model.running {
            statusText = "Saved status"
        } else {
            statusText = device.online ? "Connected" : "Offline"
        }
        return HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Image(systemName: device.symbol)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text(device.name)
                        .font(.system(size: 20, weight: .semibold))
                        .lineLimit(1)
                        .textSelection(.enabled)
                }
                HStack(spacing: 6) {
                    Circle()
                        .fill(device.online ? Color.green : Color.secondary.opacity(0.45))
                        .frame(width: 7, height: 7)
                    Text(statusText)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                if !device.isSelf, let ip = device.ips.first {
                    DetailActionButton(title: "Ping", symbol: "waveform.path.ecg") {
                        model.onPing?(ip)
                    }
                    .disabled(!model.running || model.busy)
                }
                if device.exitNode {
                    DetailActionButton(title: activeExit ? "Stop Exit Node" : "Use Exit Node",
                                       symbol: activeExit ? "stop.circle" : "rectangle.portrait.and.arrow.right",
                                       prominent: !activeExit) {
                        model.onExit?(activeExit ? "" : (device.ips.first ?? device.id))
                    }
                    .disabled(!model.running || model.busy)
                }
            }
        }
    }

    private func addressesCard(_ device: DeviceRow) -> some View {
        let entries = device.addressEntries
        return DetailCard(title: "Tailscale addresses") {
            if entries.isEmpty {
                Text("No addresses reported")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                        AddressRow(caption: entry.caption, value: entry.value) {
                            model.copy(entry.value)
                        }
                        if index < entries.count - 1 {
                            Divider().padding(.vertical, 8)
                        }
                    }
                }
            }
        }
    }

    private func infoCard(_ device: DeviceRow) -> some View {
        let activeExit = model.status?.exitNodeStatus?.ID == device.id
        let exitCapability: String
        if device.exitNode {
            exitCapability = activeExit ? "Active exit node" : "Available"
        } else {
            exitCapability = "Not supported"
        }
        return DetailCard(title: "Details") {
            VStack(alignment: .leading, spacing: 9) {
                DetailKeyValueRow(key: "OS", value: osDisplayName(device.os))
                DetailKeyValueRow(key: "Status", value: model.running ? (device.online ? "Online" : "Offline") : "Saved (Tailscale stopped)")
                DetailKeyValueRow(key: "Exit node", value: exitCapability)
                DetailKeyValueRow(key: "Owner/Group", value: device.group)
            }
        }
    }
}

private final class RowHoverState: ObservableObject {
    @Published var hovering = false
}

private struct DeviceListRow: View {
    let device: DeviceRow
    let selected: Bool
    let action: () -> Void
    @StateObject private var hover = RowHoverState()

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 7, height: 7)
                    Text(device.name)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .lineLimit(1)
                    if device.isSelf {
                        Image(systemName: "desktopcomputer")
                            .font(.system(size: 11))
                            .foregroundStyle(selected ? Color.white.opacity(0.8) : Color.secondary)
                    }
                    Spacer(minLength: 0)
                }
                Text(device.ips.first ?? "No address")
                    .font(.system(size: 12))
                    .foregroundStyle(selected ? Color.white.opacity(0.8) : Color.secondary)
                    .padding(.leading, 13)
            }
            .padding(.horizontal, DashboardMetrics.listRowHorizontalPadding)
            .padding(.vertical, DashboardMetrics.listRowVerticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(rowBackground, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .onHover { hover.hovering = $0 }
        .accessibilityLabel("\(device.name), \(device.online ? "online" : "offline"), \(device.ips.first ?? "")")
    }

    private var dotColor: Color {
        if selected {
            return device.online ? Color.white : Color.white.opacity(0.45)
        }
        return device.online ? Color.green : Color.secondary.opacity(0.4)
    }

    private var rowBackground: Color {
        if selected { return Color.accentColor }
        if hover.hovering { return Color.primary.opacity(0.055) }
        return .clear
    }
}

private struct DetailActionButton: View {
    let title: String
    let symbol: String
    var prominent = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(prominent ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.07), in: Capsule())
                .overlay(Capsule().strokeBorder(prominent ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.10)))
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
    }
}

private struct DetailCard<Content: View>: View {
    let title: String
    let content: Content

    init(title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            content
        }
        .padding(DashboardMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: DashboardMetrics.cardCornerRadius))
        .overlay(RoundedRectangle(cornerRadius: DashboardMetrics.cardCornerRadius).strokeBorder(.primary.opacity(0.08), lineWidth: 1))
    }
}

private final class CopyFeedbackState: ObservableObject {
    @Published var copied = false
    private var resetWork: DispatchWorkItem?

    func showCopied() {
        copied = true
        resetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.copied = false }
        resetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }
}

private struct AddressRow: View {
    let caption: String
    let value: String
    let onCopy: () -> Void
    @StateObject private var feedback = CopyFeedbackState()

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                    .font(.system(size: 13, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Text(caption)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if feedback.copied {
                Text("Copied")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.green)
            }
            Button {
                onCopy()
                feedback.showCopied()
            } label: {
                Image(systemName: feedback.copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(feedback.copied ? Color.green : Color.secondary)
                    .frame(width: 24, height: 24)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .help("Copy \(caption)")
        }
    }
}

private struct DetailKeyValueRow: View {
    let key: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(key)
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

/// Compact 28×28 toolbar button with native hover/active feedback. Used for
/// the trailing dashboard toolbar actions instead of bare unbordered images,
/// which collapse into one another on macOS 15+/Tahoe.
final class ToolbarIconButton: NSButton {
    static let side: CGFloat = DashboardMetrics.toolbarIconSize
    private var hovered = false { didSet { needsDisplay = true } }
    private var hoverArea: NSTrackingArea?

    init(symbol: String, label: String, target: AnyObject?, action: Selector?) {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        isBordered = false
        setButtonType(.momentaryChange)
        imagePosition = .imageOnly
        imageScaling = .scaleProportionallyDown
        let configuration = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(configuration)
        image?.isTemplate = true
        self.target = target
        self.action = action
        toolTip = label
        setAccessibilityLabel(label)
        focusRingType = .none
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { NSSize(width: Self.side, height: Self.side) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if hovered || isHighlighted {
            let rect = bounds.insetBy(dx: 1, dy: 1)
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.16 : 0.08).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
        }
        super.draw(dirtyRect)
    }
}

final class DashboardController: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    let model = DashboardModel()
    var onConnect: (() -> Void)? { didSet { model.onConnect = onConnect } }
    var onExit: ((String) -> Void)? { didSet { model.onExit = onExit } }
    var onHideDock: ((Bool) -> Void)? { didSet { model.onHideDock = onHideDock } }
    var onPing: ((String) -> Void)? { didSet { model.onPing = onPing } }
    var onPreference: ((String) -> Void)? { didSet { model.onPreference = onPreference } }
    var onLaunchAtLogin: (() -> Void)? { didSet { model.onLaunchAtLogin = onLaunchAtLogin } }
    var onAdvertiseExitNode: (() -> Void)? { didSet { model.onAdvertiseExitNode = onAdvertiseExitNode } }
    var onAccount: (() -> Void)? { didSet { model.onAccount = onAccount } }
    var onReconnectAcrossSleep: ((Bool) -> Void)? { didSet { model.onReconnectAcrossSleep = onReconnectAcrossSleep } }
    var onReconnect: (() -> Void)? { didSet { model.onReconnect = onReconnect } }
    var onAutoRepair: ((Bool) -> Void)? { didSet { model.onAutoRepair = onAutoRepair } }
    var onRepairNetwork: (() -> Void)? { didSet { model.onRepairNetwork = onRepairNetwork } }
    var onCheckDaemonUpdate: (() -> Void)? { didSet { model.onCheckDaemonUpdate = onCheckDaemonUpdate } }
    var onUpgradeDaemon: (() -> Void)? { didSet { model.onUpgradeDaemon = onUpgradeDaemon } }
    var onCheckAppUpdate: (() -> Void)? { didSet { model.onCheckAppUpdate = onCheckAppUpdate } }
    var onInstallAppUpdate: (() -> Void)? { didSet { model.onInstallAppUpdate = onInstallAppUpdate } }
    var onOpenLoginItems: (() -> Void)? { didSet { model.onOpenLoginItems = onOpenLoginItems } }
    var onCopyHelperInstallCommand: (() -> Void)? { didSet { model.onCopyHelperInstallCommand = onCopyHelperInstallCommand } }
    var onXrayToggle: (() -> Void)? { didSet { model.onXrayToggle = onXrayToggle } }
    var onXraySelectConfig: ((String) -> Void)? { didSet { model.onXraySelectConfig = onXraySelectConfig } }
    var onXrayAddSubscription: ((String, String, TimeInterval) -> Void)? { didSet { model.onXrayAddSubscription = onXrayAddSubscription } }
    var onXrayRefreshSubscription: ((String) -> Void)? { didSet { model.onXrayRefreshSubscription = onXrayRefreshSubscription } }
    var onXrayRemoveSubscription: ((String) -> Void)? { didSet { model.onXrayRemoveSubscription = onXrayRemoveSubscription } }
    var onXraySetSubscriptionInterval: ((String, TimeInterval) -> Void)? { didSet { model.onXraySetSubscriptionInterval = onXraySetSubscriptionInterval } }
    var onXraySetSubscriptionAutoUpdate: ((String, Bool) -> Void)? { didSet { model.onXraySetSubscriptionAutoUpdate = onXraySetSubscriptionAutoUpdate } }
    var onXrayToggleSubscriptionPin: ((String) -> Void)? { didSet { model.onXrayToggleSubscriptionPin = onXrayToggleSubscriptionPin } }
    var onXrayUpdateSubscription: ((String, String, String) -> Void)? { didSet { model.onXrayUpdateSubscription = onXrayUpdateSubscription } }
    var onXrayToggleFavorite: ((String) -> Void)? { didSet { model.onXrayToggleFavorite = onXrayToggleFavorite } }
    var onXrayPingSubscription: ((String) -> Void)? { didSet { model.onXrayPingSubscription = onXrayPingSubscription } }
    var onXrayImportText: ((String) -> Void)? { didSet { model.onXrayImportText = onXrayImportText } }
    var onXrayImportFile: (() -> Void)? { didSet { model.onXrayImportFile = onXrayImportFile } }
    var onXrayRemoveManualConfig: ((String) -> Void)? { didSet { model.onXrayRemoveManualConfig = onXrayRemoveManualConfig } }
    var onXraySetAutoConnect: ((Bool) -> Void)? { didSet { model.onXraySetAutoConnect = onXraySetAutoConnect } }
    var onXraySetSendHWID: ((Bool) -> Void)? { didSet { model.onXraySetSendHWID = onXraySetSendHWID } }
    var onXrayRefreshStatus: (() -> Void)? { didSet { model.onXrayRefreshStatus = onXrayRefreshStatus } }
    var onXrayPingAll: (() -> Void)? { didSet { model.onXrayPingAll = onXrayPingAll } }
    var onXrayPingFavorites: (() -> Void)? { didSet { model.onXrayPingFavorites = onXrayPingFavorites } }
    var onXrayPingConfig: ((String) -> Void)? { didSet { model.onXrayPingConfig = onXrayPingConfig } }
    var onXrayConnectConfig: ((String) -> Void)? { didSet { model.onXrayConnectConfig = onXrayConnectConfig } }
    var onXrayCancelPing: (() -> Void)? { didSet { model.onXrayCancelPing = onXrayCancelPing } }
    var onXraySetPingSettings: ((String, Int) -> Void)? { didSet { model.onXraySetPingSettings = onXraySetPingSettings } }
    var onOpenSettings: (() -> Void)?
    var onClose: (() -> Void)?

    static let frameAutosaveName = "TailbarWindowV1"
    static let defaultSize = NSSize(width: 900, height: 520)
    static let minimumSize = NSSize(width: 840, height: 500)

    static func clampedWindowFrame(_ frame: NSRect,
                                   visibleFrame: NSRect,
                                   defaultSize: NSSize = defaultSize,
                                   minSize: NSSize = minimumSize) -> NSRect {
        guard visibleFrame.width > 0, visibleFrame.height > 0 else { return frame }
        let maxW = visibleFrame.width
        let maxH = visibleFrame.height
        let minW = min(minSize.width, maxW)
        let minH = min(minSize.height, maxH)

        // If a saved/restored frame overlaps the macOS menu bar while filling the screen
        // (e.g. a wedged full-screen transition on an accessory app), reset to a centered default.
        if frame.maxY > visibleFrame.maxY + 1 && frame.height >= maxH - 1 {
            let width = min(max(defaultSize.width, minW), maxW)
            let height = min(max(defaultSize.height, minH), maxH)
            let x = visibleFrame.minX + floor((maxW - width) / 2)
            let y = visibleFrame.minY + floor((maxH - height) / 2)
            return NSRect(x: x, y: y, width: width, height: height)
        }

        let width = min(max(frame.width, minW), maxW)
        let height = min(max(frame.height, minH), maxH)
        let x = min(max(frame.minX, visibleFrame.minX), visibleFrame.maxX - width)
        let y = min(max(frame.minY, visibleFrame.minY), visibleFrame.maxY - height)
        return NSRect(x: x, y: y, width: width, height: height)
    }

    init() {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.defaultSize),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Tailbar"
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        window.minSize = Self.minimumSize
        window.isReleasedWhenClosed = false
        // Accessory/LSUIElement apps switching to .regular on demand can wedge macOS
        // WindowServer into a menu-bar-overlapping fullscreen geometry if .fullScreenPrimary is set.
        window.collectionBehavior = [.managed, .fullScreenNone]
        super.init(window: window)
        window.delegate = self
        window.contentView = NSHostingView(rootView: DashboardView(model: model))
        let toolbar = NSToolbar(identifier: "TailbarToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        let restored = window.setFrameUsingName(Self.frameAutosaveName)
        window.setFrameAutosaveName(Self.frameAutosaveName)
        if !restored {
            window.center()
        }
        ensureVisibleFrame()
    }

    func ensureVisibleFrame() {
        guard let window else { return }
        if window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        }
        guard let screen = window.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let clamped = Self.clampedWindowFrame(window.frame, visibleFrame: screen.visibleFrame)
        if clamped != window.frame {
            window.setFrame(clamped, display: true)
            window.saveFrame(usingName: Self.frameAutosaveName)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func windowWillClose(_ notification: Notification) { onClose?() }
    func update(status: TSStatus?, prefs: TSPrefs?, busy: Bool, route: String) {
        model.status = status; model.prefs = prefs; model.busy = busy; model.route = route
    }
    func showSettings() {
        if let onOpenSettings {
            onOpenSettings()
        } else if let app = NSApp.delegate as? AppDelegate {
            app.showSettingsWindow(nil)
        }
    }
    func showDiagnostics() { model.sheet = "Diagnostics" }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.init("connection"), .flexibleSpace, .init("diagnostics"), .init("settings"), .init("account")]
    }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        // Explicitly opt out of Tahoe's automatic glass backing, as in
        // Apple's AppKit WWDC25 guidance for custom toolbar content.
        item.isBordered = false
        if id.rawValue == "connection" {
            item.label = "Connection"
            item.view = NSHostingView(rootView: ConnectionHeader(model: model))
        } else {
            let symbols = ["diagnostics": "ladybug", "settings": "slider.horizontal.3", "account": "person.crop.circle.fill"]
            let labels = ["diagnostics": "Diagnostics", "settings": "Settings", "account": "Account"]
            let label = labels[id.rawValue] ?? ""
            let action: Selector = id.rawValue == "diagnostics" ? #selector(diagnosticsAction)
                : id.rawValue == "settings" ? #selector(settingsAction) : #selector(accountAction)
            item.label = label
            item.toolTip = label
            let button = ToolbarIconButton(symbol: symbols[id.rawValue] ?? "circle",
                                           label: label, target: self, action: action)
            item.view = button
        }
        return item
    }
    @objc private func diagnosticsAction() { showDiagnostics() }
    @objc private func settingsAction() { showSettings() }
    @objc private func accountAction() { onAccount?() }
}
