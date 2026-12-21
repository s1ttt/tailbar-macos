import Darwin
import Foundation

/// Narrow Unix-domain socket server for TailbarHelper IPC.
///
/// Security model:
/// - socket lives at a fixed root-owned path, directory is not client-writable
/// - socket mode 0666 (owner root:wheel) so the daemon can bind it at boot even
///   when `/dev/console` is still root-owned (Login Window) and every later
///   logged-in console user can still `connect()`; if the socket were 0660
///   root:wheel, `connect()` fails with EACCES before authorization can run
/// - every accepted connection is checked with getpeereid(); only root, the
///   current console user, or an explicit TAILBAR_ALLOWED_UID may talk to it
/// - one newline-terminated JSON request/response per connection, bounded size
///   and timeouts; the helper never executes client-provided tangs/paths.
final class HelperSocketServer {
    typealias RequestHandler = (XrayHelperRequest) -> XrayHelperResponse
    static let socketPermissions: mode_t = 0o666

    private let socketPath: String
    private let log: (String) -> Void
    private let allowedUIDsProvider: (() -> Set<uid_t>)?
    private let handler: RequestHandler
    private let queue = DispatchQueue(label: "app.tailbar.helper.ipc")
    private var listenFD: Int32 = -1
    private var source: DispatchSourceRead?

    init(socketPath: String,
         log: @escaping (String) -> Void,
         allowedUIDsProvider: (() -> Set<uid_t>)? = nil,
         handler: @escaping RequestHandler) {
        self.socketPath = socketPath
        self.log = log
        self.allowedUIDsProvider = allowedUIDsProvider
        self.handler = handler
    }

