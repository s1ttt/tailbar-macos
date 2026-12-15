import CFNetwork
import Darwin
import Foundation

// MARK: - Ping settings

enum XrayPingMode: String, Codable, Equatable, Sendable, CaseIterable {
    case keepalive
    case double

    var title: String {
        switch self {
        case .keepalive: return "Keepalive"
        case .double: return "Double"
        }
    }
}

enum XrayPingType: String, Codable, Equatable, Sendable, CaseIterable {
    case viaProxyGET = "viaProxyGET"

    var title: String { "via Proxy GET" }
}

/// Persisted ping preferences. v1 only supports "via Proxy GET" in keepalive
/// mode; the enum keeps room for a future double-request mode without changing
/// the stored schema.
struct XrayPingSettings: Codable, Equatable, Sendable {
    static let defaultTestURL = "https://www.gstatic.com/generate_204"
    static let defaultConcurrency = 10
    static let minimumConcurrency = 1
    static let maximumConcurrency = 50
    static let defaultTimeoutSeconds: TimeInterval = 8
    static let minimumTimeoutSeconds: TimeInterval = 2
    static let maximumTimeoutSeconds: TimeInterval = 30

    var mode: XrayPingMode
    var testURL: String
    var concurrency: Int
    var timeoutSeconds: TimeInterval

    init(mode: XrayPingMode = .keepalive,
         testURL: String = XrayPingSettings.defaultTestURL,
         concurrency: Int = XrayPingSettings.defaultConcurrency,
         timeoutSeconds: TimeInterval = XrayPingSettings.defaultTimeoutSeconds) {
        self.mode = mode
        self.testURL = testURL
        self.concurrency = concurrency
        self.timeoutSeconds = timeoutSeconds
    }

    static let `default` = XrayPingSettings()

    enum CodingKeys: String, CodingKey {
        case mode
        case testURL
        case concurrency
        case timeoutSeconds
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedMode = (try? container.decodeIfPresent(XrayPingMode.self, forKey: .mode)) ?? .keepalive
        let decodedURL = (try? container.decodeIfPresent(String.self, forKey: .testURL)) ?? Self.defaultTestURL
        let decodedConcurrency = (try? container.decodeIfPresent(Int.self, forKey: .concurrency)) ?? Self.defaultConcurrency
        let decodedTimeout = (try? container.decodeIfPresent(TimeInterval.self, forKey: .timeoutSeconds)) ?? Self.defaultTimeoutSeconds
        self.init(mode: decodedMode,
                  testURL: decodedURL,
                  concurrency: decodedConcurrency,
                  timeoutSeconds: decodedTimeout)
        self = sanitized()
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(mode.rawValue, forKey: .mode)
        try container.encode(testURL, forKey: .testURL)
        try container.encode(concurrency, forKey: .concurrency)
        try container.encode(timeoutSeconds, forKey: .timeoutSeconds)
    }

    var type: XrayPingType { .viaProxyGET }

    var trimmedTestURL: String {
        testURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var requestURL: URL? {
        let trimmed = trimmedTestURL
        guard Self.isValidTestURL(trimmed) else { return nil }
        return URL(string: trimmed)
    }

    static func isValidTestURL(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return false
        }
        return true
    }

    static func clampedConcurrency(_ value: Int) -> Int {
        min(max(value, minimumConcurrency), maximumConcurrency)
    }

    static func clampedTimeout(_ value: TimeInterval) -> TimeInterval {
        guard value.isFinite, value > 0 else { return defaultTimeoutSeconds }
        return min(max(value, minimumTimeoutSeconds), maximumTimeoutSeconds)
    }

    /// Safe values for persistence/decoding and for running a batch. Invalid
    /// stored URLs fall back to the default test URL; v1 always keeps keepalive.
    func sanitized() -> XrayPingSettings {
        let trimmed = trimmedTestURL
        let resolvedURL = Self.isValidTestURL(trimmed) ? trimmed : Self.defaultTestURL
        return XrayPingSettings(mode: .keepalive,
                                testURL: resolvedURL,
                                concurrency: Self.clampedConcurrency(concurrency),
                                timeoutSeconds: Self.clampedTimeout(timeoutSeconds))
    }

