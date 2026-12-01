//
//  AtollProvider.swift
//  AtollRPC
//
//  Supplies system data and control to Atoll (protocol v2).
//

import Foundation
import AtollRPCServerKit

/// Handles a command Atoll sends to a provider. Return a JSON result, or throw
/// `AtollRPCError.rpcError` to report a failure.
public typealias AtollCommandHandler = @Sendable (AtollProviderCommand) async throws -> AtollJSONValue

/// A connection through which an app offers capabilities — volume and
/// brightness changes, now playing information, media control — to Atoll.
///
/// Providers prefer the unix domain socket Atoll advertises in its discovery
/// file, where a provider signed by Atoll's team is trusted without asking.
/// When that file or socket can't be reached (non-sandboxed apps without a
/// provisioning profile are denied the app group container on macOS 15+), the
/// provider falls back to the App Store edition's loopback WebSocket
/// (`ws://127.0.0.1:9021…9029`). There ``register(_:)`` first asks Atoll for
/// approval (`atoll.requestAuthorization`, listing the capabilities) and keeps
/// the token Atoll issues in ``AtollTokenStore``, so the user is asked once.
///
/// Atoll tells providers which capabilities it currently needs
/// (``wantedCapabilities``): run the monitors behind a capability only while
/// it is wanted.
///
/// ```swift
/// let provider = AtollProvider(displayName: "My Provider")
/// try await provider.register([.systemVolume, .mediaNowPlaying])
/// provider.onCommand(.mediaCommand) { command in
///     // play, pause, …
///     return .null
/// }
/// for await wanted in provider.wantedCapabilityUpdates() {
///     volumeMonitor.isRunning = wanted.contains(.systemVolume)
/// }
/// ```
@MainActor
public final class AtollProvider {
    public let displayName: String
    public let version: String
    public let bundleIdentifier: String

    /// Capabilities Atoll accepted from this provider.
    public private(set) var acceptedCapabilities: Set<AtollCapability> = []
    /// Capabilities Atoll currently wants events for.
    public private(set) var wantedCapabilities: Set<AtollCapability> = []
    /// What Atoll reported in the handshake.
    public private(set) var serverInfo: AtollHelloResult?
    /// How the current connection reaches Atoll; `nil` while disconnected.
    public private(set) var transport: AtollProviderTransport?

    /// How long ``register(_:)`` waits for the user to answer Atoll's approval prompt.
    static let authorizationTimeout: TimeInterval = 150

    private let connection: RPCWebSocketManager
    private let tokenStore: AtollTokenStore
    private var handlers: [AtollCapability: AtollCommandHandler] = [:]
    private var wantedContinuations: [UUID: AsyncStream<Set<AtollCapability>>.Continuation] = [:]
    private var requestedCapabilities: [AtollCapability] = []
    private var connectionHandlers: [UUID: @MainActor (Bool) -> Void] = [:]
    private var connectTask: Task<Void, Error>?

    public init(
        displayName: String,
        version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0",
        bundleIdentifier: String? = nil,
        discoveryDirectory: URL = AtollDiscovery.defaultDirectory,
        tokenStore: AtollTokenStore = AtollKeychainTokenStore(),
        webSocketPorts: [Int] = Array(AtollRPCAppStorePorts)
    ) {
        self.displayName = displayName
        self.version = version
        self.bundleIdentifier = bundleIdentifier ?? Bundle.main.bundleIdentifier ?? "unknown"
        self.tokenStore = tokenStore
        self.connection = RPCWebSocketManager(discoveryDirectory: discoveryDirectory, providerWebSocketPorts: webSocketPorts)
        connection.onNotification = { [weak self] method, params in
            let json = params?.jsonValue
            Task { @MainActor in self?.handleNotification(method, json) }
        }
        connection.onRequest = { [weak self] method, params in
            guard let self else { return .error(code: AtollRPCErrorCode.internalError.rawValue, message: "Provider gone") }
            return await self.handleRequest(method, params)
        }
        connection.onConnect = { [weak self] endpoint in
            try await self?.didConnect(via: endpoint)
        }
        connection.onDisconnect = { [weak self] in
            Task { @MainActor in
                self?.transport = nil
                self?.acceptedCapabilities = []
                self?.setWanted([])
                self?.notifyConnection(false)
            }
        }
    }

