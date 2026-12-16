import Darwin
import Foundation

// MARK: - Xray network model
//
// Shared between Tailbar.app (self-tests, diagnostics) and TailbarHelper
// (root network guard + XraySupervisor). Everything in this file is pure
// data/policy so it can be unit-tested without touching routes, pf or TUNs.

struct XrayTunParameters: Codable, Equatable, Sendable {
    static let defaultGateways = ["172.19.0.1/30", "fdfe:dcba:9876::1/126"]
    static let defaultTailnetCIDRs = ["100.64.0.0/10", "fd7a:115c:a1e0::/48"]
    static let defaultSystemRoutes = ["0.0.0.0/0", "::/0"]

    /// Xray's macOS tun inbound expands 0.0.0.0/0 and ::/0 into these eight
    /// protected routes (proxy/tun/tun_darwin.go darwinProtectedDefaultRoutes).
    static let protectedIPv4Prefixes = [
        "1.0.0.0/8", "2.0.0.0/7", "4.0.0.0/6", "8.0.0.0/5",
        "16.0.0.0/4", "32.0.0.0/3", "64.0.0.0/2", "128.0.0.0/1"
    ]
    static let protectedIPv6Prefixes = [
        "100::/8", "200::/7", "400::/6", "800::/5",
        "1000::/4", "2000::/3", "4000::/2", "8000::/1"
    ]

    var name: String?
    var gateways: [String]
    var ipv4Gateways: [String]
    var ipv6Gateways: [String]
    var autoSystemRoutingTable: [String]
    var autoOutboundsInterface: String?
    var tailnetCIDRs: [String]
    var tunInboundPresent: Bool
    /// Original outbound server addresses (IP literals or hostnames).
    var serverHosts: [String]
    /// Resolved/validated server IP literals used for the fail-closed allow rule.
    var serverIPs: [String]

    init(
        name: String? = nil,
        gateways: [String] = XrayTunParameters.defaultGateways,
        autoSystemRoutingTable: [String] = XrayTunParameters.defaultSystemRoutes,
        autoOutboundsInterface: String? = "auto",
        tailnetCIDRs: [String] = XrayTunParameters.defaultTailnetCIDRs,
        tunInboundPresent: Bool = true,
        serverHosts: [String] = [],
        serverIPs: [String] = []
    ) {
        self.name = name
        self.gateways = gateways
        self.ipv4Gateways = gateways.filter { !$0.contains(":") }
        self.ipv6Gateways = gateways.filter { $0.contains(":") }
        self.autoSystemRoutingTable = autoSystemRoutingTable
        self.autoOutboundsInterface = autoOutboundsInterface
        self.tailnetCIDRs = tailnetCIDRs
        self.tunInboundPresent = tunInboundPresent
        self.serverHosts = serverHosts
        self.serverIPs = serverIPs
    }

    /// Legacy/partial state files may omit newer fields; normalize after decoding.
    func normalized() -> XrayTunParameters {
        var copy = self
        let gateways = copy.gateways.isEmpty ? XrayTunParameters.defaultGateways : copy.gateways
        copy.gateways = gateways
        copy.ipv4Gateways = gateways.filter { !$0.contains(":") }
        copy.ipv6Gateways = gateways.filter { $0.contains(":") }
        if copy.tailnetCIDRs.isEmpty { copy.tailnetCIDRs = XrayTunParameters.defaultTailnetCIDRs }
        if copy.autoSystemRoutingTable.isEmpty { copy.autoSystemRoutingTable = XrayTunParameters.defaultSystemRoutes }
        copy.serverHosts = copy.serverHosts.filter { !$0.isEmpty }
        copy.serverIPs = copy.serverIPs.filter { XrayIPAddress.isIPLiteral($0) }
        return copy
    }
}

