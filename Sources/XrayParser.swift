import Foundation

// MARK: - Errors

enum XrayParseError: Error, Equatable, LocalizedError, CustomStringConvertible {
    case emptyInput
    case unsupportedScheme(String)
    case malformedURI(String)
    case invalidBase64
    case invalidJSON(String)
    case missingField(String)
    case invalidPort
    case unsupportedTransport(String)
    case unsupportedSecurity(String)
    case subscriptionEmpty
    case noValidEntries

    var errorDescription: String? { description }

    var description: String {
        switch self {
        case .emptyInput:
            return "Input is empty"
        case .unsupportedScheme(let scheme):
            return "Unsupported URI scheme: \(scheme)"
        case .malformedURI(let reason):
            return "Malformed URI: \(reason)"
        case .invalidBase64:
            return "Invalid base64 payload"
        case .invalidJSON(let reason):
            return "Invalid JSON: \(reason)"
        case .missingField(let field):
            return "Missing required field: \(field)"
        case .invalidPort:
            return "Invalid port"
        case .unsupportedTransport(let transport):
            return "Unsupported transport: \(transport)"
        case .unsupportedSecurity(let security):
            return "Unsupported security mode: \(security)"
        case .subscriptionEmpty:
            return "Subscription is empty"
        case .noValidEntries:
            return "Subscription contains no valid entries"
        }
    }
}

// MARK: - Parser

enum XrayParser {

    // MARK: Public API

    /// Parses a single share URI. Error messages never include the URI, so credentials are not leaked.
    static func parseURI(_ uri: String) throws -> XrayProfile {
        let original = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !original.isEmpty else { throw XrayParseError.emptyInput }
        guard let schemeRange = original.range(of: "://") else {
            throw XrayParseError.malformedURI("missing scheme separator")
        }
        let schemeRaw = String(original[..<schemeRange.lowerBound]).lowercased()
        guard schemeRaw.range(of: "^[a-z][a-z0-9+.-]*$", options: .regularExpression) != nil else {
            throw XrayParseError.malformedURI("invalid scheme")
        }
        let rest = String(original[schemeRange.upperBound...])
        switch schemeRaw {
        case "vless":
            return try parseVLESS(rest: rest, source: original)
        case "vmess":
            return try parseVMess(rest: rest, source: original)
        case "trojan":
            return try parseTrojan(rest: rest, source: original)
        case "ss":
            return try parseShadowsocks(rest: rest, source: original)
        case "hysteria2", "hy2":
            return try parseHysteria2(rest: rest, source: original)
        case "socks5", "socks5h", "socks":
            return try parseProxy(rest: rest, source: original, protocolType: .socks)
        case "http":
            return try parseProxy(rest: rest, source: original, protocolType: .http)
        default:
            throw XrayParseError.unsupportedScheme(schemeRaw)
        }
    }

    /// Parses a subscription payload: base64 (standard or URL-safe, padded or not),
    /// plain-text URI lines, or Xray JSON (object or array). Malformed lines are skipped and counted.
    static func parseSubscription(data: Data,
                                  headers: [String: String] = [:],
                                  url: String? = nil,
                                  name: String = "Subscription",
                                  id: String = UUID().uuidString,
                                  updateInterval: TimeInterval = 86400,
                                  tags: [String] = [],
                                  updatedAt: Date = Date()) throws -> XraySubscription {
        guard let text = String(data: data, encoding: .utf8) else {
            throw XrayParseError.invalidJSON("payload is not UTF-8")
        }
        let cleaned = stripBOM(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw XrayParseError.subscriptionEmpty }

        var profiles: [XrayProfile] = []
        var imported: [XrayImportedConfig] = []
        var skipped = 0

        try parseSubscriptionPayload(cleaned,
                                     allowURIStringsInJSON: true,
                                     profiles: &profiles,
                                     imported: &imported,
                                     skipped: &skipped)

        guard !profiles.isEmpty || !imported.isEmpty else {
            throw XrayParseError.noValidEntries
        }

        for index in profiles.indices {
            profiles[index].subscriptionID = id
            profiles[index].tags = tags
        }
        for index in imported.indices {
            imported[index].subscriptionID = id
            imported[index].tags = tags
        }

        let userInfo = parseSubscriptionUserInfo(headers: headers)
        return XraySubscription(id: id,
                                name: name,
                                url: url,
                                updateInterval: updateInterval,
                                profiles: profiles,
                                importedConfigs: imported,
                                userInfo: userInfo,
                                updatedAt: updatedAt,
                                skippedEntries: skipped)
    }

