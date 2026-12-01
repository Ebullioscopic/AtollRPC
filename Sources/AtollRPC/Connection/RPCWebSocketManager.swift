//
//  RPCWebSocketManager.swift
//  AtollRPC
//
//  Manages the connection to Atoll's JSON-RPC server over whichever transport
//  is available (unix domain socket or WebSocket).
//

import Foundation
import AtollRPCServerKit

/// Outcome of handling a request Atoll sent to this client.
enum RPCRequestOutcome: Sendable {
    case result(AtollJSONValue)
    case error(code: Int, message: String)
}

/// Manages the connection and JSON-RPC message transport.
final class RPCWebSocketManager: NSObject, @unchecked Sendable {
    private let explicitHost: String?
    private let explicitPort: Int?
    private let discoveryDirectory: URL
    private let providerWebSocketPorts: [Int]?
    private let session = URLSession(configuration: .ephemeral)
    private let queue = DispatchQueue(label: "com.atoll.rpc.connection")
    private let lock = NSLock()

    private var channel: RPCChannel?
    private var pendingRequests: [String: CheckedContinuation<JSONRPCResponse, Error>] = [:]
    private var isConnected = false
    private var reconnectAttempts = 0
    private let maxReconnectAttempts = 5
    private let baseReconnectDelay: TimeInterval = 1.0
    private var shouldReconnect = true
    private(set) var currentEndpoint: RPCEndpoint?

    var onNotification: (@Sendable (String, AnyCodable?) -> Void)?
    var onRequest: (@Sendable (String, AtollJSONValue?) async -> RPCRequestOutcome)?
    /// Runs once a channel is open, before `connect()` returns. Throwing rejects the
    /// endpoint: the channel is closed quietly and the next candidate is tried.
    var onConnect: (@Sendable (RPCEndpoint) async throws -> Void)?
    var onDisconnect: (@Sendable () -> Void)?
    var requestTimeout: TimeInterval = 15

    /// - Parameters:
    ///   - host/port: when `port` is given, only that WebSocket endpoint is used (v1 behaviour).
    ///   - providerWebSocketPorts: set for providers. They try the unix socket first, then
    ///     only these loopback WebSocket ports (the App Store edition's).
    init(host: String? = nil, port: Int? = nil, discoveryDirectory: URL = AtollDiscovery.defaultDirectory, providerWebSocketPorts: [Int]? = nil) {
        self.explicitHost = host
        self.explicitPort = port
        self.discoveryDirectory = discoveryDirectory
        self.providerWebSocketPorts = providerWebSocketPorts
        super.init()
    }

    // MARK: - Connection Lifecycle

    func connect() async throws {
        if lock.withLock({ isConnected }) { return }
        lock.withLock { shouldReconnect = true }

        let discovery = AtollDiscovery.read(from: discoveryDirectory)
        let candidates = providerWebSocketPorts.map {
            RPCEndpoint.providerCandidates(discovery: discovery, discoveryDirectory: discoveryDirectory, webSocketPorts: $0)
        } ?? RPCEndpoint.candidates(host: explicitHost, port: explicitPort, discovery: discovery, discoveryDirectory: discoveryDirectory)
        var lastError: Error = AtollRPCError.atollNotReachable
        for endpoint in candidates {
            let channel = makeChannel(for: endpoint, session: session)
            do {
                try await channel.open()
            } catch {
                channel.close()
                lastError = Self.moreInformative(lastError, error)
                continue
            }
            do {
                lock.withLock {
                    self.channel = channel
                    self.currentEndpoint = endpoint
                    self.isConnected = true
                    self.reconnectAttempts = 0
                }
                channel.startReceiving(
                    onMessage: { [weak self] data in self?.handleMessage(data) },
                    onClose: { [weak self, weak channel] error in
                        guard let self, let channel else { return }
                        self.handleDisconnection(of: channel, error: error)
                    }
                )
                try await onConnect?(endpoint)
                return
            } catch {
                drop(channel)
                lastError = Self.moreInformative(lastError, error)
            }
        }
        throw (lastError as? AtollRPCError) ?? AtollRPCError.atollNotReachable
    }

    /// An answer from Atoll (an RPC error) says more than a port nobody listens on.
    private static func moreInformative(_ current: Error, _ new: Error) -> Error {
        isRPCError(current) && !isRPCError(new) ? current : new
    }

    private static func isRPCError(_ error: Error) -> Bool {
        if case AtollRPCError.rpcError = error { return true }
        return false
    }

    /// Closes a channel `onConnect` rejected, without reporting a disconnection or reconnecting.
    private func drop(_ rejected: RPCChannel) {
        let pending = lock.withLock { () -> [String: CheckedContinuation<JSONRPCResponse, Error>] in
            guard channel === rejected else { return [:] }
            channel = nil
            currentEndpoint = nil
            isConnected = false
            let pending = pendingRequests
            pendingRequests.removeAll()
            return pending
        }
        rejected.close()
        for continuation in pending.values { continuation.resume(throwing: AtollRPCError.atollNotReachable) }
    }

