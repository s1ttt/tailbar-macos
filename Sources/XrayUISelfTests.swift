import AppKit
import Darwin
import Foundation

func runXrayUISelfTests() {
    func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        selfTestCheck(condition(), message)
    }

    var tempDirectories: [URL] = []
    func tempStoreURL(_ label: String = "store") -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tailbar-xray-ui-tests-\(UUID().uuidString)", isDirectory: true)
        tempDirectories.append(directory)
        return directory.appendingPathComponent("xray-store.json")
    }
    defer {
        for directory in tempDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    let secretUUID = "11111111-2222-3333-4444-555555555555"
    let secretPassword = "trojan-super-secret"
    let secretToken = "sub-secret-token"
    let secretSS = "ss-secret-password"
    let secretJSON = "json-secret-password"
    let pbk = "SbVKOEMjK0sIlbwg4akyBg5mL5KZwwB-ed4eEE7A0Do"

    let profileA = XrayProfile(
        id: "profile-a",
        name: "Alpha Reality",
        protocol: .vless,
        host: "alpha.example",
        port: 443,
        userId: secretUUID,
        flow: "xtls-rprx-vision",
        transport: XrayTransportConfig(type: .tcp),
        security: .reality,
        tls: XrayTLSConfig(serverName: "www.example.com", fingerprint: "chrome", publicKey: pbk, shortId: "abcd"),
        sourceURI: "vless://\(secretUUID)@alpha.example:443?security=reality#Alpha",
        subscriptionID: "sub-1",
        tags: ["paid"]
    )
    let profileB = XrayProfile(
        id: "profile-b",
        name: "Beta WS",
        protocol: .trojan,
        host: "beta.example",
        port: 8443,
        password: secretPassword,
        transport: XrayTransportConfig(type: .ws, host: "cdn.example", path: "/ws"),
        security: .tls,
        tls: XrayTLSConfig(serverName: "beta.example"),
        sourceURI: "trojan://\(secretPassword)@beta.example:8443#Beta",
        subscriptionID: "sub-1",
        tags: ["paid"]
    )
    let profileDelta = XrayProfile(
        id: "profile-delta",
        name: "Delta Hy2",
        protocol: .hysteria2,
        host: "2001:db8::1",
        port: 443,
        password: "hy2-secret",
        security: .tls,
        tls: XrayTLSConfig(serverName: "delta.example", alpn: ["h3"]),
        hysteria2: XrayHysteria2Config(obfs: "salamander", obfsPassword: "obfs-secret"),
        subscriptionID: "sub-2"
    )
    let manualProfile = XrayProfile(
        id: "manual-1",
        name: "Zeta Manual",
        protocol: .shadowsocks,
        host: "manual.example",
        port: 8388,
        password: secretSS,
        method: "aes-256-gcm"
    )
    let importedConfig = XrayImportedConfig(
        id: "import-1",
        name: "Custom JSON",
        rawJSON: "{\"inbounds\":[{\"protocol\":\"tun\"}],\"outbounds\":[{\"protocol\":\"freedom\",\"settings\":{\"password\":\"\(secretJSON)\"}}]}",
        isFullConfig: true
    )
    let subscriptionOne = XraySubscription(
        id: "sub-1",
        name: "Paid Sub",
        url: "https://sub.example.com/\(secretToken)/path",
        updateInterval: 3600,
        profiles: [profileA, profileB],
        userInfo: XraySubscriptionUserInfo(upload: 100, download: 250, total: 1000, expire: 1_800_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
        skippedEntries: 1
    )
    let subscriptionTwo = XraySubscription(
        id: "sub-2",
        name: "Alpha Sub",
        url: "https://other.example.com/\(secretToken)",
        updateInterval: 86400,
        profiles: [profileDelta],
        updatedAt: Date(timeIntervalSince1970: 1_700_000_100)
    )
    let storeData = XrayStoreData(
        subscriptions: [subscriptionOne, subscriptionTwo],
        profiles: [manualProfile],
        importedConfigs: [importedConfig],
        selectedProfileID: "profile-a",
        autoConnect: true
    )

    // MARK: Store Codable, permissions, atomic write and redaction

    check(storeData.schemaVersion == 1, "Store defaults to schema version 1")
    let minimalDecoded = try! JSONDecoder().decode(XrayStoreData.self, from: Data("{}".utf8))
    check(minimalDecoded.schemaVersion == 1 && minimalDecoded.subscriptions.isEmpty &&
          minimalDecoded.profiles.isEmpty && minimalDecoded.importedConfigs.isEmpty &&
          minimalDecoded.selectedProfileID == nil && !minimalDecoded.autoConnect,
          "Store decodes minimal JSON with schema defaults")
    let directRoundTrip = try! JSONDecoder().decode(XrayStoreData.self,
                                                    from: JSONEncoder().encode(storeData))
    check(directRoundTrip == storeData, "XrayStoreData Codable round-trips subscriptions/profiles/imported/selection/autoConnect")
    check(!String(describing: storeData).contains(secretToken) &&
          !String(describing: storeData).contains(secretPassword) &&
          !String(describing: storeData).contains(secretUUID) &&
          !String(describing: storeData).contains(secretJSON) &&
          !String(describing: storeData).contains(secretSS),
          "Store data description redacts URLs, tokens, raw JSON and credentials")

    let storeURL = tempStoreURL()
    let store = XrayStore(fileURL: storeURL)
    check(try! store.load().subscriptions.isEmpty, "Missing store file loads an empty default store")
    let storeDirectory = storeURL.deletingLastPathComponent()
    let initialDirMode = (try? FileManager.default.attributesOfItem(atPath: storeDirectory.path)[.posixPermissions] as? NSNumber)?.intValue
    check(initialDirMode == nil, "Store directory is not created before the first save")

    try! store.save(storeData)
    let loaded = try! store.load()
    check(loaded == storeData, "Store save/load round-trips full Xray state")
    let fileMode = (try! FileManager.default.attributesOfItem(atPath: storeURL.path)[.posixPermissions] as! NSNumber).intValue & 0o777
    let dirMode = (try! FileManager.default.attributesOfItem(atPath: storeDirectory.path)[.posixPermissions] as! NSNumber).intValue & 0o777
    check(fileMode == 0o600, "Store file is written with 0600 permissions")
    check(dirMode == 0o700, "Store directory is created with 0700 permissions")
    let savedText = try! String(contentsOf: storeURL, encoding: .utf8)
    let savedObject = try! JSONSerialization.jsonObject(with: Data(savedText.utf8)) as! [String: Any]
    check(savedObject["schemaVersion"] as? Int == 1 &&
          savedObject["subscriptions"] != nil && savedObject["profiles"] != nil &&
          savedObject["importedConfigs"] != nil && savedObject["selectedProfileID"] as? String == "profile-a" &&
          savedObject["autoConnect"] as? Bool == true &&
          savedObject["sendHWID"] as? Bool == false,
          "Store JSON contains schema version and all persisted fields")
    let leftovers = (try! FileManager.default.contentsOfDirectory(atPath: storeDirectory.path)).filter { $0.contains(".tmp-") }
    check(leftovers.isEmpty, "Atomic store write leaves no temporary files behind")

    var changed = storeData
    changed.selectedProfileID = nil
    changed.autoConnect = false
    try! store.save(changed)
    let reloaded = try! store.load()
    check(reloaded == changed && reloaded.selectedProfileID == nil && !reloaded.autoConnect,
          "Second atomic save replaces the store contents")
    let secondMode = (try! FileManager.default.attributesOfItem(atPath: storeURL.path)[.posixPermissions] as! NSNumber).intValue & 0o777
    check(secondMode == 0o600, "Replaced store file keeps 0600 permissions")
    check(!String(describing: store).contains(secretToken), "Store description omits path contents and secrets")

    let corruptURL = tempStoreURL("corrupt")
    try! FileManager.default.createDirectory(at: corruptURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! Data("{not json \(secretToken)".utf8).write(to: corruptURL)
    do {
        _ = try XrayStore(fileURL: corruptURL).load()
        check(false, "Corrupted store must throw")
    } catch let error as XrayStoreError {
        check(error.description.contains("could not be decoded") && !error.description.contains(secretToken),
              "Corrupted store throws safe error without leaking raw contents")
    } catch {
        check(false, "Corrupted store threw unexpected error type")
    }

    let futureURL = tempStoreURL("future")
    try! FileManager.default.createDirectory(at: futureURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! Data("{\"schemaVersion\":99}".utf8).write(to: futureURL)
    do {
        _ = try XrayStore(fileURL: futureURL).load()
        check(false, "Future schema version must throw")
    } catch let error as XrayStoreError {
        check(error == .unsupportedVersion(99), "Future schema version reports unsupportedVersion")
    } catch {
        check(false, "Future schema version threw unexpected error type")
    }

    // MARK: Selection, search, sorting and presentation

    check(storeData.resolveConfig(id: "profile-a")?.displayName == "Alpha Reality",
          "resolveConfig finds a subscription profile by id")
    if case .importedConfig(let resolved)? = storeData.resolveConfig(id: "import-1") {
        check(resolved == importedConfig, "resolveConfig finds an imported pass-through config")
    } else {
        check(false, "resolveConfig must find imported config")
    }
    check(storeData.resolveConfig(id: "missing") == nil && storeData.resolveConfig(id: nil) == nil,
          "resolveConfig returns nil for missing or nil ids")
    check(storeData.subscriptionName(for: nil) == "Manual" &&
          storeData.subscriptionName(for: "sub-1") == "Paid Sub" &&
          storeData.subscriptionName(for: "unknown") == "Subscription",
          "Subscription names resolve with Manual fallback")
    check(storeData.allProfiles.count == 4 && storeData.allImportedConfigs.count == 1,
          "Store data flattens manual and subscription-owned entries")

    let nameRows = xrayServerRows(from: storeData, sort: .name)
    check(nameRows.map(\.name) == ["Alpha Reality", "Beta WS", "Custom JSON", "Delta Hy2", "Zeta Manual"],
          "Server list sorts by name")
    let alphaRow = nameRows.first { $0.id == "profile-a" }!
    check(alphaRow.protocolLabel == "VLESS" && alphaRow.endpoint == "alpha.example:443" &&
          alphaRow.securityTransport == "REALITY · TCP" && alphaRow.subscriptionName == "Paid Sub",
          "Profile row shows protocol, host:port, security/transport and subscription")
    let importedRow = nameRows.first { $0.id == "import-1" }!
    check(importedRow.protocolLabel == "JSON" && importedRow.endpoint == "Pass-through" &&
          importedRow.securityTransport == "Full JSON config" && importedRow.subscriptionName == "Manual",
          "Imported JSON row is listed as pass-through config")
    let deltaRow = nameRows.first { $0.id == "profile-delta" }!
    check(deltaRow.endpoint == "[2001:db8::1]:443" && deltaRow.securityTransport == "TLS · TCP",
          "IPv6 endpoints are bracketed and Hysteria2 row is labelled")
    check(!String(describing: alphaRow).contains(secretUUID) && !String(describing: alphaRow).contains(secretPassword),
          "Server row description omits credentials")

    check(xrayServerRows(from: storeData, query: "beta.example").map(\.id) == ["profile-b"],
          "Search matches host:port")
    check(xrayServerRows(from: storeData, query: "reality").map(\.id) == ["profile-a"],
          "Search matches security/transport")
    check(Set(xrayServerRows(from: storeData, query: "Paid Sub").map(\.id)) == Set(["profile-a", "profile-b"]),
          "Search matches subscription name")
    check(xrayServerRows(from: storeData, query: "json").map(\.id) == ["import-1"],
          "Search matches imported JSON label")
    check(xrayServerRows(from: storeData, query: "absent").isEmpty,
          "Search returns no rows for non-matching query")

    check(XraySortOrder.allCases == [.defaultOrder, .ping, .name] &&
          XraySortOrder.defaultOrder.title == "Default",
          "Sort order exposes Default first, then Latency (Ping) and Name")
    let defaultRows = xrayServerRows(from: storeData, sort: .defaultOrder)
    check(defaultRows.map(\.id) == ["manual-1", "profile-a", "profile-b", "profile-delta", "import-1"],
          "Default sort keeps original order: manual entries first, then each subscription's own order")
    check(defaultRows.first { $0.id == "profile-a" }?.name == "Alpha Reality" &&
          defaultRows.firstIndex { $0.id == "profile-a" }! < defaultRows.firstIndex { $0.id == "profile-b" }!,
          "Default sort never reorders servers alphabetically inside a subscription")

    // MARK: Subscription-grouped sections (no country grouping)

    let defaultSections = xrayServerSections(from: storeData)
    check(defaultSections.map(\.id) == ["sub-1", "sub-2", "__manual__"] &&
          defaultSections.map(\.title) == ["Paid Sub", "Alpha Sub", "Imported"],
          "Sections follow subscription store order with Imported last")
    check(defaultSections[0].rows.map(\.id) == ["profile-a", "profile-b"] &&
          defaultSections[1].rows.map(\.id) == ["profile-delta"] &&
          defaultSections[2].rows.map(\.id) == ["manual-1", "import-1"],
          "Each section keeps only its own subscription servers in their original order")
    check(defaultSections[0].subscription?.id == "sub-1" &&
          defaultSections[1].subscription?.id == "sub-2" &&
          defaultSections[2].subscription == nil &&
          defaultSections[2].isImported,
          "Subscription sections carry their subscription and Imported carries none")

    let betaSections = xrayServerSections(from: storeData, query: "beta.example")
    check(betaSections.map(\.id) == ["sub-1"] && betaSections.first?.rows.map(\.id) == ["profile-b"],
          "Search keeps only matching rows inside their subscription section")
    let jsonSections = xrayServerSections(from: storeData, query: "json")
    check(jsonSections.map(\.id) == ["__manual__"] && jsonSections.first?.rows.map(\.id) == ["import-1"],
          "Imported JSON configs search into the Imported section")
    check(xrayServerSections(from: storeData, query: "absent").isEmpty,
          "Search with no matches yields no sections")

    var dataWithEmptySubscription = storeData
    dataWithEmptySubscription.subscriptions.append(XraySubscription(id: "sub-empty", name: "Empty Sub"))
    check(xrayServerSections(from: dataWithEmptySubscription).map(\.id) == ["sub-1", "sub-2", "__manual__"],
          "Subscriptions without configs are omitted from sections")

    let pingSections = xrayServerSections(
        from: storeData,
        sort: .ping,
        pingResults: [
            "profile-a": XrayPingResult.success(profileID: "profile-a", latencyMs: 120),
            "profile-b": XrayPingResult.success(profileID: "profile-b", latencyMs: 25)
        ]
    )
    check(pingSections.first?.rows.map(\.id) == ["profile-b", "profile-a"],
          "Latency sort reorders rows inside a section only")

    let sweden = XrayProfile(id: "flag-se", name: "🇸🇪 Stockholm",
                             protocol: .vless, host: "se.example", port: 443,
                             subscriptionID: "sub-flags")
    let usa = XrayProfile(id: "flag-us", name: "🇺🇸 New York",
                          protocol: .vless, host: "us.example", port: 443,
                          subscriptionID: "sub-flags")
    let flagData = XrayStoreData(subscriptions: [
        XraySubscription(id: "sub-flags", name: "Mixed Region Sub", profiles: [sweden, usa])
    ])
    let flagSections = xrayServerSections(from: flagData)
    check(flagSections.count == 1 && flagSections[0].title == "Mixed Region Sub" &&
          flagSections[0].rows.map(\.id) == ["flag-se", "flag-us"],
          "Flag emoji in server names never splits a subscription into country groups")

    let dashboardModel = DashboardModel()
    dashboardModel.xrayData = storeData
    dashboardModel.xrayPresentation = XrayPresentation(state: .running, isOn: true, configId: "profile-a", helperReachable: true)
    check(dashboardModel.xraySort == .defaultOrder && dashboardModel.xrayCollapsedSubscriptions.isEmpty,
          "Dashboard Xray defaults to original order with every section expanded")
    dashboardModel.xrayCollapsedSubscriptions.insert("sub-1")
    check(dashboardModel.xrayCollapsedSubscriptions == ["sub-1"],
          "Collapsed subscriptions are tracked on the dashboard model")
    dashboardModel.xrayCollapsedSubscriptions.remove("sub-1")
    check(dashboardModel.xrayRows.count == 5 && dashboardModel.xrayActiveConfigID == "profile-a" &&
          dashboardModel.xraySelectedTarget?.id == "profile-a",
          "Dashboard model derives Xray rows, active config and selected target")
    check(dashboardModel.xraySections.map(\.id) == ["sub-1", "sub-2", "__manual__"],
          "Dashboard model derives subscription-grouped Xray sections")
    dashboardModel.section = "Xray"
    dashboardModel.query = "trojan"
    check(dashboardModel.xrayRows.map(\.id) == ["profile-b"] &&
          dashboardModel.xraySections.map(\.id) == ["sub-1"],
          "Dashboard Xray list and sections use shared search query")
    dashboardModel.chooseSection("Xray")
    check(dashboardModel.query.isEmpty && dashboardModel.section == "Xray",
          "Choosing Xray section clears search query")

    // MARK: Userinfo / expiry formatting

    check(XrayFormatting.size(0) == "0 B" && XrayFormatting.size(1024) == "1.0 KB" &&
          XrayFormatting.size(1536) == "1.5 KB", "Byte formatting matches app style")
    check(XrayFormatting.duration(90_000) == "1d 1h" && XrayFormatting.duration(5_400) == "1h 30m" &&
          XrayFormatting.duration(300) == "5m", "Duration formatting uses compact units")
    let info = XraySubscriptionUserInfo(upload: 100, download: 250, total: 1000, expire: 1_800_000_000)
    check(XrayFormatting.trafficLine(for: info) == "Used 350 B of 1000 B · 650 B left",
          "Userinfo traffic line shows used/total/remaining")
    check(XrayFormatting.trafficLine(for: XraySubscriptionUserInfo(total: 2048)) == "Total 2.0 KB" &&
          XrayFormatting.trafficLine(for: XraySubscriptionUserInfo(upload: 350)) == "Used 350 B" &&
          XrayFormatting.trafficLine(for: nil) == nil,
          "Userinfo traffic line handles partial metadata and nil")
    let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
    check(XrayFormatting.expiryLine(for: XraySubscriptionUserInfo(expire: 1_800_000_000 + 2 * 86400), now: fixedNow) == "Expires in 2d",
          "Expiry line formats future days")
    check(XrayFormatting.expiryLine(for: XraySubscriptionUserInfo(expire: 1_800_000_000 + 5 * 3600 + 30 * 60), now: fixedNow) == "Expires in 5h 30m",
          "Expiry line formats future hours/minutes")
    check(XrayFormatting.expiryLine(for: XraySubscriptionUserInfo(expire: 1_800_000_000 - 3600), now: fixedNow) == "Expired 1h ago",
          "Expiry line formats past expiry")
    check(XrayFormatting.expiryLine(for: XraySubscriptionUserInfo(expire: 0), now: fixedNow) == "No expiry date" &&
          XrayFormatting.expiryLine(for: XraySubscriptionUserInfo(), now: fixedNow) == "No expiry date" &&
          XrayFormatting.expiryLine(for: nil, now: fixedNow) == nil,
          "Expiry line handles missing/zero expiry")
    check(XrayFormatting.summaryLines(for: info, now: fixedNow).count == 2 &&
          XrayFormatting.updatedLine(for: nil) == "Never updated" &&
          XrayFormatting.updatedLine(for: fixedNow.addingTimeInterval(-120), now: fixedNow) == "Updated 2m ago",
          "Userinfo summary and updated-line formatting work together")

    // MARK: Auto-update policy

    check(XrayAutoUpdatePolicy.effectiveInterval(60) == 300 &&
          XrayAutoUpdatePolicy.effectiveInterval(0) == 86400 &&
          XrayAutoUpdatePolicy.effectiveInterval(-10) == 86400 &&
          XrayAutoUpdatePolicy.effectiveInterval(3600) == 3600 &&
          XrayAutoUpdatePolicy.normalizedInterval(120) == 300,
          "Auto-update interval clamps to a 5 minute minimum and defaults invalid values")
    check(XrayAutoUpdatePolicy.intervalLabel(300) == "5 min" &&
          XrayAutoUpdatePolicy.intervalLabel(3600) == "1 hour" &&
          XrayAutoUpdatePolicy.intervalLabel(21600) == "6 hours" &&
          XrayAutoUpdatePolicy.intervalLabel(86400) == "24 hours",
          "Auto-update interval labels are human readable")
    let dueNow = Date(timeIntervalSince1970: 1_800_000_000)
    var policySub = XraySubscription(name: "Due", url: "https://example.com/sub", updateInterval: 3600)
    check(XrayAutoUpdatePolicy.isDue(policySub, now: dueNow), "Subscription without updatedAt is due")
    policySub.updatedAt = dueNow.addingTimeInterval(-100)
    check(!XrayAutoUpdatePolicy.isDue(policySub, now: dueNow), "Recently updated subscription is not due")
    policySub.updatedAt = dueNow.addingTimeInterval(-4000)
    check(XrayAutoUpdatePolicy.isDue(policySub, now: dueNow), "Subscription past its interval is due")
    check(!XrayAutoUpdatePolicy.isDue(policySub, now: dueNow, lastAttempt: dueNow.addingTimeInterval(-100)),
          "Recent failed attempt suppresses repeated auto-refresh")
    check(XrayAutoUpdatePolicy.isDue(policySub, now: dueNow, lastAttempt: dueNow.addingTimeInterval(-4000)),
          "Old attempt allows retry")
    check(XrayAutoUpdatePolicy.isDue(policySub, now: dueNow, lastAttempt: dueNow.addingTimeInterval(-301)),
          "Failed attempt retries after 5 minutes even when interval is longer")
    policySub.updateInterval = 60
    policySub.updatedAt = dueNow.addingTimeInterval(-200)
    check(!XrayAutoUpdatePolicy.isDue(policySub, now: dueNow),
          "Stored sub-5-minute interval is treated as 5 minutes")
    policySub.updatedAt = dueNow.addingTimeInterval(-400)
    check(XrayAutoUpdatePolicy.isDue(policySub, now: dueNow),
          "Stored sub-5-minute interval becomes due after 5 minutes")
    var noURLSub = policySub
    noURLSub.url = nil
    check(!XrayAutoUpdatePolicy.isDue(noURLSub, now: dueNow), "Subscriptions without URL never auto-update")
    policySub.updatedAt = dueNow
    let dueList = XrayAutoUpdatePolicy.dueSubscriptions(in: [policySub, subscriptionOne, noURLSub],
                                                        now: dueNow,
                                                        lastAttempts: [:])
    check(dueList.count == 1 && dueList.first?.id == subscriptionOne.id,
          "dueSubscriptions filters due subscriptions with URLs")

    // MARK: Import, parse and serialization errors

    do {
        _ = try XrayImporter.importText("   \n")
        check(false, "Empty import text must throw")
    } catch let error as XrayImportError {
        check(error == .emptyInput, "Empty import text throws emptyInput")
    } catch {
        check(false, "Empty import text threw unexpected error")
    }
    let importList = """
    trojan://pass@example.com:443#Trojan One
    not a valid URI
    vless://\(secretUUID)@example.org:443?security=none#VLESS One
    """
    let imported = try! XrayImporter.importText(importList)
    check(imported.profiles.count == 2 && imported.skipped == 1 &&
          imported.summary.contains("Imported 2 servers") && imported.summary.contains("skipped 1 invalid line"),
          "Multi-line import parses valid URIs and reports skipped lines")
    check(imported.profiles.contains { $0.sourceURI?.contains(secretUUID) == true } &&
          !imported.summary.contains(secretUUID) && !imported.summary.contains("pass@"),
          "Import summary never echoes URI credentials")
    do {
        _ = try XrayImporter.importText("vless://\(secretToken)@example.com")
        check(false, "Malformed single URI must throw")
    } catch let error as XrayImportError {
        check(error.description.contains("port") &&
              !error.description.contains(secretToken),
              "Malformed single URI reports clear parse error without echoing secret")
    } catch {
        check(false, "Malformed single URI threw unexpected error")
    }
    let jsonImport = try! XrayImporter.importText(
        "{\"inbounds\":[{\"protocol\":\"tun\"}],\"outbounds\":[{\"protocol\":\"freedom\",\"settings\":{\"password\":\"\(secretJSON)\"}}]}",
        name: "Pasted JSON"
    )
    check(jsonImport.profiles.isEmpty && jsonImport.importedConfigs.count == 1 &&
          jsonImport.importedConfigs[0].isFullConfig &&
          jsonImport.importedConfigs[0].name == "Pasted JSON" &&
          jsonImport.summary.contains("Imported 1 JSON config"),
          "Pasted full Xray JSON imports as pass-through config")
    check(!String(describing: jsonImport.importedConfigs[0]).contains(secretJSON),
          "Imported config description omits raw JSON secrets")
    do {
        _ = try XrayImporter.importText("{\"outbounds\":[")
        check(false, "Malformed JSON import must throw")
    } catch let error as XrayImportError {
        check(error.description.contains("malformed JSON"), "Malformed JSON import gives clear parse error")
    } catch {
        check(false, "Malformed JSON import threw unexpected error")
    }
    let uriArrayImport = try! XrayImporter.importText("[\"trojan://pass@example.com:443#From Array\"]")
    check(uriArrayImport.profiles.count == 1 && uriArrayImport.profiles[0].name == "From Array",
          "JSON array of URI strings imports as profiles")
    let base64Lines = Data("trojan://pass@example.com:443#Base64 One".utf8).base64EncodedString()
    let base64Import = try! XrayImporter.importText(base64Lines)
    check(base64Import.profiles.count == 1 && base64Import.profiles[0].name == "Base64 One",
          "Base64 URI-list paste imports as profiles")

    let tempImportDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("tailbar-xray-import-\(UUID().uuidString)", isDirectory: true)
    tempDirectories.append(tempImportDir)
    try! FileManager.default.createDirectory(at: tempImportDir, withIntermediateDirectories: true)
    let txtURL = tempImportDir.appendingPathComponent("nodes.txt")
    try! Data(importList.utf8).write(to: txtURL)
    let fileImport = try! XrayImporter.importFile(at: txtURL)
    check(fileImport.profiles.count == 2 && fileImport.skipped == 1,
          "Text file import parses URI lists")
    let jsonURL = tempImportDir.appendingPathComponent("myconfig.json")
    try! Data("{\"inbounds\":[{\"protocol\":\"tun\"}],\"outbounds\":[{\"protocol\":\"freedom\"}]}".utf8).write(to: jsonURL)
    let jsonFileImport = try! XrayImporter.importFile(at: jsonURL)
    check(jsonFileImport.importedConfigs.count == 1 &&
          jsonFileImport.importedConfigs[0].name == "myconfig" &&
          jsonFileImport.importedConfigs[0].isFullConfig,
          "JSON file import uses filename as default config name")
    do {
        _ = try XrayImporter.importFile(at: tempImportDir.appendingPathComponent("missing.json"))
        check(false, "Missing import file must throw")
    } catch let error as XrayImportError {
        check(error.description.contains("Could not read file") && error.description.contains("missing.json"),
              "Missing import file gives clear error naming only the file")
    } catch {
        check(false, "Missing import file threw unexpected error")
    }

    let defaultOptions = XrayManager.makeBuildOptions()
    check(defaultOptions.inboundMode == .tun && defaultOptions.tun.mtu == 1500 &&
          defaultOptions.tun.excludeTailnet,
          "Centralized build options default to TUN mode")
    let managerURL = tempStoreURL("manager")
    let missingSocket = "/private/tmp/tailbar-missing-helper-ui-\(UUID().uuidString).sock"
    let missingClient = XrayHelperClient(socketPath: missingSocket, connectTimeout: 0.2, responseTimeout: 0.2)
    let manager = XrayManager(store: XrayStore(fileURL: managerURL), client: missingClient)

    let profileValue = try! manager.buildConfigValue(for: .profile(profileA))
    check(profileValue.objectValue?["inbounds"]?.arrayValue?.first?.objectValue?["protocol"]?.stringValue == "tun" &&
          profileValue.objectValue?["outbounds"]?.arrayValue?.first?.objectValue?["protocol"]?.stringValue == "vless",
          "Profile builds JSONValue with TUN inbound and VLESS outbound")
    let proxyOptions = XrayBuildOptions(inboundMode: .proxy,
                                        proxy: XrayProxyInboundSettings(enableSOCKS: true, enableHTTP: false))
    let proxyValue = try! manager.buildConfigValue(for: .profile(profileA), options: proxyOptions)
    check(proxyValue.objectValue?["inbounds"]?.arrayValue?.first?.objectValue?["protocol"]?.stringValue == "socks",
          "Build options override selects proxy inbound mode")
    let importedValue = try! manager.buildConfigValue(for: .importedConfig(importedConfig))
    check(importedValue.objectValue?["inbounds"]?.arrayValue?.count == 1 &&
          importedValue.objectValue?["outbounds"]?.arrayValue?.first?.objectValue?["protocol"]?.stringValue == "freedom",
          "Imported Xray JSON config passes through to JSONValue")
    var badProfile = manualProfile
    badProfile.port = 70000
    do {
        _ = try manager.buildConfigValue(for: .profile(badProfile))
        check(false, "Invalid profile must fail config build")
    } catch let error as XrayConfigError {
        check(error.description.contains("port") && !error.description.contains(secretSS),
              "Invalid profile reports config error without leaking credentials")
    } catch {
        check(false, "Invalid profile threw unexpected error type")
    }
    do {
        _ = try manager.buildConfigValue(for: .importedConfig(XrayImportedConfig(name: "bad", rawJSON: "{oops \(secretJSON)", isFullConfig: true)))
        check(false, "Malformed imported config must fail build")
    } catch let error as XrayConfigError {
        check(error.description.contains("malformed JSON") && !error.description.contains(secretJSON),
              "Malformed imported config reports clear error without raw JSON")
    } catch {
        check(false, "Malformed imported config threw unexpected error type")
    }
    check(xrayErrorMessage(XrayManagerError.serializationFailed("config is not valid JSON")).contains("not valid JSON"),
          "Serialization error message is clear")

    // MARK: Manager store operations

    do {
        _ = try manager.addSubscription(url: "ftp://example.com/sub")
        check(false, "Non-http subscription URL must be rejected")
    } catch let error as XrayManagerError {
        check(error == .invalidSubscriptionURL, "Invalid subscription URL throws typed error")
    } catch {
        check(false, "Invalid subscription URL threw unexpected error")
    }
    let added = try! manager.addSubscription(url: "  https://sub.example.com/\(secretToken)  ",
                                             name: " ",
                                             updateInterval: 60)
    check(added.name == "Subscription 1" && added.updateInterval == 300 &&
          added.url == "https://sub.example.com/\(secretToken)",
          "Adding subscription normalizes name, URL and minimum interval")
    check(manager.data.subscriptions.count == 1 &&
          (try! manager.store.load()).subscriptions.count == 1 &&
          !String(describing: manager.data).contains(secretToken) &&
          !String(describing: manager).contains(secretToken),
          "Subscription is persisted and redacted")
    try! manager.setSubscriptionInterval(id: added.id, seconds: 7200)
    check(manager.data.subscriptions[0].updateInterval == 7200, "Subscription interval can be updated")
    try! manager.setSubscriptionInterval(id: added.id, seconds: 30)
    check(manager.data.subscriptions[0].updateInterval == 300, "Subscription interval update enforces minimum")
    try! manager.setAutoConnect(true)
    let reloadedManager = XrayManager(store: XrayStore(fileURL: managerURL), client: missingClient)
    check(reloadedManager.data.autoConnect && reloadedManager.data.subscriptions.count == 1,
          "Manager reloads autoConnect and subscriptions from disk")
    try! manager.setAutoConnect(false)
    check(!manager.data.autoConnect, "AutoConnect can be disabled")

    let importResult = try! manager.importText("trojan://pass@example.com:443#Manager Import")
    check(importResult.profiles.count == 1 && manager.data.profiles.count == 1 &&
          manager.data.selectedProfileID == importResult.profiles[0].id &&
          (try! manager.store.load()).profiles.count == 1,
          "Manager imports and auto-selects the first manual config")
    let removed = try! manager.removeManualConfig(id: importResult.profiles[0].id)
    check(removed && manager.data.profiles.isEmpty && manager.data.selectedProfileID == nil,
          "Removing manual config clears selection and persists")
    check(try! manager.removeManualConfig(id: "missing") == false,
          "Removing unknown manual config returns false")
    let fileResult = try! manager.importFile(at: jsonURL)
    check(fileResult.importedConfigs.count == 1 && manager.data.importedConfigs.count == 1 &&
          manager.data.selectedProfileID == fileResult.importedConfigs[0].id,
          "Manager imports JSON file and selects it when nothing was selected")
    try! manager.removeSubscription(id: added.id)
    check(manager.data.subscriptions.isEmpty, "Subscription can be removed")

    // MARK: Favorites, pinned subscriptions, edit/copy helpers

    check(storeData.favoriteProfileIDs.isEmpty && !storeData.isFavorite(id: "profile-a"),
          "Store favorites default to empty")
    var favoriteData = storeData
    check(favoriteData.toggleFavorite(id: "profile-b") && favoriteData.isFavorite(id: "profile-b") &&
          favoriteData.favoriteProfileIDs == ["profile-b"],
          "toggleFavorite adds favorite profile ID")
    check(!favoriteData.toggleFavorite(id: "profile-b") && !favoriteData.isFavorite(id: "profile-b") &&
          favoriteData.favoriteProfileIDs.isEmpty,
          "toggleFavorite removes favorite profile ID")
    favoriteData.toggleFavorite(id: "profile-b")
    favoriteData.toggleFavorite(id: "profile-delta")
    favoriteData.toggleFavorite(id: "manual-1")

    let favURL = tempStoreURL("favorites")
    let favStore = XrayStore(fileURL: favURL)
    try! favStore.save(favoriteData)
    check(try! favStore.load().favoriteProfileIDs == ["profile-b", "profile-delta", "manual-1"] &&
          favStore.isFavorite(id: "profile-delta"),
          "Favorites persist through XrayStore save/load")
    let legacyFavURL = tempStoreURL("legacy-favorites")
    try! FileManager.default.createDirectory(at: legacyFavURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! Data("{\"schemaVersion\":1,\"profiles\":[]}".utf8).write(to: legacyFavURL)
    check(try! XrayStore(fileURL: legacyFavURL).load().favoriteProfileIDs.isEmpty,
          "Legacy xray-store.json without favoriteProfileIDs decodes without error")

    let favManager = XrayManager(store: XrayStore(fileURL: tempStoreURL("favorites-manager")), client: missingClient)
    try! favManager.importText("trojan://pass@example.com:443#Fav Manager")
    let favProfileID = favManager.data.profiles[0].id
    check(try! favManager.toggleFavorite(id: favProfileID) && favManager.isFavorite(id: favProfileID) &&
          (try! favManager.store.load()).isFavorite(id: favProfileID),
          "Manager toggleFavorite persists to disk")
    check(XrayManager(store: favManager.store, client: missingClient).isFavorite(id: favProfileID),
          "Favorites survive manager reload")

    let favoriteSections = xrayServerSections(from: favoriteData)
    check(favoriteSections.map(\.id) == ["__favorites__", "sub-1", "sub-2", "__manual__"] &&
          favoriteSections.first?.title == "Favorites" && favoriteSections.first?.isFavorites == true,
          "Favorites section is the very first section above subscriptions")
    check(favoriteSections.first?.rows.map(\.id) == ["profile-b", "profile-delta", "manual-1"],
          "Favorites section contains all favorited servers in store order")
    let favoriteQuery = xrayServerSections(from: favoriteData, query: "beta.example")
    check(favoriteQuery.map(\.id) == ["__favorites__", "sub-1"] &&
          favoriteQuery.first?.rows.map(\.id) == ["profile-b"],
          "Favorites section respects search query")
    let favoriteQueryMiss = xrayServerSections(from: favoriteData, query: "Alpha Reality")
    check(favoriteQueryMiss.map(\.id) == ["sub-1"] && favoriteQueryMiss.first?.isFavorites == false,
          "Favorites section is hidden when no favorite matches query")
    let favoritePing = xrayServerSections(from: favoriteData, sort: .ping, pingResults: [
        "manual-1": XrayPingResult.success(profileID: "manual-1", latencyMs: 20),
        "profile-b": XrayPingResult.success(profileID: "profile-b", latencyMs: 100)
    ])
    check(favoritePing.first?.rows.map(\.id) == ["manual-1", "profile-b", "profile-delta"],
          "Favorites section respects selected sort order")

    var pinnedData = storeData
    pinnedData.subscriptions[1].isPinned = true
    pinnedData.favoriteProfileIDs = ["profile-delta"]
    let pinnedSections = xrayServerSections(from: pinnedData)
    check(pinnedSections.map(\.id) == ["__favorites__", "sub-2", "sub-1", "__manual__"],
          "Pinned subscriptions sort above unpinned subscriptions right below Favorites")
    check(xrayOrderedSubscriptions(pinnedData.subscriptions).map(\.id) == ["sub-2", "sub-1"],
          "Subscription ordering helper puts pinned first and preserves relative order")

    let legacySubJSON = #"{"id":"legacy","name":"Legacy","updateInterval":3600,"profiles":[],"importedConfigs":[],"skippedEntries":0}"#
    let legacySub = try! JSONDecoder().decode(XraySubscription.self, from: Data(legacySubJSON.utf8))
    check(!legacySub.isPinned && legacySub.isAutoUpdateEnabled && legacySub.updateInterval == 3600,
          "Legacy subscription missing isPinned/auto-update decodes with safe defaults")
    var pinnedSub = subscriptionOne
    pinnedSub.isPinned = true
    pinnedSub.isAutoUpdateEnabled = false
    let pinnedRoundTrip = try! JSONDecoder().decode(XraySubscription.self, from: JSONEncoder().encode(pinnedSub))
    check(pinnedRoundTrip == pinnedSub && pinnedRoundTrip.isPinned && !pinnedRoundTrip.isAutoUpdateEnabled,
          "Subscription pin and manual auto-update flags round-trip")

    let subEditURL = tempStoreURL("sub-edit")
    let subEditStore = XrayStore(fileURL: subEditURL)
    try! subEditStore.save(XrayStoreData(subscriptions: [
        XraySubscription(id: "sub-a", name: "First", url: "https://example.com/first"),
        XraySubscription(id: "sub-b", name: "Second", url: "https://example.com/second")
    ]))
    let subEditManager = XrayManager(store: subEditStore, client: missingClient)
    check(try! subEditManager.setSubscriptionPinned(id: "sub-b", isPinned: true) &&
          subEditManager.data.subscriptions.first { $0.id == "sub-b" }?.isPinned == true &&
          (try! subEditStore.load()).subscriptions.first { $0.id == "sub-b" }?.isPinned == true,
          "Pin subscription persists on disk")
    check(try! subEditManager.toggleSubscriptionPinned(id: "sub-b") == false &&
          subEditManager.data.subscriptions.first { $0.id == "sub-b" }?.isPinned == false,
          "Toggle subscription pin unpins and persists")
    try! subEditManager.updateSubscription(id: "sub-a", name: "  Renamed  ", url: " https://example.com/renamed ")
    check(subEditManager.data.subscriptions.first { $0.id == "sub-a" }?.name == "Renamed" &&
          subEditManager.data.subscriptions.first { $0.id == "sub-a" }?.url == "https://example.com/renamed" &&
          (try! subEditStore.load()).subscriptions.first { $0.id == "sub-a" }?.url == "https://example.com/renamed",
          "Subscription edit trims and persists name and URL")
    do {
        try subEditManager.updateSubscription(id: "sub-a", name: "Bad", url: "ftp://invalid")
        check(false, "Subscription edit rejects invalid URL")
    } catch let error as XrayManagerError {
        check(error == .invalidSubscriptionURL, "Subscription edit invalid URL throws typed error")
    } catch {
        check(false, "Subscription edit threw unexpected error")
    }
    try! subEditManager.setSubscriptionAutoUpdate(id: "sub-a", enabled: false)
    let manualSub = subEditManager.data.subscriptions.first { $0.id == "sub-a" }!
    check(!manualSub.isAutoUpdateEnabled && !XrayAutoUpdatePolicy.isDue(manualSub, now: dueNow.addingTimeInterval(86400 * 30)),
          "Manual auto-update disables due refresh")
    try! subEditManager.setSubscriptionInterval(id: "sub-a", seconds: 3600)
    let resumedSub = subEditManager.data.subscriptions.first { $0.id == "sub-a" }!
    check(resumedSub.isAutoUpdateEnabled && resumedSub.updateInterval == 3600,
          "Choosing an interval re-enables auto-update")

    check(xraySubscriptionTargetIDs(from: storeData, subscriptionID: "sub-1") == ["profile-a", "profile-b"] &&
          xraySubscriptionTargetIDs(from: storeData, subscriptionID: "sub-2") == ["profile-delta"] &&
          xraySubscriptionTargetIDs(from: storeData, subscriptionID: "missing").isEmpty,
          "Per-subscription ping target IDs filter to one subscription")
    let subJSONData = XrayStoreData(subscriptions: [
        XraySubscription(id: "sub-json", name: "JSON Sub", importedConfigs: [importedConfig])
    ])
    check(xraySubscriptionTargetIDs(from: subJSONData, subscriptionID: "sub-json") == ["import-1"],
          "Per-subscription ping targets include imported JSON configs")
    check(xraySubscriptionCopyText(subscriptionOne) == "https://sub.example.com/\(secretToken)/path" &&
          xraySubscriptionCopyText(XraySubscription(name: "Blank", url: "  ")) == nil,
          "Subscription copy helper returns trimmed URL or nil")

    var refreshedProfile = profileB
    refreshedProfile.id = "profile-b-fresh-id"
    refreshedProfile.sourceURI = "trojan://changed@beta.example:8443#Beta"
    let refreshedSub = XraySubscription(id: "sub-1", name: "Paid Sub",
                                        url: subscriptionOne.url,
                                        profiles: [refreshedProfile],
                                        isPinned: true)
    var storedPinnedSub = subscriptionOne
    storedPinnedSub.isPinned = true
    let reconciledSub = XraySubscriptionReconciler.preservingIDs(in: refreshedSub, from: storedPinnedSub)
    check(reconciledSub.profiles.first?.id == "profile-b" && reconciledSub.isPinned,
          "Reconciler preserves profile IDs and pin flag across refresh")
    let remappedFavorites = XrayFavoriteReconciler.remapping(["profile-b", "profile-a"],
                                                             from: subscriptionOne,
                                                             to: refreshedSub)
    check(remappedFavorites == ["profile-b-fresh-id"],
          "Favorites remap by stable server key when refresh regenerates profile ID")
    let keptFavorites = XrayFavoriteReconciler.remapping(["profile-b"],
                                                         from: subscriptionOne,
                                                         to: reconciledSub)
    check(keptFavorites == ["profile-b"],
          "Favorites keep matching profile ID after refresh reconciliation")
    let dashboardFav = DashboardModel()
    dashboardFav.xrayData = favoriteData
    check(dashboardFav.isFavorite(id: "profile-b") && !dashboardFav.isFavorite(id: "profile-a"),
          "Dashboard model exposes isFavorite")
    var dashboardToggled: String?
    dashboardFav.onXrayToggleFavorite = { dashboardToggled = $0 }
    dashboardFav.toggleFavorite(id: "profile-b")
    check(dashboardToggled == "profile-b", "Dashboard model forwards toggleFavorite")
    check(dashboardFav.copySubscriptionURL(subscriptionOne) &&
          NSPasteboard.general.string(forType: .string) == xraySubscriptionCopyText(subscriptionOne),
          "Dashboard copySubscriptionURL copies URL to pasteboard")

    // MARK: Row metadata, copy helpers, latency tones and dashboard wiring

    check(xrayRowMetadataLine(alphaRow) == "VLESS · REALITY · TCP · alpha.example:443" &&
          xrayRowMetadataLine(importedRow) == "JSON · Full JSON config",
          "Row metadata line shows protocol, security/transport and endpoint")

    let alphaTarget = XrayConfigTarget.profile(profileA)
    let importedTarget = XrayConfigTarget.importedConfig(importedConfig)
    check(xrayServerShareText(alphaTarget) == profileA.sourceURI &&
          xrayServerShareText(.profile(profileDelta)) == nil &&
          xrayServerShareText(importedTarget) == nil,
          "Share link helper returns stored profile URI or nil")
    check(xrayServerEndpointText(alphaTarget) == "alpha.example:443" &&
          xrayServerEndpointText(.profile(profileDelta)) == "[2001:db8::1]:443" &&
          xrayServerEndpointText(importedTarget) == nil,
          "Endpoint helper formats host:port and skips pass-through configs")
    let alphaJSON = xrayServerJSONConfigText(alphaTarget)
    var alphaJSONValid = false
    if let alphaJSON,
       let raw = try? JSONSerialization.jsonObject(with: Data(alphaJSON.utf8)),
       let object = raw as? [String: Any],
       let outbounds = object["outbounds"] as? [Any] {
        alphaJSONValid = !outbounds.isEmpty && alphaJSON.contains("vless")
    }
    check(alphaJSONValid, "JSON config helper builds Xray JSON for profiles")
    check(xrayServerJSONConfigText(importedTarget) == importedConfig.rawJSON,
          "JSON config helper returns raw JSON for imported configs")
    let dashboardCopy = DashboardModel()
    check(dashboardCopy.copyServerShareLink(for: alphaTarget) &&
          NSPasteboard.general.string(forType: .string) == profileA.sourceURI &&
          dashboardCopy.copyServerEndpoint(for: alphaTarget) &&
          NSPasteboard.general.string(forType: .string) == "alpha.example:443" &&
          dashboardCopy.copyServerJSONConfig(for: alphaTarget) &&
          NSPasteboard.general.string(forType: .string) == alphaJSON,
          "Dashboard copy helpers write share link, endpoint and JSON config")
    check(!dashboardCopy.copyServerShareLink(for: importedTarget),
          "Copy share link returns false for configs without a share URI")

    check(xrayLatencyTone(for: .success(profileID: "x", latencyMs: 119)) == .good &&
          xrayLatencyTone(for: .success(profileID: "x", latencyMs: 120)) == .fair &&
          xrayLatencyTone(for: .success(profileID: "x", latencyMs: 249)) == .fair &&
          xrayLatencyTone(for: .success(profileID: "x", latencyMs: 250)) == .slow &&
          xrayLatencyTone(for: .success(profileID: "x", latencyMs: 500)) == .slow &&
          xrayLatencyTone(for: .success(profileID: "x", latencyMs: 501)) == .bad,
          "Latency tone buckets map <120, 120–249, 250–500 and >500ms")
    check(xrayLatencyTone(for: .failure(profileID: "x", error: "timeout")) == .bad &&
          xrayLatencyTone(for: .pending(profileID: "x")) == .neutral &&
          xrayLatencyTone(for: .cancelled(profileID: "x")) == .neutral &&
          xrayLatencyTone(for: nil) == .neutral,
          "Failure is bad while pending, cancelled and missing pings are neutral")
    check(xrayLatencyPillLabel(for: .success(profileID: "x", latencyMs: 91)) == "91 ms" &&
          xrayLatencyPillLabel(for: .failure(profileID: "x", error: "timeout")) == "n/a" &&
          xrayLatencyPillLabel(for: .pending(profileID: "x")) == "…" &&
          xrayLatencyPillLabel(for: nil) == "n/a",
          "Latency pill label formats ms and n/a fallbacks")
    check(xrayPingAgeLabel(for: fixedNow, now: fixedNow) == "just now" &&
          xrayPingAgeLabel(for: fixedNow.addingTimeInterval(-180), now: fixedNow) == "3m ago" &&
          xrayPingAgeLabel(for: nil) == nil,
          "Ping age label formats relative timestamps")

    check(xrayAutoUpdateShortLabel(300) == "5m" &&
          xrayAutoUpdateShortLabel(3600) == "1h" &&
          xrayAutoUpdateShortLabel(43200) == "12h" &&
          xrayAutoUpdateShortLabel(86400) == "24h",
          "Short auto-update labels use compact m/h units")
    var metaSubscription = subscriptionOne
    metaSubscription.userInfo = XraySubscriptionUserInfo(
        upload: 100,
        download: 250,
        total: 1000,
        expire: Int64(fixedNow.timeIntervalSince1970) + 216 * 86400
    )
    let metaLine = xraySubscriptionMetaLine(for: metaSubscription, now: fixedNow) ?? ""
    check(metaLine.contains("Used 350 B of 1000 B") &&
          metaLine.contains("Expires in 216d") &&
          metaLine.hasSuffix("ago"),
          "Subscription meta line combines traffic, expiry and updated age")
    check(xraySubscriptionMetaLine(for: XraySubscription(name: "Bare")) == nil &&
          xraySubscriptionDetailLines(for: metaSubscription, now: fixedNow).count == 3,
          "Subscription meta line hides without metadata and detail lines include update age")

    var pingFavoritesCount = 0
    let dashboardPingFav = DashboardModel()
    dashboardPingFav.onXrayPingFavorites = { pingFavoritesCount += 1 }
    dashboardPingFav.pingXrayFavorites()
    check(pingFavoritesCount == 1, "Dashboard model forwards Ping Favorites callback")

    var connectedServerID: String?
    let dashboardConnect = DashboardModel()
    dashboardConnect.onXrayConnectConfig = { connectedServerID = $0 }
    dashboardConnect.activateXrayServer(id: "profile-a")
    check(connectedServerID == "profile-a",
          "Dashboard activate forwards double-click connect callback")

    var fallbackSelectID: String?
    var fallbackToggleCount = 0
    let dashboardFallback = DashboardModel()
    dashboardFallback.onXraySelectConfig = { fallbackSelectID = $0 }
    dashboardFallback.onXrayToggle = { fallbackToggleCount += 1 }
    dashboardFallback.xrayPresentation = XrayPresentation(state: .disabled, isOn: false)
    dashboardFallback.activateXrayServer(id: "profile-b")
    check(fallbackSelectID == "profile-b" && fallbackToggleCount == 1,
          "Dashboard activate fallback selects then starts when Xray is off")

    // MARK: Manager helper lifecycle (missing helper + mock helper)

    let emptyManager = XrayManager(store: XrayStore(fileURL: tempStoreURL("empty")), client: missingClient)
    do {
        try emptyManager.enableXray()
        check(false, "Enabling Xray without selected config must throw")
    } catch let error as XrayManagerError {
        check(error == .noConfigSelected && emptyManager.presentation.state == .failed &&
              !emptyManager.presentation.isOn &&
              emptyManager.presentation.lastError?.contains("Select a profile") == true,
              "Enabling without a config reports clear failure and stays off")
    } catch {
        check(false, "Enabling without a config threw unexpected error")
    }

    // Missing helper socket: start must fail clearly, stay failed/off and keep selection.
    let failingURL = tempStoreURL("failing")
    let failingManager = XrayManager(store: XrayStore(fileURL: failingURL), client: missingClient)
    let selectedImport = try! failingManager.importText("vless://\(secretUUID)@example.com:443?security=none#Missing Helper")
    let selectedID = selectedImport.profiles[0].id
    do {
        try failingManager.enableXray()
        check(false, "Enabling with missing helper must fail")
    } catch {
        let p = failingManager.presentation
        check(p.state == .failed && !p.isOn && !p.helperReachable &&
              p.lastError?.contains("Cannot connect to Tailbar helper") == true &&
              !(p.lastError?.contains(secretUUID) ?? false) &&
              failingManager.data.selectedProfileID == selectedID,
              "Failed start with missing helper shows error, stays off and keeps selected profile")
    }
    check(failingManager.presentation.configId == nil && failingManager.presentation.pid == nil,
          "Failed start never claims a running config or PID")

    // Mock helper: start A succeeds, live switch to B is rejected by validation,
    // previous A keeps running and selection stays on A, then stop disables.
    let helperProfileA = profileA
    let helperProfileB = profileB
    let mockStoreData = XrayStoreData(profiles: [helperProfileA, helperProfileB],
                                      selectedProfileID: helperProfileA.id)
    let mockStore = XrayStore(fileURL: tempStoreURL("mock"))
    try! mockStore.save(mockStoreData)
    let mockSocketPath = "/private/tmp/tailbar-xray-ui-mock-\(UUID().uuidString).sock"
    var mockHelper: XrayMockHelper?
    let mockHandler: (XrayHelperRequest) -> XrayHelperResponse = { request in
        switch (request.action, request.configId) {
        case (.start, helperProfileA.id):
            return .success(id: request.id, status: XrayStatus(state: .running, pid: 4242, configId: helperProfileA.id))
        case (.start, helperProfileB.id):
            return .failure(id: request.id, code: .validationFailed, message: "Invalid Xray config: bad outbound")
        case (.status, _):
            return .success(id: request.id, status: XrayStatus(state: .running, pid: 4242, configId: helperProfileA.id))
        case (.stop, _):
            return .success(id: request.id, status: XrayStatus(state: .disabled))
        default:
            return .failure(id: request.id, code: .internalError, message: "unexpected mock request")
        }
    }
    mockHelper = XrayMockHelper(socketPath: mockSocketPath, expectedCount: 4, handler: mockHandler)
    if let mockHelper {
        mockHelper.start()
        let mockClient = XrayHelperClient(socketPath: mockSocketPath, connectTimeout: 1, responseTimeout: 3)
        let mockManager = XrayManager(store: mockStore, client: mockClient)
        try! mockManager.enableXray()
        check(mockManager.presentation.state == .running && mockManager.presentation.isOn &&
              mockManager.presentation.configId == helperProfileA.id &&
              mockManager.presentation.pid == 4242 &&
              mockManager.presentation.activeConfigName == "Alpha Reality" &&
              mockManager.data.selectedProfileID == helperProfileA.id,
              "Enable starts helper with selected config id and applies running status")
        do {
            try mockManager.selectConfig(id: helperProfileB.id)
            check(false, "Live switch rejected by helper validation must throw")
        } catch {
            let p = mockManager.presentation
            check(p.state == .running && p.isOn && p.configId == helperProfileA.id &&
                  p.activeConfigName == "Alpha Reality" &&
                  p.lastError?.contains("bad outbound") == true &&
                  mockManager.data.selectedProfileID == helperProfileA.id &&
                  !p.isBusy,
                  "Validation failure keeps previous running config and selected profile, but shows error")
        }
        try! mockManager.disableXray()
        check(mockManager.presentation.state == .disabled && !mockManager.presentation.isOn &&
              mockManager.presentation.configId == nil &&
              mockManager.presentation.activeConfigName == nil &&
              mockManager.presentation.lastError == nil,
              "Disable stops helper and reflects disabled state")
        mockHelper.wait()
        let actions = mockHelper.receivedActions.map(\.action)
        check(actions == [.start, .start, .status, .stop],
              "Lifecycle sends start(A), start(B), status sync and stop in order")
        check(mockManager.presentation.helperReachable, "Successful helper session marks helper reachable")
    } else {
        check(false, "Could not create mock Xray helper socket")
    }

    // Auto-connect on launch: helper reports disabled, then start selected profile.
    let autoURL = tempStoreURL("autoconnect")
    let autoStore = XrayStore(fileURL: autoURL)
    try! autoStore.save(XrayStoreData(profiles: [helperProfileA],
                                      selectedProfileID: helperProfileA.id,
                                      autoConnect: true))
    let autoSocketPath = "/private/tmp/tailbar-xray-ui-auto-\(UUID().uuidString).sock"
    var autoHelper: XrayMockHelper?
    let autoHandler: (XrayHelperRequest) -> XrayHelperResponse = { request in
        switch request.action {
        case .status:
            return .success(id: request.id, status: XrayStatus(state: .disabled))
        case .start:
            return .success(id: request.id, status: XrayStatus(state: .running, pid: 5151, configId: helperProfileA.id))
        case .stop:
            return .success(id: request.id, status: XrayStatus(state: .disabled))
        case .installUpdate, .updateStatus:
            return .failure(id: request.id, code: .invalidRequest, message: "update actions are not handled by the Xray mock helper")
        }
    }
    autoHelper = XrayMockHelper(socketPath: autoSocketPath, expectedCount: 2, handler: autoHandler)
    if let autoHelper {
        autoHelper.start()
        let autoManager = XrayManager(store: autoStore,
                                      client: XrayHelperClient(socketPath: autoSocketPath, connectTimeout: 1, responseTimeout: 3))
        autoManager.handleLaunch()
        check(autoManager.presentation.state == .running && autoManager.presentation.isOn &&
              autoManager.presentation.configId == helperProfileA.id &&
              autoManager.presentation.pid == 5151,
              "AutoConnect starts Xray at launch with the stored selected profile")
        autoHelper.wait()
        check(autoHelper.receivedActions.map(\.action) == [.status, .start],
              "Launch checks helper status before auto-starting Xray")
    } else {
        check(false, "Could not create auto-connect mock helper socket")
    }

    // Auto-connect retry: helper unavailable at launch, then becomes reachable on refresh.
    let retrySocketPath = "/private/tmp/tailbar-xray-ui-retry-\(UUID().uuidString).sock"
    let retryStore = XrayStore(fileURL: tempStoreURL("autoconnect-retry"))
    try! retryStore.save(XrayStoreData(profiles: [helperProfileA],
                                       selectedProfileID: helperProfileA.id,
                                       autoConnect: true))
    let retryClient = XrayHelperClient(socketPath: retrySocketPath, connectTimeout: 1, responseTimeout: 3)
    let retryManager = XrayManager(store: retryStore, client: retryClient)
    retryManager.handleLaunch()
    check(!retryManager.presentation.helperReachable && !retryManager.presentation.isOn,
          "AutoConnect launch with unreachable helper stays pending without starting Xray")
    let retryHandler: (XrayHelperRequest) -> XrayHelperResponse = { request in
        switch request.action {
        case .status:
            return .success(id: request.id, status: XrayStatus(state: .disabled))
        case .start:
            return .success(id: request.id, status: XrayStatus(state: .running, pid: 6161, configId: helperProfileA.id))
        case .stop:
            return .success(id: request.id, status: XrayStatus(state: .disabled))
        case .installUpdate, .updateStatus:
            return .failure(id: request.id, code: .invalidRequest, message: "not handled")
        }
    }
    let retryHelper = XrayMockHelper(socketPath: retrySocketPath, expectedCount: 2, handler: retryHandler)
    if let retryHelper {
        retryHelper.start()
        retryManager.refreshStatus()
        check(retryManager.presentation.state == .running &&
              retryManager.presentation.isOn &&
              retryManager.presentation.helperReachable &&
              retryManager.presentation.configId == helperProfileA.id &&
              retryManager.presentation.pid == 6161,
              "AutoConnect retries and starts selected profile when helper becomes reachable")
        retryHelper.wait()
        check(retryHelper.receivedActions.map(\.action) == [.status, .start],
              "AutoConnect retry checks status once and starts automatically on helper recovery")
    } else {
        check(false, "Could not create auto-connect retry mock helper socket")
    }

    // Manual disable clears pending auto-connect so helper recovery does not restart Xray.
    let disabledSocketPath = "/private/tmp/tailbar-xray-ui-autoconnect-off-\(UUID().uuidString).sock"
    let disabledStore = XrayStore(fileURL: tempStoreURL("autoconnect-off"))
    try! disabledStore.save(XrayStoreData(profiles: [helperProfileA],
                                          selectedProfileID: helperProfileA.id,
                                          autoConnect: true))
    let disabledManager = XrayManager(
        store: disabledStore,
        client: XrayHelperClient(socketPath: disabledSocketPath, connectTimeout: 1, responseTimeout: 3)
    )
    disabledManager.handleLaunch()
    _ = try? disabledManager.disableXray()
    let offHandler: (XrayHelperRequest) -> XrayHelperResponse = { request in
        switch request.action {
        case .status:
            return .success(id: request.id, status: XrayStatus(state: .disabled))
        case .start:
            return .success(id: request.id, status: XrayStatus(state: .running, pid: 7171, configId: helperProfileA.id))
        case .stop:
            return .success(id: request.id, status: XrayStatus(state: .disabled))
        case .installUpdate, .updateStatus:
            return .failure(id: request.id, code: .invalidRequest, message: "not handled")
        }
    }
    let offHelper = XrayMockHelper(socketPath: disabledSocketPath, expectedCount: 1, handler: offHandler)
    if let offHelper {
        offHelper.start()
        disabledManager.refreshStatus()
        check(!disabledManager.presentation.isOn && disabledManager.presentation.state != .running &&
              !disabledManager.presentation.isOn,
              "Manual disable clears pending AutoConnect and does not restart after helper recovery")
        offHelper.wait(timeout: 2)
        check(offHelper.receivedActions.map(\.action) == [.status],
              "Recovered helper receives only status (no auto-start) after manual disable")
    } else {
        check(false, "Could not create auto-connect disable mock helper socket")
    }

    // Store load error is surfaced safely without touching the real store path.
    let corruptManagerURL = tempStoreURL("manager-corrupt")
    try! FileManager.default.createDirectory(at: corruptManagerURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! Data("{broken \(secretToken)".utf8).write(to: corruptManagerURL)
    let corruptManager = XrayManager(store: XrayStore(fileURL: corruptManagerURL), client: missingClient)
    check(corruptManager.storeLoadError != nil &&
          !(corruptManager.storeLoadError?.contains(secretToken) ?? true) &&
          corruptManager.data.subscriptions.isEmpty,
          "Manager handles corrupted store with safe error and empty fallback state")

    // Subscription refresh reconciliation keeps active IDs stable.
    let reconciled = XraySubscriptionReconciler.preservingIDs(in: subscriptionOne, from: subscriptionOne)
    check(reconciled.profiles.map(\.id) == subscriptionOne.profiles.map(\.id) &&
          reconciled.importedConfigs.map(\.id) == subscriptionOne.importedConfigs.map(\.id),
          "Subscription reconciliation preserves matching profile/config IDs")
    var editedProfile = profileA
    editedProfile.id = "new-id"
    editedProfile.name = "Renamed Alpha"
    let renamedSub = XraySubscription(id: "sub-1", name: "Paid Sub", profiles: [editedProfile])
    let reconciledRename = XraySubscriptionReconciler.preservingIDs(in: renamedSub, from: subscriptionOne)
    check(reconciledRename.profiles.first?.id == profileA.id && reconciledRename.profiles.first?.name == "Renamed Alpha",
          "Subscription reconciliation matches by source URI even when the name changes")

    // MARK: Subscription URL detection and HWID request settings

    check(!minimalDecoded.sendHWID && minimalDecoded.hwid.isEmpty,
          "Legacy store without sendHWID defaults to disabled with an empty ID to be generated")
    let defaultStoreData = XrayStoreData()
    check(!defaultStoreData.sendHWID && defaultStoreData.hwid.count >= 32,
          "New store generates a stable per-install HWID and disables sending by default")
    let hwidTrueDecoded = try! JSONDecoder().decode(XrayStoreData.self,
        from: Data("{\"schemaVersion\":1,\"sendHWID\":true,\"hwid\":\"device-123456\"}".utf8))
    let hwidFalseDecoded = try! JSONDecoder().decode(XrayStoreData.self,
        from: Data("{\"schemaVersion\":1,\"sendHWID\":false,\"hwid\":\"device-123456\"}".utf8))
    check(hwidTrueDecoded.sendHWID && hwidTrueDecoded.hwid == "device-123456" &&
          !hwidFalseDecoded.sendHWID && hwidFalseDecoded.hwid == "device-123456",
          "Stored explicit sendHWID true/false values are preserved")
    let legacyURL = tempStoreURL("legacy-hwid")
    try! FileManager.default.createDirectory(at: legacyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! Data("{\"schemaVersion\":1}".utf8).write(to: legacyURL)
    let legacyManager = XrayManager(store: XrayStore(fileURL: legacyURL), client: missingClient)
    let legacySaved = try! legacyManager.store.load()
    check(!legacyManager.data.hwid.isEmpty && !legacyManager.data.sendHWID &&
          legacySaved.hwid == legacyManager.data.hwid && !legacySaved.sendHWID,
          "Manager generates and persists HWID for legacy stores with sending disabled")
    check(XraySubscriptionClient.deviceHeaders(hwid: legacyManager.data.hwid,
                                               sendHWID: legacyManager.data.sendHWID).isEmpty,
          "Legacy store sends no HWID headers by default")
    try! legacyManager.setSendHWID(true)
    check(legacyManager.data.sendHWID && (try! legacyManager.store.load()).sendHWID,
          "Manager persists enabling HWID sending")
    try! legacyManager.setSendHWID(false)
    check(!legacyManager.data.sendHWID && !(try! legacyManager.store.load()).sendHWID,
          "Manager persists disabling HWID sending")
    let hwidHeaders = XraySubscriptionClient.deviceHeaders(hwid: "  device-123456  ", sendHWID: true)
    check(hwidHeaders["X-HWID"] == "device-123456" &&
          hwidHeaders["X-Device-OS"] == "macOS" &&
          hwidHeaders["X-Ver-OS"]?.isEmpty == false &&
          hwidHeaders["X-Device-Model"] == "Mac",
          "HWID headers match 3x-ui device gate headers")
    check(XraySubscriptionClient.deviceHeaders(hwid: "device-123456", sendHWID: false).isEmpty &&
          XraySubscriptionClient.deviceHeaders(hwid: "   ", sendHWID: true).isEmpty,
          "HWID headers are omitted when disabled or empty")
    check(XraySubscriptionClient.detectSubscriptionURL(in: "  https://sub.example.com/path/token  ") ==
          "https://sub.example.com/path/token" &&
          XraySubscriptionClient.detectSubscriptionURL(in: "https://sub.example.com/a\nhttps://sub.example.com/b") == nil &&
          XraySubscriptionClient.detectSubscriptionURL(in: "vless://id@example.com:443") == nil &&
          XraySubscriptionClient.detectSubscriptionURL(in: "ftp://example.com/sub") == nil,
          "Pasted subscription URL is detected only for a single http(s) URL")

    // MARK: Server headers: unlimited quota, interval, title and HWID errors

    let unlimitedInfo = XraySubscriptionUserInfo(upload: 100, download: 250, total: 0, expire: 0)
    check(unlimitedInfo.isUnlimited && unlimitedInfo.remaining == nil &&
          XrayFormatting.trafficLine(for: unlimitedInfo) == "Used 350 B · Unlimited" &&
          XrayFormatting.expiryLine(for: unlimitedInfo, now: fixedNow) == "No expiry date",
          "total=0 is shown as unlimited traffic and expire=0 as no expiry")
    let updateHeaders = ["profile-update-interval": "4"]
    check(XrayParser.parseSubscriptionUpdateInterval(headers: updateHeaders) == 4 * 3600 &&
          XrayParser.parseSubscriptionUpdateInterval(headers: ["profile-update-interval": "0"]) == nil &&
          XrayParser.parseSubscriptionUpdateInterval(headers: [:]) == nil,
          "Profile-Update-Interval is converted from hours")
    let titleB64 = "base64:" + Data("🇸🇪 Sweden".utf8).base64EncodedString()
    check(XrayParser.parseSubscriptionTitle(headers: ["profile-title": titleB64]) == "🇸🇪 Sweden" &&
          XrayParser.parseSubscriptionTitle(headers: ["Profile-Title": "My%20VPN"]) == "My VPN" &&
          XrayParser.parseSubscriptionTitle(headers: [:]) == nil,
          "Profile-Title decodes base64 and percent-encoded values")
    check(XraySubscriptionFetchError.hwidRequired.description.contains("Send HWID") &&
          XraySubscriptionFetchError.hwidBlocked.description.contains("blocked") &&
          XraySubscriptionFetchError.hwidLimitReached.description.contains("limit reached"),
          "HWID server errors have clear user-facing messages")

    // MARK: Menu bar Xray header and quick-access menu

    let runningHeader = XrayPresentation(state: .running, isOn: true, helperReachable: true)
    check(xrayMenuHeaderSubtitle(presentation: runningHeader,
                                 activeName: "Germany",
                                 pingResult: .success(profileID: "x", latencyMs: 42)) == "Running · Germany · 42 ms" &&
          xrayMenuHeaderSubtitle(presentation: runningHeader,
                                 activeName: "Germany",
                                 pingResult: nil) == "Running · Germany",
          "Xray header subtitle shows running state, server name and optional ping")
    let longHeaderName = "A Very Long Server Name That Would Stretch The Status Menu Wide"
    let truncatedHeader = xrayMenuHeaderSubtitle(presentation: runningHeader,
                                                 activeName: longHeaderName,
                                                 pingResult: nil)
    check(truncatedHeader.hasSuffix("…") && truncatedHeader.count < 45 && !truncatedHeader.contains("\n"),
          "Xray header subtitle truncates long server names to keep the menu compact")
    check(xrayMenuHeaderSubtitle(presentation: XrayPresentation(state: .starting, isOn: true),
                                 activeName: "Germany",
                                 pingResult: nil) == "Starting… · Germany" &&
          xrayMenuHeaderSubtitle(presentation: XrayPresentation(state: .starting, isOn: true),
                                 activeName: nil,
                                 pingResult: nil) == "Starting…",
          "Xray header subtitle formats starting state with and without a server name")
    check(xrayMenuHeaderSubtitle(presentation: XrayPresentation(state: .failed, lastError: "bad outbound"),
                                 activeName: "Germany",
                                 pingResult: nil) == "Failed · bad outbound" &&
          xrayMenuHeaderSubtitle(presentation: XrayPresentation(state: .failed, lastError: "line one\nline two"),
                                 activeName: "Germany",
                                 pingResult: nil) == "Failed · line one line two" &&
          xrayMenuHeaderSubtitle(presentation: XrayPresentation(state: .failed),
                                 activeName: "Germany",
                                 pingResult: nil) == "Failed · Germany",
          "Xray header subtitle formats failed state with a concise single-line error or name")
    check(xrayMenuHeaderSubtitle(presentation: XrayPresentation(state: .disabled),
                                 activeName: "Germany",
                                 pingResult: nil) == "Off · Germany" &&
          xrayMenuHeaderSubtitle(presentation: XrayPresentation(state: .disabled),
                                 activeName: nil,
                                 pingResult: nil) == "Off · No server selected",
          "Xray header subtitle formats disabled state with server or empty selection")

    let xrayHeaderView = MenuConnectionHeader(title: "Xray",
                                              state: "Off · No server selected",
                                              connected: false,
                                              enabled: true) {}
    check(xrayHeaderView.titleValue == "Xray" &&
          xrayHeaderView.subtitleValue == "Off · No server selected" &&
          xrayHeaderView.accessibilityLabel() == "Xray: Off · No server selected",
          "MenuConnectionHeader accepts a custom Xray title and subtitle")
    let headerToggle = xrayHeaderView.subviews.compactMap { $0 as? ConnectionToggle }.first
    check(headerToggle?.intrinsicContentSize == MenuConnectionHeader.toggleSize &&
          headerToggle?.frame.size == MenuConnectionHeader.toggleSize,
          "MenuConnectionHeader uses the compact 38 × 20 pt switch geometry for Xray")

    var favoriteTargetData = storeData
    favoriteTargetData.favoriteProfileIDs = ["profile-b", "missing-id", "profile-b", "manual-1", "import-1"]
    check(xrayFavoritePingTargets(from: favoriteTargetData) == ["profile-b", "manual-1", "import-1"] &&
          xrayFavoritePingTargets(from: storeData).isEmpty,
          "Favorite ping targets filter missing/duplicate IDs and preserve favorite order")

    var menuData = storeData
    menuData.subscriptions[1].isPinned = true
    menuData.favoriteProfileIDs = ["profile-b", "manual-1"]
    menuData.selectedProfileID = "profile-a"
    menuData.autoConnect = true
    menuData.sendHWID = false
    let menuStore = XrayStore(fileURL: tempStoreURL("menu-store"))
    try! menuStore.save(menuData)
    let menuSocketPath = "/private/tmp/tailbar-xray-ui-menu-\(UUID().uuidString).sock"
    let menuHandler: (XrayHelperRequest) -> XrayHelperResponse = { request in
        switch request.action {
        case .status:
            return .success(id: request.id, status: XrayStatus(state: .disabled))
        default:
            return .failure(id: request.id, code: .invalidRequest, message: "not handled")
        }
    }
    let menuHelper = XrayMockHelper(socketPath: menuSocketPath, expectedCount: 1, handler: menuHandler)
    if let menuHelper {
        menuHelper.start()
        let menuManager = XrayManager(store: menuStore,
                                      client: XrayHelperClient(socketPath: menuSocketPath,
                                                               connectTimeout: 1,
                                                               responseTimeout: 3))
        menuManager.refreshStatus()
        menuHelper.wait()
        check(menuManager.presentation.helperReachable && menuManager.presentation.lastError == nil,
              "Menu test helper reports a reachable, idle Xray state")

        let menuDelegate = AppDelegate()
        menuDelegate.xrayManager = menuManager

        let runningStatus = try! JSONDecoder().decode(TSStatus.self,
                                                      from: Data(#"{"BackendState":"Running"}"#.utf8))
        let headerMenu = NSMenu()
        menuDelegate.populateStatusMenu(headerMenu, status: runningStatus)
        let headerViews = headerMenu.items.prefix(2).compactMap { $0.view as? MenuConnectionHeader }
        check(headerViews.count == 2 &&
              headerViews[0].titleValue == "Tailbar" &&
              headerViews[1].titleValue == "Xray" &&
              headerViews[1].subtitleValue == "Off · Alpha Reality" &&
              headerMenu.items.dropFirst(2).first?.isSeparatorItem == true,
              "Status menu shows Tailbar and Xray connection headers above the first separator")
        menuDelegate.menu(headerMenu, willHighlight: headerMenu.items[0])
        check(headerViews[0].isMenuHighlighted && !headerViews[1].isMenuHighlighted,
              "Menu highlighting highlights the Tailbar header only")
        menuDelegate.menu(headerMenu, willHighlight: headerMenu.items[1])
        check(!headerViews[0].isMenuHighlighted && headerViews[1].isMenuHighlighted,
              "Menu highlighting highlights the Xray header only")

        let menu = menuDelegate.buildXrayMenu()
        check(!menu.autoenablesItems, "Xray menu disables automatic item enabling")
        let menuTitles = menu.items.map(\.title)
        check(menu.items.first?.title == "Favorites" &&
              menu.items.first?.action == nil &&
              Array(menuTitles.prefix(3)) == ["Favorites", "★ Beta WS", "★ Zeta Manual"],
              "Favorites section and favorite servers appear directly at the top of the Xray menu")

        let pinnedIndex = menuTitles.firstIndex(of: "📌 Alpha Sub (1)")
        let paidIndex = menuTitles.firstIndex(of: "Paid Sub (2)")
        let importedIndex = menuTitles.firstIndex(of: "Imported (2)")
        check(pinnedIndex != nil && paidIndex != nil && importedIndex != nil &&
              pinnedIndex! < paidIndex! && paidIndex! < importedIndex!,
              "Subscription submenus are grouped with pinned subscriptions first and Imported last")

        let pinnedItems = menu.items[pinnedIndex!].submenu?.items ?? []
        check(pinnedItems.first?.title == "Update Subscription" &&
              pinnedItems.first?.target === menuDelegate &&
              pinnedItems.first?.action == #selector(AppDelegate.refreshXraySubscriptionMenuAction(_:)) &&
              pinnedItems.first?.representedObject as? String == "sub-2" &&
              pinnedItems.dropFirst().first?.title == "Ping Subscription" &&
              pinnedItems.dropFirst().first?.target === menuDelegate &&
              pinnedItems.dropFirst().first?.action == #selector(AppDelegate.pingXraySubscriptionMenuAction(_:)) &&
              pinnedItems.contains { $0.title == "Delta Hy2" &&
                  $0.target === menuDelegate &&
                  $0.action == #selector(AppDelegate.selectXrayProfileFromMenu(_:)) &&
                  $0.representedObject as? String == "profile-delta" },
              "Subscription submenu has Update Subscription, Ping Subscription and its servers")

        let paidItems = menu.items[paidIndex!].submenu?.items ?? []
        check(paidItems.contains { $0.title == "Alpha Reality" &&
                  $0.state == .on &&
                  $0.target === menuDelegate } &&
              paidItems.contains { $0.title == "★ Beta WS" &&
                  $0.target === menuDelegate &&
                  $0.representedObject as? String == "profile-b" },
              "Subscription server rows keep favorite stars, selection checkmarks and delegate targets")

        let importedItems = menu.items[importedIndex!].submenu?.items ?? []
        check(importedItems.map(\.title) == ["★ Zeta Manual", "Custom JSON"] &&
              importedItems.allSatisfy {
                  $0.target === menuDelegate &&
                  $0.action == #selector(AppDelegate.selectXrayProfileFromMenu(_:))
              },
              "Imported submenu lists manual profiles and JSON configs")

        let pingCurrent = menu.items.first { $0.title == "Ping Current" }
        let pingFavorites = menu.items.first { $0.title == "Ping Favorites (2)" }
        let pingAll = menu.items.first { $0.title == "Ping All" }
        check(pingCurrent?.isEnabled == true &&
              pingCurrent?.target === menuDelegate &&
              pingCurrent?.action == #selector(AppDelegate.pingCurrentXrayMenuAction(_:)) &&
              pingFavorites?.isEnabled == true &&
              pingFavorites?.target === menuDelegate &&
              pingFavorites?.action == #selector(AppDelegate.pingFavoritesXrayMenuAction(_:)) &&
              pingAll?.isEnabled == true &&
              pingAll?.target === menuDelegate &&
              pingAll?.action == #selector(AppDelegate.pingAllXrayMenuAction(_:)),
              "Quick ping actions are wired to Ping Current, Favorites and All")
        check(!menu.items.contains { $0.title == "Cancel Ping…" },
              "Cancel Ping is hidden when no ping batch is running")

        let updateAll = menu.items.first { $0.title == "Update All Subscriptions" }
        let importClipboard = menu.items.first { $0.title == "Import from Clipboard" }
        let autoConnect = menu.items.first { $0.title == "Auto-connect Xray" }
        let sendHWID = menu.items.first { $0.title == "Send Device ID (HWID)" }
        let manage = menu.items.first { $0.title == "Manage Xray…" }
        check(updateAll?.isEnabled == true &&
              updateAll?.target === menuDelegate &&
              updateAll?.action == #selector(AppDelegate.refreshAllXraySubscriptionsMenuAction(_:)) &&
              importClipboard?.isEnabled == true &&
              importClipboard?.target === menuDelegate &&
              importClipboard?.action == #selector(AppDelegate.importXrayFromClipboardMenuAction(_:)),
              "Update All Subscriptions and Import from Clipboard are available")
        check(autoConnect?.state == .on &&
              autoConnect?.target === menuDelegate &&
              autoConnect?.action == #selector(AppDelegate.toggleXrayAutoConnectMenuAction(_:)) &&
              sendHWID?.state == .off &&
              sendHWID?.target === menuDelegate &&
              sendHWID?.action == #selector(AppDelegate.toggleXraySendHWIDMenuAction(_:)),
              "Auto-connect and HWID toggles reflect stored settings")
        check(manage?.target === menuDelegate &&
              manage?.action == #selector(AppDelegate.showXrayDashboard(_:)),
              "Manage Xray footer opens the Dashboard on the Xray tab")

        func flattenedMenuItems(_ menu: NSMenu) -> [NSMenuItem] {
            menu.items.flatMap { item in
                [item] + (item.submenu.map(flattenedMenuItems) ?? [])
            }
        }
        let actionable = flattenedMenuItems(menu).filter { $0.action != nil && $0.submenu == nil }
        check(!actionable.isEmpty && actionable.allSatisfy { $0.target === menuDelegate },
              "Every actionable Xray menu item has the delegate as its explicit target")

        try! menuManager.setAutoConnect(false)
        try! menuManager.setSendHWID(true)
        let toggledMenu = menuDelegate.buildXrayMenu()
        check(toggledMenu.items.first { $0.title == "Auto-connect Xray" }?.state == .off &&
              toggledMenu.items.first { $0.title == "Send Device ID (HWID)" }?.state == .on,
              "Xray menu checkmarks follow toggled Auto-connect and HWID settings")

        let pingResults = ["profile-a": XrayPingResult.success(profileID: "profile-a", latencyMs: 42)]
        let runningPresentation = XrayPresentation(state: .running,
                                                   isOn: true,
                                                   configId: "profile-a",
                                                   helperReachable: true)
        let pingMenu = menuDelegate.buildXrayMenu(snapshot: menuData,
                                                  presentation: runningPresentation,
                                                  pingResults: pingResults)
        let pingCurrentWithLatency = pingMenu.items.first { $0.title == "Ping Current (42 ms)" }
        check(pingCurrentWithLatency?.isEnabled == true &&
              pingCurrentWithLatency?.target === menuDelegate,
              "Ping Current includes the known latency in its title")

        let cancelPresentation = XrayPresentation(state: .running,
                                                  isOn: true,
                                                  configId: "profile-a",
                                                  helperReachable: true,
                                                  isPinging: true)
        let cancelMenu = menuDelegate.buildXrayMenu(snapshot: menuData,
                                                    presentation: cancelPresentation,
                                                    pingResults: pingResults)
        let cancelItem = cancelMenu.items.first { $0.title == "Cancel Ping…" }
        check(cancelItem?.target === menuDelegate &&
              cancelItem?.action == #selector(AppDelegate.cancelXrayPingMenuAction(_:)) &&
              !cancelMenu.items.contains { $0.title == "Ping Current" || $0.title == "Ping All" },
              "Cancel Ping… replaces ping actions while a ping batch is running")

        let unavailableMenu = menuDelegate.buildXrayMenu(
            snapshot: menuData,
            presentation: XrayPresentation(state: .disabled, helperReachable: false),
            pingResults: [:]
        )
        check(unavailableMenu.items.first?.title == "Helper unavailable" &&
              unavailableMenu.items.first?.isEnabled == false,
              "Unreachable helper shows a compact disabled warning line at the top")
        let errorMenu = menuDelegate.buildXrayMenu(
            snapshot: menuData,
            presentation: XrayPresentation(state: .failed, lastError: "boom", helperReachable: true),
            pingResults: [:]
        )
        check(errorMenu.items.first?.title == "Error: boom" &&
              errorMenu.items.first?.isEnabled == false,
              "Last error shows a concise disabled error line at the top")

        let emptyMenu = menuDelegate.buildXrayMenu(
            snapshot: XrayStoreData(),
            presentation: XrayPresentation(state: .disabled, helperReachable: true),
            pingResults: [:]
        )
        check(emptyMenu.items.first { $0.title == "No servers imported" }?.isEnabled == false &&
              emptyMenu.items.first { $0.title == "Ping All" }?.isEnabled == false &&
              emptyMenu.items.contains { $0.title == "Ping Current" && !$0.isEnabled } &&
              !emptyMenu.items.contains { $0.title.hasPrefix("Ping Favorites") } &&
              !emptyMenu.items.contains { $0.title == "Update All Subscriptions" },
              "Empty store shows No servers imported and disables unavailable ping actions")
    } else {
        check(false, "Could not create Xray menu mock helper socket")
    }
}

private final class XrayMockHelper {
    let socketPath: String
    let expectedCount: Int
    let handler: (XrayHelperRequest) -> XrayHelperResponse
    private let lock = NSLock()
    private var requests: [XrayHelperRequest] = []
    private var serverFD: Int32 = -1
    private let done = DispatchGroup()

    var receivedActions: [XrayHelperRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }

    init?(socketPath: String, expectedCount: Int, handler: @escaping (XrayHelperRequest) -> XrayHelperResponse) {
        self.socketPath = socketPath
        self.expectedCount = expectedCount
        self.handler = handler
        unlink(socketPath)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard socketPath.utf8CString.count <= capacity else {
            Darwin.close(fd)
            return nil
        }
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: capacity) { destination in
                socketPath.withCString { source in
                    _ = strlcpy(destination, source, capacity)
                }
            }
        }
        let bindResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.bind(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0, listen(fd, 8) == 0 else {
            Darwin.close(fd)
            unlink(socketPath)
            return nil
        }
        serverFD = fd
        done.enter()
    }

    deinit {
        if serverFD >= 0 {
            Darwin.close(serverFD)
        }
        unlink(socketPath)
    }

    func start() {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let fd = serverFD
            for _ in 0..<expectedCount {
                let clientFD = accept(fd, nil, nil)
                if clientFD < 0 { break }
                let line = Self.readLine(fd: clientFD)
                let response: XrayHelperResponse
                if let request = try? XrayLineCodec.decodeLine(XrayHelperRequest.self, from: line) {
                    lock.lock()
                    requests.append(request)
                    lock.unlock()
                    response = handler(request)
                } else {
                    response = .failure(id: nil, code: .invalidRequest, message: "bad request")
                }
                if let encoded = try? XrayLineCodec.encodeLine(response) {
                    encoded.withUnsafeBytes { rawBuffer in
                        guard let base = rawBuffer.baseAddress else { return }
                        _ = Darwin.send(clientFD, base, encoded.count, 0)
                    }
                }
                Darwin.close(clientFD)
            }
            Darwin.close(fd)
            serverFD = -1
            unlink(socketPath)
            done.leave()
        }
    }

    func wait(timeout: TimeInterval = 5) {
        _ = done.wait(timeout: .now() + timeout)
    }

    private static func readLine(fd: Int32) -> Data {
        var data = Data()
        var byte: UInt8 = 0
        while true {
            let received = recv(fd, &byte, 1, 0)
            if received <= 0 { break }
            data.append(byte)
            if byte == 0x0A { break }
        }
        return data
    }
}
