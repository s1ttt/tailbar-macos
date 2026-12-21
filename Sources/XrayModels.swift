import Foundation

// MARK: - Core enums

enum XrayProtocol: String, Codable, Equatable, Sendable, CaseIterable {
    case vless
    case vmess
    case trojan
    case shadowsocks
    case hysteria2
    case socks
    case http
}

enum XrayTransport: String, Codable, Equatable, Sendable, CaseIterable {
    case tcp
    case ws
    case grpc
    case httpupgrade
    case xhttp
}

enum XraySecurity: String, Codable, Equatable, Sendable {
    case none
    case tls
    case reality
}

// MARK: - Transport / security options

struct XrayTransportConfig: Codable, Equatable, Sendable {
    var type: XrayTransport = .tcp
    /// WebSocket / HTTPUpgrade / XHTTP Host header, or TCP HTTP obfuscation host.
    var host: String?
    /// WebSocket / HTTPUpgrade / XHTTP path, or TCP HTTP obfuscation path.
    var path: String?
    /// TCP header type (`http` for HTTP obfuscation); empty/none otherwise.
    var headerType: String?
    /// gRPC service name.
    var serviceName: String?
    /// gRPC `multi` mode or XHTTP mode (`auto`, `packet-up`, `stream-up`, `stream-one`).
    var mode: String?
    /// gRPC authority override.
    var authority: String?

    init(type: XrayTransport = .tcp,
         host: String? = nil,
         path: String? = nil,
         headerType: String? = nil,
         serviceName: String? = nil,
         mode: String? = nil,
         authority: String? = nil) {
        self.type = type
        self.host = host
        self.path = path
        self.headerType = headerType
        self.serviceName = serviceName
        self.mode = mode
        self.authority = authority
    }
}

struct XrayTLSConfig: Codable, Equatable, Sendable {
    var serverName: String?
    var alpn: [String] = []
    var fingerprint: String?
    var allowInsecure: Bool = false
    /// REALITY public key (`pbk` in share links).
    var publicKey: String?
    /// REALITY short id (`sid`).
    var shortId: String?
    /// REALITY spider path (`spx`).
    var spiderX: String?

    init(serverName: String? = nil,
         alpn: [String] = [],
         fingerprint: String? = nil,
         allowInsecure: Bool = false,
         publicKey: String? = nil,
         shortId: String? = nil,
         spiderX: String? = nil) {
        self.serverName = serverName
        self.alpn = alpn
        self.fingerprint = fingerprint
        self.allowInsecure = allowInsecure
        self.publicKey = publicKey
        self.shortId = shortId
        self.spiderX = spiderX
    }
}

struct XrayHysteria2Config: Codable, Equatable, Sendable {
    /// Obfuscation method, currently `salamander` is supported by Xray-core.
    var obfs: String?
    var obfsPassword: String?
    /// Port hopping list (`mport`), e.g. `443,20000-30000`.
    var portHopping: String?

    init(obfs: String? = nil, obfsPassword: String? = nil, portHopping: String? = nil) {
        self.obfs = obfs
        self.obfsPassword = obfsPassword
        self.portHopping = portHopping
    }
}

// MARK: - Profiles

struct XrayProfile: Codable, Equatable, Sendable, Identifiable {
    var id: String
    var name: String
    var `protocol`: XrayProtocol
    var host: String
    var port: Int
    /// VLESS / VMess user id.
    var userId: String?
    /// Trojan, Shadowsocks, Hysteria2, SOCKS or HTTP password.
    var password: String?
    /// SOCKS / HTTP proxy user name.
    var username: String?
    /// Shadowsocks cipher method.
    var method: String?
    /// Legacy VMess alterId (kept for compatibility; Xray-core uses AEAD with 0).
    var alterId: Int
    /// VMess cipher (`auto`, `aes-128-gcm`, ...) or VLESS encryption (`none`).
    var encryption: String?
    /// VLESS flow control (`xtls-rprx-vision`).
    var flow: String?
    var transport: XrayTransportConfig
    var security: XraySecurity
    var tls: XrayTLSConfig
    var hysteria2: XrayHysteria2Config?
    /// Original share URI, kept for reference/export. Contains credentials; never log it.
    var sourceURI: String?
    /// Original JSON for a profile imported from JSON. Contains credentials; never log it.
    var sourceJSON: String?
    var subscriptionID: String?
    var tags: [String]