    public var isConnected: Bool { connection.connectionState }

    /// Connects (if needed) and registers capabilities. Reconnects register them again.
    ///
    /// Over the WebSocket fallback, an app Atoll doesn't know yet is first
    /// submitted for the user's approval; this call then waits for the answer.
    /// A refusal throws `notPaired`.
    @discardableResult
    public func register(_ capabilities: [AtollCapability]) async throws -> AtollProviderRegistrationResult {
        // Connect first: the connect hook re-registers `requestedCapabilities`
        // on reconnects, and must not register them a second time here.
        try await connectOnce()
        requestedCapabilities = capabilities
        try await authorizeIfNeeded(capabilities)
        return try await sendRegistration()
    }

    public func unregister() async {
        requestedCapabilities = []
        _ = try? await connection.sendRequest(method: AtollMethod.providerUnregister, params: AnyCodable([:] as [String: Any]))
        acceptedCapabilities = []
        setWanted([])
    }

    public func disconnect() {
        connection.disconnect()
        transport = nil
        acceptedCapabilities = []
        setWanted([])
    }

    /// Called with `true` when a connection (or reconnection) to Atoll is
    /// established and registered, and `false` when it drops. Returns a token;
    /// the handler stays registered until ``removeConnectionHandler(_:)``.
    @discardableResult
    public func onConnectionChange(_ handler: @escaping @MainActor (Bool) -> Void) -> UUID {
        let id = UUID()
        connectionHandlers[id] = handler
        return id
    }

    public func removeConnectionHandler(_ id: UUID) {
        connectionHandlers.removeValue(forKey: id)
    }

    /// Connects if needed. Concurrent callers share one attempt.
    public func connectOnce() async throws {
        if connection.connectionState { return }
        if let connectTask { return try await connectTask.value }
        let task = Task { try await connection.connect() }
        connectTask = task
        defer { connectTask = nil }
        try await task.value
    }

    private func notifyConnection(_ connected: Bool) {
        for handler in connectionHandlers.values { handler(connected) }
    }

    /// Registers the handler for commands of one capability (replacing any previous one).
    public func onCommand(_ capability: AtollCapability, _ handler: @escaping AtollCommandHandler) {
        handlers[capability] = handler
    }

    /// Typed convenience for `media.command`.
    public func onMediaCommand(_ handler: @escaping @Sendable (AtollMediaCommand) async throws -> Void) {
        onCommand(.mediaCommand) { command in
            guard let media = AtollMediaCommand(command: command.command, args: command.args) else {
                throw AtollRPCError.rpcError(code: AtollRPCErrorCode.invalidParams.rawValue, message: "Unknown media command \(command.command)", data: nil)
            }
            try await handler(media)
            return .null
        }
    }

    /// Typed convenience for volume, brightness, keyboard backlight and HUD commands.
    public func onSystemCommand(_ handler: @escaping @Sendable (AtollSystemCommand) async throws -> Void) {
        for capability in [AtollCapability.systemVolume, .systemBrightness, .systemKeyboardBacklight, .systemHUD] {
            onCommand(capability) { command in
                guard let system = AtollSystemCommand(capability: command.capability, command: command.command, args: command.args) else {
                    throw AtollRPCError.rpcError(code: AtollRPCErrorCode.invalidParams.rawValue, message: "Unknown command \(command.command)", data: nil)
                }
                try await handler(system)
                return .null
            }
        }
    }

