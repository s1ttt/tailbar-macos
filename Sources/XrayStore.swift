import Darwin
import Foundation

// MARK: - Store model

/// Persistent app-side Xray state. Manual imports live in `profiles` /
/// `importedConfigs`; subscription-owned entries stay inside their
/// `XraySubscription` value so refreshing a subscription replaces only its own
/// entries. Credentials and URLs are never included in descriptions.
struct XrayStoreData: Codable, Equatable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    var subscriptions: [XraySubscription]
    var profiles: [XrayProfile]
    var importedConfigs: [XrayImportedConfig]
    var selectedProfileID: String?
    var autoConnect: Bool
    var pingSettings: XrayPingSettings
    /// Send a stable per-install device ID as `X-HWID` (plus device metadata
    /// headers) when fetching subscriptions. Disabled by default; enable it
    /// manually for panels with HWID limits.
    var sendHWID: Bool
    var hwid: String
    /// Server/profile IDs pinned to the `Favorites` section at the top of the
    /// Xray list. Stored as an ordered array for deterministic JSON.
    var favoriteProfileIDs: [String]

    init(schemaVersion: Int = XrayStoreData.currentSchemaVersion,
         subscriptions: [XraySubscription] = [],
         profiles: [XrayProfile] = [],
         importedConfigs: [XrayImportedConfig] = [],
         selectedProfileID: String? = nil,
         autoConnect: Bool = false,
         pingSettings: XrayPingSettings = .default,
         sendHWID: Bool = false,
         hwid: String = UUID().uuidString.lowercased(),
         favoriteProfileIDs: [String] = []) {
        self.schemaVersion = schemaVersion
        self.subscriptions = subscriptions
        self.profiles = profiles
        self.importedConfigs = importedConfigs
        self.selectedProfileID = selectedProfileID
        self.autoConnect = autoConnect
        self.pingSettings = pingSettings
        self.sendHWID = sendHWID
        self.hwid = hwid
        self.favoriteProfileIDs = favoriteProfileIDs
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case subscriptions
        case profiles
        case importedConfigs
        case selectedProfileID
        case autoConnect
        case pingSettings
        case sendHWID
        case hwid
        case favoriteProfileIDs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion)
            ?? XrayStoreData.currentSchemaVersion
        subscriptions = try container.decodeIfPresent([XraySubscription].self, forKey: .subscriptions) ?? []
        profiles = try container.decodeIfPresent([XrayProfile].self, forKey: .profiles) ?? []
        importedConfigs = try container.decodeIfPresent([XrayImportedConfig].self, forKey: .importedConfigs) ?? []
        selectedProfileID = try container.decodeIfPresent(String.self, forKey: .selectedProfileID)
        autoConnect = try container.decodeIfPresent(Bool.self, forKey: .autoConnect) ?? false
        let decodedPingSettings = (try? container.decodeIfPresent(XrayPingSettings.self, forKey: .pingSettings)) ?? .default
        pingSettings = decodedPingSettings.sanitized()
        sendHWID = try container.decodeIfPresent(Bool.self, forKey: .sendHWID) ?? false
        hwid = try container.decodeIfPresent(String.self, forKey: .hwid) ?? ""
        favoriteProfileIDs = try container.decodeIfPresent([String].self, forKey: .favoriteProfileIDs) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(subscriptions, forKey: .subscriptions)
        try container.encode(profiles, forKey: .profiles)
        try container.encode(importedConfigs, forKey: .importedConfigs)
        try container.encodeIfPresent(selectedProfileID, forKey: .selectedProfileID)
        try container.encode(autoConnect, forKey: .autoConnect)
        try container.encode(pingSettings.sanitized(), forKey: .pingSettings)
        try container.encode(sendHWID, forKey: .sendHWID)
        try container.encode(hwid, forKey: .hwid)
        try container.encode(favoriteProfileIDs, forKey: .favoriteProfileIDs)
    }
}