    var validationError: XrayPingSettingsError? {
        let trimmed = trimmedTestURL
        guard Self.isValidTestURL(trimmed) else { return .invalidTestURL }
        guard (Self.minimumConcurrency...Self.maximumConcurrency).contains(concurrency) else {
            return .invalidConcurrency
        }
        return nil
    }
}

enum XrayPingSettingsError: Error, Equatable, LocalizedError, CustomStringConvertible {
    case invalidTestURL
    case invalidConcurrency

    var errorDescription: String? { description }

    var description: String {
        switch self {
        case .invalidTestURL:
            return "Enter a valid http(s) ping test URL"
        case .invalidConcurrency:
            return "Servers pinged at once must be between \(XrayPingSettings.minimumConcurrency) and \(XrayPingSettings.maximumConcurrency)"
        }
    }
}

// MARK: - Ping results

enum XrayPingState: String, Codable, Equatable, Sendable {
    case pending
    case success
    case failure
    case cancelled
}

struct XrayPingResult: Codable, Equatable, Sendable {
    var profileID: String
    var state: XrayPingState
    var latencyMs: Int?
    var error: String?
    var testedAt: Date?

    init(profileID: String,
         state: XrayPingState,
         latencyMs: Int? = nil,
         error: String? = nil,
         testedAt: Date? = nil) {
        self.profileID = profileID
        self.state = state
        self.latencyMs = latencyMs
        self.error = error
        self.testedAt = testedAt
    }

    static func pending(profileID: String) -> XrayPingResult {
        XrayPingResult(profileID: profileID, state: .pending)
    }

    static func success(profileID: String, latencyMs: Int, testedAt: Date = Date()) -> XrayPingResult {
        XrayPingResult(profileID: profileID, state: .success, latencyMs: max(0, latencyMs), testedAt: testedAt)
    }

    static func failure(profileID: String, error: String, testedAt: Date = Date()) -> XrayPingResult {
        XrayPingResult(profileID: profileID, state: .failure, error: error, testedAt: testedAt)
    }

    static func cancelled(profileID: String, testedAt: Date = Date()) -> XrayPingResult {
        XrayPingResult(profileID: profileID, state: .cancelled, testedAt: testedAt)
    }
}

extension XrayPingResult: CustomStringConvertible, CustomDebugStringConvertible {
    /// Avoids echoing errors that could be URLs or credential-bearing content.
    var description: String {
        "XrayPingResult(profileID: \(profileID), state: \(state.rawValue), latencyMs: \(latencyMs.map(String.init) ?? "none"))"
    }
    var debugDescription: String { description }
}

enum XrayPingFormatting {
    static func shortLabel(for result: XrayPingResult?) -> String {
        guard let result else { return "—" }
        switch result.state {
        case .pending:
            return "Pinging…"
        case .success:
            if let latency = result.latencyMs { return "\(latency) ms" }
            return "OK"
        case .failure:
            return isTimeout(result.error) ? "Timeout" : "Failed"
        case .cancelled:
            return "Cancelled"
        }
    }

    static func label(for result: XrayPingResult?) -> String {
        guard let result else { return "Not tested" }
        switch result.state {
        case .pending:
            return "Pinging…"
        case .success:
            if let latency = result.latencyMs { return "\(latency) ms" }
            return "OK"
        case .failure:
            let reason = result.error?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return reason.isEmpty ? "Failed" : "Failed: \(reason)"
        case .cancelled:
            return "Cancelled"
        }
    }

    private static func isTimeout(_ error: String?) -> Bool {
        let lowercased = (error ?? "").lowercased()
        return lowercased.contains("timeout") || lowercased.contains("timed out")
    }
}

// MARK: - Errors

enum XrayPingError: Error, Equatable, LocalizedError, CustomStringConvertible {
    case invalidPortConfiguration(String)
    case portAllocationFailed
    case xrayBinaryNotFound
    case temporaryConfigFailed(String)
    case processLaunchFailed
    case processExited
    case cancelled

    var errorDescription: String? { description }

    var description: String {
        switch self {
        case .invalidPortConfiguration(let reason):
            return "Invalid ping port configuration: \(reason)"
        case .portAllocationFailed:
            return "Could not allocate local loopback ports"
        case .xrayBinaryNotFound:
            return "Could not find the bundled Xray binary"
        case .temporaryConfigFailed(let reason):
            return "Could not prepare Xray ping config: \(reason)"
        case .processLaunchFailed:
            return "Could not start Xray for ping"
        case .processExited:
            return "Xray ping process exited"
        case .cancelled:
            return "Cancelled"
        }
    }
}