    /// Parses `subscription-userinfo: upload=1; download=2; total=3; expire=4`.
    static func parseSubscriptionUserInfo(_ value: String) -> XraySubscriptionUserInfo? {
        var upload: Int64?
        var download: Int64?
        var total: Int64?
        var expire: Int64?
        var recognized = false

        let parts = value.split { $0 == ";" || $0 == "," }
        for part in parts {
            let pieces = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pieces.count == 2 else { continue }
            let key = pieces[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let rawValue = pieces[1].trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            guard let number = Int64(rawValue) else { continue }
            switch key {
            case "upload":
                upload = number
                recognized = true
            case "download":
                download = number
                recognized = true
            case "total":
                total = number
                recognized = true
            case "expire":
                expire = number
                recognized = true
            default:
                continue
            }
        }
        guard recognized else { return nil }
        return XraySubscriptionUserInfo(upload: upload, download: download, total: total, expire: expire)
    }

    static func parseSubscriptionUserInfo(headers: [String: String]) -> XraySubscriptionUserInfo? {
        for (key, value) in headers where key.lowercased() == "subscription-userinfo" {
            if let info = parseSubscriptionUserInfo(value) { return info }
        }
        return nil
    }

    /// `Profile-Update-Interval` is expressed in hours by 3x-ui/Hiddify-compatible
    /// panels. Returns a sanitized interval in seconds.
    static func parseSubscriptionUpdateInterval(headers: [String: String]) -> TimeInterval? {
        for (key, value) in headers where key.lowercased() == "profile-update-interval" {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let hours = Double(trimmed), hours.isFinite, hours > 0 else { continue }
            return min(max(hours * 3600, 300), 365 * 24 * 3600)
        }
        return nil
    }

    /// Decodes plain, percent-encoded or `base64:` `Profile-Title` values.
    static func parseSubscriptionTitle(headers: [String: String]) -> String? {
        for (key, value) in headers where key.lowercased() == "profile-title" {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if trimmed.lowercased().hasPrefix("base64:") {
                let payload = String(trimmed.dropFirst(7))
                if let data = decodeBase64Flexible(payload),
                   let decoded = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !decoded.isEmpty {
                    return decoded
                }
                return nil
            }
            let decoded = trimmed.contains("%") ? (trimmed.removingPercentEncoding ?? trimmed) : trimmed
            let cleaned = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? nil : cleaned
        }
        return nil
    }

    /// Imports Xray JSON (single config object or array of configs) as pass-through configs.
    static func parseImportedJSON(_ data: Data,
                                  name: String? = nil,
                                  subscriptionID: String? = nil,
                                  tags: [String] = []) throws -> [XrayImportedConfig] {
        guard let text = String(data: data, encoding: .utf8) else {
            throw XrayParseError.invalidJSON("payload is not UTF-8")
        }
        let cleaned = stripBOM(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw XrayParseError.invalidJSON("empty payload") }

        var profiles: [XrayProfile] = []
        var imported: [XrayImportedConfig] = []
        var skipped = 0
        try parseJSONPayload(cleaned,
                             defaultName: name,
                             allowURIStrings: false,
                             profiles: &profiles,
                             imported: &imported,
                             skipped: &skipped)
        guard !imported.isEmpty else {
            throw XrayParseError.invalidJSON("no Xray config objects found")
        }
        for index in imported.indices {
            imported[index].subscriptionID = subscriptionID
            imported[index].tags = tags
        }
        return imported
    }

    // MARK: Subscription payload handling

    private static func stripBOM(_ text: String) -> String {
        text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
    }

    private static func parseSubscriptionPayload(_ text: String,
                                                 allowURIStringsInJSON: Bool,
                                                 profiles: inout [XrayProfile],
                                                 imported: inout [XrayImportedConfig],
                                                 skipped: inout Int) throws {
        let trimmed = stripBOM(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            try parseJSONPayload(trimmed,
                                 defaultName: nil,
                                 allowURIStrings: allowURIStringsInJSON,
                                 profiles: &profiles,
                                 imported: &imported,
                                 skipped: &skipped)
            return
        }

        // Try base64 subscription body first; if it does not decode to a usable
        // text payload, fall back to treating the input as plain text.
        if let decodedData = decodeBase64Flexible(trimmed),
           let decoded = String(data: decodedData, encoding: .utf8) {
            let decodedTrimmed = stripBOM(decoded).trimmingCharacters(in: .whitespacesAndNewlines)
            if !decodedTrimmed.isEmpty {
                if decodedTrimmed.hasPrefix("{") || decodedTrimmed.hasPrefix("[") {
                    try parseJSONPayload(decodedTrimmed,
                                         defaultName: nil,
                                         allowURIStrings: allowURIStringsInJSON,
                                         profiles: &profiles,
                                         imported: &imported,
                                         skipped: &skipped)
                    return
                }
                let (decodedProfiles, decodedSkipped) = parseURIList(decodedTrimmed)
                if !decodedProfiles.isEmpty {
                    profiles.append(contentsOf: decodedProfiles)
                    skipped += decodedSkipped
                    return
                }
                // Base64 decoded but had no usable URIs; fall through to plain text.
            }
        }

        let (plainProfiles, plainSkipped) = parseURIList(trimmed)
        profiles.append(contentsOf: plainProfiles)
        skipped += plainSkipped
        if plainProfiles.isEmpty {
            // Count the non-empty garbage payload as one skipped entry.
            if !trimmed.isEmpty { skipped = max(skipped, 1) }
        }
    }

    private static func parseURIList(_ text: String) -> ([XrayProfile], Int) {
        var profiles: [XrayProfile] = []
        var skipped = 0
        let lines = text.components(separatedBy: .newlines)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            do {
                let profile = try parseURI(trimmed)
                profiles.append(profile)
            } catch {
                skipped += 1
            }
        }
        return (profiles, skipped)
    }

