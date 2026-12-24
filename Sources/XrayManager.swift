import Foundation

// MARK: - Subscription download

struct XraySubscriptionFetchResult: Equatable {
    var data: Data
    var headers: [String: String]
}

enum XraySubscriptionFetchError: Error, Equatable, LocalizedError, CustomStringConvertible {
    case invalidURL
    case notHTTP
    case httpStatus(Int)
    case emptyResponse
    case transport(String)
    case hwidRequired
    case hwidBlocked
    case hwidLimitReached

    var errorDescription: String? { description }

    var description: String {
        switch self {
        case .invalidURL:
            return "Enter a valid http(s) subscription URL"
        case .notHTTP:
            return "Subscription URL did not return an HTTP response"
        case .httpStatus(let code):
            if code == 404 {
                return "Subscription server returned HTTP 404 (if the panel has an HWID limit, enable Send HWID in Settings and refresh)"
            }
            return "Subscription server returned HTTP \(code)"
        case .emptyResponse:
            return "Subscription server returned an empty response"
        case .transport(let reason):
            return "Could not download subscription: \(reason)"
        case .hwidRequired:
            return "Subscription server requires HWID: enable Send HWID in Settings and refresh"
        case .hwidBlocked:
            return "This device is blocked by the subscription server (HWID blocked)"
        case .hwidLimitReached:
            return "HWID device limit reached: remove a device in the panel or use another device ID"
        }
    }
}

/// Downloads subscription payloads without ever including the secret URL/token
/// in errors or logs.
final class XraySubscriptionClient {
    let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    static func isValidSubscriptionURL(_ value: String) -> Bool {
        guard let url = URL(string: value),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            return false
        }
        return true
    }

    /// Recognizes a single-line subscription URL pasted into the generic
    /// import box (instead of the dedicated Subscriptions field).
    static func detectSubscriptionURL(in text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(where: { $0.isWhitespace || $0.isNewline }),
              isValidSubscriptionURL(trimmed) else {
            return nil
        }
        return trimmed
    }

    /// HWID and device metadata headers accepted by 3x-ui and compatible panels.
    static func deviceHeaders(hwid: String, sendHWID: Bool) -> [String: String] {
        guard sendHWID else { return [:] }
        let trimmed = hwid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [:] }
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let osVersion = "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        return [
            "X-HWID": trimmed,
            "X-Device-OS": "macOS",
            "X-Ver-OS": osVersion,
            "X-Device-Model": "Mac"
        ]
    }

    func fetch(urlString: String,
               timeout: TimeInterval = 20,
               headers: [String: String] = [:],
               completion: @escaping (Result<XraySubscriptionFetchResult, XraySubscriptionFetchError>) -> Void) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidSubscriptionURL(trimmed), let url = URL(string: trimmed) else {
            completion(.failure(.invalidURL))
            return
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Tailbar/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        session.dataTask(with: request) { data, response, error in
            if let error {
                completion(.failure(Self.mapTransportError(error)))
                return
            }
            guard let httpResponse = response as? HTTPURLResponse else {
                completion(.failure(.notHTTP))
                return
            }
            var responseHeaders: [String: String] = [:]
            for (key, value) in httpResponse.allHeaderFields {
                if let key = key as? String, let value = value as? String {
                    responseHeaders[key.lowercased()] = value
                }
            }
            // 3x-ui signals HWID gate failures through headers as well as 404/200.
            if responseHeaders["x-hwid-blocked"]?.lowercased() == "true" {
                completion(.failure(.hwidBlocked))
                return
            }
            if responseHeaders["x-hwid-max-devices-reached"]?.lowercased() == "true" {
                completion(.failure(.hwidLimitReached))
                return
            }
            if responseHeaders["x-hwid-not-supported"]?.lowercased() == "true" {
                completion(.failure(.hwidRequired))
                return
            }
            guard (200...299).contains(httpResponse.statusCode) else {
                completion(.failure(.httpStatus(httpResponse.statusCode)))
                return
            }
            guard let data, !data.isEmpty else {
                completion(.failure(.emptyResponse))
                return
            }
            completion(.success(XraySubscriptionFetchResult(data: data, headers: responseHeaders)))
        }.resume()
    }

    func fetchSync(urlString: String, timeout: TimeInterval = 20, headers: [String: String] = [:]) throws -> XraySubscriptionFetchResult {
        let semaphore = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var outcome: Result<XraySubscriptionFetchResult, XraySubscriptionFetchError>?
        fetch(urlString: urlString, timeout: timeout, headers: headers) { result in
            lock.lock()
            outcome = result
            lock.unlock()
            semaphore.signal()
        }
        if semaphore.wait(timeout: .now() + timeout + 5) == .timedOut {
            throw XraySubscriptionFetchError.transport("request timed out")
        }
        lock.lock()
        let result = outcome
        lock.unlock()
        guard let result else {
            throw XraySubscriptionFetchError.transport("request failed")
        }
        return try result.get()
    }

    private static func mapTransportError(_ error: Error) -> XraySubscriptionFetchError {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet:
                return .transport("no internet connection")
            case .timedOut:
                return .transport("request timed out")
            case .cannotFindHost, .dnsLookupFailed:
                return .transport("could not find the subscription host")
            case .cannotConnectToHost:
                return .transport("could not connect to the subscription host")
            case .secureConnectionFailed, .serverCertificateUntrusted:
                return .transport("secure connection failed")
            default:
                return .transport("network error (\(urlError.code.rawValue))")
            }
        }
        return .transport("network error")
    }
}

