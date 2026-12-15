import Foundation

// MARK: - Subscription formatting

enum XrayFormatting {
    static func size(_ bytes: Int64) -> String {
        let clamped = max(0, bytes)
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(clamped)
        var index = 0
        while value >= 1024 && index < units.count - 1 {
            value /= 1024
            index += 1
        }
        return String(format: index == 0 ? "%.0f %@" : "%.1f %@", value, units[index])
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        let days = total / 86400
        let hours = (total % 86400) / 3600
        let minutes = (total % 3600) / 60
        let remainingSeconds = total % 60
        if days > 0 {
            return hours > 0 ? "\(days)d \(hours)h" : "\(days)d"
        }
        if hours > 0 {
            return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        }
        if minutes > 0 {
            return "\(minutes)m"
        }
        return "\(remainingSeconds)s"
    }

    static func trafficLine(for info: XraySubscriptionUserInfo?) -> String? {
        guard let info else { return nil }
        if let total = info.total, total == 0 {
            if let used = info.used { return "Used \(size(used)) · Unlimited" }
            return "Unlimited"
        }
        if let used = info.used, let total = info.total {
            var line = "Used \(size(used)) of \(size(total))"
            if let remaining = info.remaining {
                line += " · \(size(remaining)) left"
            }
            return line
        }
        if let used = info.used {
            return "Used \(size(used))"
        }
        if let total = info.total {
            return "Total \(size(total))"
        }
        return nil
    }

    static func expiryLine(for info: XraySubscriptionUserInfo?, now: Date = Date()) -> String? {
        guard let info else { return nil }
        guard let expire = info.expire, expire > 0 else { return "No expiry date" }
        let expiryDate = Date(timeIntervalSince1970: TimeInterval(expire))
        let interval = expiryDate.timeIntervalSince(now)
        if interval <= 0 {
            let elapsed = -interval
            return elapsed < 60 ? "Expired just now" : "Expired \(duration(elapsed)) ago"
        }
        return "Expires in \(duration(interval))"
    }

    static func summaryLines(for info: XraySubscriptionUserInfo?, now: Date = Date()) -> [String] {
        guard let info else { return [] }
        var lines: [String] = []
        if let traffic = trafficLine(for: info) { lines.append(traffic) }
        if let expiry = expiryLine(for: info, now: now) { lines.append(expiry) }
        return lines
    }

    static func updatedLine(for date: Date?, now: Date = Date()) -> String {
        guard let date else { return "Never updated" }
        let elapsed = max(0, now.timeIntervalSince(date))
        if elapsed < 60 { return "Updated just now" }
        return "Updated \(duration(elapsed)) ago"
    }
}

// MARK: - Subscription auto-update policy

enum XrayAutoUpdatePolicy {
    static let minimumInterval: TimeInterval = 5 * 60
    static let defaultInterval: TimeInterval = 24 * 60 * 60
    static let intervalOptions: [TimeInterval] = [300, 900, 3600, 21600, 43200, 86400]

    static func effectiveInterval(_ stored: TimeInterval) -> TimeInterval {
        guard stored.isFinite, stored > 0 else { return defaultInterval }
        return max(minimumInterval, stored)
    }

    static func normalizedInterval(_ requested: TimeInterval) -> TimeInterval {
        effectiveInterval(requested)
    }

    static func isDue(_ subscription: XraySubscription, now: Date = Date(), lastAttempt: Date? = nil) -> Bool {
        guard let url = subscription.url?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty else {
            return false
        }
        let interval = effectiveInterval(subscription.updateInterval)
        let lastUpdate = subscription.updatedAt ?? .distantPast
        let lastTry = lastAttempt ?? .distantPast
        let lastActivity = max(lastUpdate, lastTry)
        // After a failed refresh retry sooner (5 minutes) instead of waiting a
        // full 24h interval; successful refreshes keep the configured interval.
        let failedAttempt = lastTry > lastUpdate
        let delay = failedAttempt ? min(minimumInterval, interval) : interval
        return now.timeIntervalSince(lastActivity) >= delay
    }

    static func dueSubscriptions(in subscriptions: [XraySubscription],
                                 now: Date = Date(),
                                 lastAttempts: [String: Date] = [:]) -> [XraySubscription] {
        subscriptions.filter { isDue($0, now: now, lastAttempt: lastAttempts[$0.id]) }
    }

    static func intervalLabel(_ seconds: TimeInterval) -> String {
        let effective = effectiveInterval(seconds)
        if effective < 3600 { return "\(Int(effective / 60)) min" }
        let hours = Int(effective / 3600)
        return hours == 1 ? "1 hour" : "\(hours) hours"
    }
}

// MARK: - Server row presentation, search and sort