/// Root-owned coordination file at
/// /Library/Application Support/Tailbar/xray/state.json (0600 root:wheel).
struct XrayNetworkState: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version: Int
    var enabled: Bool
    var state: XrayState
    var configId: String?
    var pid: Int?
    var updatedAt: Int
    var helperPid: Int
    /// True for every enabled session: direct physical egress stays blocked
    /// for the whole session; traffic is allowed only through TUNs, LAN,
    /// loopback, DHCP and the Xray server endpoint.
    var failClosed: Bool
    var tun: XrayTunParameters

    init(
        version: Int = XrayNetworkState.currentVersion,
        enabled: Bool,
        state: XrayState,
        configId: String? = nil,
        pid: Int? = nil,
        updatedAt: Int = Int(Date().timeIntervalSince1970),
        helperPid: Int = Int(getpid()),
        failClosed: Bool? = nil,
        tun: XrayTunParameters = XrayTunParameters()
    ) {
        self.version = version
        self.enabled = enabled
        self.state = state
        self.configId = configId
        self.pid = pid
        self.updatedAt = updatedAt
        self.helperPid = helperPid
        self.failClosed = failClosed ?? enabled
        self.tun = tun
    }

    var isEnabled: Bool { enabled && state != .disabled }
}

/// Written by tailscale-watchdog.sh after the Xray routes are in place.
/// Its mtime/updatedAt is a heartbeat: a stale marker (sleep/wake, helper
/// restart, killed watchdog) tells the guard routes need reconfiguration.
struct XrayRoutesMarker: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version: Int
    var xrayInterface: String
    var tailscaleInterface: String?
    var exitNodeId: String?
    var updatedAt: Int

    init(
        version: Int = XrayRoutesMarker.currentVersion,
        xrayInterface: String,
        tailscaleInterface: String? = nil,
        exitNodeId: String? = nil,
        updatedAt: Int = Int(Date().timeIntervalSince1970)
    ) {
        self.version = version
        self.xrayInterface = xrayInterface
        self.tailscaleInterface = tailscaleInterface
        self.exitNodeId = exitNodeId
        self.updatedAt = updatedAt
    }
}

enum XrayNetworkPhase: Equatable, Sendable {
    case disabled
    case failClosed(reason: String, tunInterface: String?)
    case tunnelUp(tunInterface: String, routesReady: Bool)
}

struct XrayNetworkDecision: Equatable, Sendable {
    let phase: XrayNetworkPhase
    /// pf anchor is active for the whole enabled session, not only while the
    /// TUN is missing, so direct physical egress can never leak around Xray.
    let firewallRequired: Bool
    let failClosedBlockingDirect: Bool
    let routesReady: Bool
}

enum XrayNetworkPolicy {
    static let defaultMarkerMaxAge = 20

    static func evaluate(
        state: XrayNetworkState?,
        tunInterface: String?,
        marker: XrayRoutesMarker? = nil,
        now: Int = Int(Date().timeIntervalSince1970),
        markerMaxAge: Int = defaultMarkerMaxAge
    ) -> XrayNetworkDecision {
        guard let state, state.enabled else {
            return XrayNetworkDecision(
                phase: .disabled,
                firewallRequired: false,
                failClosedBlockingDirect: false,
                routesReady: false
            )
        }

        switch state.state {
        case .disabled:
            return XrayNetworkDecision(
                phase: .disabled,
                firewallRequired: false,
                failClosedBlockingDirect: false,
                routesReady: false
            )
        case .starting:
            return XrayNetworkDecision(
                phase: .failClosed(reason: "starting", tunInterface: tunInterface),
                firewallRequired: true,
                failClosedBlockingDirect: true,
                routesReady: false
            )
        case .failed:
            return XrayNetworkDecision(
                phase: .failClosed(reason: "failed_or_restarting", tunInterface: tunInterface),
                firewallRequired: true,
                failClosedBlockingDirect: true,
                routesReady: false
            )
        case .running:
            guard let tunInterface, !tunInterface.isEmpty else {
                return XrayNetworkDecision(
                    phase: .failClosed(reason: "tun_missing", tunInterface: nil),
                    firewallRequired: true,
                    failClosedBlockingDirect: true,
                    routesReady: false
                )
            }
            let markerValid = marker.map { marker in
                marker.xrayInterface == tunInterface &&
                    now - marker.updatedAt >= -5 &&
                    now - marker.updatedAt <= markerMaxAge
            } ?? false
            return XrayNetworkDecision(
                phase: .tunnelUp(tunInterface: tunInterface, routesReady: markerValid),
                firewallRequired: true,
                failClosedBlockingDirect: true,
                routesReady: markerValid
            )
        }
    }
}