    private static func parseJSONPayload(_ text: String,
                                         defaultName: String?,
                                         allowURIStrings: Bool,
                                         profiles: inout [XrayProfile],
                                         imported: inout [XrayImportedConfig],
                                         skipped: inout Int) throws {
        let data = Data(text.utf8)
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw XrayParseError.invalidJSON("malformed JSON")
        }

        if let dict = object as? [String: Any] {
            imported.append(try makeImportedConfig(from: dict,
                                                   rawJSON: text,
                                                   defaultName: defaultName ?? "Imported Xray config"))
            return
        }

        guard let array = object as? [Any] else {
            throw XrayParseError.invalidJSON("expected JSON object or array")
        }
        guard !array.isEmpty else {
            throw XrayParseError.invalidJSON("empty JSON array")
        }

        for (index, element) in array.enumerated() {
            if let dict = element as? [String: Any] {
                let serialized: String
                if let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
                   let string = String(data: data, encoding: .utf8) {
                    serialized = string
                } else {
                    throw XrayParseError.invalidJSON("could not serialize config object")
                }
                imported.append(try makeImportedConfig(from: dict,
                                                       rawJSON: serialized,
                                                       defaultName: defaultName ?? "Imported Xray config \(index + 1)"))
            } else if allowURIStrings, let string = element as? String {
                let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    skipped += 1
                    continue
                }
                do {
                    profiles.append(try parseURI(trimmed))
                } catch {
                    skipped += 1
                }
            } else {
                throw XrayParseError.invalidJSON("array elements must be Xray config objects")
            }
        }
    }

    private static func makeImportedConfig(from dict: [String: Any],
                                           rawJSON: String,
                                           defaultName: String) throws -> XrayImportedConfig {
        guard !dict.isEmpty else {
            throw XrayParseError.invalidJSON("empty config object")
        }
        if let value = dict["outbounds"], !(value is [Any]) {
            throw XrayParseError.invalidJSON("outbounds must be an array")
        }
        if let value = dict["inbounds"], !(value is [Any]) {
            throw XrayParseError.invalidJSON("inbounds must be an array")
        }
        if let value = dict["protocol"], !(value is String) {
            throw XrayParseError.invalidJSON("protocol must be a string")
        }

        let isFullConfig = dict["outbounds"] is [Any] || dict["inbounds"] is [Any]
        let recognizedKeys: Set<String> = ["outbounds", "inbounds", "protocol", "routing", "dns", "log", "settings"]
        guard isFullConfig || recognizedKeys.contains(where: { dict[$0] != nil }) else {
            throw XrayParseError.invalidJSON("object is not an Xray config")
        }

        var resolvedName = defaultName
        for key in ["remarks", "name", "ps"] {
            if let value = dict[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    resolvedName = trimmed
                    break
                }
            }
        }

        return XrayImportedConfig(name: resolvedName, rawJSON: rawJSON, isFullConfig: isFullConfig)
    }

    // MARK: URI parsers

    private static func parseVLESS(rest: String, source: String) throws -> XrayProfile {
        let (body, query, fragment) = splitURI(rest)
        let q = parseQuery(query)
        let (userinfo, hostPort) = splitUserInfo(body)
        guard let userinfo, !userinfo.isEmpty else {
            throw XrayParseError.missingField("id")
        }
        let userId = percentDecode(userinfo, plusAsSpace: false).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !userId.isEmpty else { throw XrayParseError.missingField("id") }
        let (host, port) = try parseHostPort(hostPort)

        let security = try parseSecurity(q["security"], default: .none)
        let transport = try parseTransport(q)
        let tls = parseTLS(q, security: security)
        if security == .reality && (tls.publicKey ?? "").isEmpty {
            throw XrayParseError.missingField("pbk")
        }

        let encryption = nonEmpty(q["encryption"]) ?? "none"
        let flow = nonEmpty(q["flow"])
        let name = fragmentName(fragment) ?? "\(host):\(port)"

        return XrayProfile(name: name,
                           protocol: .vless,
                           host: host,
                           port: port,
                           userId: userId,
                           encryption: encryption,
                           flow: flow,
                           transport: transport,
                           security: security,
                           tls: tls,
                           sourceURI: source)
    }

    private static func parseTrojan(rest: String, source: String) throws -> XrayProfile {
        let (body, query, fragment) = splitURI(rest)
        let q = parseQuery(query)
        let (userinfo, hostPort) = splitUserInfo(body)
        guard let userinfo, !userinfo.isEmpty else {
            throw XrayParseError.missingField("password")
        }
        let password = percentDecode(userinfo, plusAsSpace: false)
        guard !password.isEmpty else { throw XrayParseError.missingField("password") }
        let (host, port) = try parseHostPort(hostPort)

        let security = try parseSecurity(q["security"], default: .tls)
        let transport = try parseTransport(q)
        let tls = parseTLS(q, security: security)
        if security == .reality && (tls.publicKey ?? "").isEmpty {
            throw XrayParseError.missingField("pbk")
        }
        let name = fragmentName(fragment) ?? "\(host):\(port)"

        return XrayProfile(name: name,
                           protocol: .trojan,
                           host: host,
                           port: port,
                           password: password,
                           transport: transport,
                           security: security,
                           tls: tls,
                           sourceURI: source)
    }

    private static func parseHysteria2(rest: String, source: String) throws -> XrayProfile {
        let (body, query, fragment) = splitURI(rest)
        let q = parseQuery(query)
        let (userinfo, hostPort) = splitUserInfo(body)
        var password = userinfo.map { percentDecode($0, plusAsSpace: false) } ?? ""
        if password.isEmpty {
            password = nonEmpty(q["auth"]) ?? nonEmpty(q["password"]) ?? ""
        }
        guard !password.isEmpty else { throw XrayParseError.missingField("password") }
        let (host, port) = try parseHostPort(hostPort)

        let tls = parseTLS(q, security: .tls)
        let obfs = nonEmpty(q["obfs"])
        let obfsPassword = nonEmpty(q["obfs-password"]) ?? nonEmpty(q["obfs_password"])
        let mport = nonEmpty(q["mport"]) ?? nonEmpty(q["porthopping"])
        let hysteria: XrayHysteria2Config? = (obfs != nil || obfsPassword != nil || mport != nil)
            ? XrayHysteria2Config(obfs: obfs, obfsPassword: obfsPassword, portHopping: mport)
            : nil

        let name = fragmentName(fragment) ?? "\(host):\(port)"
        return XrayProfile(name: name,
                           protocol: .hysteria2,
                           host: host,
                           port: port,
                           password: password,
                           transport: XrayTransportConfig(),
                           security: .tls,
                           tls: tls,
                           hysteria2: hysteria,
                           sourceURI: source)
    }

    private static func parseProxy(rest: String, source: String, protocolType: XrayProtocol) throws -> XrayProfile {
        let (body, query, fragment) = splitURI(rest)
        _ = parseQuery(query) // consume/validate query but proxy URIs usually carry none
        let (userinfo, hostPort) = splitUserInfo(body)
        let (host, port) = try parseHostPort(hostPort)
        let (username, password) = parseUserPass(userinfo)
        let name = fragmentName(fragment) ?? "\(host):\(port)"

        return XrayProfile(name: name,
                           protocol: protocolType,
                           host: host,
                           port: port,
                           password: password,
                           username: username,
                           encryption: nil,
                           transport: XrayTransportConfig(),
                           security: .none,
                           tls: XrayTLSConfig(),
                           sourceURI: source)
    }

    private static func parseShadowsocks(rest: String, source: String) throws -> XrayProfile {
        let (rawBody, query, fragment) = splitURI(rest)
        let q = parseQuery(query)

        var method = ""
        var password = ""
        var hostPort = ""

        if let at = rawBody.lastIndex(of: "@") {
            // SIP002: ss://BASE64URL(method:password)@host:port[/][?plugin=...]
            let userinfo = String(rawBody[..<at])
            var hostPart = String(rawBody[rawBody.index(after: at)...])
            if let slash = hostPart.firstIndex(of: "/") {
                hostPart = String(hostPart[..<slash])
            }
            hostPort = hostPart
            (method, password) = try decodeShadowsocksUserInfo(userinfo)
        } else {
            // Legacy: ss://BASE64(method:password@host:port)
            let decodedBase = percentDecode(rawBody, plusAsSpace: false)
            guard let data = decodeBase64Flexible(decodedBase),
                  let decoded = String(data: data, encoding: .utf8) else {
                throw XrayParseError.invalidBase64
            }
            guard let at = decoded.lastIndex(of: "@") else {
                throw XrayParseError.malformedURI("legacy Shadowsocks payload is missing host")
            }
            let credentials = String(decoded[..<at])
            hostPort = String(decoded[decoded.index(after: at)...])
            if let slash = hostPort.firstIndex(of: "/") {
                hostPort = String(hostPort[..<slash])
            }
            guard let colon = credentials.firstIndex(of: ":") else {
                throw XrayParseError.missingField("method")
            }
            method = String(credentials[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            password = String(credentials[credentials.index(after: colon)...])
        }

        guard !method.isEmpty else { throw XrayParseError.missingField("method") }
        guard !password.isEmpty else { throw XrayParseError.missingField("password") }
        let (host, port) = try parseHostPort(hostPort)
        let name = fragmentName(fragment) ?? "\(host):\(port)"

        // plugin=... is stored only for diagnostics; Xray-core does not load SIP003 plugins.
        _ = nonEmpty(q["plugin"])

        return XrayProfile(name: name,
                           protocol: .shadowsocks,
                           host: host,
                           port: port,
                           password: password,
                           method: method,
                           transport: XrayTransportConfig(),
                           security: .none,
                           tls: XrayTLSConfig(),
                           sourceURI: source)
    }

    private static func decodeShadowsocksUserInfo(_ raw: String) throws -> (String, String) {
        let percentDecoded = percentDecode(raw, plusAsSpace: false)
        if let data = decodeBase64Flexible(percentDecoded),
           let text = String(data: data, encoding: .utf8),
           let colon = text.firstIndex(of: ":") {
            let method = String(text[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let password = String(text[text.index(after: colon)...])
            return (method, password)
        }
        if let colon = percentDecoded.firstIndex(of: ":") {
            let method = String(percentDecoded[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let password = String(percentDecoded[percentDecoded.index(after: colon)...])
            return (method, password)
        }
        throw XrayParseError.missingField("method")
    }

    private static func parseVMess(rest: String, source: String) throws -> XrayProfile {
        var body = rest
        var fragment: String?
        if let hash = body.firstIndex(of: "#") {
            fragment = String(body[body.index(after: hash)...])
            body = String(body[..<hash])
        }
        if let question = body.firstIndex(of: "?") {
            body = String(body[..<question])
        }
        let bodyDecoded = percentDecode(body, plusAsSpace: false)
        guard let data = decodeBase64Flexible(bodyDecoded) else {
            throw XrayParseError.invalidBase64
        }
        let jsonObject: Any
        do {
            jsonObject = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw XrayParseError.invalidJSON("VMess payload is not valid JSON")
        }
        guard let dict = jsonObject as? [String: Any] else {
            throw XrayParseError.invalidJSON("VMess payload must be a JSON object")
        }

        func string(_ keys: String...) -> String? {
            for key in keys {
                if let value = dict[key] as? String {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { return trimmed }
                }
            }
            return nil
        }
        func intValue(_ keys: String...) -> Int? {
            for key in keys {
                guard let value = dict[key] else { continue }
                if let number = value as? NSNumber, !(value is Bool) {
                    return number.intValue
                }
                if let string = value as? String, let parsed = Int(string.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    return parsed
                }
            }
            return nil
        }
        func boolValue(_ keys: String...) -> Bool {
            for key in keys {
                guard let value = dict[key] else { continue }
                if let bool = value as? Bool { return bool }
                if let number = value as? NSNumber { return number.boolValue }
                if let string = value as? String {
                    let lower = string.lowercased()
                    if ["1", "true", "yes", "on"].contains(lower) { return true }
                    if ["0", "false", "no", "off"].contains(lower) { return false }
                }
            }
            return false
        }

        guard let rawHost = string("add", "host", "address") else {
            throw XrayParseError.missingField("add")
        }
        let host = rawHost.hasPrefix("[") && rawHost.hasSuffix("]")
            ? String(rawHost.dropFirst().dropLast())
            : rawHost
        guard !host.isEmpty else { throw XrayParseError.missingField("add") }
        guard let rawPort = intValue("port") else {
            if dict["port"] == nil { throw XrayParseError.missingField("port") }
            throw XrayParseError.invalidPort
        }
        guard (1...65535).contains(rawPort) else { throw XrayParseError.invalidPort }
        guard let userId = string("id", "uuid") else {
            throw XrayParseError.missingField("id")
        }
        let alterId = max(0, intValue("aid", "alterId") ?? 0)

        let tlsRaw = string("tls")?.lowercased()
        let securityField = string("security")?.lowercased()
        let securityName: String?
        if let tlsRaw, !tlsRaw.isEmpty {
            securityName = tlsRaw
        } else if let securityField, ["tls", "reality", "none", "xtls"].contains(securityField) {
            securityName = securityField
        } else {
            securityName = nil
        }
        let security = try parseSecurity(securityName, default: .none)

        let cipher: String
        if let scy = string("scy") {
            cipher = scy
        } else if let securityField, !["tls", "reality", "none", "xtls"].contains(securityField) {
            cipher = securityField
        } else {
            cipher = "auto"
        }

        let net = (string("net", "network") ?? "tcp").lowercased()
        let transportType = try mapTransport(net)
        let hostHeader = string("host")
        let rawPath = string("path")
        let serviceName = string("serviceName") ?? (transportType == .grpc ? rawPath : nil)
        let rawHeaderType = string("type")?.lowercased()
        let headerType: String? = (transportType == .tcp && rawHeaderType != nil && rawHeaderType != "none")
            ? rawHeaderType : nil
        let mode = string("mode")
        let authority = string("authority") ?? (transportType == .grpc ? hostHeader : nil)

        let transport = XrayTransportConfig(type: transportType,
                                            host: hostHeader,
                                            path: rawPath,
                                            headerType: headerType,
                                            serviceName: serviceName,
                                            mode: mode,
                                            authority: authority)

        var alpn: [String] = []
        if let alpnString = dict["alpn"] as? String {
            alpn = alpnString.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        } else if let alpnArray = dict["alpn"] as? [String] {
            alpn = alpnArray.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        let tlsConfig = XrayTLSConfig(serverName: string("sni", "serverName", "peer"),
                                      alpn: alpn,
                                      fingerprint: string("fp", "fingerprint"),
                                      allowInsecure: boolValue("allowInsecure", "insecure"),
                                      publicKey: string("pbk", "publicKey"),
                                      shortId: string("sid", "shortId"),
                                      spiderX: string("spx", "spiderX"))
        if security == .reality && (tlsConfig.publicKey ?? "").isEmpty {
            throw XrayParseError.missingField("pbk")
        }

        let name = fragmentName(fragment) ?? string("ps", "remarks", "name") ?? "\(host):\(rawPort)"
        return XrayProfile(name: name,
                           protocol: .vmess,
                           host: host,
                           port: rawPort,
                           userId: userId,
                           alterId: alterId,
                           encryption: cipher,
                           transport: transport,
                           security: security,
                           tls: tlsConfig,
                           sourceURI: source)
    }

    // MARK: Parsing helpers

    private static func splitURI(_ rest: String) -> (body: String, query: String, fragment: String?) {
        var body = rest
        var fragment: String?
        if let hash = body.firstIndex(of: "#") {
            fragment = String(body[body.index(after: hash)...])
            body = String(body[..<hash])
        }
        var query = ""
        if let question = body.firstIndex(of: "?") {
            query = String(body[body.index(after: question)...])
            body = String(body[..<question])
        }
        return (body, query, fragment)
    }

    private static func splitUserInfo(_ base: String) -> (userinfo: String?, hostPort: String) {
        if let at = base.lastIndex(of: "@") {
            let userinfo = String(base[..<at])
            let hostPort = String(base[base.index(after: at)...])
            return (userinfo.isEmpty ? nil : userinfo, hostPort)
        }
        return (nil, base)
    }

    private static func parseHostPort(_ input: String) throws -> (host: String, port: Int) {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw XrayParseError.missingField("host") }

        if text.hasPrefix("[") {
            guard let close = text.firstIndex(of: "]") else {
                throw XrayParseError.malformedURI("unterminated IPv6 address")
            }
            let host = String(text[text.index(after: text.startIndex)..<close])
            let tail = text[text.index(after: close)...]
            guard tail.first == ":" else { throw XrayParseError.missingField("port") }
            var portRaw = String(tail.dropFirst())
            if let slash = portRaw.firstIndex(of: "/") {
                portRaw = String(portRaw[..<slash])
            }
            if portRaw.isEmpty { throw XrayParseError.missingField("port") }
            guard let port = parsePort(portRaw) else { throw XrayParseError.invalidPort }
            guard !host.isEmpty else { throw XrayParseError.missingField("host") }
            return (host, port)
        }

        if let slash = text.firstIndex(of: "/") {
            text = String(text[..<slash])
        }
        guard let colon = text.lastIndex(of: ":") else {
            if text.isEmpty { throw XrayParseError.missingField("host") }
            throw XrayParseError.missingField("port")
        }
        let rawHost = String(text[..<colon])
        let portRaw = String(text[text.index(after: colon)...])
        let host = percentDecode(rawHost, plusAsSpace: false).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { throw XrayParseError.missingField("host") }
        if portRaw.isEmpty { throw XrayParseError.missingField("port") }
        guard let port = parsePort(portRaw) else { throw XrayParseError.invalidPort }
        return (host, port)
    }

    private static func parsePort(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = Int(trimmed), (1...65535).contains(port) else { return nil }
        return port
    }

    private static func parseUserPass(_ rawUserInfo: String?) -> (username: String?, password: String?) {
        guard let rawUserInfo, !rawUserInfo.isEmpty else { return (nil, nil) }
        if let colon = rawUserInfo.firstIndex(of: ":") {
            let rawUser = String(rawUserInfo[..<colon])
            let rawPass = String(rawUserInfo[rawUserInfo.index(after: colon)...])
            let user = percentDecode(rawUser, plusAsSpace: false)
            let pass = percentDecode(rawPass, plusAsSpace: false)
            return (user.isEmpty ? nil : user, pass.isEmpty ? nil : pass)
        }
        let user = percentDecode(rawUserInfo, plusAsSpace: false)
        return (user.isEmpty ? nil : user, nil)
    }

    private static func parseQuery(_ raw: String) -> [String: String] {
        var result: [String: String] = [:]
        guard !raw.isEmpty else { return result }
        for pair in raw.split(separator: "&", omittingEmptySubsequences: true) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let rawKey = String(parts[0])
            let rawValue = parts.count > 1 ? String(parts[1]) : ""
            let key = percentDecode(rawKey, plusAsSpace: true).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty else { continue }
            result[key] = percentDecode(rawValue, plusAsSpace: true)
        }
        return result
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func fragmentName(_ fragment: String?) -> String? {
        guard let fragment else { return nil }
        let decoded = percentDecode(fragment, plusAsSpace: true).trimmingCharacters(in: .whitespacesAndNewlines)
        return decoded.isEmpty ? nil : decoded
    }

    private static func parseSecurity(_ raw: String?, default defaultValue: XraySecurity) throws -> XraySecurity {
        guard let value = nonEmpty(raw)?.lowercased() else { return defaultValue }
        switch value {
        case "none", "":
            return .none
        case "tls", "xtls":
            return .tls
        case "reality":
            return .reality
        default:
            throw XrayParseError.unsupportedSecurity(value)
        }
    }

    private static func mapTransport(_ raw: String) throws -> XrayTransport {
        switch raw.lowercased() {
        case "tcp", "raw", "":
            return .tcp
        case "ws", "websocket":
            return .ws
        case "grpc":
            return .grpc
        case "httpupgrade":
            return .httpupgrade
        case "xhttp", "splithttp":
            return .xhttp
        default:
            throw XrayParseError.unsupportedTransport(raw)
        }
    }

    private static func parseTransport(_ q: [String: String]) throws -> XrayTransportConfig {
        let rawType = nonEmpty(q["type"]) ?? nonEmpty(q["network"]) ?? "tcp"
        let type = try mapTransport(rawType)
        let host = nonEmpty(q["host"])
        let path = nonEmpty(q["path"])
        let rawHeaderType = nonEmpty(q["headertype"])?.lowercased()
        let headerType: String? = (type == .tcp && rawHeaderType != nil && rawHeaderType != "none") ? rawHeaderType : nil
        let serviceName = nonEmpty(q["servicename"])
        let mode = nonEmpty(q["mode"])
        let authority = nonEmpty(q["authority"])
        return XrayTransportConfig(type: type,
                                   host: host,
                                   path: path,
                                   headerType: headerType,
                                   serviceName: serviceName,
                                   mode: mode,
                                   authority: authority)
    }

    private static func parseTLS(_ q: [String: String], security: XraySecurity) -> XrayTLSConfig {
        let serverName = nonEmpty(q["sni"]) ?? nonEmpty(q["peer"]) ?? nonEmpty(q["servername"])
        var alpn: [String] = []
        if let raw = nonEmpty(q["alpn"]) {
            alpn = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        let fingerprint = nonEmpty(q["fp"]) ?? nonEmpty(q["fingerprint"])
        let allowInsecureRaw = nonEmpty(q["allowinsecure"]) ?? nonEmpty(q["insecure"]) ?? nonEmpty(q["allow_insecure"])
        let allowInsecure: Bool
        if let raw = allowInsecureRaw?.lowercased() {
            allowInsecure = ["1", "true", "yes", "on"].contains(raw)
        } else {
            allowInsecure = false
        }
        let publicKey = nonEmpty(q["pbk"]) ?? nonEmpty(q["publickey"])
        let shortId = (q["sid"] ?? q["shortid"]).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let spiderX = nonEmpty(q["spx"]) ?? nonEmpty(q["spiderx"])
        return XrayTLSConfig(serverName: serverName,
                             alpn: alpn,
                             fingerprint: fingerprint,
                             allowInsecure: allowInsecure,
                             publicKey: publicKey,
                             shortId: shortId,
                             spiderX: spiderX)
    }

    // MARK: Decoding helpers

    private static func percentDecode(_ raw: String, plusAsSpace: Bool) -> String {
        let bytes = Array(raw.utf8)
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == 0x25, index + 2 < bytes.count,
               let hi = hexValue(bytes[index + 1]),
               let lo = hexValue(bytes[index + 2]) {
                output.append((hi << 4) | lo)
                index += 3
            } else if byte == 0x2B && plusAsSpace {
                output.append(0x20)
                index += 1
            } else {
                output.append(byte)
                index += 1
            }
        }
        return String(bytes: output, encoding: .utf8) ?? raw
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30
        case 0x41...0x46: return byte - 0x41 + 10
        case 0x61...0x66: return byte - 0x61 + 10
        default: return nil
        }
    }

    private static func decodeBase64Flexible(_ raw: String) -> Data? {
        var text = raw.filter { !$0.isWhitespace }
        guard !text.isEmpty else { return nil }
        text = text
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while text.hasSuffix("=") { text.removeLast() }
        let remainder = text.count % 4
        if remainder == 1 { return nil }
        if remainder > 0 {
            text += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: text)
    }
}