    /// Emits the wanted set now and whenever Atoll changes it.
    public func wantedCapabilityUpdates() -> AsyncStream<Set<AtollCapability>> {
        AsyncStream { continuation in
            let id = UUID()
            wantedContinuations[id] = continuation
            continuation.yield(wantedCapabilities)
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in self?.wantedContinuations.removeValue(forKey: id) }
            }
        }
    }

    public func isWanted(_ capability: AtollCapability) -> Bool { wantedCapabilities.contains(capability) }

    // MARK: - Events

    /// Sends an event. Events for capabilities Atoll doesn't want are dropped,
    /// and the method returns false.
    @discardableResult
    public func send<Payload: Encodable>(_ capability: AtollCapability, event: String, payload: Payload) async throws -> Bool {
        guard isWanted(capability) else { return false }
        let envelope = AtollProviderEvent(capability: capability, event: event, payload: try AtollJSONValue(encoding: payload))
        try await connection.sendNotification(method: AtollMethod.providerEvent, params: AnyCodable(json: try AtollJSONValue(encoding: envelope)))
        return true
    }

    @discardableResult public func sendVolumeChanged(_ change: AtollVolumeChange) async throws -> Bool { try await send(.systemVolume, event: "changed", payload: change) }
    @discardableResult public func sendBrightnessChanged(_ change: AtollBrightnessChange) async throws -> Bool { try await send(.systemBrightness, event: "changed", payload: change) }
    @discardableResult public func sendKeyboardBacklightChanged(_ change: AtollKeyboardBacklightChange) async throws -> Bool { try await send(.systemKeyboardBacklight, event: "changed", payload: change) }
    @discardableResult public func sendNowPlaying(_ nowPlaying: AtollNowPlaying) async throws -> Bool { try await send(.mediaNowPlaying, event: "changed", payload: nowPlaying) }
    @discardableResult public func clearNowPlaying() async throws -> Bool { try await send(.mediaNowPlaying, event: "cleared", payload: AtollJSONValue.object([:])) }
    @discardableResult public func sendBluetoothBattery(_ battery: AtollBluetoothBattery) async throws -> Bool { try await send(.deviceBluetoothBattery, event: "changed", payload: battery) }
    @discardableResult public func sendFocusChanged(_ focus: AtollFocusChange) async throws -> Bool { try await send(.systemFocus, event: "changed", payload: focus) }

    // MARK: - Private

    /// Providers only ever talk to the App Store edition (its app group, its ports).
    private var tokenKey: String {
        AtollTokenKey.make(bundleIdentifier: bundleIdentifier, edition: serverInfo?.edition ?? .appStore)
    }

    /// Throwing rejects the endpoint, and the connection moves on to the next candidate.
    private func didConnect(via endpoint: RPCEndpoint) async throws {
        let viaWebSocket = endpoint.isWebSocket
        do {
            let info = try await hello()
            // Only the App Store edition takes providers over WebSocket; anything else on these ports is not Atoll.
            if viaWebSocket, info.edition != .appStore { throw AtollRPCError.atollNotReachable }
            serverInfo = info
            setWanted(Set(info.capabilitiesWanted))
        } catch where !viaWebSocket {
            // The unix socket belongs to Atoll; carry on as before even without a handshake.
        }
        transport = viaWebSocket ? .webSocket : .unixSocket
        // Reconnects re-register silently; they never prompt (a revoked app must not ask again by itself).
        if !requestedCapabilities.isEmpty { _ = try? await sendRegistration() }
        notifyConnection(true)
    }

    private func hello() async throws -> AtollHelloResult {
        let hello = AtollHelloParams(bundleIdentifier: bundleIdentifier, clientToken: tokenStore.token(for: tokenKey), role: .provider, sdk: "AtollRPC-swift/\(AtollRPCVersion)")
        let response = try await connection.sendRequest(method: AtollMethod.hello, params: AnyCodable(json: try AtollJSONValue(encoding: hello)))
        if let error = response.error {
            throw AtollRPCError.rpcError(code: error.code, message: error.message, data: nil)
        }
        guard let info = try response.result?.jsonValue?.decode(AtollHelloResult.self) else {
            throw AtollRPCError.unknown("Invalid hello response")
        }
        return info
    }

    /// Over WebSocket Atoll can't check who is calling, so an app it doesn't know asks the user first.
    /// The unix socket keeps its rules: Atoll trusts its own team's signature there and answers others `notPaired`.
    private func authorizeIfNeeded(_ capabilities: [AtollCapability]) async throws {
        guard transport == .webSocket, serverInfo?.authorized == false else { return }
        let params: AtollJSONValue = .object([
            "bundleIdentifier": .string(bundleIdentifier),
            "capabilities": .array(capabilities.map { .string($0.rawValue) }),
        ])
        let response = try await connection.sendRequest(method: AtollMethod.requestAuthorization, params: AnyCodable(json: params), timeout: Self.authorizationTimeout)
        if let error = response.error {
            throw AtollRPCError.rpcError(code: error.code, message: error.message, data: nil)
        }
        guard let result = try? response.result?.jsonValue?.decode(AtollAuthorizationResult.self) else {
            throw AtollRPCError.unknown("Invalid authorization response")
        }
        guard result.authorized else {
            throw AtollRPCError.rpcError(code: AtollRPCErrorCode.notPaired.rawValue, message: "Atoll did not allow this provider", data: nil)
        }
        if let token = result.clientToken, !token.isEmpty { tokenStore.setToken(token, for: tokenKey) }
        serverInfo?.authorized = true
    }

    private func sendRegistration() async throws -> AtollProviderRegistrationResult {
        let registration = AtollProviderRegistration(capabilities: requestedCapabilities, displayName: displayName, version: version)
        let response = try await connection.sendRequest(method: AtollMethod.providerRegister, params: AnyCodable(json: try AtollJSONValue(encoding: registration)))
        if let error = response.error {
            throw AtollRPCError.rpcError(code: error.code, message: error.message, data: nil)
        }
        guard let result = try response.result?.jsonValue?.decode(AtollProviderRegistrationResult.self) else {
            throw AtollRPCError.unknown("Invalid registration response")
        }
        if let token = response.result?.dictionary?["clientToken"] as? String { tokenStore.setToken(token, for: tokenKey) }
        acceptedCapabilities = Set(result.accepted)
        if result.accepted.isEmpty {
            throw AtollRPCError.rpcError(code: AtollRPCErrorCode.providerRejected.rawValue, message: "Atoll accepted none of the capabilities", data: nil)
        }
        return result
    }

    private func handleNotification(_ method: String, _ params: AtollJSONValue?) {
        switch method {
        case AtollMethod.providerStatus:
            guard let status = try? params?.decode(AtollProviderStatus.self) else { return }
            setWanted(Set(status.wantsEvents))
        case AtollMethod.authorizationDidChange where params?["isAuthorized"]?.boolValue == false:
            // The user revoked this app in Atoll's settings.
            tokenStore.setToken(nil, for: tokenKey)
            serverInfo?.authorized = false
            acceptedCapabilities = []
            setWanted([])
        default:
            break
        }
    }

    private func handleRequest(_ method: String, _ params: AtollJSONValue?) async -> RPCRequestOutcome {
        guard method == AtollMethod.providerCommand else {
            return .error(code: AtollRPCErrorCode.methodNotFound.rawValue, message: "Method not found")
        }
        guard let command = try? params?.decode(AtollProviderCommand.self) else {
            return .error(code: AtollRPCErrorCode.invalidParams.rawValue, message: "Invalid command")
        }
        guard let handler = handlers[command.capability] else {
            return .error(code: AtollRPCErrorCode.unsupported.rawValue, message: "No handler for \(command.capability.rawValue)")
        }
        do {
            return .result(try await handler(command))
        } catch AtollRPCError.rpcError(let code, let message, _) {
            return .error(code: code, message: message)
        } catch {
            return .error(code: AtollRPCErrorCode.internalError.rawValue, message: error.localizedDescription)
        }
    }

    private func setWanted(_ wanted: Set<AtollCapability>) {
        guard wanted != wantedCapabilities else { return }
        wantedCapabilities = wanted
        for continuation in wantedContinuations.values { continuation.yield(wanted) }
    }
}

/// How a provider reaches Atoll.
public enum AtollProviderTransport: String, Sendable, Equatable {
    /// The app group unix socket; Atoll checks the provider's code signature.
    case unixSocket
    /// The loopback WebSocket fallback; the user approved the provider in Atoll.
    case webSocket
}
