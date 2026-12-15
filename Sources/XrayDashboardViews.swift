import AppKit
import SwiftUI

struct XrayListView: View {
    @ObservedObject var model: DashboardModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Xray").font(.system(size: 23, weight: .medium)).padding(.top, 24)
            statusCard
            searchField
            sortRow
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if model.xrayRows.isEmpty {
                        Text(hasAnyConfigs ? "No matching servers" : "No Xray servers yet")
                            .foregroundStyle(.secondary).padding(.vertical, 16)
                    }
                    ForEach(model.xrayRows) { row in serverButton(row) }
                }
            }
        }.padding(.horizontal, 18).padding(.bottom, 14)
    }

    private var hasAnyConfigs: Bool {
        !model.xrayData.allProfiles.isEmpty || !model.xrayData.allImportedConfigs.isEmpty
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Toggle("", isOn: Binding(get: { model.xrayPresentation.isOn }, set: { _ in model.onXrayToggle?() }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .disabled(model.xrayPresentation.isBusy)
                    .accessibilityLabel("Enable Xray")
                VStack(alignment: .leading, spacing: 2) {
                    Text("Xray").font(.system(size: 14, weight: .semibold))
                    Text(model.xrayPresentation.stateTitle)
                        .font(.system(size: 12))
                        .foregroundStyle(stateColor)
                }
                Spacer(minLength: 0)
                Text(model.xrayPresentation.helperLine)
                    .font(.system(size: 11))
                    .foregroundStyle(model.xrayPresentation.helperReachable ? Color.secondary : Color.orange)
            }
            if let name = model.xrayPresentation.activeConfigName ?? model.xraySelectedTarget?.displayName {
                Text(name).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            if let error = model.xrayPresentation.lastError {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = model.xrayActionError {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let notice = model.xrayNotice {
                Text(notice)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.12)))
    }

    private var stateColor: Color {
        switch model.xrayPresentation.state {
        case .running: return .green
        case .starting: return .orange
        case .failed: return .red
        case .disabled: return .secondary
        }
    }

    private var searchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search servers…", text: $model.query)
                .textFieldStyle(.plain)
                .accessibilityLabel("Search Xray servers")
            if !model.query.isEmpty {
                Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear search")
            }
        }
        .padding(10)
        .background(colorScheme == .dark ? Color.black.opacity(0.5) : Color.black.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 6))
    }

    private var sortRow: some View {
        HStack(spacing: 8) {
            Text("Sort").font(.system(size: 11)).foregroundStyle(.secondary)
            Picker("Sort", selection: $model.xraySort) {
                ForEach(XraySortOrder.allCases) { order in
                    Text(order.title).tag(order)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(maxWidth: 115)
            Spacer(minLength: 0)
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
            Text("\(model.xrayRows.count) server\(model.xrayRows.count == 1 ? "" : "s")")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private func pingColor(_ result: XrayPingResult) -> Color {
        switch result.state {
        case .success: return .green
        case .pending: return .orange
        case .failure: return .red
        case .cancelled: return .secondary
        }
    }

    private func serverButton(_ row: XrayServerRow) -> some View {
        let selected = model.xrayData.selectedProfileID == row.id
        let active = model.xrayActiveConfigID == row.id
        return Button { model.onXraySelectConfig?(row.id) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(active ? Color.green : (selected ? Color.accentColor : Color.secondary.opacity(0.35)))
                        .frame(width: 8, height: 8)
                    Text(row.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                    Spacer(minLength: 0)
                    if let result = row.pingResult {
                        Text(XrayPingFormatting.shortLabel(for: result))
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(pingColor(result))
                            .lineLimit(1)
                            .help(XrayPingFormatting.label(for: result))
                    }
                    if active {
                        Text("Active").font(.system(size: 10, weight: .semibold)).foregroundStyle(.green)
                    }
                }
                Text("\(row.protocolLabel) · \(row.endpoint)")
                    .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).padding(.leading, 14)
                Text("\(row.securityTransport) · \(row.subscriptionName)")
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).padding(.leading, 14)
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(row.name), \(row.protocolLabel), \(row.endpoint), \(row.securityTransport), ping \(XrayPingFormatting.label(for: row.pingResult))")
    }
}

struct XrayDetailsView: View {
    @ObservedObject var model: DashboardModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                selectedSection
                importSection
                subscriptionsSection
                pingSection
                autoUpdateSection
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private func applyPingSettings() {
        let url = model.xrayPingURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let concurrency = Int(model.xrayPingConcurrencyDraft.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        model.onXraySetPingSettings?(url, concurrency)
    }

    @ViewBuilder private var selectedSection: some View {
        if let target = model.xraySelectedTarget {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: target.kindLabel == "Imported JSON" ? "doc.text" : "server.rack")
                        .foregroundStyle(.secondary)
                    Text(target.displayName).font(.system(size: 18, weight: .semibold)).lineLimit(2)
                }
                Text(target.kindLabel).font(.system(size: 12)).foregroundStyle(.secondary)
                switch target {
                case .profile(let profile):
                    Text("\(xrayProtocolLabel(profile.protocol)) · \(xrayEndpointLabel(host: profile.host, port: profile.port))")
                        .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    Text("\(xraySecurityLabel(profile.security)) · \(xrayTransportLabel(profile.transport.type))")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    Text("Subscription: \(model.xrayData.subscriptionName(for: profile.subscriptionID))")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    if !profile.tags.isEmpty {
                        Text(profile.tags.joined(separator: ", "))
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    if profile.subscriptionID == nil {
                        Button("Remove imported profile") { model.onXrayRemoveManualConfig?(profile.id) }
                            .controlSize(.small)
                    }
                case .importedConfig(let config):
                    Text("Xray JSON pass-through").font(.system(size: 12)).textSelection(.enabled)
                    Text(config.isFullConfig ? "Full config · sent to helper unchanged" : "Partial config · helper validation may reject it")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    Text("Subscription: \(model.xrayData.subscriptionName(for: config.subscriptionID))")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    if config.subscriptionID == nil {
                        Button("Remove imported config") { model.onXrayRemoveManualConfig?(config.id) }
                            .controlSize(.small)
                    }
                }
                if model.xrayActiveConfigID == target.id {
                    Label("Active Xray config", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12)).foregroundStyle(.green)
                }
                HStack(spacing: 8) {
                    if let result = model.xrayPingResults[target.id] {
                        Text("Ping: \(XrayPingFormatting.label(for: result))")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    } else {
                        Text("Ping: Not tested")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button("Ping") { model.onXrayPingConfig?(target.id) }
                        .controlSize(.small)
                        .disabled(model.xrayPingResults[target.id]?.state == .pending)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.12)))
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("No active Xray config").font(.headline)
                Text("Import a share URI or Xray JSON, or add a subscription below, then pick a server in the list.")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var importSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Import").font(.headline)
            Text("Paste a share URI (vless, vmess, trojan, ss, hy2, socks, http), Xray JSON, or an http(s) subscription URL; files can be .json / .txt.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ZStack(alignment: .topLeading) {
                if model.xrayImportText.isEmpty {
                    Text("URI, JSON, or subscription URL…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 9)
                }
                TextEditor(text: $model.xrayImportText)
                    .font(.system(size: 12, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 74, maxHeight: 110)
                    .padding(2)
            }
            .background(colorScheme == .dark ? Color.black.opacity(0.5) : Color.black.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 6))
            HStack(spacing: 8) {
                Button("Paste from Clipboard") {
                    if let text = NSPasteboard.general.string(forType: .string) {
                        if let url = XraySubscriptionClient.detectSubscriptionURL(in: text) {
                            model.onXrayAddSubscription?(url, "", XrayAutoUpdatePolicy.defaultInterval)
                        } else {
                            model.xrayImportText = text
                        }
                    }
                }
                Button("Import Text") {
                    let text = model.xrayImportText
                    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                    model.onXrayImportText?(text)
                }
                .disabled(model.xrayImportText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Import File…") { model.onXrayImportFile?() }
            }
            .controlSize(.small)
        }
    }

    private var subscriptionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Subscriptions").font(.headline)
            VStack(alignment: .leading, spacing: 8) {
                TextField("Subscription URL (https://…)", text: $model.xrayNewSubscriptionURL)
                    .textFieldStyle(.roundedBorder)
                HStack(spacing: 8) {
                    TextField("Name (optional)", text: $model.xrayNewSubscriptionName)
                        .textFieldStyle(.roundedBorder)
                    Picker("Update interval", selection: $model.xrayNewSubscriptionInterval) {
                        ForEach(XrayAutoUpdatePolicy.intervalOptions, id: \.self) { interval in
                            Text(XrayAutoUpdatePolicy.intervalLabel(interval)).tag(interval)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 110)
                }
                Button("Add Subscription") {
                    model.onXrayAddSubscription?(model.xrayNewSubscriptionURL,
                                                 model.xrayNewSubscriptionName,
                                                 model.xrayNewSubscriptionInterval)
                }
                .controlSize(.small)
                .disabled(model.xrayNewSubscriptionURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(10)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.1)))

            if model.xrayData.subscriptions.isEmpty {
                Text("No subscriptions yet").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(model.xrayData.subscriptions) { subscription in
                subscriptionCard(subscription)
            }
        }
    }

    private func subscriptionCard(_ subscription: XraySubscription) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(subscription.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 0)
                Text("\(subscription.profiles.count + subscription.importedConfigs.count) item\(subscription.profiles.count + subscription.importedConfigs.count == 1 ? "" : "s")")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Text(subscription.redactedURL)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            ForEach(XrayFormatting.summaryLines(for: subscription.userInfo), id: \.self) { line in
                Text(line).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if subscription.userInfo == nil {
                Text("No traffic or expiry metadata").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Text(XrayFormatting.updatedLine(for: subscription.updatedAt))
                .font(.system(size: 11)).foregroundStyle(.secondary)
            if subscription.skippedEntries > 0 {
                Text("Skipped \(subscription.skippedEntries) invalid entr\(subscription.skippedEntries == 1 ? "y" : "ies")")
                    .font(.system(size: 11)).foregroundStyle(.orange)
            }
            if let error = model.xraySubscriptionErrors[subscription.id] {
                Text(error)
                    .font(.system(size: 11)).foregroundStyle(.orange)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Button("Refresh") { model.onXrayRefreshSubscription?(subscription.id) }
                Menu("Every \(XrayAutoUpdatePolicy.intervalLabel(subscription.updateInterval))") {
                    ForEach(XrayAutoUpdatePolicy.intervalOptions, id: \.self) { interval in
                        Button(XrayAutoUpdatePolicy.intervalLabel(interval)) {
                            model.onXraySetSubscriptionInterval?(subscription.id, interval)
                        }
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Spacer(minLength: 0)
                Button("Remove") { model.onXrayRemoveSubscription?(subscription.id) }
            }
            .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.1)))
    }

    private var pingSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Ping").font(.headline)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("Ping type").font(.system(size: 12))
                    Spacer(minLength: 0)
                    Text(XrayPingType.viaProxyGET.title)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    Text("Mode").font(.system(size: 12))
                    Spacer(minLength: 0)
                    Text("\(XrayPingMode.keepalive.title) (2 GETs per server)")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Test URL (via Proxy)").font(.system(size: 12))
                    TextField("https://www.gstatic.com/generate_204", text: $model.xrayPingURLDraft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { applyPingSettings() }
                }
                HStack(spacing: 8) {
                    Text("Servers pinged at once").font(.system(size: 12))
                    Spacer(minLength: 0)
                    TextField("10", text: $model.xrayPingConcurrencyDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 56)
                        .onSubmit { applyPingSettings() }
                    Text("(\(XrayPingSettings.minimumConcurrency)–\(XrayPingSettings.maximumConcurrency))")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    Button("Apply") { applyPingSettings() }
                        .controlSize(.small)
                    if model.xrayPresentation.isPinging {
                        Button("Cancel ping") { model.onXrayCancelPing?() }
                            .controlSize(.small)
                    } else {
                        Button("Ping all") { model.onXrayPingAll?() }
                            .controlSize(.small)
                            .disabled(model.xrayData.allProfiles.isEmpty && model.xrayData.allImportedConfigs.isEmpty)
                    }
                    Spacer(minLength: 0)
                }
                Text("Ping result shows Time in ms; failures show Failed or Timeout with a short reason. Each server is tested with two HTTP GET requests through its own Xray outbound; best time wins.")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.1)))
        }
    }

    private var autoUpdateSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Settings").font(.headline)
            Toggle("Start Xray automatically at launch", isOn: Binding(get: { model.xrayData.autoConnect }, set: {
                model.onXraySetAutoConnect?($0)
            }))
            Toggle("Send HWID to subscription server", isOn: Binding(get: { model.xrayData.sendHWID }, set: {
                model.onXraySetSendHWID?($0)
            }))
            Text("Sends a stable per-install device ID as X-HWID (plus macOS device headers) when fetching subscriptions. Enable this for panels with an HWID device limit; refresh an existing subscription to apply the change.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !model.xrayData.hwid.isEmpty {
                Text("Device ID: \(model.xrayData.hwid)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Text("Auto-update checks each subscription on its interval while Tailbar is open. The minimum interval is 5 minutes. When Xray is off, Tailscale runs on its own as before.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
