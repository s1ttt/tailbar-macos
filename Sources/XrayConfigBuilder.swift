import Foundation

// MARK: - Errors

enum XrayConfigError: Error, Equatable, LocalizedError, CustomStringConvertible {
    case invalidProfile(String)
    case unsupportedTransport(String)
    case unsupportedProtocol(String)
    case invalidInbound(String)
    case invalidImportedConfig(String)
    case invalidOptions(String)
    case encodingFailed(String)

    var errorDescription: String? { description }

    var description: String {
        switch self {
        case .invalidProfile(let reason): return "Invalid Xray profile: \(reason)"
        case .unsupportedTransport(let reason): return "Unsupported transport: \(reason)"
        case .unsupportedProtocol(let reason): return "Unsupported protocol: \(reason)"
        case .invalidInbound(let reason): return "Invalid inbound configuration: \(reason)"
        case .invalidImportedConfig(let reason): return "Invalid imported Xray config: \(reason)"
        case .invalidOptions(let reason): return "Invalid build options: \(reason)"
        case .encodingFailed(let reason): return "JSON encoding failed: \(reason)"
        }
    }
}

// MARK: - Config builder

enum XrayConfigBuilder {

    // MARK: Public API

    static func build(profile: XrayProfile, options: XrayBuildOptions = .default) throws -> Data {
        let object = try buildObject(profile: profile, options: options)
        return try serialize(object, pretty: true)
    }

    static func buildString(profile: XrayProfile, options: XrayBuildOptions = .default) throws -> String {
        let data = try build(profile: profile, options: options)
        guard let string = String(data: data, encoding: .utf8) else {
            throw XrayConfigError.encodingFailed("UTF-8 conversion failed")
        }
        return string
    }

    /// Returns a compact single-line JSON representation of a generated config.
    static func compactJSON(profile: XrayProfile, options: XrayBuildOptions = .default) throws -> String {
        let data = try build(profile: profile, options: options)
        return try compactJSON(from: data)
    }