enum XrayPingProbeError: Error, Equatable, LocalizedError, CustomStringConvertible {
    case cancelled
    case timeout
    case httpStatus(Int)
    case connectionFailed
    case dnsFailed
    case tlsFailed
    case network(String)

    var errorDescription: String? { description }

    var description: String {
        switch self {
        case .cancelled:
            return "Cancelled"
        case .timeout:
            return "Timed out"
        case .httpStatus(let code):
            return "HTTP \(code)"
        case .connectionFailed:
            return "Connection failed"
        case .dnsFailed:
            return "DNS failed"
        case .tlsFailed:
            return "TLS failed"
        case .network(let reason):
            return reason
        }
    }
}

// MARK: - Batch config builder

struct XrayPingPreparedTarget {
    let id: String
    let outbound: [String: Any]?
    let unsupportedReason: String?
}

struct XrayPingBatchEntry: Equatable {
    let id: String
    let inboundTag: String
    let outboundTag: String
    let port: Int
}

struct XrayPingBatch {
    let config: [String: Any]
    let entries: [XrayPingBatchEntry]
    let unsupported: [String: String]
}

/// Builds a single temporary Xray config that gives every pinged profile a
/// dedicated loopback HTTP inbound and a routing rule to that profile's own
/// outbound. Imported pass-through JSON configs are supported when they contain
/// a recognizable proxy outbound; otherwise they report a clear unsupported
/// result without affecting the rest of the batch.
enum XrayPingConfigBuilder {
    static let unsupportedImportedMessage = "Ping not supported for imported JSON"

    static func prepareTargets(_ targets: [XrayConfigTarget]) -> [XrayPingPreparedTarget] {
        targets.map { target in
            switch target {
            case .profile(let profile):
                do {
                    let object = try XrayConfigBuilder.buildObject(profile: profile, options: .default)
                    guard let outbounds = object["outbounds"] as? [[String: Any]],
                          let proxy = outbounds.first(where: { ($0["tag"] as? String) == "proxy" }) else {
                        return XrayPingPreparedTarget(id: profile.id,
                                                      outbound: nil,
                                                      unsupportedReason: "Invalid profile configuration")
                    }
                    return XrayPingPreparedTarget(id: profile.id, outbound: proxy, unsupportedReason: nil)
                } catch let error as XrayConfigError {
                    return XrayPingPreparedTarget(id: profile.id,
                                                  outbound: nil,
                                                  unsupportedReason: error.description)
                } catch {
                    return XrayPingPreparedTarget(id: profile.id,
                                                  outbound: nil,
                                                  unsupportedReason: "Invalid profile configuration")
                }
            case .importedConfig(let config):
                if let outbound = extractProxyOutbound(from: config) {
                    return XrayPingPreparedTarget(id: config.id, outbound: outbound, unsupportedReason: nil)
                }
                return XrayPingPreparedTarget(id: config.id,
                                              outbound: nil,
                                              unsupportedReason: unsupportedImportedMessage)
            }
        }
    }

    static func buildBatch(targets: [XrayConfigTarget], ports: [Int]) throws -> XrayPingBatch {
        try buildBatch(prepared: prepareTargets(targets), ports: ports)
    }