extension XrayStoreData: CustomStringConvertible, CustomDebugStringConvertible {
    /// Redacted summary: no URLs, raw JSON, tokens or credentials.
    var description: String {
        "XrayStoreData(schema: \(schemaVersion), subscriptions: \(subscriptions.count), profiles: \(profiles.count), importedConfigs: \(importedConfigs.count), favorites: \(favoriteProfileIDs.count), selected: \(selectedProfileID == nil ? "none" : "set"), autoConnect: \(autoConnect))"
    }
    var debugDescription: String { description }
}

extension XrayStoreData {
    /// All profiles, manual first and then subscription-owned ones.
    var allProfiles: [XrayProfile] {
        profiles + subscriptions.flatMap(\.profiles)
    }

    /// All pass-through JSON configs, manual first and then subscription-owned ones.
    var allImportedConfigs: [XrayImportedConfig] {
        importedConfigs + subscriptions.flatMap(\.importedConfigs)
    }

    func subscriptionName(for subscriptionID: String?) -> String {
        guard let subscriptionID else { return "Manual" }
        return subscriptions.first { $0.id == subscriptionID }?.name ?? "Subscription"
    }

    /// Resolves the selected id against both profiles and imported JSON configs.
    func resolveConfig(id: String?) -> XrayConfigTarget? {
        guard let id, !id.isEmpty else { return nil }
        if let profile = allProfiles.first(where: { $0.id == id }) {
            return .profile(profile)
        }
        if let imported = allImportedConfigs.first(where: { $0.id == id }) {
            return .importedConfig(imported)
        }
        return nil
    }

    func containsSubscriptionID(_ subscriptionID: String) -> Bool {
        subscriptions.contains { $0.id == subscriptionID }
    }

    func isFavorite(id: String) -> Bool {
        favoriteProfileIDs.contains(id)
    }

    @discardableResult
    mutating func toggleFavorite(id: String) -> Bool {
        if let index = favoriteProfileIDs.firstIndex(of: id) {
            favoriteProfileIDs.remove(at: index)
            return false
        }
        favoriteProfileIDs.append(id)
        return true
    }
}

/// Unified target for a profile or pass-through imported Xray JSON config.
enum XrayConfigTarget: Equatable {
    case profile(XrayProfile)
    case importedConfig(XrayImportedConfig)

    var id: String {
        switch self {
        case .profile(let profile): return profile.id
        case .importedConfig(let config): return config.id
        }
    }

    var displayName: String {
        switch self {
        case .profile(let profile): return profile.displayName
        case .importedConfig(let config):
            let trimmed = config.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Imported Xray config" : trimmed
        }
    }

    var kindLabel: String {
        switch self {
        case .profile: return "Profile"
        case .importedConfig: return "Imported JSON"
        }
    }
}

extension XrayConfigTarget: CustomStringConvertible, CustomDebugStringConvertible {
    var description: String {
        "XrayConfigTarget(kind: \(kindLabel), id: \(id), name: \(displayName))"
    }
    var debugDescription: String { description }
}

// MARK: - Subscription refresh reconciliation

/// Keeps stable profile/config IDs across subscription refreshes so the active
/// selection (and the helper configId) survives a manual or automatic refresh.
enum XraySubscriptionReconciler {
    static func preservingIDs(in updated: XraySubscription, from previous: XraySubscription) -> XraySubscription {
        var result = updated
        var usedIDs = Set<String>()

        for index in result.profiles.indices {
            let candidate = result.profiles[index]
            guard let match = previous.profiles.first(where: { sameProfile($0, candidate) }),
                  !usedIDs.contains(match.id) else { continue }
            result.profiles[index].id = match.id
            usedIDs.insert(match.id)
        }

        for index in result.importedConfigs.indices {
            let candidate = result.importedConfigs[index]
            guard let match = previous.importedConfigs.first(where: { sameImportedConfig($0, candidate) }),
                  !usedIDs.contains(match.id) else { continue }
            result.importedConfigs[index].id = match.id
            usedIDs.insert(match.id)
        }

        result.isPinned = previous.isPinned
        result.isAutoUpdateEnabled = previous.isAutoUpdateEnabled
        return result
    }