// MARK: - Presentation and errors

struct XrayPresentation: Equatable {
    var state: XrayState = .disabled
    var isOn: Bool = false
    var isBusy: Bool = false
    var pid: Int?
    var uptimeSeconds: Int?
    var configId: String?
    var lastError: String?
    var helperReachable: Bool = false
    var activeConfigName: String?
    var isPinging: Bool = false

    var stateTitle: String {
        switch state {
        case .disabled: return "Disabled"
        case .starting: return "Starting…"
        case .running: return "Running"
        case .failed: return "Failed"
        }
    }

    var helperLine: String {
        helperReachable ? "Helper connected" : "Helper unavailable"
    }

    var statusSummary: String {
        var line = stateTitle
        if state == .running, let pid { line += " · PID \(pid)" }
        if let activeConfigName, state == .running || state == .starting {
            line += " · \(activeConfigName)"
        }
        return line
    }
}

enum XrayManagerError: Error, Equatable, LocalizedError, CustomStringConvertible {
    case noConfigSelected
    case configNotFound
    case invalidSubscriptionURL
    case subscriptionNotFound
    case subscriptionMissingURL
    case storageFailed(String)
    case serializationFailed(String)
    case invalidPingURL
    case invalidPingConcurrency

    var errorDescription: String? { description }

    var description: String {
        switch self {
        case .noConfigSelected:
            return "Select a profile or imported config first"
        case .configNotFound:
            return "The selected Xray config is no longer available"
        case .invalidSubscriptionURL:
            return "Enter a valid http(s) subscription URL"
        case .subscriptionNotFound:
            return "Subscription not found"
        case .subscriptionMissingURL:
            return "Subscription has no URL"
        case .storageFailed(let reason):
            return "Could not save Xray settings: \(reason)"
        case .serializationFailed(let reason):
            return "Could not prepare Xray config: \(reason)"
        case .invalidPingURL:
            return "Enter a valid http(s) ping test URL"
        case .invalidPingConcurrency:
            return "Servers pinged at once must be between \(XrayPingSettings.minimumConcurrency) and \(XrayPingSettings.maximumConcurrency)"
        }
    }
}

/// Maps known errors to safe messages; none of them echo URLs, URIs or config contents.
func xrayErrorMessage(_ error: Error) -> String {
    if let error = error as? XrayManagerError { return error.description }
    if let error = error as? XrayStoreError { return error.description }
    if let error = error as? XrayImportError { return error.description }
    if let error = error as? XrayParseError { return error.description }
    if let error = error as? XrayConfigError { return error.description }
    if let error = error as? XrayPingError { return error.description }
    if let error = error as? XrayPingSettingsError { return error.description }
    if let error = error as? XraySubscriptionFetchError { return error.description }
    if let error = error as? XrayHelperClientError { return error.localizedDescription }
    return "Xray operation failed"
}

// MARK: - Manager

/// App-side Xray coordinator: owns the store, builds configs with a single
/// centralized `makeBuildOptions()` hook, and drives `XrayHelperClient`.
/// All methods are synchronous and safe to call from a background queue; UI
/// updates are delivered through `onUpdate` on the main queue.
final class XrayManager {
    let store: XrayStore
    let client: XrayHelperClient
    let subscriptionClient: XraySubscriptionClient

    private let stateLock = NSRecursiveLock()
    private let helperLock = NSLock()
    private var dataValue: XrayStoreData
    private var presentationValue = XrayPresentation()
    private var subscriptionErrorsValue: [String: String] = [:]
    private var lastUpdateAttemptsValue: [String: Date] = [:]
    private var pingResultsValue: [String: XrayPingResult] = [:]
    private var activePingRunnerValue: XrayPingRunner?
    private var pingGenerationValue = 0
    private var localFailure = false
    private var pendingAutoConnect = false
    private var autoUpdateInFlight = false
    private let pingRunnerFactory: () -> XrayPingRunner

    private(set) var storeLoadError: String?
    var onUpdate: (() -> Void)?

