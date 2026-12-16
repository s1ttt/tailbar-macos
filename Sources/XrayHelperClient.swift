import Darwin
import Foundation

enum XrayHelperClientError: LocalizedError, Equatable {
    case cannotConnect(socketPath: String, reason: String)
    case timedOut(socketPath: String, operation: String, seconds: TimeInterval)
    case connectionClosed(socketPath: String)
    case messageTooLarge(socketPath: String, limit: Int)
    case invalidResponse(socketPath: String, reason: String)
    case invalidRequest(String)
    case helperError(code: XrayHelperErrorCode?, message: String)

    var errorDescription: String? {
        switch self {
        case .cannotConnect(let socketPath, let reason):
            return "Cannot connect to Tailbar helper at \(socketPath): \(reason)"
        case .timedOut(let socketPath, let operation, let seconds):
            let formatted = String(format: "%.1f", seconds)
            return "Tailbar helper at \(socketPath) timed out during \(operation) after \(formatted)s"
        case .connectionClosed(let socketPath):
            return "Tailbar helper at \(socketPath) closed the connection without a response"
        case .messageTooLarge(let socketPath, let limit):
            return "Tailbar helper at \(socketPath) sent a response larger than \(limit) bytes"
        case .invalidResponse(let socketPath, let reason):
            return "Tailbar helper at \(socketPath) returned an invalid response: \(reason)"
        case .invalidRequest(let message):
            return "Invalid Tailbar helper request: \(message)"
        case .helperError(let code, let message):
            if let code {
                return "Tailbar helper [\(code.rawValue)]: \(message)"
            }
            return "Tailbar helper: \(message)"
        }
    }
}

/// Small synchronous Unix-domain socket client for TailbarHelper's narrow
/// Xray control protocol. Each request is one newline-terminated JSON object
/// and each connection serves exactly one request/response pair.
final class XrayHelperClient {
    let socketPath: String
    let connectTimeout: TimeInterval
    let responseTimeout: TimeInterval

    init(
        socketPath: String = XrayHelperConstants.socketPath,
        connectTimeout: TimeInterval = 5,
        responseTimeout: TimeInterval = 30
    ) {
        self.socketPath = socketPath
        self.connectTimeout = connectTimeout
        self.responseTimeout = responseTimeout
    }

    func start(config: JSONValue, configId: String? = nil, timeout: TimeInterval? = nil) throws -> XrayStatus {
        let request = XrayHelperRequest(action: .start, configId: configId, config: config)
        return try status(from: send(request, timeout: timeout))
    }

    func stop(timeout: TimeInterval? = nil) throws -> XrayStatus {
        try status(from: send(XrayHelperRequest(action: .stop), timeout: timeout))
    }

    func status(timeout: TimeInterval? = nil) throws -> XrayStatus {
        try status(from: send(XrayHelperRequest(action: .status), timeout: timeout))
    }

    func installUpdate(timeout: TimeInterval? = nil) throws -> AppUpdateStatus {
        try updateStatus(from: send(XrayHelperRequest(action: .installUpdate), timeout: timeout))
    }

    func updateStatus(timeout: TimeInterval? = nil) throws -> AppUpdateStatus {
        try updateStatus(from: send(XrayHelperRequest(action: .updateStatus), timeout: timeout))
    }

    func send(_ request: XrayHelperRequest, timeout: TimeInterval? = nil) throws -> XrayHelperResponse {
        let line: Data
        do {
            line = try XrayLineCodec.encodeLine(request)
        } catch {
            throw XrayHelperClientError.invalidRequest("could not encode request: \(error.localizedDescription)")
        }
        guard line.count <= XrayHelperConstants.maxLineBytes else {
            throw XrayHelperClientError.invalidRequest(
                "encoded request exceeds \(XrayHelperConstants.maxLineBytes) bytes"
            )
        }

        let timeout = timeout ?? responseTimeout
        let fd = try connect(timeout: min(connectTimeout, max(timeout, 0.05)))
        defer { close(fd) }

        let deadline = Date().timeIntervalSinceReferenceDate + timeout
        try writeAll(fd: fd, data: line, deadline: deadline)
        let responseLine = try readLine(fd: fd, deadline: deadline)

        do {
            return try XrayLineCodec.decodeLine(XrayHelperResponse.self, from: responseLine)
        } catch {
            throw XrayHelperClientError.invalidResponse(
                socketPath: socketPath,
                reason: "invalid JSON payload (\(error.localizedDescription))"
            )
        }
    }

    private func status(from response: XrayHelperResponse) throws -> XrayStatus {
        guard response.ok else {
            throw XrayHelperClientError.helperError(
                code: response.errorCode,
                message: response.error ?? "request was rejected without a message"
            )
        }
        guard let status = response.status else {
            throw XrayHelperClientError.invalidResponse(
                socketPath: socketPath,
                reason: "successful response is missing status"
            )
        }
        return status
    }

