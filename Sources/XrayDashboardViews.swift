import AppKit
import SwiftUI

// MARK: - Shared styling

private enum XrayDashboardSheet: String, Identifiable {
    case importConfig
    case addSubscription

    var id: String { rawValue }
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
            header
            inlineNotices
            searchField
            toolbarRow
            serverList
        }
        .padding(.horizontal, DashboardMetrics.listHorizontalPadding)
        .padding(.bottom, DashboardMetrics.listBottomPadding)
        .sheet(item: activeSheetBinding) { sheet in
            switch sheet {
            case .importConfig:
                XrayImportSheet(model: model) { model.xraySheet = nil }
            case .addSubscription:
                XrayAddSubscriptionSheet(model: model) { model.xraySheet = nil }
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
            LazyVStack(alignment: .leading, spacing: 8) {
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
        }
    }

    private func sectionView(_ section: XrayServerSection) -> some View {
        let collapsed = model.xrayCollapsedSubscriptions.contains(section.id)
        return VStack(alignment: .leading, spacing: 2) {
            sectionHeader(section, collapsed: collapsed)
            if !collapsed {
                ForEach(section.rows) { row in
                    serverButton(row)
                }
            }
        }
    }

    private func sectionHeader(_ section: XrayServerSection, collapsed: Bool) -> some View {
        HStack(spacing: 6) {
            Button {
                toggleSection(section.id)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 10)
                    Text(section.title)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Text("\(section.rows.count)")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                    if let subscription = section.subscription,
                       let summary = sectionSummary(subscription) {
                        Text(summary)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(collapsed ? "Expand" : "Collapse") \(section.title)")

            Spacer(minLength: 4)

            if let subscription = section.subscription {
                Button { model.onXrayRefreshSubscription?(subscription.id) } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .help("Refresh \(subscription.name)")
                .accessibilityLabel("Refresh \(subscription.name)")
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
    }

    private func sectionSummary(_ subscription: XraySubscription) -> String? {
        guard subscription.userInfo != nil else { return nil }
        var parts: [String] = []
        if let traffic = XrayFormatting.trafficLine(for: subscription.userInfo) {
            parts.append(traffic)
        }
        if let expiry = XrayFormatting.expiryLine(for: subscription.userInfo) {
            parts.append(expiry)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func toggleSection(_ id: String) {
        if model.xrayCollapsedSubscriptions.contains(id) {
            model.xrayCollapsedSubscriptions.remove(id)
        } else {
            model.xrayCollapsedSubscriptions.insert(id)
        }
    }

    private func serverButton(_ row: XrayServerRow) -> some View {
        let selected = model.xrayData.selectedProfileID == row.id
        let active = model.xrayActiveConfigID == row.id
        return Button {
            model.onXraySelectConfig?(row.id)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(dotColor(active: active, selected: selected))
                        .frame(width: 7, height: 7)
                    Text(row.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(selected ? Color.white : Color.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let result = row.pingResult {
                        pingPill(result, selected: selected)
                    }
                    if active {
                        activeBadge(selected: selected)
                    }
                }
                Text("\(row.protocolLabel) · \(row.endpoint)")
                    .font(.system(size: 11))
                    .foregroundStyle(selected ? Color.white.opacity(0.8) : Color.secondary)
                    .lineLimit(1)
                    .padding(.leading, 13)
            }
            .padding(.horizontal, DashboardMetrics.listRowHorizontalPadding)
            .padding(.vertical, DashboardMetrics.listRowVerticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.accentColor : Color.clear,
                        in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(row.name), \(row.protocolLabel), \(row.endpoint), \(row.securityTransport), ping \(XrayPingFormatting.label(for: row.pingResult))")
    }

    private func dotColor(active: Bool, selected: Bool) -> Color {
        if active { return .green }
        return selected ? Color.white.opacity(0.65) : Color.secondary.opacity(0.35)
    }

    private func pingPill(_ result: XrayPingResult, selected: Bool) -> some View {
        let color = pingColor(result, selected: selected)
        return Text(XrayPingFormatting.shortLabel(for: result))
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundStyle(color)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(color.opacity(selected ? 0.18 : 0.12), in: Capsule())
            .help(XrayPingFormatting.label(for: result))
    }

    private func pingColor(_ result: XrayPingResult, selected: Bool) -> Color {
        if selected { return .white }
        switch result.state {
        case .success: return .green
        case .pending: return .orange
        case .failure: return .red
        case .cancelled: return .secondary
        }
    }

    private func activeBadge(selected: Bool) -> some View {
        Text("Active")
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(selected ? Color.white : Color.green)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(selected ? Color.white.opacity(0.2) : Color.green.opacity(0.12),
                        in: Capsule())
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
                subscriptionsSection
            }
            .padding(DashboardMetrics.detailsPadding)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    // MARK: Selected server

    private func selectedSection(_ target: XrayConfigTarget) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            selectedHeader(target)
            serverDetailsCard(target)
        }
    }

    private func selectedHeader(_ target: XrayConfigTarget) -> some View {
        let active = model.xrayActiveConfigID == target.id
        return HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(target.displayName)
                    .font(.system(size: 20, weight: .semibold))
                    .lineLimit(2)
                HStack(spacing: 4) {
                    Circle()
                        .fill(active ? Color.green : Color.secondary.opacity(0.5))
                        .frame(width: 6, height: 6)
                    Text(active ? "Active" : "Selected")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(active ? Color.green : Color.secondary)
                }
            }
            Spacer(minLength: 8)
            actionBar(target, active: active)
        }
    }

    private func actionBar(_ target: XrayConfigTarget, active: Bool) -> some View {
        HStack(spacing: 8) {
            Button(primaryActionTitle(active: active)) {
                performPrimaryAction(target, active: active)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            Button("Ping") { model.onXrayPingConfig?(target.id) }
                .controlSize(.small)
                .disabled(model.xrayPingResults[target.id]?.state == .pending)
                .help("Ping this server through its Xray outbound")
            if isManual(target) {
                Button("Remove") { model.onXrayRemoveManualConfig?(target.id) }
                    .controlSize(.small)
                    .help("Remove this imported server")
            }
        }
    }

    private func primaryActionTitle(active: Bool) -> String {
        if active { return "Disconnect" }
        return model.xrayPresentation.isOn ? "Use Server" : "Connect"
    }

    private func performPrimaryAction(_ target: XrayConfigTarget, active: Bool) {
        if active {
            model.onXrayToggle?()
        } else if model.xrayPresentation.isOn {
            model.onXraySelectConfig?(target.id)
        } else {
            model.onXrayToggle?()
        }
    }

    private func isManual(_ target: XrayConfigTarget) -> Bool {
        switch target {
        case .profile(let profile): return profile.subscriptionID == nil
        case .importedConfig(let config): return config.subscriptionID == nil
        }
    }

    // MARK: Server details

    private func serverDetailsCard(_ target: XrayConfigTarget) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionLabel("Server Details")
            VStack(alignment: .leading, spacing: 0) {
                switch target {
                case .profile(let profile):
                    let endpoint = xrayEndpointLabel(host: profile.host, port: profile.port)
                    detailRow("Protocol", xrayProtocolLabel(profile.protocol))
                    rowDivider
                    detailRow("Endpoint", endpoint, monospaced: true, copyValue: endpoint)
                    rowDivider
                    detailRow("Security · Transport",
                              "\(xraySecurityLabel(profile.security)) · \(xrayTransportLabel(profile.transport.type))")
                    rowDivider
                    detailRow("Subscription", model.xrayData.subscriptionName(for: profile.subscriptionID))
                    if !profile.tags.isEmpty {
                        rowDivider
                        detailRow("Tags", profile.tags.joined(separator: ", "))
                    }
                    rowDivider
                    latencyRow(target)
                case .importedConfig(let config):
                    detailRow("Protocol", "Imported JSON")
                    rowDivider
                    detailRow("Endpoint", "Pass-through")
                    rowDivider
                    detailRow("Config", config.isFullConfig ? "Full JSON config" : "Partial JSON config")
                    rowDivider
                    detailRow("Subscription", model.xrayData.subscriptionName(for: config.subscriptionID))
                    if !config.tags.isEmpty {
                        rowDivider
                        detailRow("Tags", config.tags.joined(separator: ", "))
                    }
                    rowDivider
                    latencyRow(target)
                }
            }
            .padding(.horizontal, DashboardMetrics.cardPadding)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .xrayCard()
        }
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

    private func latencyRow(_ target: XrayConfigTarget) -> some View {
        let result = model.xrayPingResults[target.id]
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("Latency")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 112, alignment: .leading)
            Text(XrayPingFormatting.label(for: result))
                .font(.system(size: 12,
                              weight: .medium,
                              design: result?.state == .success ? .monospaced : .default))
                .foregroundStyle(latencyColor(result))
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
    }

    private func latencyColor(_ result: XrayPingResult?) -> Color {
        guard let result else { return .secondary }
        switch result.state {
        case .success: return .green
        case .pending: return .orange
        case .failure: return .red
        case .cancelled: return .secondary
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

    // MARK: Subscriptions

    private var subscriptionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                sectionLabel("Subscriptions")
                Spacer(minLength: 6)
                Button { model.xraySheet = XrayDashboardSheet.addSubscription.rawValue } label: {
                    Label("Add", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .accessibilityLabel("Add subscription")
            }
            if model.xrayData.subscriptions.isEmpty {
                Text("No subscriptions yet")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 2)
            }
            ForEach(model.xrayData.subscriptions) { subscription in
                subscriptionCard(subscription)
            }
        }
    }

    private func subscriptionCard(_ subscription: XraySubscription) -> some View {
        let itemCount = subscription.profiles.count + subscription.importedConfigs.count
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(subscription.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text("\(itemCount)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.07), in: Capsule())
                    .help("\(itemCount) item\(itemCount == 1 ? "" : "s")")
                Spacer(minLength: 0)
                Text(XrayFormatting.updatedLine(for: subscription.updatedAt))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            ForEach(XrayFormatting.summaryLines(for: subscription.userInfo), id: \.self) { line in
                Text(line)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if subscription.userInfo == nil {
                Text("No traffic or expiry metadata")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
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
                Menu {
                    ForEach(XrayAutoUpdatePolicy.intervalOptions, id: \.self) { interval in
                        Button(XrayAutoUpdatePolicy.intervalLabel(interval)) {
                            model.onXraySetSubscriptionInterval?(subscription.id, interval)
                        }
                    }
                } label: {
                    Text("Every \(XrayAutoUpdatePolicy.intervalLabel(subscription.updateInterval))")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Auto-update interval")
                Spacer(minLength: 0)
                Button("Refresh") { model.onXrayRefreshSubscription?(subscription.id) }
                Button("Remove") { model.onXrayRemoveSubscription?(subscription.id) }
            }
            .controlSize(.small)
        }
        .padding(DashboardMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .xrayCard()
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
