import Darwin
import Foundation

public struct GateBridgeRequest: Codable, Equatable, Sendable {
    public let id: String
    public let agent: String
    public let command: String
    public let cwd: String
    public let timeoutMs: Int

    public init(
        id: String = "req_\(UUID().uuidString.prefix(8))",
        agent: String,
        command: String,
        cwd: String = FileManager.default.currentDirectoryPath,
        timeoutMs: Int = 30_000
    ) {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = trimmedID.isEmpty ? "req_\(UUID().uuidString.prefix(8))" : trimmedID
        self.agent = agent
        self.command = command
        self.cwd = cwd
        self.timeoutMs = timeoutMs
    }
}

public enum GateBridgeOutcome: String, Codable, Equatable, Sendable {
    case allow
    case passthrough
    case deny
    case timeout
    case hardwareOffline
}

public struct GateBridgeResponse: Codable, Equatable, Sendable {
    public let id: String
    public let outcome: GateBridgeOutcome
    public let ruleID: String?
    public let ruleName: String?
    public let reason: String

    public init(
        id: String,
        outcome: GateBridgeOutcome,
        ruleID: String? = nil,
        ruleName: String? = nil,
        reason: String
    ) {
        self.id = id
        self.outcome = outcome
        self.ruleID = ruleID
        self.ruleName = ruleName
        self.reason = reason
    }

    public var allowsExecution: Bool {
        outcome == .allow || outcome == .passthrough
    }
}

public enum GateSocketDefaults {
    public static var defaultSocketPath: String {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return appSupport
            .appendingPathComponent("PulseKey", isDirectory: true)
            .appendingPathComponent("gate.sock")
            .path
    }
}

public enum GateSocketError: Error, Sendable {
    case pathTooLong
    case socketCreateFailed(Int32)
    case bindFailed(Int32)
    case listenFailed(Int32)
    case connectFailed(Int32)
    case ioFailed(String)
}

/// Local Unix Domain Socket server hosted by `PulseKeyApp` for `pulsekey-gate` CLI queries.
public final class GateSocketServer: @unchecked Sendable {
    public typealias RequestHandler = @Sendable (GateBridgeRequest, @escaping @Sendable (GateBridgeResponse) -> Void) -> Void

    public let socketPath: String
    private let handler: RequestHandler
    private let acceptQueue = DispatchQueue(label: "com.pulsekey.gate.socket.accept", attributes: .concurrent)
    private let lock = NSLock()
    private var serverFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?

    public init(socketPath: String = GateSocketDefaults.defaultSocketPath, handler: @escaping RequestHandler) {
        self.socketPath = socketPath
        self.handler = handler
    }

    deinit {
        stop()
    }