    init(store: XrayStore = XrayStore(),
         client: XrayHelperClient = XrayHelperClient(),
         subscriptionClient: XraySubscriptionClient = XraySubscriptionClient(),
         pingRunnerFactory: @escaping () -> XrayPingRunner = { XrayPingRunner() }) {
        self.store = store
        self.client = client
        self.subscriptionClient = subscriptionClient
        self.pingRunnerFactory = pingRunnerFactory
        do {
            dataValue = try store.load()
            storeLoadError = nil
            var needsSave = !FileManager.default.fileExists(atPath: store.fileURL.path)
            if dataValue.hwid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                dataValue.hwid = UUID().uuidString.lowercased()
                needsSave = true
            }
            if needsSave {
                try? store.save(dataValue)
            }
        } catch {
            dataValue = XrayStoreData()
            let message = xrayErrorMessage(error)
            storeLoadError = message
            presentationValue.lastError = message
        }
    }

    var data: XrayStoreData {
        stateLock.lock()
        defer { stateLock.unlock() }
        return dataValue
    }

    var presentation: XrayPresentation {
        stateLock.lock()
        defer { stateLock.unlock() }
        return presentationValue
    }

    var subscriptionErrors: [String: String] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return subscriptionErrorsValue
    }

    var pingResults: [String: XrayPingResult] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return pingResultsValue
    }

    func pingResult(for id: String) -> XrayPingResult? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return pingResultsValue[id]
    }

    var selectedTarget: XrayConfigTarget? {
        let snapshot = data
        return snapshot.resolveConfig(id: snapshot.selectedProfileID)
    }

    /// Centralized build options hook for PR4 to adjust networking/TUN policy.
    static func makeBuildOptions() -> XrayBuildOptions {
        var options = XrayBuildOptions()
        options.inboundMode = .tun
        return options
    }

    func buildConfigValue(for target: XrayConfigTarget,
                          options: XrayBuildOptions = XrayManager.makeBuildOptions()) throws -> JSONValue {
        let configData: Data
        switch target {
        case .profile(let profile):
            configData = try XrayConfigBuilder.build(profile: profile, options: options)
        case .importedConfig(let config):
            configData = try XrayConfigBuilder.build(importedConfig: config)
        }
        do {
            return try JSONDecoder().decode(JSONValue.self, from: configData)
        } catch {
            throw XrayManagerError.serializationFailed("config is not valid JSON")
        }
    }

    // MARK: Lifecycle

    func handleLaunch() {
        let snapshot = data
        let canAutoConnect = snapshot.autoConnect
            && snapshot.selectedProfileID.flatMap { snapshot.resolveConfig(id: $0) } != nil
        if canAutoConnect {
            stateLock.lock()
            pendingAutoConnect = true
            stateLock.unlock()
        }
        refreshStatus()
        if canAutoConnect {
            attemptPendingAutoConnectIfNeeded()
        }
    }

    func enableXray() throws {
        helperLock.lock()
        defer { helperLock.unlock() }
        stateLock.lock()
        pendingAutoConnect = false
        stateLock.unlock()

        let snapshot = data
        let current = presentation
        if current.isOn && (current.state == .running || current.state == .starting) { return }
        guard let selectedID = snapshot.selectedProfileID,
              let target = snapshot.resolveConfig(id: selectedID) else {
            let message = XrayManagerError.noConfigSelected.description
            stateLock.lock()
            localFailure = true
            var next = presentationValue
            next.state = .failed
            next.isOn = false
            next.isBusy = false
            next.lastError = message
            next.pid = nil
            next.uptimeSeconds = nil
            next.configId = nil
            next.activeConfigName = nil
            let changed = next != presentationValue
            presentationValue = next
            stateLock.unlock()
            if changed { notifyUpdate() }
            throw XrayManagerError.noConfigSelected
        }
        try performStartTarget(target, commitSelection: false)
    }

    func disableXray() throws {
        helperLock.lock()
        defer { helperLock.unlock() }

        stateLock.lock()
        pendingAutoConnect = false
        var busy = presentationValue
        busy.isBusy = true
        let busyChanged = busy != presentationValue
        presentationValue = busy
        stateLock.unlock()
        if busyChanged { notifyUpdate() }

        do {
            let status = try client.stop()
            stateLock.lock()
            localFailure = false
            var next = presentationValue
            next.isBusy = false
            next.helperReachable = true
            next.state = status.state
            next.isOn = status.state != .disabled
            next.pid = status.pid
            next.uptimeSeconds = status.uptimeSeconds
            next.configId = status.configId
            next.lastError = status.lastError
            if status.state == .disabled {
                next.pid = nil
                next.uptimeSeconds = nil
                next.configId = nil
                next.activeConfigName = nil
                next.lastError = nil
            }
            let changed = next != presentationValue
            presentationValue = next
            stateLock.unlock()
            if changed { notifyUpdate() }
        } catch {
            let message = xrayErrorMessage(error)
            stateLock.lock()
            var next = presentationValue
            next.isBusy = false
            next.lastError = message
            if let clientError = error as? XrayHelperClientError {
                next.helperReachable = helperReachable(after: clientError)
            }
            let changed = next != presentationValue
            presentationValue = next
            stateLock.unlock()
            if changed { notifyUpdate() }
            throw error
        }
    }

    func toggleXray() throws {
        if presentation.isOn {
            try disableXray()
        } else {
            try enableXray()
        }
    }

    func refreshStatus() {
        helperLock.lock()
        let result: Result<XrayStatus, Error>
        do {
            result = .success(try client.status(timeout: 5))
        } catch {
            result = .failure(error)
        }
        helperLock.unlock()

        var shouldAttemptAutoConnect = false
        switch result {
        case .success(let status):
            stateLock.lock()
            let current = presentationValue
            shouldAttemptAutoConnect = true
            var next: XrayPresentation
            if status.state == .disabled && localFailure && !current.isBusy {
                next = current
                next.helperReachable = true
                next.isOn = false
                next.pid = nil
                next.uptimeSeconds = nil
                next.configId = nil
                if current.state != .failed {
                    next.state = .disabled
                    next.activeConfigName = nil
                }
            } else {
                next = applyStatus(status, to: current, data: dataValue, preserveError: localFailure)
                if status.state == .disabled && !localFailure {
                    next.lastError = nil
                    next.activeConfigName = nil
                }
                next.isBusy = current.isBusy
            }
            let changed = next != current
            if changed { presentationValue = next }
            stateLock.unlock()
            if changed { notifyUpdate() }

        case .failure(let error):
            let message = xrayErrorMessage(error)
            stateLock.lock()
            var next = presentationValue
            let wasActive = next.isOn || next.state == .running || next.state == .starting
            var shouldRetryOnReconnect = false
            if dataValue.autoConnect,
               let selectedID = dataValue.selectedProfileID,
               dataValue.resolveConfig(id: selectedID) != nil,
               wasActive || pendingAutoConnect {
                pendingAutoConnect = true
                shouldRetryOnReconnect = true
            }
            next.helperReachable = false
            next.lastError = message
            if next.state == .running || next.state == .starting {
                next.state = .failed
                next.isOn = false
                next.pid = nil
                next.uptimeSeconds = nil
                next.configId = nil
            }
            let changed = next != presentationValue
            if changed { presentationValue = next }
            stateLock.unlock()
            if changed { notifyUpdate() }
            _ = shouldRetryOnReconnect
        }
        if shouldAttemptAutoConnect {
            attemptPendingAutoConnectIfNeeded()
        }
    }

    /// Retries auto-connect only while a launch/helper-loss attempt is pending.
    /// Manual toggles, disabling Auto-connect, config errors and successful
    /// starts clear the pending flag so a user who stopped Xray is respected.
    private func attemptPendingAutoConnectIfNeeded() {
        helperLock.lock()
        defer { helperLock.unlock() }

        stateLock.lock()
        let pending = pendingAutoConnect
        let snapshot = dataValue
        let current = presentationValue
        stateLock.unlock()
        guard pending else { return }
        guard snapshot.autoConnect,
              let selectedID = snapshot.selectedProfileID,
              let target = snapshot.resolveConfig(id: selectedID) else {
            stateLock.lock()
            pendingAutoConnect = false
            stateLock.unlock()
            return
        }
        if current.isOn || current.state == .running || current.state == .starting || current.isBusy {
            if current.isOn || current.state == .running || current.state == .starting {
                stateLock.lock()
                pendingAutoConnect = false
                stateLock.unlock()
            }
            return
        }
        do {
            try performStartTarget(target, commitSelection: false)
            stateLock.lock()
            pendingAutoConnect = false
            stateLock.unlock()
        } catch let error as XrayHelperClientError {
            if helperReachable(after: error) {
                stateLock.lock()
                pendingAutoConnect = false
                stateLock.unlock()
            }
        } catch {
            stateLock.lock()
            pendingAutoConnect = false
            stateLock.unlock()
        }
    }

    /// Best-effort synchronous stop for app termination; never throws.
    func stopForTermination() {
        cancelPing()
        helperLock.lock()
        defer { helperLock.unlock() }
        _ = try? client.stop(timeout: 8)
        stateLock.lock()
        localFailure = false
        presentationValue.state = .disabled
        presentationValue.isOn = false
        presentationValue.isBusy = false
        presentationValue.pid = nil
        presentationValue.uptimeSeconds = nil
        presentationValue.configId = nil
        presentationValue.activeConfigName = nil
        stateLock.unlock()
    }

    // MARK: Selection

    func selectConfig(id: String?) throws {
        helperLock.lock()
        defer { helperLock.unlock() }
        stateLock.lock()
        pendingAutoConnect = false
        stateLock.unlock()

        if id == nil {
            try commitData { $0.selectedProfileID = nil }
            stateLock.lock()
            var next = presentationValue
            if !next.isOn && !next.isBusy {
                localFailure = false
                next.lastError = nil
                if next.state == .failed { next.state = .disabled }
            }
            presentationValue = next
            stateLock.unlock()
            notifyUpdate()
            return
        }

        guard let id, let target = data.resolveConfig(id: id) else {
            throw XrayManagerError.configNotFound
        }
        if data.selectedProfileID == id { return }

        let current = presentation
        let active = current.isOn || current.isBusy || current.state == .running || current.state == .starting
        if !active {
            try commitData { $0.selectedProfileID = id }
            stateLock.lock()
            localFailure = false
            var next = presentationValue
            next.lastError = nil
            if next.state == .failed { next.state = .disabled }
            next.pid = nil
            next.uptimeSeconds = nil
            next.configId = nil
            presentationValue = next
            stateLock.unlock()
            notifyUpdate()
            return
        }
        try performStartTarget(target, commitSelection: true)
    }

    // MARK: Store mutations

    func isFavorite(id: String) -> Bool {
        data.isFavorite(id: id)
    }

    @discardableResult
    func toggleFavorite(id: String) throws -> Bool {
        var isFavorite = false
        try commitData { data in
            isFavorite = data.toggleFavorite(id: id)
        }
        notifyUpdate()
        return isFavorite
    }

    func setAutoConnect(_ value: Bool) throws {
        try commitData { $0.autoConnect = value }
        if !value {
            stateLock.lock()
            pendingAutoConnect = false
            stateLock.unlock()
        }
        notifyUpdate()
    }

    func setSendHWID(_ value: Bool) throws {
        try commitData { $0.sendHWID = value }
        notifyUpdate()
    }

    func updatePingSettings(_ settings: XrayPingSettings) throws {
        let trimmedURL = settings.testURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard XrayPingSettings.isValidTestURL(trimmedURL) else {
            throw XrayManagerError.invalidPingURL
        }
        guard (XrayPingSettings.minimumConcurrency...XrayPingSettings.maximumConcurrency).contains(settings.concurrency) else {
            throw XrayManagerError.invalidPingConcurrency
        }
        var normalized = settings
        normalized.testURL = trimmedURL
        normalized.mode = .keepalive
        normalized.timeoutSeconds = XrayPingSettings.clampedTimeout(settings.timeoutSeconds)
        try commitData { $0.pingSettings = normalized }
        notifyUpdate()
    }

    func setPingTestURL(_ value: String) throws {
        var settings = data.pingSettings
        settings.testURL = value
        try updatePingSettings(settings)
    }

    func setPingConcurrency(_ value: Int) throws {
        var settings = data.pingSettings
        settings.concurrency = value
        try updatePingSettings(settings)
    }

    // MARK: Ping

    /// Pings every profile and imported config in the store. Imported JSON
    /// configs without a recognizable proxy outbound report a clear failure
    /// without affecting the other targets.
    func pingAllProfiles() {
        let snapshot = data
        let ids = snapshot.allProfiles.map(\.id) + snapshot.allImportedConfigs.map(\.id)
        pingProfiles(ids: ids)
    }

    /// Pings only the profiles and imported configs owned by one subscription.
    func pingSubscription(id: String) {
        let snapshot = data
        pingProfiles(ids: xraySubscriptionTargetIDs(from: snapshot, subscriptionID: id))
    }

    /// Pings only the favorited profiles and imported configs that still exist.
    func pingFavorites() {
        let snapshot = data
        pingProfiles(ids: xrayFavoritePingTargets(from: snapshot))
    }

    func pingProfiles(ids: [String]) {
        let snapshot = data
        var seen = Set<String>()
        var targets: [XrayConfigTarget] = []
        for id in ids where !seen.contains(id) {
            if let target = snapshot.resolveConfig(id: id) {
                seen.insert(id)
                targets.append(target)
            }
        }
        guard !targets.isEmpty else { return }

        let settings = snapshot.pingSettings.sanitized()
        let runner = pingRunnerFactory()
        let generation: Int

        stateLock.lock()
        let previousRunner = activePingRunnerValue
        activePingRunnerValue = runner
        pingGenerationValue += 1
        generation = pingGenerationValue
        for target in targets {
            pingResultsValue[target.id] = XrayPingResult.pending(profileID: target.id)
        }
        presentationValue.isPinging = true
        stateLock.unlock()
        previousRunner?.cancel()
        notifyUpdate()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else {
                runner.cancel()
                return
            }
            let results = runner.run(targets: targets, settings: settings) { result in
                self.stateLock.lock()
                guard self.pingGenerationValue == generation else {
                    self.stateLock.unlock()
                    return
                }
                self.pingResultsValue[result.profileID] = result
                self.stateLock.unlock()
                self.notifyUpdate()
            }

            self.stateLock.lock()
            guard self.pingGenerationValue == generation else {
                self.stateLock.unlock()
                return
            }
            for result in results {
                self.pingResultsValue[result.profileID] = result
            }
            if self.activePingRunnerValue === runner {
                self.activePingRunnerValue = nil
            }
            self.presentationValue.isPinging = false
            self.stateLock.unlock()
            self.notifyUpdate()
        }
    }

    func cancelPing() {
        stateLock.lock()
        let runner = activePingRunnerValue
        activePingRunnerValue = nil
        pingGenerationValue += 1
        var changed = false
        let now = Date()
        for (id, result) in pingResultsValue where result.state == .pending {
            pingResultsValue[id] = XrayPingResult.cancelled(profileID: id, testedAt: now)
            changed = true
        }
        if presentationValue.isPinging {
            presentationValue.isPinging = false
            changed = true
        }
        stateLock.unlock()
        runner?.cancel()
        if changed { notifyUpdate() }
    }

    func addSubscription(url: String,
                         name: String? = nil,
                         updateInterval: TimeInterval = XrayAutoUpdatePolicy.defaultInterval) throws -> XraySubscription {
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard XraySubscriptionClient.isValidSubscriptionURL(trimmedURL) else {
            throw XrayManagerError.invalidSubscriptionURL
        }
        let trimmedName = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? "Subscription \(data.subscriptions.count + 1)" : trimmedName
        let interval = XrayAutoUpdatePolicy.normalizedInterval(updateInterval)
        let subscription = XraySubscription(
            id: UUID().uuidString,
            name: resolvedName,
            url: trimmedURL,
            updateInterval: interval
        )
        try commitData { $0.subscriptions.append(subscription) }
        notifyUpdate()
        return subscription
    }

    func setSubscriptionInterval(id: String, seconds: TimeInterval) throws {
        let normalized = XrayAutoUpdatePolicy.normalizedInterval(seconds)
        try commitData { data in
            guard let index = data.subscriptions.firstIndex(where: { $0.id == id }) else {
                throw XrayManagerError.subscriptionNotFound
            }
            data.subscriptions[index].updateInterval = normalized
            data.subscriptions[index].isAutoUpdateEnabled = true
        }
        notifyUpdate()
    }

    func setSubscriptionAutoUpdate(id: String, enabled: Bool) throws {
        try commitData { data in
            guard let index = data.subscriptions.firstIndex(where: { $0.id == id }) else {
                throw XrayManagerError.subscriptionNotFound
            }
            data.subscriptions[index].isAutoUpdateEnabled = enabled
        }
        notifyUpdate()
    }

    @discardableResult
    func setSubscriptionPinned(id: String, isPinned: Bool) throws -> Bool {
        try commitData { data in
            guard let index = data.subscriptions.firstIndex(where: { $0.id == id }) else {
                throw XrayManagerError.subscriptionNotFound
            }
            data.subscriptions[index].isPinned = isPinned
        }
        notifyUpdate()
        return isPinned
    }

    @discardableResult
    func toggleSubscriptionPinned(id: String) throws -> Bool {
        var pinned = false
        try commitData { data in
            guard let index = data.subscriptions.firstIndex(where: { $0.id == id }) else {
                throw XrayManagerError.subscriptionNotFound
            }
            data.subscriptions[index].isPinned.toggle()
            pinned = data.subscriptions[index].isPinned
        }
        notifyUpdate()
        return pinned
    }

    func updateSubscription(id: String, name: String, url: String) throws {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard XraySubscriptionClient.isValidSubscriptionURL(trimmedURL) else {
            throw XrayManagerError.invalidSubscriptionURL
        }
        try commitData { data in
            guard let index = data.subscriptions.firstIndex(where: { $0.id == id }) else {
                throw XrayManagerError.subscriptionNotFound
            }
            if !trimmedName.isEmpty {
                data.subscriptions[index].name = trimmedName
            }
            data.subscriptions[index].url = trimmedURL
        }
        notifyUpdate()
    }

    func removeSubscription(id: String) throws {
        var removedIDs = Set<String>()
        try commitData { data in
            guard let index = data.subscriptions.firstIndex(where: { $0.id == id }) else {
                throw XrayManagerError.subscriptionNotFound
            }
            let removed = data.subscriptions.remove(at: index)
            removedIDs = Set(removed.profiles.map(\.id) + removed.importedConfigs.map(\.id))
            data.favoriteProfileIDs.removeAll { removedIDs.contains($0) }
            if let selected = data.selectedProfileID, removedIDs.contains(selected) {
                data.selectedProfileID = nil
            }
        }
        stateLock.lock()
        subscriptionErrorsValue[id] = nil
        lastUpdateAttemptsValue[id] = nil
        for key in removedIDs { pingResultsValue[key] = nil }
        stateLock.unlock()
        notifyUpdate()
    }

    @discardableResult
    func refreshSubscription(id: String, now: Date = Date()) throws -> XraySubscription {
        let existing: XraySubscription
        stateLock.lock()
        guard let found = dataValue.subscriptions.first(where: { $0.id == id }) else {
            stateLock.unlock()
            throw XrayManagerError.subscriptionNotFound
        }
        existing = found
        lastUpdateAttemptsValue[id] = now
        stateLock.unlock()

        guard let url = existing.url?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty else {
            let error = XrayManagerError.subscriptionMissingURL
            recordSubscriptionError(id: id, message: xrayErrorMessage(error))
            throw error
        }

        do {
            let requestData = data
            let headers = XraySubscriptionClient.deviceHeaders(hwid: requestData.hwid, sendHWID: requestData.sendHWID)
            let fetched: XraySubscriptionFetchResult
            do {
                fetched = try subscriptionClient.fetchSync(urlString: url, headers: headers)
            } catch let error as XraySubscriptionFetchError {
                // One short retry helps with flaky mobile networks/whitelist
                // handshakes without making the user press Refresh again.
                if case .transport = error {
                    Thread.sleep(forTimeInterval: 0.5)
                    fetched = try subscriptionClient.fetchSync(urlString: url, headers: headers)
                } else {
                    throw error
                }
            }
            let tags = existing.profiles.first?.tags ?? []
            var parsed = try XrayParser.parseSubscription(
                data: fetched.data,
                headers: fetched.headers,
                url: url,
                name: existing.name,
                id: existing.id,
                updateInterval: existing.updateInterval,
                tags: tags,
                updatedAt: now
            )
            if let serverInterval = XrayParser.parseSubscriptionUpdateInterval(headers: fetched.headers) {
                parsed.updateInterval = XrayAutoUpdatePolicy.normalizedInterval(serverInterval)
            }
            if let title = XrayParser.parseSubscriptionTitle(headers: fetched.headers),
               existing.name.isEmpty || existing.name.hasPrefix("Subscription ") {
                parsed.name = title
            }
            var updated = XraySubscriptionReconciler.preservingIDs(in: parsed, from: existing)
            try commitData { data in
                guard let index = data.subscriptions.firstIndex(where: { $0.id == id }) else {
                    throw XrayManagerError.subscriptionNotFound
                }
                let previous = data.subscriptions[index]
                updated.isPinned = previous.isPinned
                updated.isAutoUpdateEnabled = previous.isAutoUpdateEnabled
                let oldIDs = Set(previous.profiles.map(\.id) + previous.importedConfigs.map(\.id))
                let newIDs = Set(updated.profiles.map(\.id) + updated.importedConfigs.map(\.id))
                data.favoriteProfileIDs = XrayFavoriteReconciler.remapping(data.favoriteProfileIDs,
                                                                           from: previous,
                                                                           to: updated)
                data.subscriptions[index] = updated
                if let selected = data.selectedProfileID,
                   oldIDs.contains(selected),
                   !newIDs.contains(selected) {
                    data.selectedProfileID = nil
                }
            }
            stateLock.lock()
            subscriptionErrorsValue[id] = nil
            stateLock.unlock()
            notifyUpdate()
            return updated
        } catch {
            let message = xrayErrorMessage(error)
            recordSubscriptionError(id: id, message: message)
            throw error
        }
    }

    @discardableResult
    func importText(_ text: String, name: String? = nil) throws -> XrayImportResult {
        let result = try XrayImporter.importText(text, name: name)
        try storeImport(result)
        return result
    }

    @discardableResult
    func importFile(at url: URL) throws -> XrayImportResult {
        let result = try XrayImporter.importFile(at: url)
        try storeImport(result)
        return result
    }

    @discardableResult
    func removeManualConfig(id: String) throws -> Bool {
        var removed = false
        try commitData { data in
            let before = data.profiles.count + data.importedConfigs.count
            data.profiles.removeAll { $0.id == id }
            data.importedConfigs.removeAll { $0.id == id }
            data.favoriteProfileIDs.removeAll { $0 == id }
            removed = (data.profiles.count + data.importedConfigs.count) != before
            if removed && data.selectedProfileID == id {
                data.selectedProfileID = nil
            }
        }
        if removed {
            stateLock.lock()
            pingResultsValue[id] = nil
            stateLock.unlock()
            notifyUpdate()
        }
        return removed
    }

    /// Refreshes subscriptions whose interval elapsed. Safe to call from refresh ticks.
    func refreshDueSubscriptionsIfNeeded(now: Date = Date()) {
        stateLock.lock()
        if autoUpdateInFlight {
            stateLock.unlock()
            return
        }
        autoUpdateInFlight = true
        let attempts = lastUpdateAttemptsValue
        let subscriptions = dataValue.subscriptions
        stateLock.unlock()

        defer {
            stateLock.lock()
            autoUpdateInFlight = false
            stateLock.unlock()
        }

        let due = XrayAutoUpdatePolicy.dueSubscriptions(in: subscriptions, now: now, lastAttempts: attempts)
        for subscription in due {
            _ = try? refreshSubscription(id: subscription.id, now: now)
        }
    }

    // MARK: Internals

    private func storeImport(_ result: XrayImportResult) throws {
        guard result.totalCount > 0 else { throw XrayImportError.emptyInput }
        try commitData { data in
            data.profiles.append(contentsOf: result.profiles)
            data.importedConfigs.append(contentsOf: result.importedConfigs)
            if data.selectedProfileID == nil {
                data.selectedProfileID = result.profiles.first?.id ?? result.importedConfigs.first?.id
            }
        }
        notifyUpdate()
    }

    private func recordSubscriptionError(id: String, message: String) {
        stateLock.lock()
        subscriptionErrorsValue[id] = message
        stateLock.unlock()
        notifyUpdate()
    }

    /// Assumes `helperLock` is held by the caller.
    private func performStartTarget(_ target: XrayConfigTarget, commitSelection: Bool) throws {
        stateLock.lock()
        var starting = presentationValue
        starting.isBusy = true
        starting.state = .starting
        starting.isOn = true
        starting.lastError = nil
        starting.pid = nil
        starting.uptimeSeconds = nil
        starting.configId = nil
        let startingChanged = starting != presentationValue
        presentationValue = starting
        stateLock.unlock()
        if startingChanged { notifyUpdate() }

        do {
            let configValue = try buildConfigValue(for: target, options: XrayManager.makeBuildOptions())
            let status = try client.start(config: configValue, configId: target.id)
            if commitSelection {
                try commitData { $0.selectedProfileID = target.id }
            }
            stateLock.lock()
            localFailure = false
            var next = applyStatus(status, to: presentationValue, data: dataValue, preserveError: false)
            next.isBusy = false
            next.helperReachable = true
            next.lastError = status.state == .failed ? (status.lastError ?? "Xray failed") : nil
            if status.state == .running || status.state == .starting {
                next.activeConfigName = target.displayName
                next.configId = status.configId ?? target.id
            }
            if next.state == .disabled {
                next.isOn = false
                next.pid = nil
                next.uptimeSeconds = nil
                next.configId = nil
                next.activeConfigName = nil
            }
            let changed = next != presentationValue
            presentationValue = next
            stateLock.unlock()
            if changed { notifyUpdate() }
        } catch {
            let message = xrayErrorMessage(error)
            let reachableAfter = (error as? XrayHelperClientError).map { helperReachable(after: $0) }
            let syncStatus: XrayStatus? = commitSelection ? (try? client.status(timeout: 5)) : nil

            stateLock.lock()
            localFailure = true
            var next = presentationValue
            next.isBusy = false
            next.lastError = message
            if let syncStatus {
                next = applyStatus(syncStatus, to: next, data: dataValue, preserveError: true)
                next.isBusy = false
                next.lastError = message
                next.helperReachable = true
                if next.state == .disabled {
                    next.isOn = false
                    next.pid = nil
                    next.uptimeSeconds = nil
                    next.configId = nil
                    next.activeConfigName = nil
                }
            } else {
                next.state = .failed
                next.isOn = false
                next.pid = nil
                next.uptimeSeconds = nil
                next.configId = nil
                next.activeConfigName = nil
                if let reachableAfter {
                    next.helperReachable = reachableAfter
                }
            }
            let changed = next != presentationValue
            presentationValue = next
            stateLock.unlock()
            if changed { notifyUpdate() }
            throw error
        }
    }

    private func applyStatus(_ status: XrayStatus,
                             to current: XrayPresentation,
                             data: XrayStoreData,
                             preserveError: Bool) -> XrayPresentation {
        var next = current
        next.helperReachable = true
        next.state = status.state
        next.pid = status.pid
        next.uptimeSeconds = status.uptimeSeconds
        next.configId = status.configId

        switch status.state {
        case .disabled:
            next.isOn = false
            next.pid = nil
            next.uptimeSeconds = nil
            next.configId = nil
            if !preserveError {
                next.lastError = nil
                next.activeConfigName = nil
            }
        case .starting, .running:
            next.isOn = true
            if let error = status.lastError, !error.isEmpty {
                next.lastError = error
            } else if !preserveError {
                next.lastError = nil
            }
            if let configId = status.configId,
               let target = data.resolveConfig(id: configId) {
                next.activeConfigName = target.displayName
            }
        case .failed:
            next.isOn = true
            next.lastError = status.lastError ?? next.lastError ?? "Xray failed"
            if status.pid == nil {
                next.uptimeSeconds = nil
            }
            if let configId = status.configId,
               let target = data.resolveConfig(id: configId) {
                next.activeConfigName = target.displayName
            }
        }
        return next
    }

    private func helperReachable(after error: XrayHelperClientError) -> Bool {
        switch error {
        case .helperError:
            return true
        default:
            return false
        }
    }

    /// Serializes read-modify-write of the store and persists atomically.
    private func commitData(_ transform: (inout XrayStoreData) throws -> Void) throws {
        stateLock.lock()
        defer { stateLock.unlock() }
        var copy = dataValue
        try transform(&copy)
        try store.save(copy)
        dataValue = copy
    }

    private func notifyUpdate() {
        guard let callback = onUpdate else { return }
        if Thread.isMainThread {
            callback()
        } else {
            DispatchQueue.main.async {
                callback()
            }
        }
    }
}

extension XrayManager: CustomStringConvertible, CustomDebugStringConvertible {
    var description: String {
        "XrayManager(state: \(presentation.state.rawValue), on: \(presentation.isOn), helperReachable: \(presentation.helperReachable))"
    }
    var debugDescription: String { description }
}