// MARK: - Config parsing / resolution

enum XrayNetworkConfigParser {
    static func tunParameters(from config: JSONValue) -> XrayTunParameters {
        var name: String?
        var gateways: [String] = []
        var systemRoutes: [String] = []
        var outboundsInterface: String?
        var tailnetCIDRs: [String] = []
        var tunPresent = false

        if let root = config.objectValue {
            if let inbounds = root["inbounds"]?.arrayValue {
                for inbound in inbounds {
                    guard let object = inbound.objectValue,
                          object["protocol"]?.stringValue == "tun" else { continue }
                    tunPresent = true
                    if let settings = object["settings"]?.objectValue {
                        if let n = settings["name"]?.stringValue, !n.isEmpty { name = n }
                        if let gws = settings["gateway"]?.arrayValue {
                            gateways = gws.compactMap { $0.stringValue }.filter { !$0.isEmpty }
                        } else if let gw = settings["gateway"]?.stringValue, !gw.isEmpty {
                            gateways = [gw]
                        }
                        if let routes = settings["autoSystemRoutingTable"]?.arrayValue {
                            systemRoutes = routes.compactMap { $0.stringValue }.filter { !$0.isEmpty }
                        }
                        if let iface = settings["autoOutboundsInterface"]?.stringValue, !isBlank(iface) {
                            outboundsInterface = iface
                        }
                    }
                    break
                }
            }

            if let rules = root["routing"]?.objectValue?["rules"]?.arrayValue {
                for rule in rules {
                    guard let object = rule.objectValue,
                          object["ruleTag"]?.stringValue == "tailnet-direct" else { continue }
                    if let ips = object["ip"]?.arrayValue {
                        let parsed = ips.compactMap { $0.stringValue }.filter { !$0.isEmpty }
                        if !parsed.isEmpty { tailnetCIDRs = parsed }
                    }
                    break
                }
            }

            if let outbounds = root["outbounds"]?.arrayValue {
                var hosts: [String] = []
                var seen = Set<String>()
                for outbound in outbounds {
                    if let settings = outbound.objectValue?["settings"] {
                        collectServerAddresses(from: settings, into: &hosts, seen: &seen)
                    }
                }
                let resolved = resolveServerAddresses(hosts)
                return XrayTunParameters(
                    name: name,
                    gateways: gateways.isEmpty ? XrayTunParameters.defaultGateways : gateways,
                    autoSystemRoutingTable: systemRoutes.isEmpty ? XrayTunParameters.defaultSystemRoutes : systemRoutes,
                    autoOutboundsInterface: outboundsInterface ?? "auto",
                    tailnetCIDRs: tailnetCIDRs.isEmpty ? XrayTunParameters.defaultTailnetCIDRs : tailnetCIDRs,
                    tunInboundPresent: tunPresent,
                    serverHosts: hosts,
                    serverIPs: resolved
                )
            }
        }

        return XrayTunParameters(
            name: name,
            gateways: gateways.isEmpty ? XrayTunParameters.defaultGateways : gateways,
            autoSystemRoutingTable: systemRoutes.isEmpty ? XrayTunParameters.defaultSystemRoutes : systemRoutes,
            autoOutboundsInterface: outboundsInterface ?? "auto",
            tailnetCIDRs: tailnetCIDRs.isEmpty ? XrayTunParameters.defaultTailnetCIDRs : tailnetCIDRs,
            tunInboundPresent: tunPresent,
            serverHosts: [],
            serverIPs: []
        )
    }

