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

// MARK: - Subscription row presentation helpers

/// Compact auto-update tag shown in a subscription header (`12h`, `30m`).
func xrayAutoUpdateShortLabel(_ seconds: TimeInterval) -> String {
    let effective = XrayAutoUpdatePolicy.effectiveInterval(seconds)
    if effective < 3600 { return "\(Int(effective / 60))m" }
    return "\(Int(effective / 3600))h"
}

/// Second line of a subscription card header: traffic, expiry and update age.
/// Returns nil when the subscription has neither metadata nor an update time.
func xraySubscriptionMetaLine(for subscription: XraySubscription,
                              now: Date = Date()) -> String? {
    guard subscription.userInfo != nil || subscription.updatedAt != nil else { return nil }
    var parts: [String] = []
    if let traffic = XrayFormatting.trafficLine(for: subscription.userInfo) {
        parts.append(traffic)
    }
    if let expiry = XrayFormatting.expiryLine(for: subscription.userInfo, now: now) {
        parts.append(expiry)
    }
    parts.append(XrayFormatting.updatedLine(for: subscription.updatedAt, now: now))
    return parts.joined(separator: " · ")
}

/// Lines shown in the contextual Subscription Info card for the selected server.
func xraySubscriptionDetailLines(for subscription: XraySubscription,
                                 now: Date = Date()) -> [String] {
    var lines = XrayFormatting.summaryLines(for: subscription.userInfo, now: now)
    lines.append(XrayFormatting.updatedLine(for: subscription.updatedAt, now: now))
    return lines
}

/// Compact metadata line under a server row title: protocol, security/transport
/// and endpoint (imported JSON configs omit the pass-through endpoint).
func xrayRowMetadataLine(_ row: XrayServerRow) -> String {
    if row.isImportedConfig {
        return "\(row.protocolLabel) · \(row.securityTransport)"
    }
    return "\(row.protocolLabel) · \(row.securityTransport) · \(row.endpoint)"
}

// MARK: - Server copy helpers (shared by rows, menus and details)

/// The share URI stored on a profile, trimmed, or nil when unavailable.
func xrayServerShareText(_ target: XrayConfigTarget) -> String? {
    switch target {
    case .profile(let profile):
        guard let uri = profile.sourceURI?.trimmingCharacters(in: .whitespacesAndNewlines),
              !uri.isEmpty else { return nil }
        return uri
    case .importedConfig:
        return nil
    }
}

/// The `host:port` endpoint of a profile, or nil for pass-through JSON configs.
func xrayServerEndpointText(_ target: XrayConfigTarget) -> String? {
    switch target {
    case .profile(let profile):
        return xrayEndpointLabel(host: profile.host, port: profile.port)
    case .importedConfig:
        return nil
    }
}

/// Generated Xray JSON for a profile, or the raw pass-through JSON for an
/// imported config. Never logs or redacts: callers copy it to the pasteboard.
func xrayServerJSONConfigText(_ target: XrayConfigTarget,
                              options: XrayBuildOptions = XrayManager.makeBuildOptions()) -> String? {
    switch target {
    case .profile(let profile):
        return try? XrayConfigBuilder.buildString(profile: profile, options: options)
    case .importedConfig(let config):
        return try? XrayConfigBuilder.buildString(importedConfig: config)
    }
}

/// Subscription owning a profile or imported config, or nil for manual entries.
func xrayServerSubscriptionID(_ target: XrayConfigTarget) -> String? {
    switch target {
    case .profile(let profile): return profile.subscriptionID
    case .importedConfig(let config): return config.subscriptionID
    }
}

// MARK: - Latency tone

/// Pure latency buckets used for quick-ping pills and detail rows.
enum XrayLatencyTone: Equatable {
    case good
    case fair
    case slow
    case bad
    case neutral
}

func xrayLatencyTone(for result: XrayPingResult?) -> XrayLatencyTone {
    guard let result else { return .neutral }
    switch result.state {
    case .success:
        guard let latency = result.latencyMs else { return .good }
        if latency < 120 { return .good }
        if latency < 250 { return .fair }
        if latency <= 500 { return .slow }
        return .bad
    case .failure:
        return .bad
    case .pending, .cancelled:
        return .neutral
    }
}