    static func buildBatch(prepared: [XrayPingPreparedTarget], ports: [Int]) throws -> XrayPingBatch {
        var unsupported: [String: String] = [:]
        var supported: [(id: String, outbound: [String: Any])] = []
        for target in prepared {
            if let outbound = target.outbound {
                supported.append((target.id, outbound))
            } else {
                unsupported[target.id] = target.unsupportedReason ?? "Ping unavailable"
            }
        }

        guard ports.count == supported.count else {
            throw XrayPingError.invalidPortConfiguration("expected \(supported.count) loopback port(s)")
        }
        guard ports.allSatisfy({ (1...65535).contains($0) }) else {
            throw XrayPingError.invalidPortConfiguration("port is out of range")
        }
        guard Set(ports).count == ports.count else {
            throw XrayPingError.invalidPortConfiguration("ports must be unique")
        }

        var inbounds: [[String: Any]] = []
        var outbounds: [[String: Any]] = []
        var rules: [[String: Any]] = []
        var entries: [XrayPingBatchEntry] = []

        for (index, target) in supported.enumerated() {
            let inboundTag = "ping-in-\(index)"
            let outboundTag = "ping-out-\(index)"
            let port = ports[index]

            var outbound = target.outbound
            outbound["tag"] = outboundTag
            outbounds.append(outbound)

            inbounds.append([
                "tag": inboundTag,
                "listen": "127.0.0.1",
                "port": port,
                "protocol": "http",
                "settings": ["allowTransparent": false]
            ])
            rules.append([
                "type": "field",
                "inboundTag": [inboundTag],
                "outboundTag": outboundTag
            ])
            entries.append(XrayPingBatchEntry(id: target.id,
                                              inboundTag: inboundTag,
                                              outboundTag: outboundTag,
                                              port: port))
        }

        let config: [String: Any] = [
            "log": [
                "loglevel": "warning",
                "access": "none",
                "error": ""
            ],
            "inbounds": inbounds,
            "outbounds": outbounds,
            "routing": [
                "domainStrategy": "AsIs",
                "rules": rules
            ]
        ]
        return XrayPingBatch(config: config, entries: entries, unsupported: unsupported)
    }

    static func serialize(_ batch: XrayPingBatch) throws -> Data {
        do {
            return try JSONSerialization.data(withJSONObject: batch.config,
                                              options: [.sortedKeys, .prettyPrinted])
        } catch {
            throw XrayPingError.temporaryConfigFailed("serialization failed")
        }
    }

    private static func extractProxyOutbound(from config: XrayImportedConfig) -> [String: Any]? {
        let trimmed = config.rawJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else {
            return nil
        }

        let proxyProtocols: Set<String> = [
            "vless", "vmess", "trojan", "shadowsocks", "hysteria", "hysteria2",
            "socks", "http", "wireguard"
        ]
        func isProxyOutbound(_ dict: [String: Any]) -> Bool {
            guard let proto = (dict["protocol"] as? String)?.lowercased() else { return false }
            return proxyProtocols.contains(proto)
        }
        func pick(from array: [Any]) -> [String: Any]? {
            let dicts = array.compactMap { $0 as? [String: Any] }
            if let tagged = dicts.first(where: { ($0["tag"] as? String) == "proxy" && isProxyOutbound($0) }) {
                return tagged
            }
            return dicts.first(where: isProxyOutbound)
        }

        if let dict = object as? [String: Any] {
            if let outbounds = dict["outbounds"] as? [Any] {
                return pick(from: outbounds)
            }
            if isProxyOutbound(dict) {
                return dict
            }
            return nil
        }
        if let array = object as? [Any] {
            return pick(from: array)
        }
        return nil
    }
}

// MARK: - Loopback ports

enum XrayPingPortAllocator {
    /// Binds temporary loopback sockets to port 0, keeps them open while
    /// collecting distinct ports, then releases them for Xray to bind.
    static func allocate(count: Int) throws -> [Int] {
        guard count > 0 else { return [] }
        var sockets: [Int32] = []
        var ports: [Int] = []
        defer {
            for fd in sockets {
                _ = Darwin.close(fd)
            }
        }

        for _ in 0..<count {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { throw XrayPingError.portAllocationFailed }
            sockets.append(fd)

            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = 0
            address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

            let bindResult = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                    Darwin.bind(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bindResult == 0, listen(fd, 1) == 0 else {
                throw XrayPingError.portAllocationFailed
            }

            var bound = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let nameResult = withUnsafeMutablePointer(to: &bound) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                    getsockname(fd, sockaddrPointer, &length)
                }
            }
            guard nameResult == 0 else { throw XrayPingError.portAllocationFailed }
            let port = Int(UInt16(bigEndian: bound.sin_port))
            guard port > 0, !ports.contains(port) else { throw XrayPingError.portAllocationFailed }
            ports.append(port)
        }
        return ports
    }
}

// MARK: - Temporary config file

/// Creates a private temporary directory (0700) with a 0600 config file and
/// removes both on deinit/cleanup. Config contains profile credentials, so it
/// is never logged or left behind.
final class XrayPingTemporaryConfig {
    let directoryURL: URL
    let configURL: URL
    private let lock = NSLock()
    private var cleaned = false