    private static func isBlank(_ value: String) -> Bool {
        value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func collectServerAddresses(
        from value: JSONValue,
        into hosts: inout [String],
        seen: inout Set<String>
    ) {
        switch value {
        case .object(let object):
            if let address = object["address"]?.stringValue {
                let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, seen.insert(trimmed).inserted {
                    hosts.append(trimmed)
                }
            }
            if let server = object["server"]?.stringValue {
                let trimmed = server.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, seen.insert(trimmed).inserted {
                    hosts.append(trimmed)
                }
            }
            for key in object.keys.sorted() {
                if let child = object[key] { collectServerAddresses(from: child, into: &hosts, seen: &seen) }
            }
        case .array(let array):
            for item in array { collectServerAddresses(from: item, into: &hosts, seen: &seen) }
        default:
            break
        }
    }

    static func resolveServerAddresses(_ hosts: [String]) -> [String] {
        var result = Set<String>()
        for host in hosts {
            if XrayIPAddress.isIPLiteral(host) {
                result.insert(host.lowercased())
                continue
            }
            var hints = addrinfo()
            hints.ai_family = AF_UNSPEC
            hints.ai_socktype = SOCK_STREAM
            var pointer: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(host, nil, &hints, &pointer) == 0, let first = pointer else { continue }
            defer { freeaddrinfo(first) }
            var cursor: UnsafeMutablePointer<addrinfo>? = first
            while let info = cursor {
                var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(info.pointee.ai_addr, info.pointee.ai_addrlen, &buffer, socklen_t(buffer.count),
                               nil, 0, NI_NUMERICHOST) == 0 {
                    let address = String(cString: buffer)
                    if XrayIPAddress.isIPLiteral(address) { result.insert(address.lowercased()) }
                }
                cursor = info.pointee.ai_next
            }
        }
        return result.sorted()
    }
}

// MARK: - IP helpers

enum XrayIPAddress {
    static func isIPv4(_ value: String) -> Bool {
        var addr = in_addr()
        return value.withCString { inet_pton(AF_INET, $0, &addr) == 1 }
    }

    static func isIPv6(_ value: String) -> Bool {
        var addr = in6_addr()
        return value.withCString { inet_pton(AF_INET6, $0, &addr) == 1 }
    }

    static func isIPLiteral(_ value: String) -> Bool {
        isIPv4(value) || isIPv6(value)
    }

    static func stripCIDR(_ value: String) -> String {
        value.split(separator: "/", maxSplits: 1).first.map(String.init) ?? value
    }

    static func stripZone(_ value: String) -> String {
        value.split(separator: "%", maxSplits: 1).first.map(String.init) ?? value
    }

    static func normalizedIPv6(_ value: String) -> String? {
        var addr = in6_addr()
        let plain = stripZone(stripCIDR(value))
        guard plain.withCString({ inet_pton(AF_INET6, $0, &addr) }) == 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &addr, &buffer, socklen_t(buffer.count)) != nil else { return nil }
        return String(cString: buffer).lowercased()
    }

    static func nextIPv4(_ value: String) -> String? {
        var addr = in_addr()
        guard value.withCString({ inet_pton(AF_INET, $0, &addr) }) == 1 else { return nil }
        var bytes = withUnsafeBytes(of: &addr) { Array($0) }
        guard bytes.count == 4 else { return nil }
        for index in stride(from: 3, through: 0, by: -1) {
            bytes[index] = bytes[index] &+ 1
            if bytes[index] != 0 { break }
        }
        var result = in_addr()
        withUnsafeMutableBytes(of: &result) { raw in
            for index in 0..<4 { raw[index] = bytes[index] }
        }
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &result, &buffer, socklen_t(buffer.count)) != nil else { return nil }
        return String(cString: buffer)
    }

    static func nextIPv6(_ value: String) -> String? {
        var addr = in6_addr()
        let plain = stripZone(stripCIDR(value))
        guard plain.withCString({ inet_pton(AF_INET6, $0, &addr) }) == 1 else { return nil }
        var bytes = withUnsafeBytes(of: &addr) { Array($0) }
        guard bytes.count == 16 else { return nil }
        for index in stride(from: 15, through: 0, by: -1) {
            bytes[index] = bytes[index] &+ 1
            if bytes[index] != 0 { break }
        }
        var result = in6_addr()
        withUnsafeMutableBytes(of: &result) { raw in
            for index in 0..<16 { raw[index] = bytes[index] }
        }
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        guard inet_ntop(AF_INET6, &result, &buffer, socklen_t(buffer.count)) != nil else { return nil }
        return String(cString: buffer).lowercased()
    }

    static func isPrivateOrLocalIPv4(_ value: String) -> Bool {
        guard isIPv4(value) else { return false }
        let parts = value.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        let a = parts[0], b = parts[1]
        if a == 10 { return true }
        if a == 172, (16...31).contains(b) { return true }
        if a == 192, b == 168 { return true }
        if a == 169, b == 254 { return true }
        if a == 127 { return true }
        if (224...239).contains(a) { return true } // multicast
        if a == 255, b == 255, parts[2] == 255, parts[3] == 255 { return true }
        return false
    }
}