/// Text inside the quick-ping pill. Failures/cancellations read as `n/a`.
func xrayLatencyPillLabel(for result: XrayPingResult?) -> String {
    guard let result else { return "n/a" }
    switch result.state {
    case .success:
        if let latency = result.latencyMs { return "\(latency) ms" }
        return "OK"
    case .failure, .cancelled:
        return "n/a"
    case .pending:
        return "…"
    }
}

/// Relative age of a ping result (e.g. `just now`, `3m ago`).
func xrayPingAgeLabel(for date: Date?, now: Date = Date()) -> String? {
    guard let date else { return nil }
    let elapsed = max(0, now.timeIntervalSince(date))
    if elapsed < 60 { return "just now" }
    return "\(XrayFormatting.duration(elapsed)) ago"
}

// MARK: - Subscription auto-update policy

enum XrayAutoUpdatePolicy {
    static let minimumInterval: TimeInterval = 5 * 60
    static let defaultInterval: TimeInterval = 24 * 60 * 60
    static let intervalOptions: [TimeInterval] = [300, 900, 3600, 21600, 43200, 86400]
    /// Compact options shown in the per-subscription section menu (`Manual` is
    /// represented by `isAutoUpdateEnabled == false`).
    static let menuIntervalOptions: [TimeInterval] = [3600, 21600, 43200, 86400]

    static func effectiveInterval(_ stored: TimeInterval) -> TimeInterval {
        guard stored.isFinite, stored > 0 else { return defaultInterval }
        return max(minimumInterval, stored)
    }

    static func normalizedInterval(_ requested: TimeInterval) -> TimeInterval {
        effectiveInterval(requested)
    }