enum XraySortOrder: String, CaseIterable, Identifiable {
    case name = "name"
    case protocolName = "protocol"
    case subscription = "subscription"
    case ping = "ping"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .name: return "Name"
        case .protocolName: return "Protocol"
        case .subscription: return "Subscription"
        case .ping: return "Ping"
        }
    }
}

struct XrayServerRow: Identifiable, Equatable {
    enum Kind: String {
        case profile
        case importedConfig
    }

    let id: String
    let kind: Kind
    let name: String
    let protocolLabel: String
    let endpoint: String
    let securityTransport: String
    let subscriptionID: String?
    let subscriptionName: String
    let tags: [String]
    let pingResult: XrayPingResult?

    var isImportedConfig: Bool { kind == .importedConfig }

    var searchText: String {
        [name, protocolLabel, endpoint, securityTransport, subscriptionName, tags.joined(separator: " ")]
            .joined(separator: " ")
    }
}

extension XrayServerRow: CustomStringConvertible, CustomDebugStringConvertible {
    var description: String {
        "XrayServerRow(name: \(name), protocol: \(protocolLabel), endpoint: \(endpoint), subscription: \(subscriptionName))"
    }
    var debugDescription: String { description }
}

func xrayProtocolLabel(_ value: XrayProtocol) -> String {
    switch value {
    case .vless: return "VLESS"
    case .vmess: return "VMess"
    case .trojan: return "Trojan"
    case .shadowsocks: return "Shadowsocks"
    case .hysteria2: return "Hysteria2"
    case .socks: return "SOCKS"
    case .http: return "HTTP"
    }
}

func xraySecurityLabel(_ value: XraySecurity) -> String {
    switch value {
    case .none: return "None"
    case .tls: return "TLS"
    case .reality: return "REALITY"
    }
}

func xrayTransportLabel(_ value: XrayTransport) -> String {
    switch value {
    case .tcp: return "TCP"
    case .ws: return "WS"
    case .grpc: return "gRPC"
    case .httpupgrade: return "HTTPUpgrade"
    case .xhttp: return "XHTTP"
    }
}

func xrayEndpointLabel(host: String, port: Int) -> String {
    if host.contains(":") && !host.hasPrefix("[") {
        return "[\(host)]:\(port)"
    }
    return "\(host):\(port)"
}

func xrayServerRows(from data: XrayStoreData,
                    query: String = "",
                    sort: XraySortOrder = .name,
                    pingResults: [String: XrayPingResult] = [:]) -> [XrayServerRow] {
    var rows: [XrayServerRow] = []

    for profile in data.allProfiles {
        rows.append(XrayServerRow(
            id: profile.id,
            kind: .profile,
            name: profile.displayName,
            protocolLabel: xrayProtocolLabel(profile.protocol),
            endpoint: xrayEndpointLabel(host: profile.host, port: profile.port),
            securityTransport: "\(xraySecurityLabel(profile.security)) · \(xrayTransportLabel(profile.transport.type))",
            subscriptionID: profile.subscriptionID,
            subscriptionName: data.subscriptionName(for: profile.subscriptionID),
            tags: profile.tags,
            pingResult: pingResults[profile.id]
        ))
    }

    for config in data.allImportedConfigs {
        let trimmedName = config.name.trimmingCharacters(in: .whitespacesAndNewlines)
        rows.append(XrayServerRow(
            id: config.id,
            kind: .importedConfig,
            name: trimmedName.isEmpty ? "Imported Xray config" : trimmedName,
            protocolLabel: "JSON",
            endpoint: "Pass-through",
            securityTransport: config.isFullConfig ? "Full JSON config" : "Partial JSON config",
            subscriptionID: config.subscriptionID,
            subscriptionName: data.subscriptionName(for: config.subscriptionID),
            tags: config.tags,
            pingResult: pingResults[config.id]
        ))
    }

    let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedQuery.isEmpty {
        rows = rows.filter { $0.searchText.localizedCaseInsensitiveContains(trimmedQuery) }
    }

    func compareNames(_ lhs: XrayServerRow, _ rhs: XrayServerRow) -> Bool {
        let ordered = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
        if ordered != .orderedSame { return ordered == .orderedAscending }
        return lhs.id < rhs.id
    }

    switch sort {
    case .name:
        rows.sort(by: compareNames)
    case .protocolName:
        rows.sort { lhs, rhs in
            let ordered = lhs.protocolLabel.localizedCaseInsensitiveCompare(rhs.protocolLabel)
            if ordered != .orderedSame { return ordered == .orderedAscending }
            return compareNames(lhs, rhs)
        }
    case .subscription:
        rows.sort { lhs, rhs in
            let ordered = lhs.subscriptionName.localizedCaseInsensitiveCompare(rhs.subscriptionName)
            if ordered != .orderedSame { return ordered == .orderedAscending }
            return compareNames(lhs, rhs)
        }
    case .ping:
        func rank(_ result: XrayPingResult?) -> Int {
            guard let result else { return 4 }
            switch result.state {
            case .success: return 0
            case .pending: return 1
            case .failure: return 2
            case .cancelled: return 3
            }
        }
        rows.sort { lhs, rhs in
            let leftRank = rank(lhs.pingResult)
            let rightRank = rank(rhs.pingResult)
            if leftRank != rightRank { return leftRank < rightRank }
            if let leftLatency = lhs.pingResult?.latencyMs,
               let rightLatency = rhs.pingResult?.latencyMs,
               leftLatency != rightLatency {
                return leftLatency < rightLatency
            }
            return compareNames(lhs, rhs)
        }
    }

    return rows
}