    init(id: String = UUID().uuidString,
         name: String = "",
         `protocol`: XrayProtocol,
         host: String,
         port: Int,
         userId: String? = nil,
         password: String? = nil,
         username: String? = nil,
         method: String? = nil,
         alterId: Int = 0,
         encryption: String? = nil,
         flow: String? = nil,
         transport: XrayTransportConfig = XrayTransportConfig(),
         security: XraySecurity = .none,
         tls: XrayTLSConfig = XrayTLSConfig(),
         hysteria2: XrayHysteria2Config? = nil,
         sourceURI: String? = nil,
         sourceJSON: String? = nil,
         subscriptionID: String? = nil,
         tags: [String] = []) {
        self.id = id
        self.name = name
        self.protocol = `protocol`
        self.host = host
        self.port = port
        self.userId = userId
        self.password = password
        self.username = username
        self.method = method
        self.alterId = alterId
        self.encryption = encryption
        self.flow = flow
        self.transport = transport
        self.security = security
        self.tls = tls
        self.hysteria2 = hysteria2
        self.sourceURI = sourceURI
        self.sourceJSON = sourceJSON
        self.subscriptionID = subscriptionID
        self.tags = tags
    }

    var displayName: String {
        if !name.isEmpty { return name }
        return "\(host):\(port)"
    }
}

typealias XrayServer = XrayProfile

extension XrayProfile: CustomStringConvertible, CustomDebugStringConvertible {
    /// Redacted description: credentials and original URIs are intentionally omitted.
    var description: String {
        "XrayProfile(id: \(id), name: \(name), protocol: \(`protocol`.rawValue), endpoint: \(host):\(port))"
    }
    var debugDescription: String { description }
}

// MARK: - Imported JSON configs (pass-through)

struct XrayImportedConfig: Codable, Equatable, Sendable, Identifiable {
    var id: String
    var name: String
    /// Original JSON text. May contain credentials; never log it.
    var rawJSON: String
    /// True when the object looks like a full Xray config (has `outbounds`/`inbounds`).
    var isFullConfig: Bool
    var tags: [String]
    var subscriptionID: String?

    init(id: String = UUID().uuidString,
         name: String = "Imported Xray config",
         rawJSON: String,
         isFullConfig: Bool,
         tags: [String] = [],
         subscriptionID: String? = nil) {
        self.id = id
        self.name = name
        self.rawJSON = rawJSON
        self.isFullConfig = isFullConfig
        self.tags = tags
        self.subscriptionID = subscriptionID
    }
}

extension XrayImportedConfig: CustomStringConvertible, CustomDebugStringConvertible {
    var description: String {
        "XrayImportedConfig(id: \(id), name: \(name), fullConfig: \(isFullConfig))"
    }
    var debugDescription: String { description }
}

// MARK: - Subscription metadata

struct XraySubscriptionUserInfo: Codable, Equatable, Sendable {
    var upload: Int64?
    var download: Int64?
    var total: Int64?
    /// Unix timestamp from `expire=...`.
    var expire: Int64?

    init(upload: Int64? = nil, download: Int64? = nil, total: Int64? = nil, expire: Int64? = nil) {
        self.upload = upload
        self.download = download
        self.total = total
        self.expire = expire
    }

    var used: Int64? {
        guard upload != nil || download != nil else { return nil }
        return (upload ?? 0) + (download ?? 0)
    }

    /// `total == 0` is the standard "unlimited" marker used by 3x-ui and
    /// other panels; missing total also means unknown/unlimited.
    var isUnlimited: Bool { total == 0 }

    var remaining: Int64? {
        guard let total, total > 0, let used else { return nil }
        return max(0, total - used)
    }

    var expiresAt: Date? {
        expire.map { Date(timeIntervalSince1970: TimeInterval($0)) }
    }
}

struct XraySubscription: Codable, Equatable, Sendable, Identifiable {
    var id: String
    var name: String
    /// Subscription URL. May contain a secret token; never log it.
    var url: String?
    /// Refresh interval in seconds.
    var updateInterval: TimeInterval
    var profiles: [XrayProfile]
    var importedConfigs: [XrayImportedConfig]
    var userInfo: XraySubscriptionUserInfo?
    var updatedAt: Date?
    var skippedEntries: Int
    /// Pinned subscriptions sort above unpinned ones (right below Favorites).
    var isPinned: Bool
    /// When false the subscription is updated only manually (`Manual` menu item).
    var isAutoUpdateEnabled: Bool

