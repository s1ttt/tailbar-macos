import AppKit

/// Summary of Tailbar's built-in transport mode: Direct Tailscale or the
/// bundled Xray TUN tunnel.
struct TransportStatus: Equatable {
    static let diagnosticsCardTitle = "Transport & Xray"

    var xrayState: XrayState = .disabled
    var activeServerName: String?

    var isXrayTunnel: Bool { xrayState != .disabled }
    var modeLabel: String { isXrayTunnel ? "Xray TUN" : "Direct" }

    var statusLabel: String {
        switch xrayState {
        case .disabled: return "Direct"
        case .starting: return "Starting…"
        case .running: return "Running"
        case .failed: return "Failed"
        }
    }

    var statusLine: String {
        xrayState == .disabled ? "Direct" : "Xray TUN · \(statusLabel)"
    }

    var activeServerDisplay: String {
        guard isXrayTunnel else { return "None" }
        if let name = activeServerName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        return "None"
    }

    var summary: String {
        xrayState == .disabled ? "Transport: Direct" : "Transport: Xray TUN · \(statusLabel)"
    }

    var explanation: String {
        switch xrayState {
        case .disabled:
            return "Tailscale connects directly through this Mac's network. Built-in Xray TUN is off."
        case .starting:
            return "Built-in Xray TUN is starting. Tailscale will use it once the tunnel is ready."
        case .running:
            return "Tailscale uses the built-in Xray TUN tunnel for its underlay connection."
        case .failed:
            return "Built-in Xray TUN failed to start. Check the Xray server or turn Xray off to use Direct."
        }
    }
}
