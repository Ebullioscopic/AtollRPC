import Foundation
import Network
import AtollRPCServerKit

/// Where a client can reach Atoll.
enum RPCEndpoint: Equatable, Sendable, CustomStringConvertible {
    case unixSocket(URL)
    case webSocket(host: String, port: Int)

    var description: String {
        switch self {
        case .unixSocket(let url): "unix:\(url.path)"
        case .webSocket(let host, let port): "ws://\(host):\(port)"
        }
    }

    var isWebSocket: Bool {
        if case .webSocket = self { return true }
        return false
    }

    /// Candidates in the order a client should try them.
    ///
    /// An explicit host/port means exactly that endpoint (v1 behaviour). Otherwise:
    /// the discovery file's socket, its advertised port, the App Store edition's
    /// default port, then the open-source edition's port.
    static func candidates(host: String?, port: Int?, discovery: AtollDiscovery?, discoveryDirectory: URL) -> [RPCEndpoint] {
        if let port { return [.webSocket(host: host ?? "127.0.0.1", port: port)] }
        var result: [RPCEndpoint] = []
        if let socket = discovery?.socketURL(in: discoveryDirectory) { result.append(.unixSocket(socket)) }
        if let advertised = discovery?.port { result.append(.webSocket(host: "127.0.0.1", port: advertised)) }
        for fallback in [RPCEndpoint.webSocket(host: "127.0.0.1", port: AtollRPCAppStorePort),
                         .webSocket(host: "localhost", port: AtollRPCDefaultPort)] where !result.contains(fallback) {
            result.append(fallback)
        }
        return result
    }

    /// Candidates for a provider: the unix socket from the discovery file first, then
    /// the App Store edition's loopback WebSocket ports (the advertised one first).
    ///
    /// The WebSocket fallback exists for providers that can't read the app group
    /// container (non-sandboxed apps without a provisioning profile on macOS 15+).
    static func providerCandidates(discovery: AtollDiscovery?, discoveryDirectory: URL, webSocketPorts: [Int]) -> [RPCEndpoint] {
        var result: [RPCEndpoint] = []
        if let socket = discovery?.socketURL(in: discoveryDirectory) { result.append(.unixSocket(socket)) }
        var ports = webSocketPorts
        if let advertised = discovery?.port, let index = ports.firstIndex(of: advertised) {
            ports.remove(at: index)
            ports.insert(advertised, at: 0)
        }
        result += ports.map { .webSocket(host: "127.0.0.1", port: $0) }
        return result
    }
}

/// One message-oriented connection to Atoll.
protocol RPCChannel: AnyObject, Sendable {
    func open() async throws
    func send(_ message: Data) async throws
    func startReceiving(onMessage: @escaping @Sendable (Data) -> Void, onClose: @escaping @Sendable (Error?) -> Void)
    func close()
}

func makeChannel(for endpoint: RPCEndpoint, session: URLSession) -> RPCChannel {
    switch endpoint {
    case .unixSocket(let url): UnixSocketChannel(path: url.path)
    case .webSocket(let host, let port): WebSocketChannel(url: URL(string: "ws://\(host):\(port)")!, session: session)
    }
}

// MARK: - WebSocket

final class WebSocketChannel: RPCChannel, @unchecked Sendable {
    private let url: URL
    private let session: URLSession
    private var task: URLSessionWebSocketTask?
    private let lock = NSLock()

    init(url: URL, session: URLSession) {
        self.url = url
        self.session = session
    }

    func open() async throws {
        let task = session.webSocketTask(with: url)
        lock.withLock { self.task = task }
        task.resume()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let resumed = OSAllocatedFlag()
            task.sendPing { error in
                guard resumed.set() else { return }
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
            // Something other than Atoll may hold the port and never answer.
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                if resumed.set() { task.cancel(); continuation.resume(throwing: AtollRPCError.timeout) }
            }
        }
    }

    func send(_ message: Data) async throws {
        guard let task = lock.withLock({ self.task }) else { throw AtollRPCError.atollNotReachable }
        try await task.send(.data(message))
    }

    func startReceiving(onMessage: @escaping @Sendable (Data) -> Void, onClose: @escaping @Sendable (Error?) -> Void) {
        guard let task = lock.withLock({ self.task }) else { onClose(nil); return }
        task.receive { [weak self] result in
            switch result {
            case .success(.data(let data)): onMessage(data)
            case .success(.string(let string)): onMessage(Data(string.utf8))
            case .success: break
            case .failure(let error): onClose(error); return
            }
            self?.startReceiving(onMessage: onMessage, onClose: onClose)
        }
    }

    func close() {
        lock.withLock { task }?.cancel(with: .normalClosure, reason: nil)
        lock.withLock { task = nil }
    }
}

// MARK: - Unix domain socket

/// JSON-RPC over a unix domain socket with 4-byte big-endian length prefixes.
final class UnixSocketChannel: RPCChannel, @unchecked Sendable {
    private let path: String
    private let queue = DispatchQueue(label: "com.ebullioscopic.atollrpc.unix")
    private var connection: NWConnection?
    private var decoder = AtollFrameDecoder()

    init(path: String) { self.path = path }

    func open() async throws {
        guard FileManager.default.fileExists(atPath: path) else { throw AtollRPCError.atollNotReachable }
        let connection = NWConnection(to: .unix(path: path), using: .tcp)
        queue.sync { self.connection = connection }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let resumed = OSAllocatedFlag()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if resumed.set() { continuation.resume() }
                case .failed(let error), .waiting(let error):
                    if resumed.set() { connection.cancel(); continuation.resume(throwing: AtollRPCError.connectionFailed(underlying: error.localizedDescription)) }
                case .cancelled:
                    if resumed.set() { continuation.resume(throwing: AtollRPCError.atollNotReachable) }
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 3) {
                if resumed.set() { connection.cancel(); continuation.resume(throwing: AtollRPCError.timeout) }
            }
        }
    }

    func send(_ message: Data) async throws {
        guard let connection = queue.sync(execute: { self.connection }) else { throw AtollRPCError.atollNotReachable }
        let frame = AtollFrameCodec.encode(message)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: frame, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    func startReceiving(onMessage: @escaping @Sendable (Data) -> Void, onClose: @escaping @Sendable (Error?) -> Void) {
        guard let connection = queue.sync(execute: { self.connection }) else { onClose(nil); return }
        receiveLoop(connection, onMessage: onMessage, onClose: onClose)
    }

    /// Runs on `queue` after the first call, so it must never `queue.sync`.
    private func receiveLoop(_ connection: NWConnection, onMessage: @escaping @Sendable (Data) -> Void, onClose: @escaping @Sendable (Error?) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                do {
                    for message in try self.decoder.append(data) { onMessage(message) }
                } catch {
                    connection.cancel()
                    onClose(error)
                    return
                }
            }
            if let error { onClose(error); return }
            if isComplete { onClose(nil); return }
            self.receiveLoop(connection, onMessage: onMessage, onClose: onClose)
        }
    }

    func close() {
        queue.sync { connection?.cancel(); connection = nil }
    }
}

/// A set-once flag that is safe to use from any thread.
final class OSAllocatedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    /// Returns true the first time only.
    func set() -> Bool {
        lock.withLock {
            if value { return false }
            value = true
            return true
        }
    }
}