    init(configData: Data) throws {
        let fileManager = FileManager.default
        let directory = fileManager.temporaryDirectory
            .appendingPathComponent("tailbar-xray-ping-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.createDirectory(at: directory,
                                            withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
        } catch {
            throw XrayPingError.temporaryConfigFailed("could not create private temp directory")
        }
        _ = chmod(directory.path, 0o700)

        let file = directory.appendingPathComponent("config.json", isDirectory: false)
        let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else {
            try? fileManager.removeItem(at: directory)
            throw XrayPingError.temporaryConfigFailed("could not create temp config file")
        }

        var wroteAll = true
        configData.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var offset = 0
            while offset < configData.count {
                let written = Darwin.write(fd, base.advanced(by: offset), configData.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    wroteAll = false
                    break
                }
                offset += written
            }
        }
        guard wroteAll, fchmod(fd, 0o600) == 0 else {
            _ = Darwin.close(fd)
            _ = unlink(file.path)
            try? fileManager.removeItem(at: directory)
            throw XrayPingError.temporaryConfigFailed("could not write temp config file")
        }
        _ = Darwin.close(fd)
        directoryURL = directory
        configURL = file
    }

    deinit {
        cleanup()
    }

    func cleanup() {
        lock.lock()
        if cleaned {
            lock.unlock()
            return
        }
        cleaned = true
        lock.unlock()
        _ = unlink(configURL.path)
        try? FileManager.default.removeItem(at: directoryURL)
    }
}

// MARK: - Binary lookup

enum XrayPingBinaryLocator {
    static let environmentOverrideKey = "TAILBAR_XRAY_BIN"

    static func locate(environment: [String: String] = ProcessInfo.processInfo.environment,
                       bundleURL: URL? = Bundle.main.bundleURL,
                       executableURL: URL? = Bundle.main.executableURL) -> URL? {
        if let override = environment[environmentOverrideKey], !override.isEmpty {
            let candidate = URL(fileURLWithPath: override)
            if isExecutable(candidate) { return candidate }
        }
        var candidates: [URL] = []
        if let bundleURL {
            candidates.append(bundleURL.appendingPathComponent("Contents/Library/HelperTools/xray"))
        }
        if let executableURL {
            let executableDirectory = executableURL.standardizedFileURL.deletingLastPathComponent()
            candidates.append(executableDirectory
                .deletingLastPathComponent()
                .appendingPathComponent("Library/HelperTools/xray"))
            candidates.append(executableDirectory
                .appendingPathComponent("../Library/HelperTools/xray")
                .standardizedFileURL)
        }
        for candidate in candidates {
            if isExecutable(candidate) { return candidate }
        }
        return nil
    }

    private static func isExecutable(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            return false
        }
        return FileManager.default.isExecutableFile(atPath: url.path)
    }
}

// MARK: - Cancellation and concurrency

final class XrayPingCancelToken {
    private let lock = NSLock()
    private var cancelledValue = false
    private var handlers: [() -> Void] = []

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelledValue
    }

    func onCancel(_ handler: @escaping () -> Void) {
        lock.lock()
        if cancelledValue {
            lock.unlock()
            handler()
            return
        }
        handlers.append(handler)
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        if cancelledValue {
            lock.unlock()
            return
        }
        cancelledValue = true
        let pending = handlers
        handlers.removeAll()
        lock.unlock()
        for handler in pending { handler() }
    }
}

enum XrayPingConcurrency {
    static func clamped(_ value: Int) -> Int {
        XrayPingSettings.clampedConcurrency(value)
    }
}

enum XrayPingParallelRunner {
    /// Runs synchronous operations on an OperationQueue capped at
    /// `maxConcurrency` and returns outputs in input order.
    static func run<Item, Output>(items: [Item],
                                  maxConcurrency: Int,
                                  operation: @escaping (Item) -> Output) -> [Output] {
        guard !items.isEmpty else { return [] }
        let queue = OperationQueue()
        queue.name = "app.tailbar.xray-ping"
        queue.maxConcurrentOperationCount = XrayPingConcurrency.clamped(maxConcurrency)
        queue.qualityOfService = .userInitiated

        let lock = NSLock()
        var outputs = [Output?](repeating: nil, count: items.count)
        let group = DispatchGroup()
        for (index, item) in items.enumerated() {
            group.enter()
            queue.addOperation {
                let value = autoreleasepool { operation(item) }
                lock.lock()
                outputs[index] = value
                lock.unlock()
                group.leave()
            }
        }
        group.wait()
        lock.lock()
        defer { lock.unlock() }
        return outputs.compactMap { $0 }
    }
}

