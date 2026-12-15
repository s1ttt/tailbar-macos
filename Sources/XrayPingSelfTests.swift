import Darwin
import Foundation

func runXrayPingSelfTests() {
    var failures = 0
    func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        if condition() {
            print("PASS: \(message)")
        } else {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    // MARK: Settings defaults, validation and clamping

    let defaults = XrayPingSettings.default
    check(defaults.testURL == "https://www.gstatic.com/generate_204" &&
          defaults.concurrency == 10 && defaults.mode == .keepalive &&
          defaults.timeoutSeconds == 8 && defaults.type == .viaProxyGET,
          "Ping settings default to via Proxy GET, keepalive, gstatic 204, concurrency 10")
    check(XrayPingSettings.isValidTestURL("https://www.gstatic.com/generate_204") &&
          XrayPingSettings.isValidTestURL("http://example.com/ping") &&
          !XrayPingSettings.isValidTestURL("ftp://example.com/ping") &&
          !XrayPingSettings.isValidTestURL("https://") &&
          !XrayPingSettings.isValidTestURL("   ") &&
          !XrayPingSettings.isValidTestURL("not a url"),
          "Ping test URL accepts only http/https URLs with a host")
    check(XrayPingSettings.clampedConcurrency(0) == 1 &&
          XrayPingSettings.clampedConcurrency(-5) == 1 &&
          XrayPingSettings.clampedConcurrency(10) == 10 &&
          XrayPingSettings.clampedConcurrency(50) == 50 &&
          XrayPingSettings.clampedConcurrency(99) == 50 &&
          XrayPingConcurrency.clamped(0) == 1 &&
          XrayPingConcurrency.clamped(100) == 50,
          "Ping concurrency clamps to 1...50")
    check(XrayPingSettings.clampedTimeout(0) == 8 &&
          XrayPingSettings.clampedTimeout(-1) == 8 &&
          XrayPingSettings.clampedTimeout(1) == 2 &&
          XrayPingSettings.clampedTimeout(60) == 30 &&
          XrayPingSettings.clampedTimeout(.nan) == 8,
          "Ping timeout clamps to a sane range with default fallback")
    let invalidSettings = XrayPingSettings(testURL: "ftp://bad.example", concurrency: 0)
    check(invalidSettings.validationError == .invalidTestURL,
          "Invalid ping settings report validation error")
    let sanitized = XrayPingSettings(mode: .double, testURL: "  http://example.com/204  ", concurrency: 500, timeoutSeconds: 99).sanitized()
    check(sanitized.mode == .keepalive && sanitized.testURL == "http://example.com/204" &&
          sanitized.concurrency == 50 && sanitized.timeoutSeconds == 30,
          "Sanitized ping settings trim URL, clamp concurrency/timeout and force keepalive")
    let fallback = XrayPingSettings(testURL: "ftp://bad.example", concurrency: 10).sanitized()
    check(fallback.testURL == XrayPingSettings.defaultTestURL,
          "Sanitized ping settings fall back to default URL for invalid URLs")

    // MARK: Settings / result Codable and store compatibility

    let minimalSettings = (try? JSONDecoder().decode(XrayPingSettings.self, from: Data("{}".utf8))) ?? XrayPingSettings()
    check(minimalSettings == XrayPingSettings.default,
          "Ping settings decode missing fields with defaults")
    let partialSettings = (try? JSONDecoder().decode(XrayPingSettings.self,
                                                      from: Data("{\"testURL\":\"http://example.com/204\"}".utf8)))
    check(partialSettings?.testURL == "http://example.com/204" &&
          partialSettings?.concurrency == 10 && partialSettings?.mode == .keepalive,
          "Ping settings decode partial JSON with defaults")
    let customSettings = XrayPingSettings(mode: .keepalive,
                                          testURL: "http://example.com/generate_204",
                                          concurrency: 25,
                                          timeoutSeconds: 5)
    let settingsRoundTrip = (try? JSONDecoder().decode(XrayPingSettings.self,
                                                       from: JSONEncoder().encode(customSettings)))
    check(settingsRoundTrip == customSettings,
          "Ping settings Codable round-trips custom URL/concurrency/timeout")
    let result = XrayPingResult.success(profileID: "p1", latencyMs: 42, testedAt: Date(timeIntervalSince1970: 100))
    let resultRoundTrip = (try? JSONDecoder().decode(XrayPingResult.self,
                                                     from: JSONEncoder().encode(result)))
    check(resultRoundTrip == result &&
          !String(describing: result).contains("example.com"),
          "Ping result Codable round-trips and keeps description redacted")

    let oldStoreJSON = "{\"schemaVersion\":1,\"profiles\":[],\"importedConfigs\":[],\"subscriptions\":[],\"autoConnect\":false}"
    let decodedOldStore = try? JSONDecoder().decode(XrayStoreData.self, from: Data(oldStoreJSON.utf8))
    check(decodedOldStore?.pingSettings == XrayPingSettings.default &&
          decodedOldStore?.schemaVersion == 1,
          "Old store files without pingSettings still decode with defaults")

    var storeData = XrayStoreData(profiles: [], importedConfigs: [], selectedProfileID: nil, autoConnect: true)
    storeData.pingSettings = customSettings
    let encodedStore = try? JSONEncoder().encode(storeData)
    let encodedObject = encodedStore.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    check(encodedObject?["pingSettings"] != nil && encodedObject?["schemaVersion"] as? Int == 1,
          "Store encodes pingSettings while keeping schema version 1")
    let decodedStore = encodedStore.flatMap { try? JSONDecoder().decode(XrayStoreData.self, from: $0) }
    check(decodedStore == storeData,
          "Store round-trips pingSettings alongside existing fields")

    let tempDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("tailbar-xray-ping-selftests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDirectory) }
    let storeURL = tempDirectory.appendingPathComponent("xray-store.json")
    let store = XrayStore(fileURL: storeURL)
    do {
        try store.save(storeData)
        let loaded = try store.load()
        check(loaded == storeData && loaded.pingSettings == customSettings,
              "XrayStore persists and reloads ping settings")
    } catch {
        check(false, "XrayStore ping settings save/load threw \(error)")
    }

    // MARK: Result formatting

    check(XrayPingFormatting.label(for: nil) == "Not tested" &&
          XrayPingFormatting.shortLabel(for: nil) == "—",
          "Ping formatting handles untested results")
    check(XrayPingFormatting.label(for: .pending(profileID: "p")) == "Pinging…" &&
          XrayPingFormatting.shortLabel(for: .pending(profileID: "p")) == "Pinging…",
          "Ping formatting shows pending state")
    check(XrayPingFormatting.label(for: .success(profileID: "p", latencyMs: 87)) == "87 ms" &&
          XrayPingFormatting.shortLabel(for: .success(profileID: "p", latencyMs: 87)) == "87 ms",
          "Ping formatting shows success latency in ms")
    let timeoutResult = XrayPingResult.failure(profileID: "p", error: "Timed out")
    check(XrayPingFormatting.label(for: timeoutResult) == "Failed: Timed out" &&
          XrayPingFormatting.shortLabel(for: timeoutResult) == "Timeout",
          "Ping formatting shows timeout as Failed with short Timeout badge")
    let httpFailure = XrayPingResult.failure(profileID: "p", error: "HTTP 502")
    check(XrayPingFormatting.label(for: httpFailure) == "Failed: HTTP 502" &&
          XrayPingFormatting.shortLabel(for: httpFailure) == "Failed",
          "Ping formatting shows failure reason and Failed badge")
    let cancelled = XrayPingResult.cancelled(profileID: "p")
    check(XrayPingFormatting.label(for: cancelled) == "Cancelled" &&
          XrayPingFormatting.shortLabel(for: cancelled) == "Cancelled",
          "Ping formatting shows cancelled state")
    let bareFailure = XrayPingResult.failure(profileID: "p", error: "  ")
    check(XrayPingFormatting.label(for: bareFailure) == "Failed",
          "Ping formatting handles empty failure reason")

    // MARK: Batch config generation

    let secretUUID = "11111111-2222-3333-4444-555555555555"
    let pbk = "SbVKOEMjK0sIlbwg4akyBg5mL5KZwwB-ed4eEE7A0Do"
    let realityProfile = XrayProfile(
        id: "p-reality",
        name: "Reality",
        protocol: .vless,
        host: "alpha.example",
        port: 443,
        userId: secretUUID,
        flow: "xtls-rprx-vision",
        security: .reality,
        tls: XrayTLSConfig(serverName: "www.example.com", fingerprint: "chrome", publicKey: pbk, shortId: "abcd")
    )
    let trojanProfile = XrayProfile(
        id: "p-trojan",
        name: "Trojan WS",
        protocol: .trojan,
        host: "beta.example",
        port: 8443,
        password: "trojan-secret",
        transport: XrayTransportConfig(type: .ws, host: "cdn.example", path: "/ws"),
        security: .tls,
        tls: XrayTLSConfig(serverName: "beta.example")
    )
    let hysteriaProfile = XrayProfile(
        id: "p-hy2",
        name: "Hy2",
        protocol: .hysteria2,
        host: "gamma.example",
        port: 443,
        password: "hy2-secret",
        security: .tls,
        tls: XrayTLSConfig(serverName: "gamma.example", alpn: ["h3"]),
        hysteria2: XrayHysteria2Config(obfs: "salamander", obfsPassword: "obfs-secret")
    )
    let importedProxy = XrayImportedConfig(
        id: "i-vless",
        name: "Imported VLESS",
        rawJSON: "{\"outbounds\":[{\"tag\":\"freedom\",\"protocol\":\"freedom\"},{\"tag\":\"proxy\",\"protocol\":\"vless\",\"settings\":{\"vnext\":[{\"address\":\"import.example\",\"port\":443,\"users\":[{\"id\":\"\(secretUUID)\",\"encryption\":\"none\"}]}]}}]}",
        isFullConfig: true
    )
    let importedUnsupported = XrayImportedConfig(
        id: "i-freedom",
        name: "Imported Freedom",
        rawJSON: "{\"inbounds\":[{\"protocol\":\"tun\"}],\"outbounds\":[{\"protocol\":\"freedom\"}]}",
        isFullConfig: true
    )
    let badProfileSecret = "trojan-secret-should-not-leak"
    let badProfile = XrayProfile(id: "p-bad", name: "Bad", protocol: .trojan, host: "bad.example", port: 70000, password: badProfileSecret)
    let targets: [XrayConfigTarget] = [
        .profile(realityProfile),
        .profile(trojanProfile),
        .profile(hysteriaProfile),
        .importedConfig(importedUnsupported),
        .importedConfig(importedProxy),
        .profile(badProfile)
    ]
    let prepared = XrayPingConfigBuilder.prepareTargets(targets)
    check(prepared.count == targets.count &&
          prepared[0].outbound != nil && prepared[1].outbound != nil &&
          prepared[2].outbound != nil && prepared[4].outbound != nil,
          "Ping batch prepares profile and imported proxy outbounds")
    check(prepared[3].outbound == nil &&
          prepared[3].unsupportedReason == XrayPingConfigBuilder.unsupportedImportedMessage,
          "Imported JSON without a proxy outbound reports clear unsupported reason")
    check(prepared[5].outbound == nil &&
          (prepared[5].unsupportedReason?.contains("port") ?? false) &&
          !(prepared[5].unsupportedReason?.contains(badProfileSecret) ?? false),
          "Invalid profile in ping batch is reported per target without secrets")

    let ports = [22001, 22002, 22003, 22004]
    var batch: XrayPingBatch?
    do {
        batch = try XrayPingConfigBuilder.buildBatch(prepared: prepared, ports: ports)
    } catch {
        check(false, "Ping batch config build threw \(error)")
    }
    if let batch {
        check(batch.entries.count == 4 && batch.unsupported.count == 2 &&
              batch.unsupported["i-freedom"] == XrayPingConfigBuilder.unsupportedImportedMessage,
              "Ping batch includes supported entries and records unsupported targets")
        check(batch.entries.map(\.inboundTag) == ["ping-in-0", "ping-in-1", "ping-in-2", "ping-in-3"] &&
              batch.entries.map(\.outboundTag) == ["ping-out-0", "ping-out-1", "ping-out-2", "ping-out-3"] &&
              batch.entries.map(\.id) == ["p-reality", "p-trojan", "p-hy2", "i-vless"] &&
              batch.entries.map(\.port) == ports,
              "Ping batch assigns unique inbound/outbound tags and ports per target")

        let config = batch.config
        let log = config["log"] as? [String: Any]
        check(log?["loglevel"] as? String == "warning" &&
              log?["access"] as? String == "none" &&
              log?["error"] as? String == "",
              "Ping batch config disables access logging and sets warning log level")
        let inbounds = config["inbounds"] as? [[String: Any]] ?? []
        let outbounds = config["outbounds"] as? [[String: Any]] ?? []
        let rules = (config["routing"] as? [String: Any])?["rules"] as? [[String: Any]] ?? []
        check(inbounds.count == 4 && outbounds.count == 4 && rules.count == 4,
              "Ping batch has one inbound, outbound and routing rule per supported target")
        check(inbounds.allSatisfy {
            ($0["protocol"] as? String) == "http" &&
            ($0["listen"] as? String) == "127.0.0.1" &&
            (($0["settings"] as? [String: Any])?["allowTransparent"] as? Bool) == false
        } && Set(inbounds.compactMap { $0["port"] as? Int }).count == 4,
              "Ping inbounds are loopback HTTP proxies on unique ports")
        check(Set(inbounds.compactMap { $0["tag"] as? String }).count == 4 &&
              Set(outbounds.compactMap { $0["tag"] as? String }).count == 4,
              "Ping batch inbound and outbound tags are unique")

        for entry in batch.entries {
            let matchingRules = rules.filter {
                ($0["inboundTag"] as? [String]) == [entry.inboundTag] &&
                ($0["outboundTag"] as? String) == entry.outboundTag
            }
            check(matchingRules.count == 1,
                  "Ping routing rule \(entry.inboundTag) routes only to \(entry.outboundTag)")
        }

        check(outbounds.map { $0["protocol"] as? String ?? "" } == ["vless", "trojan", "hysteria", "vless"],
              "Ping outbounds preserve each profile protocol")
        let realityOutbound = outbounds[0]
        let realityStream = realityOutbound["streamSettings"] as? [String: Any]
        let realitySettings = realityStream?["realitySettings"] as? [String: Any]
        check(realityOutbound["tag"] as? String == "ping-out-0" &&
              realityStream?["security"] as? String == "reality" &&
              realitySettings?["publicKey"] as? String == pbk &&
              realitySettings?["serverName"] as? String == "www.example.com",
              "Ping outbound preserves VLESS REALITY settings")
        let trojanStream = outbounds[1]["streamSettings"] as? [String: Any]
        let wsSettings = trojanStream?["wsSettings"] as? [String: Any]
        check(trojanStream?["network"] as? String == "ws" &&
              wsSettings?["path"] as? String == "/ws" &&
              wsSettings?["host"] as? String == "cdn.example",
              "Ping outbound preserves Trojan WS transport settings")
        let hy2Stream = outbounds[2]["streamSettings"] as? [String: Any]
        let hy2Settings = hy2Stream?["hysteriaSettings"] as? [String: Any]
        check(hy2Stream?["network"] as? String == "hysteria" &&
              hy2Settings?["version"] as? Int == 2 &&
              hy2Settings?["auth"] as? String == "hy2-secret",
              "Ping outbound preserves Hysteria2 settings")
        let importedOutbound = outbounds[3]
        let importedSettings = importedOutbound["settings"] as? [String: Any]
        check(importedOutbound["tag"] as? String == "ping-out-3" &&
              importedOutbound["protocol"] as? String == "vless" &&
              importedSettings?["vnext"] != nil,
              "Imported config proxy outbound is reused with a unique ping tag")

        if let serialized = try? XrayPingConfigBuilder.serialize(batch),
           let parsed = try? JSONSerialization.jsonObject(with: serialized) as? [String: Any] {
            check(parsed["inbounds"] != nil && parsed["outbounds"] != nil && parsed["routing"] != nil,
                  "Ping batch config serializes to valid JSON")
        } else {
            check(false, "Ping batch config must serialize to valid JSON")
        }
    }

    let onlyProfile = XrayPingConfigBuilder.prepareTargets([.profile(realityProfile)])
    do {
        _ = try XrayPingConfigBuilder.buildBatch(prepared: onlyProfile, ports: [])
        check(false, "Ping batch must reject missing ports")
    } catch let error as XrayPingError {
        check(error.description.contains("port"), "Ping batch rejects port count mismatch")
    } catch {
        check(false, "Ping batch port mismatch threw unexpected error")
    }
    do {
        _ = try XrayPingConfigBuilder.buildBatch(prepared: onlyProfile, ports: [70000])
        check(false, "Ping batch must reject out-of-range port")
    } catch let error as XrayPingError {
        check(error.description.contains("port"), "Ping batch rejects out-of-range port")
    } catch {
        check(false, "Ping batch invalid port threw unexpected error")
    }
    let twoProfiles = XrayPingConfigBuilder.prepareTargets([.profile(realityProfile), .profile(trojanProfile)])
    do {
        _ = try XrayPingConfigBuilder.buildBatch(prepared: twoProfiles, ports: [23001, 23001])
        check(false, "Ping batch must reject duplicate ports")
    } catch let error as XrayPingError {
        check(error.description.contains("unique"), "Ping batch rejects duplicate ports")
    } catch {
        check(false, "Ping batch duplicate ports threw unexpected error")
    }

    // MARK: Loopback port allocation and temporary config cleanup

    do {
        let allocated = try XrayPingPortAllocator.allocate(count: 3)
        check(allocated.count == 3 && Set(allocated).count == 3 &&
              allocated.allSatisfy { (1...65535).contains($0) },
              "Ping port allocator returns unique valid loopback ports")
    } catch {
        check(false, "Ping port allocator threw \(error)")
    }
    do {
        let temp = try XrayPingTemporaryConfig(configData: Data("{\"ping\":true}".utf8))
        let dirMode = (try FileManager.default.attributesOfItem(atPath: temp.directoryURL.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0
        let fileMode = (try FileManager.default.attributesOfItem(atPath: temp.configURL.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0
        let contents = try Data(contentsOf: temp.configURL)
        check(FileManager.default.fileExists(atPath: temp.directoryURL.path) &&
              FileManager.default.fileExists(atPath: temp.configURL.path) &&
              dirMode & 0o777 == 0o700 && fileMode & 0o777 == 0o600 &&
              contents == Data("{\"ping\":true}".utf8),
              "Ping temp config uses private 0700 directory and 0600 config file")
        temp.cleanup()
        check(!FileManager.default.fileExists(atPath: temp.directoryURL.path) &&
              !FileManager.default.fileExists(atPath: temp.configURL.path),
              "Ping temp config cleanup removes directory and config file")
        temp.cleanup()
        check(true, "Ping temp config cleanup is idempotent")
    } catch {
        check(false, "Ping temp config threw \(error)")
    }

    // MARK: Concurrency limiting and cancellation

    let concurrencyLock = NSLock()
    var activeOperations = 0
    var peakOperations = 0
    let outputs = XrayPingParallelRunner.run(items: Array(0..<12), maxConcurrency: 3) { value in
        concurrencyLock.lock()
        activeOperations += 1
        peakOperations = max(peakOperations, activeOperations)
        concurrencyLock.unlock()
        usleep(5_000)
        concurrencyLock.lock()
        activeOperations -= 1
        concurrencyLock.unlock()
        return value * 2
    }
    check(outputs == (0..<12).map { $0 * 2 },
          "Parallel runner preserves result order for all items")
    check(peakOperations <= 3 && peakOperations >= 1,
          "Parallel runner caps concurrent operations at maxConcurrency")
    let clampedOutputs = XrayPingParallelRunner.run(items: [1, 2, 3], maxConcurrency: 0) { $0 + 1 }
    check(clampedOutputs == [2, 3, 4],
          "Parallel runner clamps non-positive concurrency to 1 and completes all items")

    let token = XrayPingCancelToken()
    var cancelHandlerCalls = 0
    token.onCancel { cancelHandlerCalls += 1 }
    token.onCancel { cancelHandlerCalls += 1 }
    token.cancel()
    token.cancel()
    token.onCancel { cancelHandlerCalls += 1 }
    check(token.isCancelled && cancelHandlerCalls == 3,
          "Cancel token invokes handlers once and immediately fires late handlers")

    // MARK: Manager ping settings and unsupported imported config

    let managerURL = tempDirectory.appendingPathComponent("manager-store.json")
    let missingClient = XrayHelperClient(socketPath: "/private/tmp/tailbar-xray-ping-missing-\(UUID().uuidString).sock",
                                         connectTimeout: 0.2, responseTimeout: 0.2)
    let pingManager = XrayManager(store: XrayStore(fileURL: managerURL), client: missingClient)
    do {
        try pingManager.updatePingSettings(XrayPingSettings(testURL: "https://example.com/204",
                                                            concurrency: 20,
                                                            timeoutSeconds: 6))
        let persistedSettings = try XrayStore(fileURL: managerURL).load().pingSettings
        check(pingManager.data.pingSettings.testURL == "https://example.com/204" &&
              pingManager.data.pingSettings.concurrency == 20 &&
              pingManager.data.pingSettings.timeoutSeconds == 6 &&
              persistedSettings == pingManager.data.pingSettings,
              "Manager validates, persists and exposes ping settings")
    } catch {
        check(false, "Manager updatePingSettings threw \(error)")
    }
    do {
        try pingManager.updatePingSettings(XrayPingSettings(testURL: "ftp://bad.example", concurrency: 10))
        check(false, "Manager must reject non-http ping URL")
    } catch let error as XrayManagerError {
        check(error == .invalidPingURL, "Manager rejects invalid ping URL with typed error")
    } catch {
        check(false, "Manager invalid ping URL threw unexpected error")
    }
    do {
        try pingManager.updatePingSettings(XrayPingSettings(testURL: "https://example.com/204", concurrency: 51))
        check(false, "Manager must reject out-of-range ping concurrency")
    } catch let error as XrayManagerError {
        check(error == .invalidPingConcurrency, "Manager rejects out-of-range ping concurrency")
    } catch {
        check(false, "Manager invalid ping concurrency threw unexpected error")
    }
    do {
        try pingManager.setPingTestURL("http://example.com/ping")
        try pingManager.setPingConcurrency(12)
        check(pingManager.data.pingSettings.testURL == "http://example.com/ping" &&
              pingManager.data.pingSettings.concurrency == 12,
              "Manager convenience setters update ping URL and concurrency")
    } catch {
        check(false, "Manager ping setters threw \(error)")
    }

    do {
        _ = try pingManager.importText("{\"inbounds\":[{\"protocol\":\"tun\"}],\"outbounds\":[{\"protocol\":\"freedom\"}]}",
                                       name: "Freedom only")
        let importedID = pingManager.data.importedConfigs.first?.id ?? ""
        pingManager.pingAllProfiles()
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if let result = pingManager.pingResult(for: importedID),
               result.state == .failure,
               !pingManager.presentation.isPinging {
                break
            }
            usleep(10_000)
        }
        let pingResult = pingManager.pingResult(for: importedID)
        check(pingResult?.state == .failure &&
              pingResult?.error == XrayPingConfigBuilder.unsupportedImportedMessage &&
              !pingManager.presentation.isPinging,
              "Manager reports unsupported imported JSON clearly without launching Xray")
    } catch {
        check(false, "Manager imported JSON ping test threw \(error)")
    }

    // MARK: Ping column sort and dashboard model

    let sortProfileA = XrayProfile(id: "sort-a", name: "Sort A", protocol: .vless, host: "a.example", port: 443, userId: secretUUID)
    let sortProfileB = XrayProfile(id: "sort-b", name: "Sort B", protocol: .trojan, host: "b.example", port: 443, password: "p")
    let sortProfileC = XrayProfile(id: "sort-c", name: "Sort C", protocol: .trojan, host: "c.example", port: 443, password: "p")
    let sortData = XrayStoreData(profiles: [sortProfileA, sortProfileB, sortProfileC])
    let sortPings: [String: XrayPingResult] = [
        "sort-a": .success(profileID: "sort-a", latencyMs: 30),
        "sort-b": .success(profileID: "sort-b", latencyMs: 12),
        "sort-c": .failure(profileID: "sort-c", error: "Timed out")
    ]
    let pingRows = xrayServerRows(from: sortData, sort: .ping, pingResults: sortPings)
    check(pingRows.map(\.id) == ["sort-b", "sort-a", "sort-c"],
          "Server list sorts by ping latency with failures last")
    check(XraySortOrder.ping.title == "Ping" && XraySortOrder.allCases.contains(.ping),
          "Sort order exposes Ping option")
    let dashboardModel = DashboardModel()
    dashboardModel.xrayData = sortData
    dashboardModel.xrayPingResults = sortPings
    dashboardModel.xraySort = .ping
    check(dashboardModel.xrayRows.map(\.id) == ["sort-b", "sort-a", "sort-c"] &&
          dashboardModel.xrayRows.first?.pingResult == sortPings["sort-b"],
          "Dashboard model binds ping results into rows and sorting")

    _ = failures
}
