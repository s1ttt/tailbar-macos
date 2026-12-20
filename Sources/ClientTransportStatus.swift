import AppKit

enum TransportIndicator {
    case none
    case clientOnly
    case proxyReady
}

/// Label for the detected local proxy listener. Ports 10809/10820 are Happ-only;
/// :10808 is shared by INCY and Happ, so disambiguate using running clients.
func proxyDisplayLabel(port: Int, runningClients: [String]) -> String {
    if port == 10808 {
        let hasHapp = runningClients.contains("Happ")
        let hasIncy = runningClients.contains("INCY")
        if hasHapp && !hasIncy {
            return "Happ · 127.0.0.1:\(port)"
        }
        if hasIncy && !hasHapp {
            return "INCY · 127.0.0.1:\(port)"
        }
        return "INCY / Happ · 127.0.0.1:\(port)"
    }
    return "Happ · 127.0.0.1:\(port)"
}

/// Tailscale's macOS health check treats any failed control-plane dial over a
/// loopback connection as a Screen Time / webfilterproxyd block. When Tailbar
/// runs tailscaled through INCY/Happ's local proxy (127.0.0.1:10808 etc.),
/// every control dial is loopback -> loopback by design, so a cancelled or
/// losing parallel dial attempt triggers a false-positive warning. Hide only
/// that warning while a local proxy is actually configured.
func visibleHealthWarnings(_ health: [String]?, localProxyActive: Bool) -> [String] {
    guard let health else { return [] }
    guard localProxyActive else { return health }
    return health.filter { !$0.contains("Screen Time seems to be blocking Tailscale") }
}

struct ClientTransportStatus {
    var runningClients: [String] = []
    var proxyPort: Int?
    var checked = false

    static func runningClientsNow() -> [String] {
        let apps = NSWorkspace.shared.runningApplications
        return [("INCY", "llc.itdev.incy"), ("Happ", "com.happ.www")].compactMap { name, id in
            apps.contains { $0.bundleIdentifier == id } ? name : nil
        }
    }
    var clientLine: String {
        guard checked else { return "Checking INCY / Happ…" }
        guard !runningClients.isEmpty else { return "INCY / Happ not running" }
        return runningClients.joined(separator: " + ") + " running"
    }
    var modeLine: String {
        guard checked else { return "Choosing connection automatically" }
        return proxyPort.map { "Auto · local proxy :\($0)" } ?? "Auto · no local proxy"
    }
    var indicator: TransportIndicator {
        guard checked else { return .none }
        if proxyPort != nil { return .proxyReady }
        return runningClients.isEmpty ? .none : .clientOnly
    }
    var menuSummary: String {
        guard checked else { return "INCY / Happ: checking…" }
        let clients = runningClients.joined(separator: " + ")
        if let port = proxyPort {
            return clients.isEmpty ? "Local proxy :\(port) available" : "\(clients) · proxy :\(port) available"
        }
        return clients.isEmpty ? "INCY / Happ not running · direct" : "\(clients) running · no local proxy"
    }
    var explanation: String {
        if let port = proxyPort {
            return "TCP port 127.0.0.1:\(port) is reachable. The wrapper prefers this local proxy. A port check does not confirm CONNECT, authorization, or internet access."
        }
        return "No local proxy detected. Connecting directly is allowed. This does not guarantee bypassing other system VPNs or TUNs. If the network blocks Tailscale, start INCY or Happ and try again."
    }
}