// MARK: - HTTP probe

private final class XrayPingProbeOutcomeBox {
    private let lock = NSLock()
    private var outcome: Result<Int, XrayPingProbeError>?

    func resolve(_ value: Result<Int, XrayPingProbeError>) {
        lock.lock()
        if outcome == nil { outcome = value }
        lock.unlock()
    }

    var value: Result<Int, XrayPingProbeError>? {
        lock.lock()
        defer { lock.unlock() }
        return outcome
    }
}

enum XrayPingHTTPProbe {
    static func proxyConfiguration(port: Int, timeout: TimeInterval) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [
            kCFNetworkProxiesHTTPEnable: 1,
            kCFNetworkProxiesHTTPProxy: "127.0.0.1",
            kCFNetworkProxiesHTTPPort: port,
            kCFNetworkProxiesHTTPSEnable: 1,
            kCFNetworkProxiesHTTPSProxy: "127.0.0.1",
            kCFNetworkProxiesHTTPSPort: port,
            kCFNetworkProxiesProxyAutoConfigEnable: 0,
            kCFNetworkProxiesSOCKSEnable: 0,
            kCFNetworkProxiesExcludeSimpleHostnames: false,
            kCFNetworkProxiesExceptionsList: [String]()
        ]
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = max(timeout * 2 + 1, timeout + 1)
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpMaximumConnectionsPerHost = 1
        return configuration
    }

    /// Performs two sequential GET requests through the same local proxy
    /// outbound (keepalive mode reuses one URLSession so the proxy connection
    /// can stay alive). Both requests must succeed; the faster time is returned.
    static func probe(port: Int,
                      url: URL,
                      timeout: TimeInterval,
                      mode: XrayPingMode,
                      token: XrayPingCancelToken) -> Result<Int, XrayPingProbeError> {
        if token.isCancelled { return .failure(.cancelled) }

        switch mode {
        case .keepalive:
            let session = makeSession(port: port, timeout: timeout)
            token.onCancel { session.invalidateAndCancel() }
            defer { session.invalidateAndCancel() }
            return probePairInSameSession(session: session, url: url, timeout: timeout, token: token)
        case .double:
            let first = probeWithFreshSession(port: port, url: url, timeout: timeout, token: token)
            if token.isCancelled { return .failure(.cancelled) }
            guard case .success(let firstMs) = first else { return first }
            if token.isCancelled { return .failure(.cancelled) }
            let second = probeWithFreshSession(port: port, url: url, timeout: timeout, token: token)
            if token.isCancelled { return .failure(.cancelled) }
            switch second {
            case .success(let secondMs):
                return .success(min(firstMs, secondMs))
            case .failure(let error):
                return .failure(error)
            }
        }
    }

    private static func makeSession(port: Int, timeout: TimeInterval) -> URLSession {
        URLSession(configuration: proxyConfiguration(port: port, timeout: timeout),
                   delegate: XrayPingRedirectBlocker.shared,
                   delegateQueue: nil)
    }

    private static func probeWithFreshSession(port: Int,
                                              url: URL,
                                              timeout: TimeInterval,
                                              token: XrayPingCancelToken) -> Result<Int, XrayPingProbeError> {
        let session = makeSession(port: port, timeout: timeout)
        token.onCancel { session.invalidateAndCancel() }
        defer { session.invalidateAndCancel() }
        return performOnce(session: session, url: url, timeout: timeout, token: token)
    }

    private static func probePairInSameSession(session: URLSession,
                                               url: URL,
                                               timeout: TimeInterval,
                                               token: XrayPingCancelToken) -> Result<Int, XrayPingProbeError> {
        let first = performOnce(session: session, url: url, timeout: timeout, token: token)
        if token.isCancelled { return .failure(.cancelled) }
        guard case .success(let firstMs) = first else { return first }
        let second = performOnce(session: session, url: url, timeout: timeout, token: token)
        if token.isCancelled { return .failure(.cancelled) }
        switch second {
        case .success(let secondMs):
            return .success(min(firstMs, secondMs))
        case .failure(let error):
            return .failure(error)
        }
    }

    private static func performOnce(session: URLSession,
                                    url: URL,
                                    timeout: TimeInterval,
                                    token: XrayPingCancelToken) -> Result<Int, XrayPingProbeError> {
        if token.isCancelled { return .failure(.cancelled) }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.httpShouldHandleCookies = false
        request.setValue("Tailbar/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")

        let semaphore = DispatchSemaphore(value: 0)
        let box = XrayPingProbeOutcomeBox()
        let start = DispatchTime.now().uptimeNanoseconds

        let task = session.dataTask(with: request) { _, response, error in
            let elapsedNs = DispatchTime.now().uptimeNanoseconds - start
            let latencyMs = max(0, Int((Double(elapsedNs) / 1_000_000.0).rounded()))
            let outcome: Result<Int, XrayPingProbeError>
            if token.isCancelled || (error as? URLError)?.code == .cancelled {
                outcome = .failure(.cancelled)
            } else if let error {
                outcome = .failure(mapTransportError(error))
            } else if let httpResponse = response as? HTTPURLResponse {
                if (200...299).contains(httpResponse.statusCode) {
                    outcome = .success(latencyMs)
                } else {
                    outcome = .failure(.httpStatus(httpResponse.statusCode))
                }
            } else {
                outcome = .failure(.connectionFailed)
            }
            box.resolve(outcome)
            semaphore.signal()
        }
        task.resume()

        let wait = semaphore.wait(timeout: .now() + timeout + 1.5)
        if wait == .timedOut {
            task.cancel()
            box.resolve(.failure(token.isCancelled ? .cancelled : .timeout))
        }
        return box.value ?? .failure(.timeout)
    }

    private static func mapTransportError(_ error: Error) -> XrayPingProbeError {
        guard let urlError = error as? URLError else { return .connectionFailed }
        switch urlError.code {
        case .timedOut:
            return .timeout
        case .cancelled:
            return .cancelled
        case .cannotFindHost, .dnsLookupFailed:
            return .dnsFailed
        case .secureConnectionFailed,
             .serverCertificateUntrusted,
             .serverCertificateHasBadDate,
             .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid:
            return .tlsFailed
        case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost:
            return .connectionFailed
        default:
            return .network("Network error \(urlError.code.rawValue)")
        }
    }
}