    /// Converts pretty or arbitrary JSON data into a compact single-line JSON string.
    static func compactJSON(from data: Data) throws -> String {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw XrayConfigError.encodingFailed("input is not valid JSON")
        }
        let compactData: Data
        do {
            compactData = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        } catch {
            throw XrayConfigError.encodingFailed("compact serialization failed")
        }
        guard let string = String(data: compactData, encoding: .utf8) else {
            throw XrayConfigError.encodingFailed("UTF-8 conversion failed")
        }
        return string
    }

    static func buildObject(profile: XrayProfile, options: XrayBuildOptions = .default) throws -> [String: Any] {
        try validateProfile(profile)
        try validateOptions(options)

        let outbounds = try buildOutbounds(profile: profile)
        let dnsResult = buildDNS(options.dns)
        let routing = buildRouting(options: options, dns: dnsResult)

        var root: [String: Any] = [
            "log": ["loglevel": options.logLevel],
            "dns": dnsResult.object,
            "inbounds": try buildInbounds(options: options),
            "outbounds": outbounds,
            "routing": routing
        ]
        if options.dns.enableFakeDNS {
            root["fakeDns"] = [
                "ipPool": options.dns.fakeDNSPool,
                "poolSize": options.dns.fakeDNSPoolSize
            ]
        }
        return root
    }

    /// Validates and returns an imported Xray JSON config unchanged (pass-through).
    static func build(importedConfig: XrayImportedConfig) throws -> Data {
        let trimmed = importedConfig.rawJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            throw XrayConfigError.invalidImportedConfig("empty JSON")
        }
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw XrayConfigError.invalidImportedConfig("malformed JSON")
        }
        if importedConfig.isFullConfig {
            guard let dict = object as? [String: Any] else {
                throw XrayConfigError.invalidImportedConfig("full config must be a JSON object")
            }
            if let outbounds = dict["outbounds"], !(outbounds is [Any]) {
                throw XrayConfigError.invalidImportedConfig("outbounds must be an array")
            }
            if let inbounds = dict["inbounds"], !(inbounds is [Any]) {
                throw XrayConfigError.invalidImportedConfig("inbounds must be an array")
            }
            guard dict["outbounds"] is [Any] || dict["inbounds"] is [Any] else {
                throw XrayConfigError.invalidImportedConfig("missing outbounds or inbounds")
            }
        } else {
            guard object is [String: Any] || object is [Any] else {
                throw XrayConfigError.invalidImportedConfig("expected JSON object or array")
            }
        }
        return data
    }

    static func buildString(importedConfig: XrayImportedConfig) throws -> String {
        let data = try build(importedConfig: importedConfig)
        guard let string = String(data: data, encoding: .utf8) else {
            throw XrayConfigError.encodingFailed("UTF-8 conversion failed")
        }
        return string
    }

    // MARK: Validation

    private static func validateOptions(_ options: XrayBuildOptions) throws {
        guard !options.logLevel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw XrayConfigError.invalidOptions("log level must not be empty")
        }
        switch options.inboundMode {
        case .tun:
            guard options.tun.mtu > 0 else {
                throw XrayConfigError.invalidInbound("TUN MTU must be positive")
            }
            guard !options.tun.gateways.isEmpty,
                  options.tun.gateways.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                throw XrayConfigError.invalidInbound("TUN gateways must not be empty")
            }
            if let name = nonEmpty(options.tun.name), name.range(of: "^utun[0-9]+$", options: .regularExpression) == nil {
                throw XrayConfigError.invalidInbound("macOS TUN interface name must be utunN")
            }
        case .proxy:
            let socksEnabled = options.proxy.enableSOCKS
            let httpEnabled = options.proxy.enableHTTP
            guard socksEnabled || httpEnabled else {
                throw XrayConfigError.invalidInbound("at least one proxy inbound must be enabled")
            }
            guard !options.proxy.listenAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw XrayConfigError.invalidInbound("proxy listen address must not be empty")
            }
            if socksEnabled, !(1...65535).contains(options.proxy.socksPort) {
                throw XrayConfigError.invalidInbound("invalid SOCKS port")
            }
            if httpEnabled, !(1...65535).contains(options.proxy.httpPort) {
                throw XrayConfigError.invalidInbound("invalid HTTP port")
            }
            if socksEnabled && httpEnabled && options.proxy.socksPort == options.proxy.httpPort {
                throw XrayConfigError.invalidInbound("SOCKS and HTTP ports must differ")
            }
        }
    }

    private static func validateProfile(_ profile: XrayProfile) throws {
        guard !profile.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw XrayConfigError.invalidProfile("host must not be empty")
        }
        guard (1...65535).contains(profile.port) else {
            throw XrayConfigError.invalidProfile("port is out of range")
        }

        switch profile.protocol {
        case .vless:
            guard let userId = nonEmpty(profile.userId) else {
                throw XrayConfigError.invalidProfile("VLESS id is required")
            }
            _ = userId
            if let flow = nonEmpty(profile.flow) {
                let allowed = ["xtls-rprx-vision", "xtls-rprx-vision-udp443"]
                guard allowed.contains(flow) else {
                    throw XrayConfigError.invalidProfile("unsupported VLESS flow")
                }
            }
        case .vmess:
            guard nonEmpty(profile.userId) != nil else {
                throw XrayConfigError.invalidProfile("VMess id is required")
            }
        case .trojan:
            guard nonEmpty(profile.password) != nil else {
                throw XrayConfigError.invalidProfile("Trojan password is required")
            }
        case .shadowsocks:
            guard nonEmpty(profile.method) != nil else {
                throw XrayConfigError.invalidProfile("Shadowsocks method is required")
            }
            guard nonEmpty(profile.password) != nil else {
                throw XrayConfigError.invalidProfile("Shadowsocks password is required")
            }
        case .hysteria2:
            guard nonEmpty(profile.password) != nil else {
                throw XrayConfigError.invalidProfile("Hysteria2 auth password is required")
            }
        case .socks, .http:
            break
        }

        if profile.security == .reality {
            guard profile.protocol != .hysteria2 else {
                throw XrayConfigError.invalidProfile("REALITY is not supported for Hysteria2")
            }
            guard [.tcp, .xhttp, .grpc].contains(profile.transport.type) else {
                throw XrayConfigError.unsupportedTransport("REALITY does not support \(profile.transport.type.rawValue)")
            }
            guard nonEmpty(profile.tls.publicKey) != nil else {
                throw XrayConfigError.invalidProfile("REALITY publicKey is required")
            }
            if let shortId = nonEmpty(profile.tls.shortId) {
                guard shortId.count <= 16,
                      shortId.count % 2 == 0,
                      shortId.range(of: "^[0-9a-fA-F]+$", options: .regularExpression) != nil else {
                    throw XrayConfigError.invalidProfile("REALITY shortId must be even-length hex up to 16 characters")
                }
            }
            if let spiderX = nonEmpty(profile.tls.spiderX), !spiderX.hasPrefix("/") {
                throw XrayConfigError.invalidProfile("REALITY spiderX must start with /")
            }
        }

        if profile.protocol != .hysteria2 && profile.transport.type == .tcp {
            if let headerType = nonEmpty(profile.transport.headerType)?.lowercased(), headerType != "http" {
                throw XrayConfigError.unsupportedTransport("tcp headerType \(headerType)")
            }
        }
        if profile.protocol != .hysteria2 && profile.transport.type == .xhttp {
            if let mode = nonEmpty(profile.transport.mode)?.lowercased(),
               !["auto", "packet-up", "stream-up", "stream-one"].contains(mode) {
                throw XrayConfigError.invalidProfile("unsupported XHTTP mode")
            }
        }
        if profile.protocol == .hysteria2, let hysteria = profile.hysteria2 {
            if let obfs = nonEmpty(hysteria.obfs)?.lowercased(), obfs != "salamander" {
                throw XrayConfigError.invalidProfile("unsupported Hysteria2 obfuscation")
            }
            if nonEmpty(hysteria.obfs) != nil && nonEmpty(hysteria.obfsPassword) == nil {
                throw XrayConfigError.invalidProfile("Hysteria2 obfs requires obfs-password")
            }
        }
    }

    // MARK: Inbounds

    private static func buildInbounds(options: XrayBuildOptions) throws -> [[String: Any]] {
        switch options.inboundMode {
        case .tun:
            var settings: [String: Any] = [
                "mtu": options.tun.mtu,
                "gateway": options.tun.gateways,
                "userLevel": 0,
                "autoSystemRoutingTable": options.tun.autoSystemRoutingTable
            ]
            if let name = nonEmpty(options.tun.name) {
                settings["name"] = name
            }
            if let interface = nonEmpty(options.tun.autoOutboundsInterface) {
                settings["autoOutboundsInterface"] = interface
            }
            var inbound: [String: Any] = [
                "tag": "tun-in",
                "protocol": "tun",
                "settings": settings
            ]
            if options.tun.sniffing {
                inbound["sniffing"] = sniffingObject(enableFakeDNS: options.dns.enableFakeDNS)
            }
            return [inbound]

        case .proxy:
            var inbounds: [[String: Any]] = []
            let listen = options.proxy.listenAddress.trimmingCharacters(in: .whitespacesAndNewlines)
            if options.proxy.enableSOCKS {
                var inbound: [String: Any] = [
                    "tag": "socks-in",
                    "listen": listen,
                    "port": options.proxy.socksPort,
                    "protocol": "socks",
                    "settings": ["auth": "noauth", "udp": true]
                ]
                if options.proxy.sniffing {
                    inbound["sniffing"] = sniffingObject(enableFakeDNS: options.dns.enableFakeDNS)
                }
                inbounds.append(inbound)
            }
            if options.proxy.enableHTTP {
                var inbound: [String: Any] = [
                    "tag": "http-in",
                    "listen": listen,
                    "port": options.proxy.httpPort,
                    "protocol": "http",
                    "settings": ["allowTransparent": false]
                ]
                if options.proxy.sniffing {
                    inbound["sniffing"] = sniffingObject(enableFakeDNS: options.dns.enableFakeDNS)
                }
                inbounds.append(inbound)
            }
            return inbounds
        }
    }

    private static func sniffingObject(enableFakeDNS: Bool) -> [String: Any] {
        let destOverride = enableFakeDNS ? ["fakedns+others"] : ["http", "tls", "quic"]
        return ["enabled": true, "destOverride": destOverride]
    }

    // MARK: Outbounds

    private static func buildOutbounds(profile: XrayProfile) throws -> [[String: Any]] {
        var proxy: [String: Any] = [
            "tag": "proxy",
            "protocol": outboundProtocolName(profile.protocol)
        ]
        proxy["settings"] = try outboundSettings(profile)
        if let stream = try buildStreamSettings(profile) {
            proxy["streamSettings"] = stream
        }

        let direct: [String: Any] = [
            "tag": "direct",
            "protocol": "freedom",
            "settings": ["domainStrategy": "UseIP"]
        ]
        let block: [String: Any] = [
            "tag": "block",
            "protocol": "blackhole",
            "settings": ["response": ["type": "http"]]
        ]
        let dnsOut: [String: Any] = [
            "tag": "dns-out",
            "protocol": "dns",
            "settings": [String: Any]()
        ]
        return [proxy, direct, block, dnsOut]
    }

    private static func outboundProtocolName(_ proto: XrayProtocol) -> String {
        switch proto {
        case .vless, .vmess, .trojan, .shadowsocks, .socks, .http:
            return proto.rawValue
        case .hysteria2:
            return "hysteria"
        }
    }

    private static func outboundSettings(_ profile: XrayProfile) throws -> [String: Any] {
        let address = profile.host
        let port = profile.port
        switch profile.protocol {
        case .vless:
            guard let id = nonEmpty(profile.userId) else {
                throw XrayConfigError.invalidProfile("VLESS id is required")
            }
            var user: [String: Any] = [
                "id": id,
                "encryption": nonEmpty(profile.encryption) ?? "none"
            ]
            if let flow = nonEmpty(profile.flow) {
                user["flow"] = flow
            }
            return [
                "vnext": [[
                    "address": address,
                    "port": port,
                    "users": [user]
                ]]
            ]

        case .vmess:
            guard let id = nonEmpty(profile.userId) else {
                throw XrayConfigError.invalidProfile("VMess id is required")
            }
            let cipher = nonEmpty(profile.encryption) ?? "auto"
            var user: [String: Any] = [
                "id": id,
                "security": cipher
            ]
            if profile.alterId > 0 {
                user["alterId"] = profile.alterId
            }
            return [
                "vnext": [[
                    "address": address,
                    "port": port,
                    "users": [user]
                ]]
            ]

        case .trojan:
            guard let password = nonEmpty(profile.password) else {
                throw XrayConfigError.invalidProfile("Trojan password is required")
            }
            return [
                "servers": [[
                    "address": address,
                    "port": port,
                    "password": password
                ]]
            ]

        case .shadowsocks:
            guard let method = nonEmpty(profile.method) else {
                throw XrayConfigError.invalidProfile("Shadowsocks method is required")
            }
            guard let password = nonEmpty(profile.password) else {
                throw XrayConfigError.invalidProfile("Shadowsocks password is required")
            }
            return [
                "servers": [[
                    "address": address,
                    "port": port,
                    "method": method,
                    "password": password
                ]]
            ]

        case .hysteria2:
            guard let password = nonEmpty(profile.password) else {
                throw XrayConfigError.invalidProfile("Hysteria2 auth password is required")
            }
            _ = password
            return [
                "version": 2,
                "address": address,
                "port": port
            ]

        case .socks, .http:
            var server: [String: Any] = ["address": address, "port": port]
            if let username = profile.username, !username.isEmpty {
                server["users"] = [[
                    "user": username,
                    "pass": profile.password ?? ""
                ]]
            } else if let password = profile.password, !password.isEmpty {
                server["users"] = [[
                    "user": "",
                    "pass": password
                ]]
            }
            return ["servers": [server]]
        }
    }

    private static func buildStreamSettings(_ profile: XrayProfile) throws -> [String: Any]? {
        if profile.protocol == .hysteria2 {
            return try buildHysteriaStreamSettings(profile)
        }

        let hasCustomTransport = profile.transport.type != .tcp || profile.transport.headerType != nil
        let hasSecurity = profile.security != .none
        guard hasCustomTransport || hasSecurity else { return nil }

        var stream: [String: Any] = [
            "network": networkValue(profile.transport.type),
            "security": profile.security.rawValue
        ]

        switch profile.transport.type {
        case .tcp:
            if let headerType = nonEmpty(profile.transport.headerType)?.lowercased() {
                guard headerType == "http" else {
                    throw XrayConfigError.unsupportedTransport("tcp headerType \(headerType)")
                }
                let path = nonEmpty(profile.transport.path) ?? "/"
                var request: [String: Any] = ["path": [path]]
                if let host = nonEmpty(profile.transport.host) {
                    request["headers"] = ["Host": [host]]
                }
                stream["tcpSettings"] = [
                    "header": [
                        "type": "http",
                        "request": request
                    ]
                ]
            }
        case .ws:
            var ws: [String: Any] = ["path": nonEmpty(profile.transport.path) ?? "/"]
            if let host = nonEmpty(profile.transport.host) {
                ws["host"] = host
            }
            stream["wsSettings"] = ws
        case .grpc:
            var grpc: [String: Any] = [
                "serviceName": nonEmpty(profile.transport.serviceName) ?? nonEmpty(profile.transport.path) ?? ""
            ]
            if nonEmpty(profile.transport.mode)?.lowercased() == "multi" {
                grpc["multiMode"] = true
            }
            if let authority = nonEmpty(profile.transport.authority) {
                grpc["authority"] = authority
            }
            stream["grpcSettings"] = grpc
        case .httpupgrade:
            var upgrade: [String: Any] = ["path": nonEmpty(profile.transport.path) ?? "/"]
            if let host = nonEmpty(profile.transport.host) {
                upgrade["host"] = host
            }
            stream["httpupgradeSettings"] = upgrade
        case .xhttp:
            var xhttp: [String: Any] = [
                "path": nonEmpty(profile.transport.path) ?? "/",
                "mode": nonEmpty(profile.transport.mode)?.lowercased() ?? "auto"
            ]
            if let host = nonEmpty(profile.transport.host) {
                xhttp["host"] = host
            }
            stream["xhttpSettings"] = xhttp
        }

        switch profile.security {
        case .none:
            break
        case .tls:
            stream["tlsSettings"] = buildTLSSettings(profile, defaultALPN: nil)
        case .reality:
            stream["realitySettings"] = try buildRealitySettings(profile)
        }
        return stream
    }

    private static func buildTLSSettings(_ profile: XrayProfile, defaultALPN: [String]?) -> [String: Any] {
        var tls: [String: Any] = [:]
        if let serverName = nonEmpty(profile.tls.serverName) ?? nonEmpty(profile.host) {
            tls["serverName"] = serverName
        }
        // Xray-core v26.11.9 removed `allowInsecure` (it fails config validation).
        // The parsed flag stays in XrayTLSConfig for UI/import fidelity, but is
        // intentionally not emitted so generated configs remain valid.
        if let fingerprint = nonEmpty(profile.tls.fingerprint) {
            tls["fingerprint"] = fingerprint.lowercased()
        }
        let alpn = profile.tls.alpn.isEmpty ? (defaultALPN ?? []) : profile.tls.alpn
        if !alpn.isEmpty {
            tls["alpn"] = alpn
        }
        return tls
    }

    private static func buildRealitySettings(_ profile: XrayProfile) throws -> [String: Any] {
        guard let publicKey = nonEmpty(profile.tls.publicKey) else {
            throw XrayConfigError.invalidProfile("REALITY publicKey is required")
        }
        let serverName = nonEmpty(profile.tls.serverName) ?? nonEmpty(profile.host) ?? ""
        let fingerprint = nonEmpty(profile.tls.fingerprint)?.lowercased() ?? "chrome"
        let shortId = nonEmpty(profile.tls.shortId) ?? ""
        let spiderX = nonEmpty(profile.tls.spiderX) ?? "/"
        return [
            "serverName": serverName,
            "fingerprint": fingerprint,
            "publicKey": publicKey,
            "shortId": shortId,
            "spiderX": spiderX
        ]
    }

    private static func buildHysteriaStreamSettings(_ profile: XrayProfile) throws -> [String: Any] {
        guard let password = nonEmpty(profile.password) else {
            throw XrayConfigError.invalidProfile("Hysteria2 auth password is required")
        }
        var stream: [String: Any] = [
            "network": "hysteria",
            "security": "tls",
            "tlsSettings": buildTLSSettings(profile, defaultALPN: ["h3"]),
            "hysteriaSettings": [
                "version": 2,
                "auth": password
            ]
        ]

        var udpMasks: [[String: Any]] = []
        if let hysteria = profile.hysteria2 {
            if let obfs = nonEmpty(hysteria.obfs)?.lowercased() {
                guard obfs == "salamander" else {
                    throw XrayConfigError.invalidProfile("unsupported Hysteria2 obfuscation")
                }
                guard let obfsPassword = nonEmpty(hysteria.obfsPassword) else {
                    throw XrayConfigError.invalidProfile("Hysteria2 obfs requires obfs-password")
                }
                udpMasks.append([
                    "type": "salamander",
                    "settings": ["password": obfsPassword]
                ])
            }
            if let ports = nonEmpty(hysteria.portHopping) {
                udpMasks.append([
                    "type": "udphop",
                    "settings": [
                        "mode": "intervalremote",
                        "interval": 30,
                        "remotePorts": ports
                    ]
                ])
            }
        }
        if !udpMasks.isEmpty {
            stream["finalmask"] = ["udp": udpMasks]
        }
        return stream
    }

    private static func networkValue(_ transport: XrayTransport) -> String {
        switch transport {
        case .tcp: return "tcp"
        case .ws: return "ws"
        case .grpc: return "grpc"
        case .httpupgrade: return "httpupgrade"
        case .xhttp: return "xhttp"
        }
    }

    // MARK: DNS

    private struct DNSBuildResult {
        let object: [String: Any]
        let remoteTags: [String]
        let directTags: [String]
    }

    private static func buildDNS(_ dns: XrayDNSConfig) -> DNSBuildResult {
        var servers: [Any] = []
        var remoteTags: [String] = []
        var directTags: [String] = []

        if dns.enableFakeDNS {
            servers.append("fakedns")
        }

        for (index, address) in dns.remoteServers.enumerated() {
            guard let serverAddress = nonEmpty(address) else { continue }
            var server: [String: Any] = ["address": serverAddress]
            if index == 0 {
                if !dns.remoteDomains.isEmpty { server["domains"] = dns.remoteDomains }
                if !dns.remoteExpectedIPs.isEmpty { server["expectIPs"] = dns.remoteExpectedIPs }
            }
            server["tag"] = "dns-remote"
            servers.append(server)
        }
        if !dns.remoteServers.filter({ nonEmpty($0) != nil }).isEmpty {
            remoteTags.append("dns-remote")
        }

        for (index, address) in dns.directServers.enumerated() {
            guard let serverAddress = nonEmpty(address) else { continue }
            var server: [String: Any] = ["address": serverAddress]
            if index == 0 {
                if !dns.directDomains.isEmpty { server["domains"] = dns.directDomains }
                if !dns.directExpectedIPs.isEmpty { server["expectIPs"] = dns.directExpectedIPs }
            }
            server["tag"] = "dns-direct"
            servers.append(server)
        }
        if !dns.directServers.filter({ nonEmpty($0) != nil }).isEmpty {
            directTags.append("dns-direct")
        }

        if servers.isEmpty {
            servers.append("localhost")
        }

        var object: [String: Any] = ["servers": servers]
        if !dns.hosts.isEmpty {
            object["hosts"] = dns.hosts
        }
        if let strategy = nonEmpty(dns.queryStrategy) {
            object["queryStrategy"] = strategy
        }
        return DNSBuildResult(object: object, remoteTags: remoteTags, directTags: directTags)
    }

    // MARK: Routing

    private static func buildRouting(options: XrayBuildOptions, dns: DNSBuildResult) -> [String: Any] {
        var rules: [[String: Any]] = []

        if options.tun.excludeTailnet && !options.tun.tailnetCIDRs.isEmpty {
            rules.append([
                "type": "field",
                "ruleTag": "tailnet-direct",
                "ip": options.tun.tailnetCIDRs,
                "outboundTag": "direct"
            ])
        }

        if !dns.remoteTags.isEmpty {
            rules.append([
                "type": "field",
                "inboundTag": dns.remoteTags,
                "outboundTag": "proxy"
            ])
        }
        if !dns.directTags.isEmpty {
            rules.append([
                "type": "field",
                "inboundTag": dns.directTags,
                "outboundTag": "direct"
            ])
        }

        if options.inboundMode == .tun {
            rules.append([
                "type": "field",
                "inboundTag": ["tun-in"],
                "network": "tcp,udp",
                "port": "53",
                "outboundTag": "dns-out"
            ])
        }

        let routing = options.routing
        if !routing.blockDomains.isEmpty {
            rules.append([
                "type": "field",
                "domain": routing.blockDomains,
                "outboundTag": "block"
            ])
        }
        if !routing.blockIPs.isEmpty {
            rules.append([
                "type": "field",
                "ip": routing.blockIPs,
                "outboundTag": "block"
            ])
        }
        if !routing.directDomains.isEmpty {
            rules.append([
                "type": "field",
                "domain": routing.directDomains,
                "outboundTag": "direct"
            ])
        }
        if !routing.directIPs.isEmpty {
            rules.append([
                "type": "field",
                "ip": routing.directIPs,
                "outboundTag": "direct"
            ])
        }
        if !routing.proxyDomains.isEmpty {
            rules.append([
                "type": "field",
                "domain": routing.proxyDomains,
                "outboundTag": "proxy"
            ])
        }
        if !routing.proxyIPs.isEmpty {
            rules.append([
                "type": "field",
                "ip": routing.proxyIPs,
                "outboundTag": "proxy"
            ])
        }

        for custom in routing.rules {
            let tag: String
            switch custom.action {
            case .direct: tag = "direct"
            case .proxy: tag = "proxy"
            case .block: tag = "block"
            }
            var rule: [String: Any] = ["type": "field", "outboundTag": tag]
            if !custom.domains.isEmpty { rule["domain"] = custom.domains }
            if !custom.ips.isEmpty { rule["ip"] = custom.ips }
            if !custom.ports.isEmpty { rule["port"] = custom.ports.joined(separator: ",") }
            if let network = nonEmpty(custom.network) {
                rule["network"] = network
            } else if custom.domains.isEmpty && custom.ips.isEmpty && custom.ports.isEmpty && custom.inboundTags.isEmpty {
                // Xray rejects rules without any effective matcher field.
                rule["network"] = "tcp,udp"
            }
            if !custom.inboundTags.isEmpty { rule["inboundTag"] = custom.inboundTags }
            if let ruleTag = nonEmpty(custom.ruleTag) { rule["ruleTag"] = ruleTag }
            rules.append(rule)
        }

        // Catch-all: everything unmatched goes through the selected proxy.
        // Xray-core requires at least one effective matcher field per rule.
        rules.append([
            "type": "field",
            "network": "tcp,udp",
            "outboundTag": "proxy"
        ])

        return [
            "domainStrategy": routing.domainStrategy.rawValue,
            "rules": rules
        ]
    }

    // MARK: Helpers

    private static func serialize(_ object: [String: Any], pretty: Bool) throws -> Data {
        var options: JSONSerialization.WritingOptions = [.sortedKeys]
        if pretty { options.insert(.prettyPrinted) }
        do {
            return try JSONSerialization.data(withJSONObject: object, options: options)
        } catch {
            throw XrayConfigError.encodingFailed("JSON serialization failed")
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