// MARK: - Xray TUN detection

enum XrayTunDetector {
    static func matchTokens(for parameters: XrayTunParameters) -> Set<String> {
        var tokens = Set<String>()
        for gateway in parameters.ipv4Gateways + parameters.ipv6Gateways {
            let address = XrayIPAddress.stripCIDR(gateway)
            if XrayIPAddress.isIPv4(address) {
                tokens.insert(address.lowercased())
                if let next = XrayIPAddress.nextIPv4(address) { tokens.insert(next.lowercased()) }
            } else if let normalized = XrayIPAddress.normalizedIPv6(address) {
                tokens.insert(normalized)
                if let next = XrayIPAddress.nextIPv6(address) { tokens.insert(next) }
            }
        }
        if tokens.isEmpty {
            for gateway in XrayTunParameters.defaultGateways {
                let address = XrayIPAddress.stripCIDR(gateway)
                if XrayIPAddress.isIPv4(address) {
                    tokens.insert(address)
                    if let next = XrayIPAddress.nextIPv4(address) { tokens.insert(next) }
                } else if let normalized = XrayIPAddress.normalizedIPv6(address) {
                    tokens.insert(normalized)
                    if let next = XrayIPAddress.nextIPv6(address) { tokens.insert(next) }
                }
            }
        }
        return tokens
    }

    static func utunInterfaceNames(ifconfig: String) -> [String] {
        var names = Set<String>()
        for rawLine in ifconfig.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let line = String(rawLine)
            guard let first = line.first, first != " ", first != "\t", line.contains(":") else { continue }
            let name = String(line.prefix { $0 != ":" })
            if name.hasPrefix("utun"), name.dropFirst(4).allSatisfy({ $0.isNumber }) {
                names.insert(name)
            }
        }
        return names.sorted { lhs, rhs in
            let l = Int(lhs.dropFirst(4)) ?? 0
            let r = Int(rhs.dropFirst(4)) ?? 0
            return l == r ? lhs < rhs : l < r
        }
    }

    static func parseInterfaceAddresses(ifconfig: String) -> [String: Set<String>] {
        var result: [String: Set<String>] = [:]
        var current: String?
        for rawLine in ifconfig.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let line = String(rawLine)
            if let first = line.first, first != " ", first != "\t" {
                let name = line.prefix { $0 != ":" }
                current = String(name)
                if !line.contains(":") { current = nil }
                continue
            }
            guard let iface = current else { continue }
            let fields = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard fields.first == "inet" || fields.first == "inet6" else { continue }
            for token in fields.dropFirst() {
                if token == "-->" || token == "netmask" || token == "prefixlen" { continue }
                if token.hasPrefix("0x") { continue }
                let cleaned = XrayIPAddress.stripZone(token)
                if XrayIPAddress.isIPv4(cleaned) {
                    result[iface, default: []].insert(cleaned.lowercased())
                } else if let normalized = XrayIPAddress.normalizedIPv6(cleaned) {
                    result[iface, default: []].insert(normalized)
                }
            }
        }
        return result
    }

    static func detect(ifconfig: String, parameters: XrayTunParameters) -> String? {
        let tokens = matchTokens(for: parameters)
        let parsed = parseInterfaceAddresses(ifconfig: ifconfig)
        let names = parsed.keys.filter { $0.hasPrefix("utun") }.sorted()
        if let preferred = parameters.name, tokens.contains(where: { address in
            parsed[preferred]?.contains(address) ?? false
        }) {
            return preferred
        }
        for name in names {
            guard let addresses = parsed[name] else { continue }
            if !addresses.isDisjoint(with: tokens) { return name }
            // If the configured interface name is present and has an address,
            // prefer it only when it matches a configured gateway; otherwise
            // fall back to address matching so custom gateways still work.
        }
        return nil
    }

    static func isLegacyUnixTun(ifconfig: String, name: String) -> Bool {
        let parsed = parseInterfaceAddresses(ifconfig: ifconfig)
        guard let addresses = parsed[name], addresses.contains(where: { address in
            if XrayIPAddress.isIPv4(address) {
                return address.hasPrefix("198.18.") || address.hasPrefix("198.19.") || address.hasPrefix("169.254.10.")
            }
            return false
        }) else { return false }
        return true
    }
}