    func start() throws {
        if listenFD >= 0 { return }

        let pathBytes = Array(socketPath.utf8CString)
        var address = sockaddr_un()
        let pathCapacity = MemoryLayout.size(ofValue: address.sun_path)
        guard pathBytes.count <= pathCapacity else {
            throw HelperSocketError.socketPathTooLong(socketPath)
        }

        var info = stat()
        if lstat(socketPath, &info) == 0 {
            guard (info.st_mode & S_IFMT) == S_IFSOCK else {
                throw HelperSocketError.refusingToReplaceNonSocket(socketPath)
            }
            unlink(socketPath)
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw HelperSocketError.posix("socket", errno)
        }

        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: pathCapacity) { destination in
                socketPath.withCString { source in
                    _ = strlcpy(destination, source, pathCapacity)
                }
            }
        }

        let oldMask = umask(0o177)
        let bindResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.bind(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        umask(oldMask)
        guard bindResult == 0 else {
            let code = errno
            close(fd)
            throw HelperSocketError.posix("bind", code)
        }

        let ownerUID: uid_t = geteuid() == 0 ? 0 : geteuid()
        let ownerGID: gid_t = geteuid() == 0 ? 0 : getegid()
        if chown(socketPath, ownerUID, ownerGID) != 0 {
            let code = errno
            close(fd)
            unlink(socketPath)
            throw HelperSocketError.posix("chown", code)
        }
        if chmod(socketPath, Self.socketPermissions) != 0 {
            let code = errno
            close(fd)
            unlink(socketPath)
            throw HelperSocketError.posix("chmod", code)
        }

        guard listen(fd, 16) == 0 else {
            let code = errno
            close(fd)
            unlink(socketPath)
            throw HelperSocketError.posix("listen", code)
        }

        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        listenFD = fd
        let readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        readSource.setEventHandler { [weak self] in
            self?.acceptConnections()
        }
        readSource.setCancelHandler {
            close(fd)
        }
        source = readSource
        log("helper IPC listening at \(socketPath) (mode 0666, owner \(ownerUID):\(ownerGID))")
        readSource.resume()
    }

    func stop() {
        queue.sync {
            guard listenFD >= 0 else { return }
            source?.cancel()
            source = nil
            listenFD = -1
        }
        unlink(socketPath)
    }

    private func acceptConnections() {
        while listenFD >= 0 {
            let client = accept(listenFD, nil, nil)
            if client < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR { return }
                log("IPC accept failed: \(String(cString: strerror(errno)))")
                return
            }

            var peerUID: uid_t = 0
            var peerGID: gid_t = 0
            if getpeereid(client, &peerUID, &peerGID) != 0 {
                log("IPC rejected connection: getpeereid failed (\(String(cString: strerror(errno))))")
                close(client)
                continue
            }
            let allowed = allowedPeerUIDs()
            guard allowed.contains(peerUID) else {
                log("IPC rejected connection from uid \(peerUID) (allowed: \(allowed.sorted()))")
                close(client)
                continue
            }

            var noSigPipe: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.handleClient(client)
            }
        }
    }

    private func handleClient(_ client: Int32) {
        defer { close(client) }

        let outcome = readRequestLine(fd: client, timeout: 10)
        let response: XrayHelperResponse
        switch outcome {
        case .timeout:
            response = .failure(id: nil, code: .invalidRequest, message: "request timed out while reading")
        case .tooLarge:
            response = .failure(
                id: nil,
                code: .invalidRequest,
                message: "request exceeds \(XrayHelperConstants.maxLineBytes) bytes"
            )
        case .closed:
            response = .failure(id: nil, code: .invalidRequest, message: "connection closed before a request was received")
        case .line(let line):
            do {
                let request = try XrayLineCodec.decodeLine(XrayHelperRequest.self, from: line)
                let handler = self.handler
                response = DispatchQueue.main.sync {
                    handler(request)
                }
            } catch {
                response = .failure(
                    id: nil,
                    code: .invalidRequest,
                    message: "invalid request JSON: \(error.localizedDescription)"
                )
            }
        }

        writeResponse(response, to: client)
    }

    private enum LineOutcome {
        case line(Data)
        case closed
        case tooLarge
        case timeout
    }

    private func readRequestLine(fd: Int32, timeout: TimeInterval) -> LineOutcome {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().timeIntervalSinceReferenceDate + timeout

        while true {
            if let newline = buffer.firstIndex(of: 0x0A) {
                return .line(buffer.subdata(in: buffer.startIndex..<buffer.index(after: newline)))
            }
            let remaining = deadline - Date().timeIntervalSinceReferenceDate
            if remaining <= 0 { return .timeout }
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let milliseconds = max(1, Int32(min(remaining * 1000, Double(Int32.max))))
            let pollResult = poll(&descriptor, 1, milliseconds)
            if pollResult == 0 { return .timeout }
            if pollResult < 0 {
                if errno == EINTR { continue }
                return .closed
            }

            let chunkCount = chunk.count
            let received = chunk.withUnsafeMutableBytes { rawBuffer -> Int in
                recv(fd, rawBuffer.baseAddress, chunkCount, 0)
            }
            if received > 0 {
                buffer.append(contentsOf: chunk[0..<received])
                if buffer.count > XrayHelperConstants.maxLineBytes {
                    return .tooLarge
                }
                continue
            }
            if received == 0 {
                return buffer.isEmpty ? .closed : .line(buffer)
            }
            if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
            return .closed
        }
    }

    private func writeResponse(_ response: XrayHelperResponse, to fd: Int32) {
        guard let data = try? XrayLineCodec.encodeLine(response) else { return }
        let deadline = Date().timeIntervalSinceReferenceDate + 5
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
                let remaining = deadline - Date().timeIntervalSinceReferenceDate
                if remaining <= 0 { return }
                var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                if poll(&descriptor, 1, Int32(max(1, remaining * 1000))) <= 0 { return }
                continue
            }
            return
        }
    }

    private func allowedPeerUIDs() -> Set<uid_t> {
        if let allowedUIDsProvider {
            return allowedUIDsProvider()
        }
        return helperAllowedPeerUIDs()
    }
}

func helperAllowedPeerUIDs(consoleUID: uid_t? = consoleUserUID(),
                           effectiveUID: uid_t = geteuid(),
                           environment: [String: String] = ProcessInfo.processInfo.environment) -> Set<uid_t> {
    var allowed: Set<uid_t> = [0, effectiveUID]
    if let consoleUID {
        allowed.insert(consoleUID)
    }
    if let override = environment["TAILBAR_ALLOWED_UID"],
       let value = uid_t(override.trimmingCharacters(in: .whitespaces)) {
        allowed.insert(value)
    }
    return allowed
}

func consoleUserUID() -> uid_t? {
    var info = stat()
    guard stat("/dev/console", &info) == 0 else { return nil }
    return info.st_uid
}

enum HelperSocketError: Error, LocalizedError {
    case socketPathTooLong(String)
    case refusingToReplaceNonSocket(String)
    case posix(String, Int32)

    var errorDescription: String? {
        switch self {
        case .socketPathTooLong(let path):
            return "helper socket path is too long: \(path)"
        case .refusingToReplaceNonSocket(let path):
            return "refusing to replace non-socket file at \(path)"
        case .posix(let operation, let code):
            return "\(operation) failed: \(String(cString: strerror(code)))"
        }
    }
}
