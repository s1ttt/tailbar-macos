import AppKit
import SwiftUI

enum DiagnosticsStatusTone: Equatable {
    case neutral
    case ok
    case warning
    case error

    var color: Color {
        switch self {
        case .neutral: return .secondary
        case .ok: return .green
        case .warning: return .orange
        case .error: return .red
        }
    }
}

func diagnosticsTransportTone(_ transport: TransportStatus) -> DiagnosticsStatusTone {
    switch transport.xrayState {
    case .disabled: return .neutral
    case .starting: return .warning
    case .running: return .ok
    case .failed: return .error
    }
}

func diagnosticsHelperTone(_ state: HelperRegistrationState) -> DiagnosticsStatusTone {
    switch state {
    case .enabled: return .ok
    case .outdated: return .warning
    case .notRunning: return .warning
    case .notInstalled: return .neutral
    case .error: return .error
    }
}

func diagnosticsHealthTone(warnings: [String]) -> DiagnosticsStatusTone {
    warnings.isEmpty ? .ok : .warning
}

struct DiagnosticsView: View {
    @ObservedObject var model: DashboardModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Diagnostics")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                Button("Done") { model.sheet = nil }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    transportCard
                    networkHealthCard
                    helperCard
                    tailscaleHealthCard
                }
                .padding(DashboardMetrics.detailsPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(width: 560, height: 600)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var transportCard: some View {
        let transport = model.transport
        return DiagnosticCard(TransportStatus.diagnosticsCardTitle) {
            HStack(spacing: 8) {
                Circle()
                    .fill(diagnosticsTransportTone(transport).color)
                    .frame(width: 8, height: 8)
                Text(transport.statusLine)
                    .font(.system(size: 13, weight: .medium))
                    .textSelection(.enabled)
                Spacer(minLength: 0)
            }
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Mode")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text(transport.modeLabel)
                    .font(.system(size: 12))
                    .textSelection(.enabled)
            }
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Active server")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text(transport.activeServerDisplay)
                    .font(.system(size: 12))
                    .multilineTextAlignment(.trailing)
                    .textSelection(.enabled)
            }
            Text(transport.explanation)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var networkHealthCard: some View {
        DiagnosticCard("Network Health") {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(model.networkHealth)
                    .font(.system(size: 12))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Repair Network") { model.onRepairNetwork?() }
                    .controlSize(.small)
                    .disabled(model.busy)
            }
            Divider()
            VStack(alignment: .leading, spacing: 3) {
                Text("IPv4 route")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(model.route)
                    .font(.system(size: 12))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("A route lookup is not a connectivity or public-IP test.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var helperCard: some View {
        DiagnosticCard("Background Helper") {
            HStack(spacing: 8) {
                Circle()
                    .fill(diagnosticsHelperTone(model.helper.state).color)
                    .frame(width: 8, height: 8)
                Text(model.helper.title)
                    .font(.system(size: 13, weight: .medium))
                    .textSelection(.enabled)
                Spacer(minLength: 0)
            }
            Text(model.helper.detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let action = model.helper.action {
                Button(helperActionTitle(action)) {
                    switch action {
                    case .openLoginItems: model.onOpenLoginItems?()
                    case .copyInstallCommand: model.onCopyHelperInstallCommand?()
                    }
                }
                .controlSize(.small)
            }
            Text("One Tailbar helper LaunchDaemon (app.tailbar.helperd) replaces the old separate tailscaled-wrapper and route-watchdog LaunchDaemons.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var tailscaleHealthCard: some View {
        DiagnosticCard("Tailscale Health") {
            let warnings = model.healthWarnings
            if warnings.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.green)
                    Text("No warnings")
                        .font(.system(size: 12, weight: .medium))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(warnings.enumerated()), id: \.offset) { _, warning in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(Color.orange)
                                Text(warning)
                                    .font(.system(size: 12, design: .monospaced))
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 150)
            }
        }
    }
}

private struct DiagnosticCard<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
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