// MARK: - Fail-closed pf anchor

enum XrayFirewallRules {
    static let anchorName = "com.apple/tailbar-xray-failclosed"

    /// Rules for the nested pf anchor evaluated by macOS's default
    /// `/etc/pf.conf` (`anchor "com.apple/*"`). Loopback, DHCP and LAN stay
    /// usable so the UI can always talk to the helper and turn Xray off;
    /// all public direct egress is dropped except traffic entering a utun
    /// (Xray TUN / Tailscale utun) and the Xray server endpoints themselves.
    static func rules(serverIPs: [String], dnsServers: [String] = [], utunInterfaces: [String] = []) -> String {
        var lines: [String] = []
        lines.append("# Managed by TailbarHelper XrayNetworkGuard; do not edit.")
        lines.append("# Active while Xray TUN mode is enabled (fail-closed outer tunnel).")
        // Loopback must work in both directions: the helper's shell workers,
        // Tailbar's local proxy probe (nc to 127.0.0.1) and local IPC/HTTP
        // tools must never be blocked by fail-closed rules.
        lines.append("pass in quick on lo0 all")
        lines.append("pass out quick on lo0 all")
        lines.append("pass out quick inet from any to 127.0.0.0/8")
        lines.append("pass in quick inet from 127.0.0.0/8 to any")
        lines.append("pass out quick inet6 from any to ::1")
        lines.append("pass in quick inet6 from ::1 to any")
        lines.append("pass in quick on utun* all")
        lines.append("pass out quick on utun* all")
        let validUtuns = utunInterfaces.filter { name in
            guard name.hasPrefix("utun"), name.count > 4 else { return false }
            return name.dropFirst(4).allSatisfy { $0.isNumber }
        }
        if !validUtuns.isEmpty {
            let sortedUtuns = validUtuns.sorted { lhs, rhs in
                let l = Int(lhs.dropFirst(4)) ?? 0
                let r = Int(rhs.dropFirst(4)) ?? 0
                return l == r ? lhs < rhs : l < r
            }
            lines.append("pass in quick on { \(sortedUtuns.joined(separator: ", ")) } all")
            lines.append("pass out quick on { \(sortedUtuns.joined(separator: ", ")) } all")
        }
        lines.append("pass out quick inet proto udp from any port 68 to any port 67 keep state")
        lines.append("pass out quick inet6 proto udp from any port 546 to any port 547 keep state")
        lines.append("pass out quick inet from any to { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, 224.0.0.0/4, 255.255.255.255/32 } keep state")
        lines.append("pass out quick inet6 from any to { fc00::/7, fe80::/10, ff00::/8 } keep state")

        let validServers = uniqueValidIPs(serverIPs)
        let validDNS = uniqueValidIPs(dnsServers).filter { !validServers.contains($0) }
        for ip in validDNS.sorted() {
            let af = XrayIPAddress.isIPv4(ip) ? "inet" : "inet6"
            lines.append("pass out quick \(af) proto udp from any to \(ip) port 53 keep state # system DNS for resolver/Xray upstream")
            lines.append("pass out quick \(af) proto tcp from any to \(ip) port 53 keep state # system DNS for resolver/Xray upstream")
        }
        for ip in validServers.sorted() {
            let af = XrayIPAddress.isIPv4(ip) ? "inet" : "inet6"
            lines.append("pass out quick \(af) from any to \(ip) keep state # Xray upstream endpoint")
        }
        lines.append("block drop out quick all")
        return lines.joined(separator: "\n") + "\n"
    }

    private static func uniqueValidIPs(_ values: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in values {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard XrayIPAddress.isIPv4(value) || XrayIPAddress.isIPv6(value) else { continue }
            if seen.insert(value).inserted { result.append(value) }
        }
        return result
    }
}