    public func start() throws {
        stop()

        let parent = (socketPath as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: socketPath) {
            try? FileManager.default.removeItem(atPath: socketPath)
        }

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw GateSocketError.socketCreateFailed(errno)
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxSunPathLen = MemoryLayout.size(ofValue: addr.sun_path)
        let pathBytes = Array(socketPath.utf8)
        guard pathBytes.count < maxSunPathLen else {
            Darwin.close(fd)
            throw GateSocketError.pathTooLong
        }

        withUnsafeMutableBytes(of: &addr.sun_path) { rawPtr in
            rawPtr.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in pathBytes.enumerated() {
                rawPtr[index] = byte
            }
        }

        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, addrLen)
            }
        }
        guard bindRes == 0 else {
            let err = errno
            Darwin.close(fd)
            throw GateSocketError.bindFailed(err)
        }

        // Restrict socket permissions to the current local user (0600).
        _ = Darwin.chmod(socketPath, S_IRUSR | S_IWUSR)

        guard Darwin.listen(fd, 16) == 0 else {
            let err = errno
            Darwin.close(fd)
            throw GateSocketError.listenFailed(err)
        }

        var flags = Darwin.fcntl(fd, F_GETFL, 0)
        flags |= O_NONBLOCK
        _ = Darwin.fcntl(fd, F_SETFL, flags)

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingConnections()
        }
        source.setCancelHandler { [weak self] in
            self?.closeServerFD()
        }

        lock.lock()
        self.serverFD = fd
        self.acceptSource = source
        lock.unlock()

        source.resume()
    }

    public func stop() {
        lock.lock()
        let source = acceptSource
        acceptSource = nil
        lock.unlock()

        source?.cancel()
        closeServerFD()
        try? FileManager.default.removeItem(atPath: socketPath)
    }

    private func closeServerFD() {
        lock.lock()
        let fd = serverFD
        serverFD = -1
        lock.unlock()
        if fd >= 0 {
            Darwin.close(fd)
        }
    }

    private func acceptPendingConnections() {
        lock.lock()
        let fd = serverFD
        lock.unlock()
        guard fd >= 0 else { return }

        while true {
            var clientAddr = sockaddr_un()
            var clientLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(fd, sockPtr, &clientLen)
                }
            }
            if clientFD < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    return
                }
                return
            }

            // Ensure client socket uses blocking I/O, ignores SIGPIPE, and enforces read/write timeouts.
            var clientFlags = Darwin.fcntl(clientFD, F_GETFL, 0)
            clientFlags &= ~O_NONBLOCK
            _ = Darwin.fcntl(clientFD, F_SETFL, clientFlags)
            GateSocketOptions.configure(fd: clientFD, receiveTimeoutMs: 2_000, sendTimeoutMs: 2_000)

            acceptQueue.async { [weak self] in
                self?.serveClient(fd: clientFD)
            }
        }
    }

    private func serveClient(fd: Int32) {
        guard let lineData = readLine(fd: fd) else {
            Darwin.close(fd)
            return
        }

        let decoder = JSONDecoder()
        guard let decoded = try? decoder.decode(GateBridgeRequest.self, from: lineData) else {
            let invalid = GateBridgeResponse(
                id: "unknown",
                outcome: .deny,
                reason: "Invalid gate request payload"
            )
            writeResponse(invalid, to: fd)
            Darwin.close(fd)
            return
        }

        let trimmedID = decoded.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = trimmedID.isEmpty
            ? GateBridgeRequest(
                id: "req_\(UUID().uuidString.prefix(8))",
                agent: decoded.agent,
                command: decoded.command,
                cwd: decoded.cwd,
                timeoutMs: decoded.timeoutMs
            )
            : decoded

        handler(request) { response in
            self.writeResponse(response, to: fd)
            Darwin.close(fd)
        }
    }

    private func readLine(fd: Int32) -> Data? {
        var buffer = Data()
        var byte: UInt8 = 0
        while buffer.count < 8192 {
            let n = Darwin.read(fd, &byte, 1)
            if n == 1 {
                if byte == 0x0A {
                    return buffer
                }
                buffer.append(byte)
            } else if n == 0 {
                return buffer.isEmpty ? nil : buffer
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        return buffer
    }

    private func writeResponse(_ response: GateBridgeResponse, to fd: Int32) {
        guard var data = try? JSONEncoder().encode(response) else { return }
        data.append(0x0A)
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < data.count {
                let n = Darwin.write(fd, base.advanced(by: sent), data.count - sent)
                if n > 0 {
                    sent += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
    }
}

/// Client used by `pulsekey-gate` CLI to request gate evaluation over the Unix socket.
public struct GateSocketClient: Sendable {
    public let socketPath: String

    public init(socketPath: String = GateSocketDefaults.defaultSocketPath) {
        self.socketPath = socketPath
    }

    public func send(_ request: GateBridgeRequest) throws -> GateBridgeResponse {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw GateSocketError.socketCreateFailed(errno)
        }
        defer { Darwin.close(fd) }

        let rcvTimeoutMs = max(5_000, request.timeoutMs + 5_000)
        GateSocketOptions.configure(fd: fd, receiveTimeoutMs: rcvTimeoutMs, sendTimeoutMs: 2_000)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        let pathBytes = Array(socketPath.utf8)
        guard pathBytes.count < maxLen else {
            throw GateSocketError.pathTooLong
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { rawPtr in
            rawPtr.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in pathBytes.enumerated() {
                rawPtr[index] = byte
            }
        }

        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, addrLen)
            }
        }
        guard connRes == 0 else {
            throw GateSocketError.connectFailed(errno)
        }

        var payload = try JSONEncoder().encode(request)
        payload.append(0x0A)
        try payload.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < payload.count {
                let n = Darwin.write(fd, base.advanced(by: sent), payload.count - sent)
                if n > 0 {
                    sent += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    throw GateSocketError.ioFailed("Failed writing to gate socket")
                }
            }
        }

        var responseBytes = Data()
        var byte: UInt8 = 0
        while responseBytes.count < 8192 {
            let n = Darwin.read(fd, &byte, 1)
            if n == 1 {
                if byte == 0x0A { break }
                responseBytes.append(byte)
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                throw GateSocketError.ioFailed("Failed reading gate socket response")
            }
        }

        guard !responseBytes.isEmpty else {
            throw GateSocketError.ioFailed("Empty response from gate server")
        }
        return try JSONDecoder().decode(GateBridgeResponse.self, from: responseBytes)
    }
}

private enum GateSocketOptions {
    static func configure(fd: Int32, receiveTimeoutMs: Int, sendTimeoutMs: Int) {
        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(
            fd,
            SOL_SOCKET,
            SO_NOSIGPIPE,
            &noSigPipe,
            socklen_t(MemoryLayout<Int32>.size)
        )

        var rcv = makeTimeval(milliseconds: receiveTimeoutMs)
        _ = Darwin.setsockopt(
            fd,
            SOL_SOCKET,
            SO_RCVTIMEO,
            &rcv,
            socklen_t(MemoryLayout<timeval>.size)
        )

        var snd = makeTimeval(milliseconds: sendTimeoutMs)
        _ = Darwin.setsockopt(
            fd,
            SOL_SOCKET,
            SO_SNDTIMEO,
            &snd,
            socklen_t(MemoryLayout<timeval>.size)
        )
    }

    private static func makeTimeval(milliseconds: Int) -> timeval {
        let clampedMs = max(100, milliseconds)
        return timeval(
            tv_sec: clampedMs / 1000,
            tv_usec: __darwin_suseconds_t((clampedMs % 1000) * 1000)
        )
    }
}
