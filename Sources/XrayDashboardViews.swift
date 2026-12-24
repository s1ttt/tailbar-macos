import AppKit
import SwiftUI

// MARK: - Shared styling

private enum XrayDashboardSheet: String, Identifiable {
    case importConfig
    case addSubscription
    case editSubscription

    var id: String { rawValue }
}

private enum XrayPalette {
    static let favorite = Color(red: 0.95, green: 0.70, blue: 0.10)
}

private func xrayLatencyColor(_ tone: XrayLatencyTone) -> Color {
    switch tone {
    case .good: return .green
    case .fair: return .accentColor
    case .slow: return .orange
    case .bad: return .red
    case .neutral: return .secondary
    }
}

private struct XrayCardSurface: ViewModifier {
    var cornerRadius: CGFloat = 10

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(Color.primary.opacity(0.08))
            )
    }
}

private extension View {
    func xrayCard(cornerRadius: CGFloat = 10) -> some View {
        modifier(XrayCardSurface(cornerRadius: cornerRadius))
    }
}

private func xrayPasteboardText() -> String? {
    NSPasteboard.general.string(forType: .string)
}

// MARK: - Middle column

struct XrayListView: View {
    @ObservedObject var model: DashboardModel

    private var activeSheetBinding: Binding<XrayDashboardSheet?> {
        Binding(
            get: { model.xraySheet.flatMap(XrayDashboardSheet.init(rawValue:)) },
            set: { model.xraySheet = $0?.rawValue }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                header
                inlineNotices
                searchField
                toolbarRow
            }
            .padding(.horizontal, DashboardMetrics.listHorizontalPadding)
            serverList
        }
        .sheet(item: activeSheetBinding) { sheet in
            switch sheet {
            case .importConfig:
                XrayImportSheet(model: model) { model.xraySheet = nil }
            case .addSubscription:
                XrayAddSubscriptionSheet(model: model) { model.xraySheet = nil }
            case .editSubscription:
                XrayEditSubscriptionSheet(model: model) {
                    model.xraySheet = nil
                    model.xrayEditingSubscriptionID = nil
                }
            }
        }
    }

    private var hasAnyConfigs: Bool {
        !model.xrayData.allProfiles.isEmpty || !model.xrayData.allImportedConfigs.isEmpty
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            Text("Xray")
                .font(.system(size: 22, weight: .semibold))
            Toggle("", isOn: Binding(get: { model.xrayPresentation.isOn },
                                     set: { _ in model.onXrayToggle?() }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(model.xrayPresentation.isBusy)
                .accessibilityLabel("Enable Xray")
            Text(statusText)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(stateColor)
                .lineLimit(1)
            Spacer(minLength: 8)
            addMenu
        }
        .padding(.top, DashboardMetrics.headerTopPadding)
    }

    private var addMenu: some View {
        Menu {
            Button("Paste from Clipboard") { pasteFromClipboard() }
            Button("Import URI or JSON…") { model.xraySheet = XrayDashboardSheet.importConfig.rawValue }
            Button("Import File…") { model.onXrayImportFile?() }
            Divider()
            Button("Add Subscription…") { model.xraySheet = XrayDashboardSheet.addSubscription.rawValue }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Add server or subscription")
        .accessibilityLabel("Add Xray server or subscription")
    }

    private func pasteFromClipboard() {
        guard let text = xrayPasteboardText() else { return }
        if let url = XraySubscriptionClient.detectSubscriptionURL(in: text) {
            model.onXrayAddSubscription?(url, "", XrayAutoUpdatePolicy.defaultInterval)
        } else {
            model.xrayImportText = text
            model.xraySheet = XrayDashboardSheet.importConfig.rawValue
        }
    }

    private var statusText: String {
        switch model.xrayPresentation.state {
        case .disabled: return "Off"
        case .starting: return "Starting…"
        case .running: return "Running"
        case .failed: return "Failed"
        }
    }

    private var stateColor: Color {
        switch model.xrayPresentation.state {
        case .running: return .green
        case .starting: return .orange
        case .failed: return .red
        case .disabled: return .secondary
        }
    }

    // MARK: Inline notices

    @ViewBuilder
    private var inlineNotices: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !model.xrayPresentation.helperReachable {
                noticeBanner(model.xrayPresentation.helperLine, tint: .orange)
            }
            if let error = model.xrayPresentation.lastError {
                noticeBanner(error, tint: .orange)
            }
            if let error = model.xrayActionError {
                noticeBanner(error, tint: .red)
            }
            if let notice = model.xrayNotice {
                noticeBanner(notice, tint: .accentColor)
            }
        }
    }

    private func noticeBanner(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(tint)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
    }

    // MARK: Search and toolbar

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("Search servers…", text: $model.query)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .accessibilityLabel("Search Xray servers")
            if !model.query.isEmpty {
                Button { model.query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.1)))
    }

    private var toolbarRow: some View {
        HStack(spacing: 8) {
            Picker("Sort", selection: $model.xraySort) {
                ForEach(XraySortOrder.allCases) { order in
                    Text(sortLabel(order)).tag(order)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .fixedSize()
            .accessibilityLabel("Sort servers")

            Spacer(minLength: 6)

            if model.xrayPresentation.isPinging {
                Button("Cancel") { model.onXrayCancelPing?() }
                    .controlSize(.small)
                    .help("Stop the current ping batch")
            } else {
                Button("Ping all") { model.onXrayPingAll?() }
                    .controlSize(.small)
                    .disabled(!hasAnyConfigs)
                    .help("Ping every server through its Xray outbound (via Proxy GET)")
            }
            Text("\(model.xrayRows.count)")
                .font(.system(size: 11, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    private func sortLabel(_ order: XraySortOrder) -> String {
        switch order {
        case .defaultOrder: return "Default"
        case .ping: return "Latency"
        case .name: return "Name"
        }
    }

    // MARK: Server list

    private var serverList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if model.xraySections.isEmpty {
                    Text(hasAnyConfigs ? "No matching servers" : "No Xray servers yet")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 14)
                        .padding(.leading, 4)
                }
                ForEach(model.xraySections) { section in
                    sectionView(section)
                }
            }
            .padding(.top, 2)
            .padding(.horizontal, DashboardMetrics.listHorizontalPadding)
            .padding(.bottom, DashboardMetrics.listBottomPadding)
        }
    }

    private func sectionView(_ section: XrayServerSection) -> some View {
        let collapsed = model.xrayCollapsedSubscriptions.contains(section.id)
        return VStack(alignment: .leading, spacing: 0) {
            sectionHeader(section, collapsed: collapsed)
            if !collapsed && !section.rows.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(section.rows.enumerated()), id: \.element.id) { item in
                        if item.offset > 0 {
                            Rectangle()
                                .fill(Color.primary.opacity(0.07))
                                .frame(height: 0.5)
                                .padding(.horizontal, 10)
                        }
                        XrayServerRowView(model: model, row: item.element)
                            .padding(.horizontal, 5)
                    }
                }
                .padding(.bottom, 5)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .xrayCard(cornerRadius: 10)
    }

    @ViewBuilder
    private func sectionHeader(_ section: XrayServerSection, collapsed: Bool) -> some View {
        if section.isFavorites {
            HStack(spacing: 4) {
                Button { toggleSection(section.id) } label: {
                    HStack(spacing: 6) {
                        sectionChevron(collapsed)
                        Image(systemName: "star.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(XrayPalette.favorite)
                        Text(section.title)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                        countBadge(section.rows.count)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(collapsed ? "Expand" : "Collapse") \(section.title)")

                Button { model.pingXrayFavorites() } label: {
                    Image(systemName: "bolt")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .disabled(model.xrayPresentation.isPinging)
                .help("Ping favorites")
                .accessibilityLabel("Ping favorites")
                .fixedSize()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
        } else if let subscription = section.subscription {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Button { toggleSection(section.id) } label: {
                        HStack(spacing: 6) {
                            sectionChevron(collapsed)
                            if subscription.isPinned {
                                Image(systemName: "pin.fill")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .help("Pinned to top")
                            }
                            Text(section.title)
                                .font(.system(size: 13, weight: .semibold))
                                .lineLimit(1)
                            countBadge(section.rows.count)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(collapsed ? "Expand" : "Collapse") \(section.title)")

                    HStack(spacing: 2) {
                        if subscription.isAutoUpdateEnabled {
                            Text(xrayAutoUpdateShortLabel(subscription.updateInterval))
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .fixedSize()
                                .help("Auto-updates every \(XrayAutoUpdatePolicy.intervalLabel(subscription.updateInterval))")
                        }
                        Button { model.onXrayRefreshSubscription?(subscription.id) } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10, weight: .semibold))
                                .frame(width: 20, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .help("Update \(subscription.name)")
                        .accessibilityLabel("Update \(subscription.name)")

                        Button { model.onXrayPingSubscription?(subscription.id) } label: {
                            Image(systemName: "bolt")
                                .font(.system(size: 10, weight: .semibold))
                                .frame(width: 20, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .disabled(model.xrayPresentation.isPinging)
                        .help("Ping servers in \(subscription.name)")
                        .accessibilityLabel("Ping \(subscription.name)")

                        subscriptionActionsMenu(subscription)
                    }
                    .fixedSize()
                }
                if let meta = xraySubscriptionMetaLine(for: subscription) {
                    Text(meta)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.leading, 16)
                        .help(meta)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
        } else {
            HStack(spacing: 4) {
                Button { toggleSection(section.id) } label: {
                    HStack(spacing: 6) {
                        sectionChevron(collapsed)
                        Text(section.title)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                        countBadge(section.rows.count)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(collapsed ? "Expand" : "Collapse") \(section.title)")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
        }
    }

    private func sectionChevron(_ collapsed: Bool) -> some View {
        Image(systemName: collapsed ? "chevron.right" : "chevron.down")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 10)
    }

    private func countBadge(_ count: Int) -> some View {
        Text("\(count)")
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Color.primary.opacity(0.07), in: Capsule())
    }

    private func subscriptionActionsMenu(_ subscription: XraySubscription) -> some View {
        Menu {
            Button("Update") { model.onXrayRefreshSubscription?(subscription.id) }
            Button("Ping Subscription") { model.onXrayPingSubscription?(subscription.id) }
                .disabled(model.xrayPresentation.isPinging)
            Divider()
            Button(subscription.isPinned ? "Unpin" : "Pin to Top") {
                model.onXrayToggleSubscriptionPin?(subscription.id)
            }
            Button("Copy URL") { _ = model.copySubscriptionURL(subscription) }
                .disabled(xraySubscriptionCopyText(subscription) == nil)
            Menu("Auto-update") {
                Button {
                    if subscription.isAutoUpdateEnabled {
                        model.onXraySetSubscriptionAutoUpdate?(subscription.id, false)
                    }
                } label: {
                    if subscription.isAutoUpdateEnabled {
                        Text("Manual")
                    } else {
                        Label("Manual", systemImage: "checkmark")
                    }
                }
                Divider()
                ForEach(XrayAutoUpdatePolicy.menuIntervalOptions, id: \.self) { interval in
                    Button {
                        model.onXraySetSubscriptionInterval?(subscription.id, interval)
                    } label: {
                        let current = subscription.isAutoUpdateEnabled &&
                            abs(XrayAutoUpdatePolicy.effectiveInterval(subscription.updateInterval) - interval) < 0.5
                        if current {
                            Label("Every \(XrayAutoUpdatePolicy.intervalLabel(interval))", systemImage: "checkmark")
                        } else {
                            Text("Every \(XrayAutoUpdatePolicy.intervalLabel(interval))")
                        }
                    }
                }
            }
            Button("Edit…") {
                model.xrayEditingSubscriptionID = subscription.id
                model.xrayEditSubscriptionName = subscription.name
                model.xrayEditSubscriptionURL = subscription.url ?? ""
                model.xraySheet = XrayDashboardSheet.editSubscription.rawValue
            }
            Divider()
            Button("Remove", role: .destructive) {
                model.onXrayRemoveSubscription?(subscription.id)
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Subscription actions")
        .accessibilityLabel("\(subscription.name) actions")
    }

    private func toggleSection(_ id: String) {
        if model.xrayCollapsedSubscriptions.contains(id) {
            model.xrayCollapsedSubscriptions.remove(id)
        } else {
            model.xrayCollapsedSubscriptions.insert(id)
        }
    }
}

private final class XrayHoverState: ObservableObject {
    @Published var hovering = false
}

private struct XrayServerRowView: View {
    @ObservedObject var model: DashboardModel
    let row: XrayServerRow
    @StateObject private var hover = XrayHoverState()

    private var selected: Bool { model.xrayData.selectedProfileID == row.id }
    private var active: Bool { model.xrayActiveConfigID == row.id }
    private var favorite: Bool { model.isFavorite(id: row.id) }
    private var pingResult: XrayPingResult? { model.xrayPingResults[row.id] ?? row.pingResult }
    private var target: XrayConfigTarget? { model.xrayData.resolveConfig(id: row.id) }
    private var shareText: String? { target.flatMap(xrayServerShareText) }
    private var endpointText: String? { target.flatMap(xrayServerEndpointText) }

    var body: some View {
        HStack(spacing: 6) {
            rowContent
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    model.activateXrayServer(id: row.id)
                }
                .onTapGesture(count: 1) {
                    model.onXraySelectConfig?(row.id)
                }
            quickPingControl
        }
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .padding(.vertical, DashboardMetrics.listRowVerticalPadding)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(selected ? Color.accentColor.opacity(0.14)
                               : (hover.hovering ? Color.primary.opacity(0.035) : Color.clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(selected ? Color.accentColor.opacity(0.65) : Color.clear, lineWidth: 1.2)
        )
        .contentShape(RoundedRectangle(cornerRadius: 7))
        .onHover { hover.hovering = $0 }
        .contextMenu { contextMenu }
    }

    private var rowContent: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(row.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                    if favorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(XrayPalette.favorite)
                            .help("Favorite")
                            .accessibilityLabel("Favorite")
                    }
                    if active {
                        activeBadge
                    }
                }
                Text(xrayRowMetadataLine(row))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 0)
        }
    }

    private var dotColor: Color {
        if active { return .green }
        return selected ? Color.accentColor : Color.secondary.opacity(0.35)
    }

    private var activeBadge: some View {
        Text("Active")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(Color.green)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Color.green.opacity(0.12), in: Capsule())
    }

    @ViewBuilder
    private var quickPingControl: some View {
        if let result = pingResult, result.state == .pending {
            ProgressView()
                .controlSize(.mini)
                .frame(width: 24, height: 22)
                .help("Pinging \(row.name)…")
                .accessibilityLabel("Pinging \(row.name)")
                .fixedSize()
        } else if let result = pingResult {
            let color = xrayLatencyColor(xrayLatencyTone(for: result))
            Button { model.onXrayPingConfig?(row.id) } label: {
                HStack(spacing: 3) {
                    Circle()
                        .fill(color)
                        .frame(width: 5, height: 5)
                    Text(xrayLatencyPillLabel(for: result))
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(color)
                        .lineLimit(1)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(color.opacity(0.12), in: Capsule())
                .overlay(Capsule().strokeBorder(color.opacity(0.25)))
                .frame(minWidth: 24, minHeight: 22)
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .help("Ping \(row.name) — \(XrayPingFormatting.label(for: result))")
            .accessibilityLabel("Ping \(row.name), \(XrayPingFormatting.label(for: result))")
            .fixedSize()
        } else {
            Button { model.onXrayPingConfig?(row.id) } label: {
                Image(systemName: "bolt")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Ping \(row.name)")
            .accessibilityLabel("Ping \(row.name)")
            .fixedSize()
        }
    }

    private var contextConnectTitle: String {
        if active && model.xrayPresentation.isOn { return "Disconnect" }
        return model.xrayPresentation.isOn ? "Use Server" : "Connect"
    }

    private func performContextConnect() {
        if active && model.xrayPresentation.isOn {
            model.onXrayToggle?()
        } else {
            model.activateXrayServer(id: row.id)
        }
    }

    @ViewBuilder
    private var contextMenu: some View {
        Button(contextConnectTitle) { performContextConnect() }
        Button("Ping Server") { model.onXrayPingConfig?(row.id) }
        Divider()
        Button(favorite ? "Remove from Favorites" : "Add to Favorites") {
            model.toggleFavorite(id: row.id)
        }
        Divider()
        Button("Copy Share Link") {
            guard let target else { return }
            _ = model.copyServerShareLink(for: target)
        }
        .disabled(shareText == nil)
        Button("Copy Endpoint") {
            guard let target else { return }
            _ = model.copyServerEndpoint(for: target)
        }
        .disabled(endpointText == nil)
        Button("Copy JSON Config") {
            guard let target else { return }
            _ = model.copyServerJSONConfig(for: target)
        }
        .disabled(target == nil)
        if row.subscriptionID == nil {
            Divider()
            Button("Remove", role: .destructive) {
                model.onXrayRemoveManualConfig?(row.id)
            }
        }
    }
}

// MARK: - Right column

struct XrayDetailsView: View {
    @ObservedObject var model: DashboardModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let target = model.xraySelectedTarget {
                    selectedSection(target)
                } else {
                    emptyState
                }
            }
            .padding(DashboardMetrics.detailsPadding)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    // MARK: Selected server

    private func selectedSection(_ target: XrayConfigTarget) -> some View {
        let active = model.xrayActiveConfigID == target.id
        return VStack(alignment: .leading, spacing: 14) {
            selectedHeader(target, active: active)
            actionBar(target, active: active)
            serverDetailsCard(target)
            if let subscription = subscription(for: target) {
                subscriptionInfoCard(subscription)
            }
        }
    }

    private func selectedHeader(_ target: XrayConfigTarget, active: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(target.displayName)
                .font(.system(size: 19, weight: .semibold))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            HStack(spacing: 5) {
                Circle()
                    .fill(active ? Color.green : Color.secondary.opacity(0.5))
                    .frame(width: 6, height: 6)
                Text(active ? "Active" : "Selected")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(active ? Color.green : Color.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func actionBar(_ target: XrayConfigTarget, active: Bool) -> some View {
        let favorite = model.isFavorite(id: target.id)
        return ViewThatFits(in: .horizontal) {
            fullActionBar(target, active: active, favorite: favorite)
            compactActionBar(target, active: active, favorite: favorite)
        }
    }

    private func primaryActionButton(_ target: XrayConfigTarget, active: Bool) -> some View {
        Button(primaryActionTitle(active: active)) {
            performPrimaryAction(target, active: active)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .fixedSize()
    }

    private func fullActionBar(_ target: XrayConfigTarget, active: Bool, favorite: Bool) -> some View {
        HStack(spacing: 8) {
            primaryActionButton(target, active: active)
            pingButton(target, compact: false)
            favoriteButton(target, favorite: favorite, compact: false)
            copyMenu(target, compact: false)
            if isManual(target) {
                removeButton(target, compact: false)
            }
        }
    }

    private func compactActionBar(_ target: XrayConfigTarget, active: Bool, favorite: Bool) -> some View {
        HStack(spacing: 6) {
            primaryActionButton(target, active: active)
            pingButton(target, compact: true)
            favoriteButton(target, favorite: favorite, compact: true)
            copyMenu(target, compact: true)
            if isManual(target) {
                removeButton(target, compact: true)
            }
        }
    }

    private func pingButton(_ target: XrayConfigTarget, compact: Bool) -> some View {
        Button { model.onXrayPingConfig?(target.id) } label: {
            if compact {
                Image(systemName: "bolt")
            } else {
                Label("Ping", systemImage: "bolt")
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(model.xrayPingResults[target.id]?.state == .pending)
        .help("Ping this server through its Xray outbound")
        .fixedSize()
    }

    private func favoriteButton(_ target: XrayConfigTarget, favorite: Bool, compact: Bool) -> some View {
        Button {
            model.toggleFavorite(id: target.id)
        } label: {
            if compact {
                Image(systemName: favorite ? "star.fill" : "star")
                    .foregroundStyle(favorite ? XrayPalette.favorite : Color.primary)
            } else {
                Label(favorite ? "Unfavorite" : "Favorite", systemImage: favorite ? "star.fill" : "star")
                    .foregroundStyle(favorite ? XrayPalette.favorite : Color.primary)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help(favorite ? "Remove from Favorites" : "Add to Favorites")
        .accessibilityLabel(favorite ? "Remove from Favorites" : "Add to Favorites")
        .fixedSize()
    }

    private func copyMenu(_ target: XrayConfigTarget, compact: Bool) -> some View {
        let share = xrayServerShareText(target)
        let endpoint = xrayServerEndpointText(target)
        return Menu {
            Button("Copy Share Link") {
                if let share { model.copy(share) }
            }
            .disabled(share == nil)
            Button("Copy Endpoint") {
                if let endpoint { model.copy(endpoint) }
            }
            .disabled(endpoint == nil)
            Divider()
            Button("Copy JSON Config") {
                _ = model.copyServerJSONConfig(for: target)
            }
        } label: {
            if compact {
                Image(systemName: "doc.on.doc")
            } else {
                Label("Copy", systemImage: "doc.on.doc")
            }
        }
        .controlSize(.small)
        .fixedSize()
        .help("Copy share link, endpoint or JSON config")
        .accessibilityLabel("Copy server details")
    }

    private func removeButton(_ target: XrayConfigTarget, compact: Bool) -> some View {
        Button(role: .destructive) {
            model.onXrayRemoveManualConfig?(target.id)
        } label: {
            if compact {
                Image(systemName: "trash")
            } else {
                Text("Remove")
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help("Remove this imported server")
        .fixedSize()
    }

    private func primaryActionTitle(active: Bool) -> String {
        if active { return "Disconnect" }
        return model.xrayPresentation.isOn ? "Use Server" : "Connect"
    }

    private func performPrimaryAction(_ target: XrayConfigTarget, active: Bool) {
        if active {
            model.onXrayToggle?()
        } else {
            model.activateXrayServer(id: target.id)
        }
    }

    private func isManual(_ target: XrayConfigTarget) -> Bool {
        xrayServerSubscriptionID(target) == nil
    }

    // MARK: Server details

    private func serverDetailsCard(_ target: XrayConfigTarget) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel("Server Details")
            VStack(alignment: .leading, spacing: 0) {
                switch target {
                case .profile(let profile):
                    let endpoint = xrayEndpointLabel(host: profile.host, port: profile.port)
                    detailRow("Protocol", xrayProtocolLabel(profile.protocol))
                    rowDivider
                    detailRow("Security · Transport",
                              "\(xraySecurityLabel(profile.security)) · \(xrayTransportLabel(profile.transport.type))")
                    rowDivider
                    detailRow("Endpoint", endpoint, monospaced: true, copyValue: endpoint)
                    rowDivider
                    detailRow("Subscription", subscriptionLabel(for: profile.subscriptionID))
                    if !profile.tags.isEmpty {
                        rowDivider
                        detailRow("Tags", profile.tags.joined(separator: ", "))
                    }
                    rowDivider
                    latencyDetailRow(target)
                case .importedConfig(let config):
                    detailRow("Protocol", "Imported JSON")
                    rowDivider
                    detailRow("Endpoint", "Pass-through")
                    rowDivider
                    detailRow("Config", config.isFullConfig ? "Full JSON config" : "Partial JSON config")
                    rowDivider
                    detailRow("Subscription", subscriptionLabel(for: config.subscriptionID))
                    if !config.tags.isEmpty {
                        rowDivider
                        detailRow("Tags", config.tags.joined(separator: ", "))
                    }
                    rowDivider
                    latencyDetailRow(target)
                }
            }
            .padding(.horizontal, DashboardMetrics.cardPadding)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .xrayCard()
        }
    }

    private func subscriptionLabel(for subscriptionID: String?) -> String {
        guard let subscriptionID else { return "Imported" }
        return model.xrayData.subscriptionName(for: subscriptionID)
    }

    private var rowDivider: some View {
        Divider().opacity(0.5)
    }

    private func detailRow(_ label: String,
                           _ value: String,
                           monospaced: Bool = false,
                           copyValue: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 112, alignment: .leading)
            Text(value)
                .font(.system(size: 12, design: monospaced ? .monospaced : .default))
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            if let copyValue {
                Button { model.copy(copyValue) } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 10))
                }
                .buttonStyle(.borderless)
                .help("Copy \(label.lowercased())")
                .accessibilityLabel("Copy \(label)")
            }
        }
        .padding(.vertical, 6)
    }

    private func latencyDetailRow(_ target: XrayConfigTarget) -> some View {
        let result = model.xrayPingResults[target.id]
        let tone = xrayLatencyTone(for: result)
        let color = xrayLatencyColor(tone)
        let age = xrayPingAgeLabel(for: result?.testedAt)
        return HStack(alignment: .center, spacing: 8) {
            Text("Latency")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 112, alignment: .leading)
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(XrayPingFormatting.label(for: result))
                .font(.system(size: 12,
                              weight: .medium,
                              design: result?.state == .success ? .monospaced : .default))
                .foregroundStyle(color)
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.tail)
            if let age {
                Text("· \(age)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .help(XrayPingFormatting.label(for: result))
    }

    // MARK: Subscription info (contextual to selected server)

    private func subscription(for target: XrayConfigTarget) -> XraySubscription? {
        guard let id = xrayServerSubscriptionID(target) else { return nil }
        return model.xrayData.subscriptions.first { $0.id == id }
    }

    private func subscriptionInfoCard(_ subscription: XraySubscription) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel("Subscription Info")
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    if subscription.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .help("Pinned to top")
                    }
                    Text(subscription.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if subscription.isAutoUpdateEnabled {
                        Text(xrayAutoUpdateShortLabel(subscription.updateInterval))
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .fixedSize()
                            .help("Auto-updates every \(XrayAutoUpdatePolicy.intervalLabel(subscription.updateInterval))")
                    }
                }
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(xraySubscriptionDetailLines(for: subscription), id: \.self) { line in
                        Text(line)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                if subscription.skippedEntries > 0 {
                    Text("Skipped \(subscription.skippedEntries) invalid entr\(subscription.skippedEntries == 1 ? "y" : "ies")")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                }
                if let error = model.xraySubscriptionErrors[subscription.id] {
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                }
                HStack(spacing: 8) {
                    Button("Refresh") { model.onXrayRefreshSubscription?(subscription.id) }
                        .controlSize(.small)
                    Button("Copy URL") { _ = model.copySubscriptionURL(subscription) }
                        .controlSize(.small)
                        .disabled(xraySubscriptionCopyText(subscription) == nil)
                    Spacer(minLength: 0)
                }
            }
            .padding(DashboardMetrics.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .xrayCard()
        }
    }

    // MARK: Empty state

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "network")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(.secondary)
            Text("No server selected")
                .font(.system(size: 14, weight: .semibold))
            Text("Pick a server from the list, or import a config or subscription.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 8) {
                Button("Import…") { model.xraySheet = XrayDashboardSheet.importConfig.rawValue }
                Button("Add Subscription…") { model.xraySheet = XrayDashboardSheet.addSubscription.rawValue }
            }
            .controlSize(.small)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.secondary)
    }
}

// MARK: - Sheets

private struct XrayImportSheet: View {
    @ObservedObject var model: DashboardModel
    var onClose: () -> Void

    private var trimmedText: String {
        model.xrayImportText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Import Xray Config")
                    .font(.system(size: 15, weight: .semibold))
                Text("Paste a share URI or Xray JSON, or import a file.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            editor
            HStack(spacing: 8) {
                Button("Paste from Clipboard") { pasteFromClipboard() }
                Button("Import File…") {
                    onClose()
                    model.onXrayImportFile?()
                }
                Spacer(minLength: 12)
                Button("Cancel") { onClose() }
                    .keyboardShortcut(.cancelAction)
                Button("Import") { importText() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(trimmedText.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private var editor: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $model.xrayImportText)
                .font(.system(size: 12, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(4)
            if model.xrayImportText.isEmpty {
                Text("vless://… or { \"outbounds\": … }")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 8)
                    .allowsHitTesting(false)
            }
        }
        .frame(height: 170)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.12)))
    }

    private func pasteFromClipboard() {
        if let text = xrayPasteboardText() {
            model.xrayImportText = text
        }
    }

    private func importText() {
        guard !trimmedText.isEmpty else { return }
        let text = model.xrayImportText
        onClose()
        model.onXrayImportText?(text)
    }
}

private struct XrayAddSubscriptionSheet: View {
    @ObservedObject var model: DashboardModel
    var onClose: () -> Void

    private var trimmedURL: String {
        model.xrayNewSubscriptionURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Add Subscription")
                    .font(.system(size: 15, weight: .semibold))
                Text("Tailbar downloads servers from an http(s) subscription link.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 10) {
                field("URL") {
                    TextField("https://example.com/sub", text: $model.xrayNewSubscriptionURL)
                        .textFieldStyle(.roundedBorder)
                }
                field("Name (optional)") {
                    TextField("My subscription", text: $model.xrayNewSubscriptionName)
                        .textFieldStyle(.roundedBorder)
                }
                HStack(spacing: 10) {
                    Text("Auto-update")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Picker("Auto-update", selection: $model.xrayNewSubscriptionInterval) {
                        ForEach(XrayAutoUpdatePolicy.intervalOptions, id: \.self) { interval in
                            Text(XrayAutoUpdatePolicy.intervalLabel(interval)).tag(interval)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 130)
                }
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Cancel") { onClose() }
                    .keyboardShortcut(.cancelAction)
                Button("Add") { addSubscription() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(trimmedURL.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func field<Content: View>(_ title: String,
                                      @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func addSubscription() {
        guard !trimmedURL.isEmpty else { return }
        let url = trimmedURL
        let name = model.xrayNewSubscriptionName
        let interval = model.xrayNewSubscriptionInterval
        onClose()
        model.onXrayAddSubscription?(url, name, interval)
    }
}

private struct XrayEditSubscriptionSheet: View {
    @ObservedObject var model: DashboardModel
    var onClose: () -> Void

    private var trimmedURL: String {
        model.xrayEditSubscriptionURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSave: Bool {
        model.xrayEditingSubscriptionID != nil && XraySubscriptionClient.isValidSubscriptionURL(trimmedURL)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Edit Subscription")
                    .font(.system(size: 15, weight: .semibold))
                Text("Update the subscription's display name or download URL.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 10) {
                field("Name") {
                    TextField("My subscription", text: $model.xrayEditSubscriptionName)
                        .textFieldStyle(.roundedBorder)
                }
                field("URL") {
                    TextField("https://example.com/sub", text: $model.xrayEditSubscriptionURL)
                        .textFieldStyle(.roundedBorder)
                }
                if !trimmedURL.isEmpty && !XraySubscriptionClient.isValidSubscriptionURL(trimmedURL) {
                    Text("Enter a valid http(s) subscription URL")
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                }
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Cancel") { onClose() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSave)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func field<Content: View>(_ title: String,
                                      @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func save() {
        guard let id = model.xrayEditingSubscriptionID, canSave else { return }
        let name = model.xrayEditSubscriptionName
        let url = trimmedURL
        onClose()
        model.onXrayUpdateSubscription?(id, name, url)
    }
}