// MARK: - Pure routing/cleanup plans (mirrors tailscale-watchdog.sh)

struct XrayRoutePlan: Equatable, Sendable {
    let phase: XrayNetworkPhase
    let failClosedFirewall: Bool
    let cleanupLegacyRoutes: Bool
    let cleanupXrayRoutes: Bool
    let configureXrayRoutes: Bool
    let defaultViaXray: Bool
    let useExitNode: Bool
    let redirectProtectedIPv4ToTailscale: Bool
    let pinTailnetRoutes: Bool
    let tailnetIPv4CIDRs: [String]
    let tailnetIPv6CIDRs: [String]
    let scopedDefaultViaXray: Bool
    let syncTailscaleHostRoutesViaXray: Bool
    let exitDNSSystemOverride: Bool
    let writesRoutesMarker: Bool
    let tailscaledRestartOnModeChange: Bool
}

enum XrayRoutePlanner {
    static func plan(
        state: XrayNetworkState?,
        tunInterface: String?,
        tailscaleInterface: String?,
        tailscaleRunning: Bool,
        exitNodeId: String?,
        marker: XrayRoutesMarker? = nil,
        now: Int = Int(Date().timeIntervalSince1970)
    ) -> XrayRoutePlan {
        let decision = XrayNetworkPolicy.evaluate(
            state: state,
            tunInterface: tunInterface,
            marker: marker,
            now: now
        )
        guard let state, state.enabled, state.state != .disabled else {
            return XrayRoutePlan(
                phase: .disabled,
                failClosedFirewall: false,
                cleanupLegacyRoutes: false,
                cleanupXrayRoutes: true,
                configureXrayRoutes: false,
                defaultViaXray: false,
                useExitNode: false,
                redirectProtectedIPv4ToTailscale: false,
                pinTailnetRoutes: false,
                tailnetIPv4CIDRs: [],
                tailnetIPv6CIDRs: [],
                scopedDefaultViaXray: false,
                syncTailscaleHostRoutesViaXray: false,
                exitDNSSystemOverride: false,
                writesRoutesMarker: false,
                tailscaledRestartOnModeChange: false
            )
        }

        let hasTailscaleTunnel = tailscaleRunning && tailscaleInterface != nil && !(tailscaleInterface ?? "").isEmpty
        let useExitNode = hasTailscaleTunnel && exitNodeId != nil && !(exitNodeId ?? "").isEmpty

        switch decision.phase {
        case .disabled:
            return XrayRoutePlan(
                phase: .disabled,
                failClosedFirewall: false,
                cleanupLegacyRoutes: false,
                cleanupXrayRoutes: true,
                configureXrayRoutes: false,
                defaultViaXray: false,
                useExitNode: false,
                redirectProtectedIPv4ToTailscale: false,
                pinTailnetRoutes: false,
                tailnetIPv4CIDRs: [],
                tailnetIPv6CIDRs: [],
                scopedDefaultViaXray: false,
                syncTailscaleHostRoutesViaXray: false,
                exitDNSSystemOverride: false,
                writesRoutesMarker: false,
                tailscaledRestartOnModeChange: false
            )
        case .failClosed:
            return XrayRoutePlan(
                phase: decision.phase,
                failClosedFirewall: true,
                cleanupLegacyRoutes: true,
                cleanupXrayRoutes: true,
                configureXrayRoutes: false,
                defaultViaXray: false,
                useExitNode: false,
                redirectProtectedIPv4ToTailscale: false,
                pinTailnetRoutes: false,
                tailnetIPv4CIDRs: [],
                tailnetIPv6CIDRs: [],
                scopedDefaultViaXray: false,
                syncTailscaleHostRoutesViaXray: false,
                exitDNSSystemOverride: false,
                writesRoutesMarker: false,
                tailscaledRestartOnModeChange: false
            )
        case .tunnelUp:
            let tailnetCIDRs = state.tun.normalized().tailnetCIDRs
            let v4 = tailnetCIDRs.filter { !$0.contains(":") }
            let v6 = tailnetCIDRs.filter { $0.contains(":") }
            return XrayRoutePlan(
                phase: decision.phase,
                failClosedFirewall: true,
                cleanupLegacyRoutes: true,
                cleanupXrayRoutes: false,
                configureXrayRoutes: true,
                defaultViaXray: true,
                useExitNode: useExitNode,
                redirectProtectedIPv4ToTailscale: useExitNode,
                pinTailnetRoutes: hasTailscaleTunnel,
                tailnetIPv4CIDRs: hasTailscaleTunnel ? v4 : [],
                tailnetIPv6CIDRs: hasTailscaleTunnel ? v6 : [],
                scopedDefaultViaXray: hasTailscaleTunnel,
                syncTailscaleHostRoutesViaXray: hasTailscaleTunnel,
                exitDNSSystemOverride: false,
                writesRoutesMarker: true,
                tailscaledRestartOnModeChange: true
            )
        }
    }
}