    init(id: String = UUID().uuidString,
         name: String = "Subscription",
         url: String? = nil,
         updateInterval: TimeInterval = 86400,
         profiles: [XrayProfile] = [],
         importedConfigs: [XrayImportedConfig] = [],
         userInfo: XraySubscriptionUserInfo? = nil,
         updatedAt: Date? = nil,
         skippedEntries: Int = 0,
         isPinned: Bool = false,
         isAutoUpdateEnabled: Bool = true) {
        self.id = id
        self.name = name
        self.url = url
        self.updateInterval = updateInterval
        self.profiles = profiles
        self.importedConfigs = importedConfigs
        self.userInfo = userInfo
        self.updatedAt = updatedAt
        self.skippedEntries = skippedEntries
        self.isPinned = isPinned
        self.isAutoUpdateEnabled = isAutoUpdateEnabled
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case url
        case updateInterval
        case profiles
        case importedConfigs
        case userInfo
        case updatedAt
        case skippedEntries
        case isPinned
        case isAutoUpdateEnabled
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Subscription"
        url = try container.decodeIfPresent(String.self, forKey: .url)
        updateInterval = try container.decodeIfPresent(TimeInterval.self, forKey: .updateInterval) ?? 86400
        profiles = try container.decodeIfPresent([XrayProfile].self, forKey: .profiles) ?? []
        importedConfigs = try container.decodeIfPresent([XrayImportedConfig].self, forKey: .importedConfigs) ?? []
        userInfo = try container.decodeIfPresent(XraySubscriptionUserInfo.self, forKey: .userInfo)
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt)
        skippedEntries = try container.decodeIfPresent(Int.self, forKey: .skippedEntries) ?? 0
        isPinned = try container.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        isAutoUpdateEnabled = try container.decodeIfPresent(Bool.self, forKey: .isAutoUpdateEnabled) ?? true
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(url, forKey: .url)
        try container.encode(updateInterval, forKey: .updateInterval)
        try container.encode(profiles, forKey: .profiles)
        try container.encode(importedConfigs, forKey: .importedConfigs)
        try container.encodeIfPresent(userInfo, forKey: .userInfo)
        try container.encodeIfPresent(updatedAt, forKey: .updatedAt)
        try container.encode(skippedEntries, forKey: .skippedEntries)
        try container.encode(isPinned, forKey: .isPinned)
        try container.encode(isAutoUpdateEnabled, forKey: .isAutoUpdateEnabled)
    }

    var redactedURL: String {
        guard let url, let components = URLComponents(string: url), let host = components.host else {
            return url == nil ? "<none>" : "<redacted>"
        }
        let scheme = components.scheme ?? "https"
        let port = components.port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)/<redacted>"
    }
}

extension XraySubscription: CustomStringConvertible, CustomDebugStringConvertible {
    var description: String {
        "XraySubscription(id: \(id), name: \(name), url: \(redactedURL), profiles: \(profiles.count), imported: \(importedConfigs.count))"
    }
    var debugDescription: String { description }
}

// MARK: - Routing / DNS / TUN / build options

enum XrayRoutingAction: String, Codable, Equatable, Sendable {
    case direct
    case proxy
    case block
}

enum XrayDomainStrategy: String, Codable, Equatable, Sendable {
    case asIs = "AsIs"
    case ipIfNonMatch = "IPIfNonMatch"
    case ipOnDemand = "IPOnDemand"
}

struct XrayRoutingRule: Codable, Equatable, Sendable {
    var action: XrayRoutingAction
    var domains: [String]
    var ips: [String]
    var ports: [String]
    /// `tcp`, `udp` or `tcp,udp`.
    var network: String?
    var inboundTags: [String]
    var ruleTag: String?

    init(action: XrayRoutingAction,
         domains: [String] = [],
         ips: [String] = [],
         ports: [String] = [],
         network: String? = nil,
         inboundTags: [String] = [],
         ruleTag: String? = nil) {
        self.action = action
        self.domains = domains
        self.ips = ips
        self.ports = ports
        self.network = network
        self.inboundTags = inboundTags
        self.ruleTag = ruleTag
    }
}

struct XrayRoutingConfig: Codable, Equatable, Sendable {
    var directDomains: [String]
    var directIPs: [String]
    var proxyDomains: [String]
    var proxyIPs: [String]
    var blockDomains: [String]
    var blockIPs: [String]
    /// Extra rules applied after block/direct rules and before the proxy catch-all.
    var rules: [XrayRoutingRule]
    var domainStrategy: XrayDomainStrategy

    init(directDomains: [String] = ["geosite:private"],
         directIPs: [String] = ["geoip:private"],
         proxyDomains: [String] = [],
         proxyIPs: [String] = [],
         blockDomains: [String] = ["geosite:category-ads-all"],
         blockIPs: [String] = [],
         rules: [XrayRoutingRule] = [],
         domainStrategy: XrayDomainStrategy = .ipIfNonMatch) {
        self.directDomains = directDomains
        self.directIPs = directIPs
        self.proxyDomains = proxyDomains
        self.proxyIPs = proxyIPs
        self.blockDomains = blockDomains
        self.blockIPs = blockIPs
        self.rules = rules
        self.domainStrategy = domainStrategy
    }

    static let `default` = XrayRoutingConfig()
}