// MARK: - Config import

struct XrayImportResult: Equatable {
    var profiles: [XrayProfile]
    var importedConfigs: [XrayImportedConfig]
    var skipped: Int

    var totalCount: Int { profiles.count + importedConfigs.count }

    var summary: String {
        var parts: [String] = []
        if !profiles.isEmpty {
            parts.append("Imported \(profiles.count) server\(profiles.count == 1 ? "" : "s")")
        }
        if !importedConfigs.isEmpty {
            parts.append("Imported \(importedConfigs.count) JSON config\(importedConfigs.count == 1 ? "" : "s")")
        }
        if parts.isEmpty {
            parts.append("Nothing imported")
        }
        var line = parts.joined(separator: ", ")
        if skipped > 0 {
            line += ", skipped \(skipped) invalid line\(skipped == 1 ? "" : "s")"
        }
        return line
    }
}

enum XrayImportError: Error, Equatable, LocalizedError, CustomStringConvertible {
    case emptyInput
    case noValidEntries(String)
    case parseFailed(String)
    case fileReadFailed(String)

    var errorDescription: String? { description }

    var description: String {
        switch self {
        case .emptyInput:
            return "Nothing to import"
        case .noValidEntries(let reason):
            return "No valid entries found: \(reason)"
        case .parseFailed(let reason):
            return "Import failed: \(reason)"
        case .fileReadFailed(let reason):
            return "Could not read file: \(reason)"
        }
    }
}

enum XrayImporter {
    static func importText(_ text: String, name: String? = nil) throws -> XrayImportResult {
        let cleaned = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw XrayImportError.emptyInput }
        let data = Data(trimmed.utf8)

        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            do {
                let imported = try XrayParser.parseImportedJSON(data, name: name)
                return XrayImportResult(profiles: [], importedConfigs: imported, skipped: 0)
            } catch {
                if trimmed.hasPrefix("[") {
                    if let subscription = try? XrayParser.parseSubscription(data: data,
                                                                            name: name ?? "Imported") {
                        if !subscription.profiles.isEmpty || !subscription.importedConfigs.isEmpty {
                            return XrayImportResult(profiles: subscription.profiles,
                                                    importedConfigs: subscription.importedConfigs,
                                                    skipped: subscription.skippedEntries)
                        }
                    }
                }
                throw XrayImportError.parseFailed(error.localizedDescription)
            }
        }

        // Base64 URI-list payloads are supported through the shared parser.
        if !trimmed.contains("://") {
            if let subscription = try? XrayParser.parseSubscription(data: data, name: name ?? "Imported"),
               !subscription.profiles.isEmpty || !subscription.importedConfigs.isEmpty {
                return XrayImportResult(profiles: subscription.profiles,
                                        importedConfigs: subscription.importedConfigs,
                                        skipped: subscription.skippedEntries)
            }
        }

        let lines = trimmed.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        guard !lines.isEmpty else { throw XrayImportError.emptyInput }

        if lines.count == 1 {
            do {
                let profile = try XrayParser.parseURI(lines[0])
                return XrayImportResult(profiles: [profile], importedConfigs: [], skipped: 0)
            } catch let error as XrayParseError {
                throw XrayImportError.parseFailed(error.description)
            }
        }

        var profiles: [XrayProfile] = []
        var skipped = 0
        var firstError: String?
        for line in lines {
            do {
                profiles.append(try XrayParser.parseURI(line))
            } catch {
                skipped += 1
                if firstError == nil {
                    firstError = error.localizedDescription
                }
            }
        }
        guard !profiles.isEmpty else {
            throw XrayImportError.noValidEntries(firstError ?? "expected share URIs")
        }
        return XrayImportResult(profiles: profiles, importedConfigs: [], skipped: skipped)
    }

    static func importFile(at url: URL) throws -> XrayImportResult {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw XrayImportError.fileReadFailed(url.lastPathComponent)
        }
        guard data.count <= 16 * 1024 * 1024 else {
            throw XrayImportError.fileReadFailed("file is too large")
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw XrayImportError.fileReadFailed("file is not UTF-8 text")
        }
        let defaultName = url.deletingPathExtension().lastPathComponent
        return try importText(text, name: defaultName.isEmpty ? nil : defaultName)
    }
}