    static func isDue(_ subscription: XraySubscription, now: Date = Date(), lastAttempt: Date? = nil) -> Bool {
        guard subscription.isAutoUpdateEnabled else { return false }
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
    /// Keep servers exactly as they appear in each subscription (no sorting).
    case defaultOrder = "default"
    case ping = "ping"
    case name = "name"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .defaultOrder: return "Default"
        case .ping: return "Ping"
        case .name: return "Name"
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

func xrayProfileRow(_ profile: XrayProfile,
                    subscriptionName: String,
                    pingResults: [String: XrayPingResult]) -> XrayServerRow {
    XrayServerRow(
        id: profile.id,
        kind: .profile,
        name: profile.displayName,
        protocolLabel: xrayProtocolLabel(profile.protocol),
        endpoint: xrayEndpointLabel(host: profile.host, port: profile.port),
        securityTransport: "\(xraySecurityLabel(profile.security)) · \(xrayTransportLabel(profile.transport.type))",
        subscriptionID: profile.subscriptionID,
        subscriptionName: subscriptionName,
        tags: profile.tags,
        pingResult: pingResults[profile.id]
    )
}

func xrayImportedConfigRow(_ config: XrayImportedConfig,
                           subscriptionName: String,
                           pingResults: [String: XrayPingResult]) -> XrayServerRow {
    let trimmedName = config.name.trimmingCharacters(in: .whitespacesAndNewlines)
    return XrayServerRow(
        id: config.id,
        kind: .importedConfig,
        name: trimmedName.isEmpty ? "Imported Xray config" : trimmedName,
        protocolLabel: "JSON",
        endpoint: "Pass-through",
        securityTransport: config.isFullConfig ? "Full JSON config" : "Partial JSON config",
        subscriptionID: config.subscriptionID,
        subscriptionName: subscriptionName,
        tags: config.tags,
        pingResult: pingResults[config.id]
    )
}

private func xrayCompareNames(_ lhs: XrayServerRow, _ rhs: XrayServerRow) -> Bool {
    let ordered = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
    if ordered != .orderedSame { return ordered == .orderedAscending }
    return lhs.id < rhs.id
}

/// Applies the selected sort. `.defaultOrder` deliberately leaves the input
/// order untouched so each subscription keeps its original server order.
func xraySortedRows(_ rows: [XrayServerRow], sort: XraySortOrder) -> [XrayServerRow] {
    var sorted = rows
    switch sort {
    case .defaultOrder:
        break
    case .name:
        sorted.sort(by: xrayCompareNames)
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
        sorted.sort { lhs, rhs in
            let leftRank = rank(lhs.pingResult)
            let rightRank = rank(rhs.pingResult)
            if leftRank != rightRank { return leftRank < rightRank }
            if let leftLatency = lhs.pingResult?.latencyMs,
               let rightLatency = rhs.pingResult?.latencyMs,
               leftLatency != rightLatency {
                return leftLatency < rightLatency
            }
            return xrayCompareNames(lhs, rhs)
        }
    }
    return sorted
}

func xrayServerRows(from data: XrayStoreData,
                    query: String = "",
                    sort: XraySortOrder = .defaultOrder,
                    pingResults: [String: XrayPingResult] = [:]) -> [XrayServerRow] {
    var rows: [XrayServerRow] = []

    for profile in data.allProfiles {
        rows.append(xrayProfileRow(profile,
                                   subscriptionName: data.subscriptionName(for: profile.subscriptionID),
                                   pingResults: pingResults))
    }
    for config in data.allImportedConfigs {
        rows.append(xrayImportedConfigRow(config,
                                          subscriptionName: data.subscriptionName(for: config.subscriptionID),
                                          pingResults: pingResults))
    }

    let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedQuery.isEmpty {
        rows = rows.filter { $0.searchText.localizedCaseInsensitiveContains(trimmedQuery) }
    }

    return xraySortedRows(rows, sort: sort)
}

// MARK: - Subscription-grouped server sections

/// One group of servers: either a single subscription or the manual/imported
/// bucket. Sections never group by country or flag emoji.
struct XrayServerSection: Identifiable, Equatable {
    let id: String
    let title: String
    let subscription: XraySubscription?
    let rows: [XrayServerRow]

    var isImported: Bool { subscription == nil }
    var isFavorites: Bool { id == "__favorites__" }
}

/// Pinned subscriptions sort above unpinned ones while preserving the
/// original store order within each group.
func xrayOrderedSubscriptions(_ subscriptions: [XraySubscription]) -> [XraySubscription] {
    subscriptions.enumerated()
        .sorted { lhs, rhs in
            if lhs.element.isPinned != rhs.element.isPinned { return lhs.element.isPinned }
            return lhs.offset < rhs.offset
        }
        .map(\.element)
}

/// IDs of every profile and imported JSON config belonging to one subscription.
func xraySubscriptionTargetIDs(from data: XrayStoreData, subscriptionID: String) -> [String] {
    guard let subscription = data.subscriptions.first(where: { $0.id == subscriptionID }) else { return [] }
    return subscription.profiles.map(\.id) + subscription.importedConfigs.map(\.id)
}

/// IDs of favorited profiles/configs that still exist in the store, in
/// favorite order, used by the menu bar's "Ping Favorites" action.
func xrayFavoritePingTargets(from data: XrayStoreData) -> [String] {
    let existing = Set(data.allProfiles.map(\.id) + data.allImportedConfigs.map(\.id))
    var seen = Set<String>()
    return data.favoriteProfileIDs.filter { existing.contains($0) && seen.insert($0).inserted }
}

// MARK: - Menu bar header helpers

/// Collapses whitespace/newlines to a single line and truncates long values
/// with an ellipsis so menu bar headers and items stay compact.
func xrayMenuTruncatedText(_ text: String, maxLength: Int) -> String {
    let singleLine = text
        .split(whereSeparator: \.isNewline)
        .joined(separator: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard maxLength > 1, singleLine.count > maxLength else { return singleLine }
    return String(singleLine.prefix(maxLength - 1)) + "…"
}

/// Subtitle for the big Xray header row directly beneath Tailbar in the
/// status menu. Pure and deterministic for self-tests.
func xrayMenuHeaderSubtitle(presentation: XrayPresentation,
                            activeName: String?,
                            pingResult: XrayPingResult?) -> String {
    let trimmedName = activeName?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let name = trimmedName.isEmpty ? "" : xrayMenuTruncatedText(trimmedName, maxLength: 32)
    switch presentation.state {
    case .running:
        var parts = ["Running"]
        if !name.isEmpty { parts.append(name) }
        if let pingResult {
            parts.append(XrayPingFormatting.shortLabel(for: pingResult))
        }
        return parts.joined(separator: " · ")
    case .starting:
        return name.isEmpty ? "Starting…" : "Starting… · \(name)"
    case .failed:
        let rawError = presentation.lastError?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let shortError = rawError.isEmpty ? "" : xrayMenuTruncatedText(rawError, maxLength: 34)
        let detail = !shortError.isEmpty ? shortError : name
        return detail.isEmpty ? "Failed" : "Failed · \(detail)"
    case .disabled:
        return name.isEmpty ? "Off · No server selected" : "Off · \(name)"
    }
}

/// The URL copied by the subscription menu's Copy URL action, or nil when no
/// URL is stored. Trims surrounding whitespace and never logs the token.
func xraySubscriptionCopyText(_ subscription: XraySubscription) -> String? {
    guard let url = subscription.url?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty else {
        return nil
    }
    return url
}

func xrayServerSections(from data: XrayStoreData,
                        query: String = "",
                        sort: XraySortOrder = .defaultOrder,
                        pingResults: [String: XrayPingResult] = [:]) -> [XrayServerSection] {
    let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)

    func matchingRows(profiles: [XrayProfile],
                      configs: [XrayImportedConfig],
                      subscriptionName: String) -> [XrayServerRow] {
        var rows = profiles.map {
            xrayProfileRow($0, subscriptionName: subscriptionName, pingResults: pingResults)
        }
        rows += configs.map {
            xrayImportedConfigRow($0, subscriptionName: subscriptionName, pingResults: pingResults)
        }
        if !trimmedQuery.isEmpty {
            rows = rows.filter { $0.searchText.localizedCaseInsensitiveContains(trimmedQuery) }
        }
        return xraySortedRows(rows, sort: sort)
    }

    var sections: [XrayServerSection] = []

    // Favorites appear above every subscription (and above pinned
    // subscriptions), filtered by the current query and sorted with the list.
    let favoriteIDs = Set(data.favoriteProfileIDs)
    if !favoriteIDs.isEmpty {
        var favoriteRows: [XrayServerRow] = []
        for subscription in data.subscriptions {
            for profile in subscription.profiles where favoriteIDs.contains(profile.id) {
                favoriteRows.append(xrayProfileRow(profile,
                                                   subscriptionName: subscription.name,
                                                   pingResults: pingResults))
            }
            for config in subscription.importedConfigs where favoriteIDs.contains(config.id) {
                favoriteRows.append(xrayImportedConfigRow(config,
                                                          subscriptionName: subscription.name,
                                                          pingResults: pingResults))
            }
        }
        for profile in data.profiles where favoriteIDs.contains(profile.id) {
            favoriteRows.append(xrayProfileRow(profile,
                                               subscriptionName: "Manual",
                                               pingResults: pingResults))
        }
        for config in data.importedConfigs where favoriteIDs.contains(config.id) {
            favoriteRows.append(xrayImportedConfigRow(config,
                                                      subscriptionName: "Manual",
                                                      pingResults: pingResults))
        }
        if !trimmedQuery.isEmpty {
            favoriteRows = favoriteRows.filter { $0.searchText.localizedCaseInsensitiveContains(trimmedQuery) }
        }
        favoriteRows = xraySortedRows(favoriteRows, sort: sort)
        if !favoriteRows.isEmpty {
            sections.append(XrayServerSection(id: "__favorites__",
                                              title: "Favorites",
                                              subscription: nil,
                                              rows: favoriteRows))
        }
    }

    for subscription in xrayOrderedSubscriptions(data.subscriptions) {
        let rows = matchingRows(profiles: subscription.profiles,
                                configs: subscription.importedConfigs,
                                subscriptionName: subscription.name)
        guard !rows.isEmpty else { continue }
        sections.append(XrayServerSection(id: subscription.id,
                                          title: subscription.name,
                                          subscription: subscription,
                                          rows: rows))
    }

    let manualRows = matchingRows(profiles: data.profiles,
                                  configs: data.importedConfigs,
                                  subscriptionName: "Manual")
    if !manualRows.isEmpty {
        sections.append(XrayServerSection(id: "__manual__",
                                          title: "Imported",
                                          subscription: nil,
                                          rows: manualRows))
    }
    return sections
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