    private func updateStatus(from response: XrayHelperResponse) throws -> AppUpdateStatus {
        guard response.ok else {
            throw XrayHelperClientError.helperError(
                code: response.errorCode,
                message: response.error ?? "update request was rejected without a message"
            )
        }
        guard let status = response.updateStatus else {
            throw XrayHelperClientError.invalidResponse(
                socketPath: socketPath,
                reason: "successful update response is missing updateStatus"
            )
        }
        return status
    }

    // MARK: - POSIX socket I/O

    private func connect(timeout: TimeInterval) throws -> Int32 {
        let pathBytes = Array(socketPath.utf8CString)
        var address = sockaddr_un()
        let pathCapacity = MemoryLayout.size(ofValue: address.sun_path)
        guard pathBytes.count <= pathCapacity else {
            throw XrayHelperClientError.cannotConnect(
                socketPath: socketPath,
                reason: "socket path is too long"
            )
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw XrayHelperClientError.cannotConnect(
                socketPath: socketPath,
                reason: String(cString: strerror(errno))
            )
        }

        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: pathCapacity) { destination in
                socketPath.withCString { source in
                    _ = strlcpy(destination, source, pathCapacity)
                }
            }
        }

        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.connect(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }

        if result != 0 {
            let code = errno
            if code != EINPROGRESS {
                close(fd)
                throw XrayHelperClientError.cannotConnect(
                    socketPath: socketPath,
                    reason: String(cString: strerror(code))
                )
            }

            var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let pollResult = poll(&descriptor, 1, Int32(max(1, timeout * 1000)))
            if pollResult == 0 {
                close(fd)
                throw XrayHelperClientError.timedOut(socketPath: socketPath, operation: "connect", seconds: timeout)
            }
            if pollResult < 0 {
                let pollError = errno
                close(fd)
                throw XrayHelperClientError.cannotConnect(
                    socketPath: socketPath,
                    reason: String(cString: strerror(pollError))
                )
            }

            var socketError: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            if getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &length) != 0 {
                let optionError = errno
                close(fd)
                throw XrayHelperClientError.cannotConnect(
                    socketPath: socketPath,
                    reason: String(cString: strerror(optionError))
                )
            }
            if socketError != 0 {
                close(fd)
                throw XrayHelperClientError.cannotConnect(
                    socketPath: socketPath,
                    reason: String(cString: strerror(socketError))
                )
            }
        }
        return fd
    }

    private func waitForEvents(fd: Int32, events: Int16, operation: String, deadline: TimeInterval) throws {
        while true {
            let remaining = deadline - Date().timeIntervalSinceReferenceDate
            if remaining <= 0 {
                throw XrayHelperClientError.timedOut(
                    socketPath: socketPath,
                    operation: operation,
                    seconds: responseTimeout
                )
            }
            var descriptor = pollfd(fd: fd, events: events, revents: 0)
            let milliseconds = max(1, Int32(min(remaining * 1000, Double(Int32.max))))
            let result = poll(&descriptor, 1, milliseconds)
            if result > 0 {
                return
            }
            if result == 0 {
                throw XrayHelperClientError.timedOut(
                    socketPath: socketPath,
                    operation: operation,
                    seconds: responseTimeout
                )
            }
            if errno == EINTR { continue }
            throw XrayHelperClientError.cannotConnect(
                socketPath: socketPath,
                reason: String(cString: strerror(errno))
            )
        }
    }

    private func writeAll(fd: Int32, data: Data, deadline: TimeInterval) throws {
        var offset = 0
        while offset < data.count {
            let sent = data.withUnsafeBytes { rawBuffer -> Int in
                guard let base = rawBuffer.baseAddress else { return 0 }
                return Darwin.send(fd, base.advanced(by: offset), data.count - offset, 0)
            }
            if sent > 0 {
                offset += sent
                continue
            }
            if sent < 0 && errno == EINTR { continue }
            if sent < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                try waitForEvents(fd: fd, events: Int16(POLLOUT), operation: "write", deadline: deadline)
                continue
            }
            throw XrayHelperClientError.connectionClosed(socketPath: socketPath)
        }
    }

    private func readLine(fd: Int32, deadline: TimeInterval) throws -> Data {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            if let newline = buffer.firstIndex(of: 0x0A) {
                return buffer.subdata(in: buffer.startIndex..<buffer.index(after: newline))
            }
            try waitForEvents(fd: fd, events: Int16(POLLIN), operation: "read", deadline: deadline)
            let chunkCount = chunk.count
            let received = chunk.withUnsafeMutableBytes { rawBuffer -> Int in
                recv(fd, rawBuffer.baseAddress, chunkCount, 0)
            }
            if received > 0 {
                buffer.append(contentsOf: chunk[0..<received])
                if buffer.count > XrayHelperConstants.maxLineBytes {
                    throw XrayHelperClientError.messageTooLarge(
                        socketPath: socketPath,
                        limit: XrayHelperConstants.maxLineBytes
                    )
                }
                continue
            }
            if received == 0 {
                if buffer.isEmpty {
                    throw XrayHelperClientError.connectionClosed(socketPath: socketPath)
                }
                return buffer
            }
            if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
            throw XrayHelperClientError.connectionClosed(socketPath: socketPath)
        }
    }
}