    func disconnect() {
        let (channel, pending) = lock.withLock { () -> (RPCChannel?, [String: CheckedContinuation<JSONRPCResponse, Error>]) in
            shouldReconnect = false
            isConnected = false
            let channel = self.channel
            self.channel = nil
            let pending = pendingRequests
            pendingRequests.removeAll()
            return (channel, pending)
        }
        channel?.close()
        for continuation in pending.values { continuation.resume(throwing: AtollRPCError.serviceUnavailable) }
    }

    var connectionState: Bool { lock.withLock { isConnected } }

    // MARK: - JSON-RPC Transport

    func sendRequest(method: String, params: AnyCodable? = nil, timeout: TimeInterval? = nil) async throws -> JSONRPCResponse {
        guard let channel = lock.withLock({ isConnected ? self.channel : nil }) else {
            throw AtollRPCError.atollNotReachable
        }
        let requestId = UUID().uuidString
        let data = try JSONEncoder().encode(JSONRPCRequest(method: method, params: params, id: requestId))

        return try await withCheckedThrowingContinuation { continuation in
            lock.withLock { pendingRequests[requestId] = continuation }
            Task {
                do {
                    try await channel.send(data)
                } catch {
                    self.failPending(requestId, error: AtollRPCError.connectionFailed(underlying: error.localizedDescription))
                }
            }
            queue.asyncAfter(deadline: .now() + (timeout ?? requestTimeout)) { [weak self] in
                self?.failPending(requestId, error: AtollRPCError.timeout)
            }
        }
    }

    func sendNotification(method: String, params: AnyCodable?) async throws {
        guard let channel = lock.withLock({ isConnected ? self.channel : nil }) else {
            throw AtollRPCError.atollNotReachable
        }
        try await channel.send(JSONEncoder().encode(JSONRPCNotification(jsonrpc: "2.0", method: method, params: params)))
    }

    // MARK: - Private

    private func failPending(_ id: String, error: Error) {
        lock.withLock { pendingRequests.removeValue(forKey: id) }?.resume(throwing: error)
    }

    private func handleMessage(_ data: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let method = object["method"] as? String
        let rawID = object["id"]

        if let method, let rawID, !(rawID is NSNull) {
            handleIncomingRequest(method: method, rawID: rawID, data: data)
            return
        }
        if method == nil, let responseID = (rawID as? String) ?? (rawID as? NSNumber)?.stringValue {
            guard let response = try? JSONDecoder().decode(JSONRPCResponse.self, from: data) else { return }
            lock.withLock { pendingRequests.removeValue(forKey: responseID) }?.resume(returning: response)
            return
        }
        if let method {
            let params = (try? JSONDecoder().decode(JSONRPCNotification.self, from: data))?.params
            onNotification?(method, params)
        }
    }

    /// Requests from Atoll to this client (provider commands).
    private func handleIncomingRequest(method: String, rawID: Any, data: Data) {
        struct Incoming: Decodable { let params: AtollJSONValue? }
        let params = (try? JSONDecoder().decode(Incoming.self, from: data))?.params
        let id: AtollJSONValue = (rawID as? String).map { .string($0) } ?? .number((rawID as? NSNumber)?.doubleValue ?? 0)
        Task {
            let outcome = await onRequest?(method, params) ?? .error(code: AtollRPCErrorCode.methodNotFound.rawValue, message: "Method not found")
            var reply: [String: AtollJSONValue] = ["jsonrpc": .string("2.0"), "id": id]
            switch outcome {
            case .result(let value): reply["result"] = value
            case .error(let code, let message): reply["error"] = .object(["code": .number(Double(code)), "message": .string(message)])
            }
            guard let channel = lock.withLock({ self.channel }),
                  let encoded = try? JSONEncoder().encode(AtollJSONValue.object(reply)) else { return }
            try? await channel.send(encoded)
        }
    }

    private func handleDisconnection(of closedChannel: RPCChannel, error: Error?) {
        let (pending, reconnect, attempt) = lock.withLock { () -> ([String: CheckedContinuation<JSONRPCResponse, Error>], Bool, Int) in
            guard channel === closedChannel else { return ([:], false, 0) }
            isConnected = false
            channel = nil
            let pending = pendingRequests
            pendingRequests.removeAll()
            let reconnect = shouldReconnect && reconnectAttempts < maxReconnectAttempts
            if reconnect { reconnectAttempts += 1 }
            return (pending, reconnect, reconnectAttempts)
        }
        let reason = error?.localizedDescription ?? "Connection closed"
        for continuation in pending.values { continuation.resume(throwing: AtollRPCError.connectionFailed(underlying: reason)) }
        onDisconnect?()

        if reconnect {
            let delay = baseReconnectDelay * pow(2.0, Double(attempt - 1))
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                // `disconnect()` may have been called while waiting.
                guard let self, self.lock.withLock({ self.shouldReconnect }) else { return }
                Task { try? await self.connect() }
            }
        }
    }

    deinit {
        channel?.close()
    }
}