    static func sameProfile(_ lhs: XrayProfile, _ rhs: XrayProfile) -> Bool {
        if let left = lhs.sourceURI, let right = rhs.sourceURI, !left.isEmpty, !right.isEmpty, left == right {
            return true
        }
        return lhs.protocol == rhs.protocol &&
            lhs.host == rhs.host &&
            lhs.port == rhs.port &&
            lhs.name == rhs.name &&
            lhs.userId == rhs.userId &&
            lhs.password == rhs.password &&
            lhs.method == rhs.method &&
            lhs.username == rhs.username
    }

    static func sameImportedConfig(_ lhs: XrayImportedConfig, _ rhs: XrayImportedConfig) -> Bool {
        if lhs.rawJSON == rhs.rawJSON { return true }
        return lhs.name == rhs.name && lhs.isFullConfig == rhs.isFullConfig
    }
}

/// Keeps favorite server IDs pointing at the refreshed server even if its
/// profile ID was regenerated (for example when a panel rewrites a URI's
/// query). Matches by the stable `subscriptionID + protocol + host + port +
/// name` server key.
enum XrayFavoriteReconciler {
    static func stableKey(for profile: XrayProfile) -> String {
        [profile.subscriptionID ?? "", profile.protocol.rawValue, profile.host, String(profile.port), profile.name]
            .joined(separator: "\u{1F}")
    }

    static func stableKey(for config: XrayImportedConfig) -> String {
        [config.subscriptionID ?? "", "imported", config.name, String(config.isFullConfig)]
            .joined(separator: "\u{1F}")
    }

    static func remapping(_ favoriteIDs: [String], from previous: XraySubscription, to updated: XraySubscription) -> [String] {
        let favoriteSet = Set(favoriteIDs)
        let previousIDs = Set(previous.profiles.map(\.id) + previous.importedConfigs.map(\.id))
        var result = favoriteIDs.filter { !previousIDs.contains($0) }

        let previousFavoriteProfiles = previous.profiles.filter { favoriteSet.contains($0.id) }
        if !previousFavoriteProfiles.isEmpty {
            let keys = Set(previousFavoriteProfiles.map(stableKey(for:)))
            let updatedIDs = Set(updated.profiles.map(\.id))
            let matchedIDs = updated.profiles.filter { keys.contains(stableKey(for: $0)) }.map(\.id)
            for id in matchedIDs where !result.contains(id) {
                result.append(id)
            }
            for profile in previousFavoriteProfiles
            where updatedIDs.contains(profile.id) && !result.contains(profile.id) {
                result.append(profile.id)
            }
        }

        let previousFavoriteConfigs = previous.importedConfigs.filter { favoriteSet.contains($0.id) }
        if !previousFavoriteConfigs.isEmpty {
            let keys = Set(previousFavoriteConfigs.map(stableKey(for:)))
            let updatedIDs = Set(updated.importedConfigs.map(\.id))
            let matchedIDs = updated.importedConfigs.filter { keys.contains(stableKey(for: $0)) }.map(\.id)
            for id in matchedIDs where !result.contains(id) {
                result.append(id)
            }
            for config in previousFavoriteConfigs
            where updatedIDs.contains(config.id) && !result.contains(config.id) {
                result.append(config.id)
            }
        }

        return result
    }
}

// MARK: - Store errors

enum XrayStoreError: Error, Equatable, LocalizedError, CustomStringConvertible {
    case readFailed(String)
    case writeFailed(String)
    case encodingFailed(String)
    case corrupted(String)
    case unsupportedVersion(Int)

    var errorDescription: String? { description }