struct XrayDNSConfig: Codable, Equatable, Sendable {
    var remoteServers: [String]
    var directServers: [String]
    var remoteDomains: [String]
    var remoteExpectedIPs: [String]
    var directDomains: [String]
    var directExpectedIPs: [String]
    var hosts: [String: [String]]
    var queryStrategy: String
    var enableFakeDNS: Bool
    /// Must not overlap INCY's pinned 198.18.0.0/16 range.
    var fakeDNSPool: String
    var fakeDNSPoolSize: Int

    init(remoteServers: [String] = ["https://1.1.1.1/dns-query"],
         directServers: [String] = ["https://dns.alidns.com/dns-query"],
         remoteDomains: [String] = ["geosite:geolocation-!cn"],
         remoteExpectedIPs: [String] = ["geoip:!cn"],
         directDomains: [String] = ["geosite:cn", "geosite:private"],
         directExpectedIPs: [String] = ["geoip:cn"],
         hosts: [String: [String]] = [:],
         queryStrategy: String = "UseIP",
         enableFakeDNS: Bool = false,
         fakeDNSPool: String = "198.19.0.0/16",
         fakeDNSPoolSize: Int = 65535) {
        self.remoteServers = remoteServers
        self.directServers = directServers
        self.remoteDomains = remoteDomains
        self.remoteExpectedIPs = remoteExpectedIPs
        self.directDomains = directDomains
        self.directExpectedIPs = directExpectedIPs
        self.hosts = hosts
        self.queryStrategy = queryStrategy
        self.enableFakeDNS = enableFakeDNS
        self.fakeDNSPool = fakeDNSPool
        self.fakeDNSPoolSize = fakeDNSPoolSize
    }

    static let `default` = XrayDNSConfig()
}

struct XrayTUNSettings: Codable, Equatable, Sendable {
    /// Optional utunN name; empty/nil lets Xray pick a free utun.
    var name: String?
    var mtu: Int
    var gateways: [String]
    var autoSystemRoutingTable: [String]
    var autoOutboundsInterface: String?
    /// Route tailnet traffic (100.64.0.0/10 and Tailscale IPv6) directly, not through the proxy.
    var excludeTailnet: Bool
    var tailnetCIDRs: [String]
    var sniffing: Bool

    init(name: String? = nil,
         mtu: Int = 1500,
         gateways: [String] = ["172.19.0.1/30", "fdfe:dcba:9876::1/126"],
         autoSystemRoutingTable: [String] = ["0.0.0.0/0", "::/0"],
         autoOutboundsInterface: String? = "auto",
         excludeTailnet: Bool = true,
         tailnetCIDRs: [String] = ["100.64.0.0/10", "fd7a:115c:a1e0::/48"],
         sniffing: Bool = true) {
        self.name = name
        self.mtu = mtu
        self.gateways = gateways
        self.autoSystemRoutingTable = autoSystemRoutingTable
        self.autoOutboundsInterface = autoOutboundsInterface
        self.excludeTailnet = excludeTailnet
        self.tailnetCIDRs = tailnetCIDRs
        self.sniffing = sniffing
    }
}

struct XrayProxyInboundSettings: Codable, Equatable, Sendable {
    var listenAddress: String
    var socksPort: Int
    var httpPort: Int
    var enableSOCKS: Bool
    var enableHTTP: Bool
    var sniffing: Bool

    init(listenAddress: String = "127.0.0.1",
         socksPort: Int = 10808,
         httpPort: Int = 10809,
         enableSOCKS: Bool = true,
         enableHTTP: Bool = true,
         sniffing: Bool = true) {
        self.listenAddress = listenAddress
        self.socksPort = socksPort
        self.httpPort = httpPort
        self.enableSOCKS = enableSOCKS
        self.enableHTTP = enableHTTP
        self.sniffing = sniffing
    }
}

enum XrayInboundMode: String, Codable, Equatable, Sendable {
    case tun
    case proxy
}

struct XrayBuildOptions: Codable, Equatable, Sendable {
    var inboundMode: XrayInboundMode
    var tun: XrayTUNSettings
    var proxy: XrayProxyInboundSettings
    var routing: XrayRoutingConfig
    var dns: XrayDNSConfig
    var logLevel: String

    init(inboundMode: XrayInboundMode = .tun,
         tun: XrayTUNSettings = XrayTUNSettings(),
         proxy: XrayProxyInboundSettings = XrayProxyInboundSettings(),
         routing: XrayRoutingConfig = .default,
         dns: XrayDNSConfig = .default,
         logLevel: String = "warning") {
        self.inboundMode = inboundMode
        self.tun = tun
        self.proxy = proxy
        self.routing = routing
        self.dns = dns
        self.logLevel = logLevel
    }

    static let `default` = XrayBuildOptions()
}