private final class XrayPingRedirectBlocker: NSObject, URLSessionTaskDelegate {
    static let shared = XrayPingRedirectBlocker()

    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        // A captive portal redirect is not a working proxy path to the test URL.
        completionHandler(nil)
    }
}

// MARK: - Runner

/// Runs one ping batch: starts a temporary local Xray process with a dedicated
/// inbound/outbound per target, probes every inbound with two HTTP GETs, then
/// terminates Xray and deletes the temporary config.
final class XrayPingRunner {
    private let token = XrayPingCancelToken()
    private let processLock = NSLock()
    private var processValue: Process?
    private let binaryURLProvider: () -> URL?

    init(binaryURLProvider: @escaping () -> URL? = { XrayPingBinaryLocator.locate() }) {
        self.binaryURLProvider = binaryURLProvider
    }

    deinit {
        cancel()
    }

    func cancel() {
        token.cancel()
        processLock.lock()
        let process = processValue
        processLock.unlock()
        if let process, process.isRunning {
            process.terminate()
        }
    }

    func run(targets: [XrayConfigTarget],
             settings: XrayPingSettings,
             progress: @escaping (XrayPingResult) -> Void) -> [XrayPingResult] {
        guard !targets.isEmpty else { return [] }
        if token.isCancelled {
            let results = targets.map { XrayPingResult.cancelled(profileID: $0.id) }
            results.forEach(progress)
            return results
        }

        let effective = settings.sanitized()
        guard let url = effective.requestURL else {
            let results = targets.map {
                XrayPingResult.failure(profileID: $0.id, error: "Invalid ping test URL")
            }
            results.forEach(progress)
            return results
        }

        let prepared = XrayPingConfigBuilder.prepareTargets(targets)
        var resultsByID: [String: XrayPingResult] = [:]
        var supported: [XrayPingPreparedTarget] = []

        func record(_ result: XrayPingResult) {
            resultsByID[result.profileID] = result
            progress(result)
        }
        func orderedResults() -> [XrayPingResult] {
            targets.map { target in
                resultsByID[target.id]
                    ?? (token.isCancelled
                        ? XrayPingResult.cancelled(profileID: target.id)
                        : XrayPingResult.failure(profileID: target.id, error: "Ping failed"))
            }
        }
        func failMissingSupported(_ message: String, cancelled: Bool = false) {
            for target in supported where resultsByID[target.id] == nil {
                if cancelled || token.isCancelled {
                    record(XrayPingResult.cancelled(profileID: target.id))
                } else {
                    record(XrayPingResult.failure(profileID: target.id, error: message))
                }
            }
        }

        for target in prepared {
            if target.outbound == nil {
                record(XrayPingResult.failure(profileID: target.id,
                                              error: target.unsupportedReason ?? "Ping failed"))
            } else {
                supported.append(target)
            }
        }
        if supported.isEmpty { return orderedResults() }
        if token.isCancelled {
            failMissingSupported("Cancelled", cancelled: true)
            return orderedResults()
        }

        do {
            let ports = try XrayPingPortAllocator.allocate(count: supported.count)
            let batch = try XrayPingConfigBuilder.buildBatch(prepared: prepared, ports: ports)
            let configData = try XrayPingConfigBuilder.serialize(batch)
            guard let binaryURL = binaryURLProvider() else {
                throw XrayPingError.xrayBinaryNotFound
            }
            let temporaryConfig = try XrayPingTemporaryConfig(configData: configData)
            defer { temporaryConfig.cleanup() }

            let process = Process()
            process.executableURL = binaryURL
            process.arguments = ["run", "-c", temporaryConfig.configURL.path]
            process.currentDirectoryURL = URL(fileURLWithPath: "/")
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.environment = [
                "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                "HOME": NSHomeDirectory(),
                "XRAY_LOCATION_ASSET": binaryURL.deletingLastPathComponent().path
            ]
            token.onCancel {
                if process.isRunning { process.terminate() }
            }

            processLock.lock()
            processValue = process
            processLock.unlock()
            defer { stopProcess(process) }

            do {
                try process.run()
            } catch {
                throw XrayPingError.processLaunchFailed
            }

            let ready = waitForPorts(ports, process: process)
            if token.isCancelled {
                failMissingSupported("Cancelled", cancelled: true)
                return orderedResults()
            }
            guard ready else {
                throw XrayPingError.processExited
            }

            let entries = batch.entries
            let outcomes = XrayPingParallelRunner.run(items: entries,
                                                      maxConcurrency: effective.concurrency) { entry in
                if self.token.isCancelled {
                    return XrayPingResult.cancelled(profileID: entry.id)
                }
                let result = XrayPingHTTPProbe.probe(port: entry.port,
                                                     url: url,
                                                     timeout: effective.timeoutSeconds,
                                                     mode: .keepalive,
                                                     token: self.token)
                let pingResult: XrayPingResult
                switch result {
                case .success(let latency):
                    pingResult = XrayPingResult.success(profileID: entry.id, latencyMs: latency)
                case .failure(let error):
                    if error == .cancelled || self.token.isCancelled {
                        pingResult = XrayPingResult.cancelled(profileID: entry.id)
                    } else {
                        pingResult = XrayPingResult.failure(profileID: entry.id, error: error.description)
                    }
                }
                progress(pingResult)
                return pingResult
            }
            for outcome in outcomes {
                resultsByID[outcome.profileID] = outcome
            }
            return orderedResults()
        } catch let error as XrayPingError {
            failMissingSupported(error.description, cancelled: error == .cancelled)
            return orderedResults()
        } catch {
            failMissingSupported("Ping failed")
            return orderedResults()
        }
    }

    private func waitForPorts(_ ports: [Int], process: Process) -> Bool {
        let deadline = Date().addingTimeInterval(5)
        while !token.isCancelled {
            if !process.isRunning { return false }
            if ports.allSatisfy({ Self.loopbackPortIsOpen($0) }) {
                return true
            }
            if Date() >= deadline { return false }
            usleep(50_000)
        }
        return false
    }

    private func stopProcess(_ process: Process) {
        processLock.lock()
        if processValue === process { processValue = nil }
        processLock.unlock()
        if process.isRunning {
            process.terminate()
            let deadline = Date().addingTimeInterval(1)
            while process.isRunning && Date() < deadline {
                usleep(20_000)
            }
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
            process.waitUntilExit()
        }
    }

    private static func loopbackPortIsOpen(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { _ = Darwin.close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.connect(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }
}