    var description: String {
        switch self {
        case .readFailed(let reason):
            return "Could not read saved Xray settings: \(reason)"
        case .writeFailed(let reason):
            return "Could not save Xray settings: \(reason)"
        case .encodingFailed(let reason):
            return "Could not encode Xray settings: \(reason)"
        case .corrupted(let reason):
            return "Saved Xray settings could not be decoded: \(reason)"
        case .unsupportedVersion(let version):
            return "Saved Xray settings use a newer schema version (\(version))"
        }
    }
}

// MARK: - Store

/// Owns `~/Library/Application Support/app.tailbar.menubar/xray-store.json`.
/// Writes are atomic rename with 0600 permissions; the directory is 0700.
final class XrayStore {
    static let directoryName = "app.tailbar.menubar"
    static let fileName = "xray-store.json"

    let fileURL: URL

    init(fileURL: URL = XrayStore.defaultFileURL()) {
        self.fileURL = fileURL
    }

    static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent(directoryName, isDirectory: true)
            .appendingPathComponent(fileName, isDirectory: false)
    }

    func load() throws -> XrayStoreData {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return XrayStoreData()
        }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw XrayStoreError.readFailed("file is not readable")
        }
        let decoded: XrayStoreData
        do {
            decoded = try JSONDecoder().decode(XrayStoreData.self, from: data)
        } catch {
            throw XrayStoreError.corrupted("invalid JSON or unexpected field types")
        }
        if decoded.schemaVersion > XrayStoreData.currentSchemaVersion {
            throw XrayStoreError.unsupportedVersion(decoded.schemaVersion)
        }
        return decoded
    }

    func save(_ data: XrayStoreData) throws {
        var normalized = data
        normalized.schemaVersion = XrayStoreData.currentSchemaVersion

        let encoded: Data
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoded = try encoder.encode(normalized)
        } catch {
            throw XrayStoreError.encodingFailed("serialization failed")
        }

        let directory = fileURL.deletingLastPathComponent()
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: directory,
                                            withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
        } catch {
            throw XrayStoreError.writeFailed("could not create the settings directory")
        }
        // Tighten an existing directory as well (best effort).
        _ = chmod(directory.path, 0o700)

        let tempURL = directory.appendingPathComponent(".\(fileURL.lastPathComponent).tmp-\(UUID().uuidString)")
        let fd = open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else {
            throw XrayStoreError.writeFailed("could not create a temporary settings file")
        }

        var renamed = false
        defer {
            if !renamed {
                _ = tempURL.path.withCString { unlink($0) }
            }
        }

        let wroteAll = encoded.withUnsafeBytes { rawBuffer -> Bool in
            guard let base = rawBuffer.baseAddress else { return true }
            var offset = 0
            while offset < encoded.count {
                let written = Darwin.write(fd, base.advanced(by: offset), encoded.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += written
            }
            return true
        }
        guard wroteAll else {
            _ = Darwin.close(fd)
            throw XrayStoreError.writeFailed("could not write the settings file")
        }
        guard fchmod(fd, 0o600) == 0 else {
            _ = Darwin.close(fd)
            throw XrayStoreError.writeFailed("could not set settings file permissions")
        }
        if fsync(fd) != 0 && errno != EINTR {
            _ = Darwin.close(fd)
            throw XrayStoreError.writeFailed("could not flush the settings file")
        }
        _ = Darwin.close(fd)

        guard rename(tempURL.path, fileURL.path) == 0 else {
            throw XrayStoreError.writeFailed("could not replace the settings file")
        }
        _ = chmod(fileURL.path, 0o600)
        renamed = true
    }
}

extension XrayStore: CustomStringConvertible, CustomDebugStringConvertible {
    func isFavorite(id: String) -> Bool {
        (try? load())?.isFavorite(id: id) ?? false
    }

    @discardableResult
    func toggleFavorite(id: String) throws -> Bool {
        var data = try load()
        let isFavorite = data.toggleFavorite(id: id)
        try save(data)
        return isFavorite
    }

    var description: String {
        "XrayStore(file: \(fileURL.lastPathComponent))"
    }
    var debugDescription: String { description }
}