enum XrayCleanupReason: String, Equatable, Sendable {
    case stop
    case shutdown
    case configChange
    case sleepWake
    case failClosed
    case staleStartup
}

struct XrayCleanupPlan: Equatable, Sendable {
    let removeFailClosedFirewall: Bool
    let flushFailClosedAnchorOnly: Bool
    let removeRoutesMarker: Bool
    let removeTunnelDefault: Bool
    let removeScopedXrayDefault: Bool
    let removeXrayHostRoutes: Bool
    let removeRedirectedPrefixes: Bool
    let restorePhysicalDefault: Bool
    let restoreConflictingClientRoutes: Bool
    let cleanupLegacyRoutes: Bool
}

enum XrayCleanupPlanner {
    static func plan(for reason: XrayCleanupReason) -> XrayCleanupPlan {
        switch reason {
        case .stop, .shutdown:
            return XrayCleanupPlan(
                removeFailClosedFirewall: true,
                flushFailClosedAnchorOnly: false,
                removeRoutesMarker: true,
                removeTunnelDefault: true,
                removeScopedXrayDefault: true,
                removeXrayHostRoutes: true,
                removeRedirectedPrefixes: true,
                restorePhysicalDefault: true,
                restoreConflictingClientRoutes: true,
                cleanupLegacyRoutes: true
            )
        case .configChange:
            // Keep the firewall engaged during a profile switch.
            return XrayCleanupPlan(
                removeFailClosedFirewall: false,
                flushFailClosedAnchorOnly: false,
                removeRoutesMarker: true,
                removeTunnelDefault: true,
                removeScopedXrayDefault: true,
                removeXrayHostRoutes: true,
                removeRedirectedPrefixes: true,
                restorePhysicalDefault: true,
                restoreConflictingClientRoutes: false,
                cleanupLegacyRoutes: true
            )
        case .sleepWake:
            // Routes are rebuilt after wake; the fail-closed anchor stays on
            // so no direct traffic leaks while the chain is being reconfigured.
            return XrayCleanupPlan(
                removeFailClosedFirewall: false,
                flushFailClosedAnchorOnly: false,
                removeRoutesMarker: true,
                removeTunnelDefault: true,
                removeScopedXrayDefault: true,
                removeXrayHostRoutes: true,
                removeRedirectedPrefixes: true,
                restorePhysicalDefault: true,
                restoreConflictingClientRoutes: false,
                cleanupLegacyRoutes: true
            )
        case .failClosed:
            return XrayCleanupPlan(
                removeFailClosedFirewall: false,
                flushFailClosedAnchorOnly: false,
                removeRoutesMarker: true,
                removeTunnelDefault: true,
                removeScopedXrayDefault: true,
                removeXrayHostRoutes: true,
                removeRedirectedPrefixes: true,
                restorePhysicalDefault: true,
                restoreConflictingClientRoutes: false,
                cleanupLegacyRoutes: true
            )
        case .staleStartup:
            return XrayCleanupPlan(
                removeFailClosedFirewall: true,
                flushFailClosedAnchorOnly: false,
                removeRoutesMarker: true,
                removeTunnelDefault: true,
                removeScopedXrayDefault: true,
                removeXrayHostRoutes: true,
                removeRedirectedPrefixes: true,
                restorePhysicalDefault: true,
                restoreConflictingClientRoutes: true,
                cleanupLegacyRoutes: true
            )
        }
    }
}
