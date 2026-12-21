import Darwin
import Foundation

func runXrayHelperSelfTests() {
    func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        selfTestCheck(condition(), message)
    }

    // JSON config embedding, structural validation and log sanitizing.
    let configJSON = #"{"log":{"access":"/tmp/leaky-access.log","loglevel":"info"},"inbounds":[{"protocol":"tun","settings":{"name":"utun9"}}],"outbounds":[{"protocol":"vless","settings":{"vnext":[{"address":"example.invalid","port":443,"users":[{"id":"test-id","encryption":"none"}]}]}}]}"#
    let configValue = try! JSONDecoder().decode(JSONValue.self, from: Data(configJSON.utf8))
    check(configValue.objectValue?["inbounds"]?.arrayValue?.count == 1,
          "JSONValue decodes embedded Xray config object")
    check(configValue.objectValue?["outbounds"]?.arrayValue?.first?.objectValue?["protocol"]?.stringValue == "vless",
          "JSONValue preserves nested outbound protocol")

    let sanitized = try! XrayConfigSanitizer.sanitized(configValue)
    let sanitizedData = try! XrayConfigSanitizer.encode(sanitized)
    let sanitizedValue = try! JSONDecoder().decode(JSONValue.self, from: sanitizedData)
    check(sanitizedValue.objectValue?["log"]?.objectValue?["access"]?.stringValue == "none",
          "config sanitizer forces access log off")
    check(sanitizedValue.objectValue?["log"]?.objectValue?["error"]?.stringValue == "",
          "config sanitizer sends Xray errors to helper-captured stdout/stderr")
    check(sanitizedValue.objectValue?["log"]?.objectValue?["loglevel"]?.stringValue == "info",
          "config sanitizer preserves allowed loglevel")

    func invalidMessage(_ json: String) -> String? {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)) else {
            return "decode failed"
        }
        do {
            _ = try XrayConfigSanitizer.sanitized(value)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
    check(invalidMessage(#"{"inbounds":[{"protocol":"tun"}]}"#)?.contains("outbounds") == true,
          "config sanitizer rejects missing outbounds")
    check(invalidMessage(#"{"inbounds":[],"outbounds":[{"protocol":"freedom"}]}"#)?.contains("inbounds") == true,
          "config sanitizer rejects empty inbounds")
    check(invalidMessage(#"{"inbounds":[{"protocol":"tun"}],"outbounds":[{"protocol":"freedom"}]}"#) == nil,
          "config sanitizer accepts minimal valid config")
    check(invalidMessage(#"{"inbounds":[{"protocol":"tun"}],"outbounds":[{"settings":{}}]}"#)?.contains("protocol") == true,
          "config sanitizer rejects outbound without protocol")

    // JSON-lines request encoding/decoding.
    let startRequest = XrayHelperRequest(action: .start, configId: "profile-1", config: configValue, id: "req-1")
    let startLine = try! XrayLineCodec.encodeLine(startRequest)
    check(startLine.last == 0x0A, "request line is newline terminated")
    check(!startLine.dropLast().contains(0x0A), "request line contains no embedded newlines")
    let decodedStart = try! XrayLineCodec.decodeLine(XrayHelperRequest.self, from: startLine)
    check(decodedStart == startRequest, "start request roundtrips through JSON-lines codec")
    check(decodedStart.id == "req-1" && decodedStart.configId == "profile-1",
          "start request preserves request id and config id")
    let rawStart = try! JSONSerialization.jsonObject(with: startLine.dropLast()) as? [String: Any]
    check(rawStart?["action"] as? String == "start" && rawStart?["version"] as? Int == 1,
          "start request wire format uses expected action and protocol version")

    let stopRequest = XrayHelperRequest(action: .stop, id: "req-2")
    let decodedStop = try! XrayLineCodec.decodeLine(XrayHelperRequest.self, from: try! XrayLineCodec.encodeLine(stopRequest))
    check(decodedStop == stopRequest && decodedStop.action == .stop && decodedStop.config == nil,
          "stop request roundtrips without a config")
    let statusRequest = XrayHelperRequest(action: .status, id: "req-3")
    let decodedStatusRequest = try! XrayLineCodec.decodeLine(XrayHelperRequest.self, from: try! XrayLineCodec.encodeLine(statusRequest))
    check(decodedStatusRequest.action == .status && decodedStatusRequest.configId == nil,
          "status request roundtrips without a config id")

    let statusLine = try! JSONSerialization.jsonObject(
        with: XrayLineCodec.encodeLine(XrayHelperRequest(action: .status)).dropLast()
    ) as? [String: Any]
    check(statusLine?["action"] as? String == "status", "status action encodes as plain string")

    // Response/status serialization.
    let runningStatus = XrayStatus(
        state: .running,
        pid: 4242,
        lastError: nil,
        uptimeSeconds: 17,
        configId: "profile-1"
    )
    let runningResponse = XrayHelperResponse.success(id: "req-1", status: runningStatus)
    let decodedRunning = try! XrayLineCodec.decodeLine(
        XrayHelperResponse.self,
        from: try! XrayLineCodec.encodeLine(runningResponse)
    )
    check(decodedRunning.ok && decodedRunning.status == runningStatus,
          "running status response roundtrips with pid/uptime/config id")
    check(decodedRunning.status?.pid == 4242 && decodedRunning.status?.uptimeSeconds == 17 &&
          decodedRunning.status?.configId == "profile-1",
          "status fields parse to expected pid, uptime and config id")

    let failedStatus = XrayStatus(
        state: .failed,
        pid: nil,
        lastError: "xray exited unexpectedly (status 1)",
        uptimeSeconds: nil,
        configId: "profile-2"
    )
    let decodedFailed = try! XrayLineCodec.decodeLine(
        XrayHelperResponse.self,
        from: try! XrayLineCodec.encodeLine(XrayHelperResponse.success(id: "req-2", status: failedStatus))
    )
    check(decodedFailed.status?.state == .failed && decodedFailed.status?.lastError?.contains("exited") == true,
          "failed status response preserves lastError and config id")
    check(decodedFailed.status?.pid == nil && decodedFailed.status?.uptimeSeconds == nil,
          "failed/stopped status omits pid and uptime")

    let errorResponse = XrayHelperResponse.failure(
        id: "req-4",
        code: .validationFailed,
        message: "Xray rejected the config: bad outbound"
    )
    let decodedError = try! XrayLineCodec.decodeLine(
        XrayHelperResponse.self,
        from: try! XrayLineCodec.encodeLine(errorResponse)
    )
    check(!decodedError.ok && decodedError.errorCode == .validationFailed &&
          decodedError.error == "Xray rejected the config: bad outbound" && decodedError.id == "req-4",
          "validation error response roundtrips with code and message")
    check([XrayState.disabled, .starting, .running, .failed].map(\.rawValue) == ["disabled", "starting", "running", "failed"],
          "Xray state wire names are stable")

    // Client can't-connect error.
    let missingPath = "/private/tmp/tailbar-missing-helper-\(UUID().uuidString).sock"
    let missingClient = XrayHelperClient(socketPath: missingPath, connectTimeout: 0.5, responseTimeout: 0.5)
    do {
        _ = try missingClient.status()
        check(false, "missing helper socket must throw can't-connect error")
    } catch let error as XrayHelperClientError {
        let text = error.localizedDescription
        check(text.contains("Cannot connect to Tailbar helper") && text.contains(missingPath) &&
              text.lowercased().contains("no such file"),
              "client reports clear can't-connect error with socket path")
    } catch {
        check(false, "missing helper socket threw unexpected error type")
    }

    // Local mock socket exercises the client wire path end-to-end.
    let mockPath = "/private/tmp/tailbar-mock-helper-\(UUID().uuidString).sock"
    if let serverFD = makeMockUnixSocket(at: mockPath) {
        DispatchQueue.global(qos: .userInitiated).async {
            let clientFD = accept(serverFD, nil, nil)
            if clientFD >= 0 {
                var buffer = [UInt8](repeating: 0, count: 4096)
                _ = recv(clientFD, &buffer, buffer.count, 0)
                let response = XrayHelperResponse.success(
                    id: "mock",
                    status: XrayStatus(state: .running, pid: 123, uptimeSeconds: 5, configId: "mock-config")
                )
                if let line = try? XrayLineCodec.encodeLine(response) {
                    line.withUnsafeBytes { rawBuffer in
                        guard let base = rawBuffer.baseAddress else { return }
                        _ = Darwin.send(clientFD, base, line.count, 0)
                    }
                }
                Darwin.close(clientFD)
            }
            Darwin.close(serverFD)
            unlink(mockPath)
        }
        let mockClient = XrayHelperClient(socketPath: mockPath, connectTimeout: 1, responseTimeout: 2)
        do {
            let status = try mockClient.status()
            check(status.state == .running && status.pid == 123 && status.configId == "mock-config",
                  "client roundtrips status over Unix-domain socket")
        } catch {
            check(false, "mock helper status failed: \(error.localizedDescription)")
        }
    } else {
        check(false, "could not create mock helper socket")
    }

    let errorMockPath = "/private/tmp/tailbar-error-mock-\(UUID().uuidString).sock"
    if let serverFD = makeMockUnixSocket(at: errorMockPath) {
        DispatchQueue.global(qos: .userInitiated).async {
            let clientFD = accept(serverFD, nil, nil)
            if clientFD >= 0 {
                var buffer = [UInt8](repeating: 0, count: 4096)
                _ = recv(clientFD, &buffer, buffer.count, 0)
                let response = XrayHelperResponse.failure(
                    id: "mock",
                    code: .validationFailed,
                    message: "Invalid Xray config: inbounds must be a non-empty array"
                )
                if let line = try? XrayLineCodec.encodeLine(response) {
                    line.withUnsafeBytes { rawBuffer in
                        guard let base = rawBuffer.baseAddress else { return }
                        _ = Darwin.send(clientFD, base, line.count, 0)
                    }
                }
                Darwin.close(clientFD)
            }
            Darwin.close(serverFD)
            unlink(errorMockPath)
        }
        let errorClient = XrayHelperClient(socketPath: errorMockPath, connectTimeout: 1, responseTimeout: 2)
        do {
            _ = try errorClient.start(config: configValue, configId: "bad")
            check(false, "helper validation failure must throw")
        } catch let error as XrayHelperClientError {
            check(error == .helperError(
                code: .validationFailed,
                message: "Invalid Xray config: inbounds must be a non-empty array"
            ), "client maps helper error response to typed helperError")
        } catch {
            check(false, "helper error response threw unexpected error type")
        }
    } else {
        check(false, "could not create mock error socket")
    }

    let timeoutPath = "/private/tmp/tailbar-timeout-mock-\(UUID().uuidString).sock"
    if let serverFD = makeMockUnixSocket(at: timeoutPath) {
        DispatchQueue.global(qos: .userInitiated).async {
            let clientFD = accept(serverFD, nil, nil)
            usleep(800_000)
            if clientFD >= 0 { Darwin.close(clientFD) }
            Darwin.close(serverFD)
            unlink(timeoutPath)
        }
        let timeoutClient = XrayHelperClient(socketPath: timeoutPath, connectTimeout: 0.5, responseTimeout: 0.15)
        do {
            _ = try timeoutClient.status()
            check(false, "client must time out when helper does not answer")
        } catch let error as XrayHelperClientError {
            if case .timedOut = error {
                check(error.localizedDescription.contains("timed out"), "client enforces response timeout with clear error")
            } else {
                check(false, "unresponsive helper returned wrong error: \(error.localizedDescription)")
            }
        } catch {
            check(false, "unresponsive helper threw unexpected error type")
        }
    } else {
        check(false, "could not create mock timeout socket")
    }

    // Helper socket permissions and getpeereid authorization.
    check(HelperSocketServer.socketPermissions == 0o666,
          "helper socket uses mode 0666 so boot-time root-owned /dev/console never blocks console-user connect()")
    check(helperAllowedPeerUIDs(consoleUID: 0, effectiveUID: 501, environment: [:]) == Set<uid_t>([0, 501]),
          "allowed peer UIDs include root, helper euid and root-owned boot console UID")
    check(helperAllowedPeerUIDs(consoleUID: 501, effectiveUID: 0, environment: ["TAILBAR_ALLOWED_UID": " 777 "]) == Set<uid_t>([0, 501, 777]),
          "allowed peer UIDs include live console user and TAILBAR_ALLOWED_UID override")
    check(helperAllowedPeerUIDs(consoleUID: nil, effectiveUID: 501, environment: ["TAILBAR_ALLOWED_UID": "not-a-number"]) == Set<uid_t>([0, 501]),
          "allowed peer UIDs tolerate missing console and ignore malformed override")

    let socketTestPath = "/private/tmp/tailbar-helper-socket-\(UUID().uuidString).sock"
    var serverLogs: [String] = []
    let logLock = NSLock()
    func recordServerLog(_ message: String) {
        logLock.lock()
        serverLogs.append(message)
        logLock.unlock()
    }
    let statusHandler: (XrayHelperRequest) -> XrayHelperResponse = { request in
        .success(id: request.id, status: XrayStatus(state: .disabled))
    }
    do {
        let server = HelperSocketServer(socketPath: socketTestPath, log: recordServerLog, handler: statusHandler)
        try server.start()
        defer { server.stop() }
        let mode = ((try FileManager.default.attributesOfItem(atPath: socketTestPath)[.posixPermissions]) as? NSNumber)?.intValue ?? -1
        check(mode & 0o777 == 0o666,
              "helper socket created at boot (root-owned /dev/console) is 0666 and connectable after login")
        check(helperSocketCanConnect(path: socketTestPath),
              "console user connect() succeeds on socket created with root-owned boot console")
    } catch {
        check(false, "could not start HelperSocketServer for permissions test: \(error)")
    }

    let rejectPath = "/private/tmp/tailbar-helper-reject-\(UUID().uuidString).sock"
    do {
        let server = HelperSocketServer(socketPath: rejectPath,
                                        log: recordServerLog,
                                        allowedUIDsProvider: { [geteuid() ^ 1] },
                                        handler: statusHandler)
        try server.start()
        defer { server.stop() }
        let connected = helperSocketCanConnect(path: rejectPath)
        check(connected, "0666 socket accepts TCP-level connect before peer UID authorization")
        check(helperSocketClosedByServer(path: rejectPath),
              "getpeereid() authorization closes unauthorized peer UID without a response")
        logLock.lock()
        let logs = serverLogs
        logLock.unlock()
        check(logs.contains(where: { $0.contains("IPC rejected connection from uid \(geteuid())") }),
              "unauthorized peer UID is rejected by getpeereid() check")
    } catch {
        check(false, "could not start rejecting HelperSocketServer: \(error)")
    }
}

private func helperSocketConnect(path: String) -> Int32? {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let capacity = MemoryLayout.size(ofValue: address.sun_path)
    guard path.utf8CString.count <= capacity else {
        Darwin.close(fd)
        return nil
    }
    withUnsafeMutablePointer(to: &address.sun_path) { pointer in
        pointer.withMemoryRebound(to: CChar.self, capacity: capacity) { destination in
            path.withCString { source in
                _ = strlcpy(destination, source, capacity)
            }
        }
    }
    let result = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
            Darwin.connect(fd, socketAddress, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard result == 0 else {
        Darwin.close(fd)
        return nil
    }
    return fd
}

private func helperSocketCanConnect(path: String) -> Bool {
    guard let fd = helperSocketConnect(path: path) else { return false }
    Darwin.close(fd)
    return true
}

private func helperSocketClosedByServer(path: String) -> Bool {
    guard let fd = helperSocketConnect(path: path) else { return false }
    defer { Darwin.close(fd) }
    var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    let pollResult = poll(&descriptor, 1, 1500)
    guard pollResult > 0 else { return false }
    var buffer = [UInt8](repeating: 0, count: 16)
    let received = recv(fd, &buffer, buffer.count, 0)
    return received == 0
}

private func makeMockUnixSocket(at path: String) -> Int32? {
    unlink(path)
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let capacity = MemoryLayout.size(ofValue: address.sun_path)
    guard path.utf8CString.count <= capacity else {
        Darwin.close(fd)
        return nil
    }
    withUnsafeMutablePointer(to: &address.sun_path) { pointer in
        pointer.withMemoryRebound(to: CChar.self, capacity: capacity) { destination in
            path.withCString { source in
                _ = strlcpy(destination, source, capacity)
            }
        }
    }
    let bindResult = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
            Darwin.bind(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard bindResult == 0, listen(fd, 4) == 0 else {
        Darwin.close(fd)
        unlink(path)
        return nil
    }
    return fd
}
