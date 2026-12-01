import Foundation
import Network
import Testing
@testable import AtollRPC
import AtollRPCServerKit

@Suite("Framing")
struct FramingTests {
    @Test func roundTripsSplitAndCoalescedFrames() throws {
        let a = Data(#"{"a":1}"#.utf8), b = Data(#"{"b":[1,2,3]}"#.utf8)
        let wire = AtollFrameCodec.encode(a) + AtollFrameCodec.encode(b)
        var decoder = AtollFrameDecoder()
        var out: [Data] = []
        for byte in wire { out += try decoder.append(Data([byte])) }
        #expect(out == [a, b])
        var whole = AtollFrameDecoder()
        #expect(try whole.append(wire) == [a, b])
    }

    @Test func rejectsOversizedFrames() {
        var decoder = AtollFrameDecoder()
        var length = UInt32(AtollFrameCodec.maximumFrameLength + 1).bigEndian
        #expect(throws: AtollFrameError.self) { try decoder.append(Data(bytes: &length, count: 4)) }
    }
}

@Suite("Payloads")
struct PayloadTests {
    @Test func volumeChangeMatchesSpecShape() throws {
        let change = AtollVolumeChange(level: 0.5, muted: false, device: .init(name: "AirPods", kind: .airpods), source: .key)
        let json = try AtollJSONValue(encoding: change)
        #expect(json["level"]?.doubleValue == 0.5)
        #expect(json["muted"]?.boolValue == false)
        #expect(json["device"]?["kind"]?.stringValue == "airpods")
        #expect(json["source"]?.stringValue == "key")
    }

    @Test func brightnessDisplayNameIsOptionalOnTheWire() throws {
        let named = AtollBrightnessChange(level: 0.4, displayID: 7, isBuiltIn: false, source: .external, displayName: "LG UltraFine")
        #expect(try AtollJSONValue(encoding: named)["displayName"]?.stringValue == "LG UltraFine")

        let unnamed = AtollBrightnessChange(level: 0.4, displayID: 7, isBuiltIn: false, source: .external)
        #expect(try AtollJSONValue(encoding: unnamed)["displayName"] == nil)

        let legacy = Data(#"{"level":0.4,"displayID":7,"isBuiltIn":false,"source":"key"}"#.utf8)
        let decoded = try JSONDecoder().decode(AtollBrightnessChange.self, from: legacy)
        #expect(decoded.displayName == nil)
        #expect(decoded.displayID == 7)
    }

    @Test func mediaCommandsRoundTrip() {
        let commands: [AtollMediaCommand] = [.play, .pause, .toggle, .next, .previous, .seek(position: 42), .setShuffle(true), .setRepeat(.one), .favorite(false)]
        for command in commands {
            let wire = command.wire
            #expect(AtollMediaCommand(command: wire.command, args: wire.args) == command)
        }
        #expect(AtollMediaCommand(command: "seek", args: .object([:])) == nil)
    }

    @Test func systemCommandsRoundTrip() {
        let commands: [AtollSystemCommand] = [.setVolume(0.3), .setMuted(true), .stepVolume(-0.0625), .setBrightness(level: 1.6, displayID: 1), .setBrightness(level: 0.2, displayID: nil), .setKeyboardBacklight(0.5), .suppressNativeHUD(true)]
        for command in commands {
            let wire = command.wire
            #expect(AtollSystemCommand(capability: wire.capability, command: wire.command, args: wire.args) == command)
        }
    }

    @Test func nowPlayingExtrapolatesElapsed() {
        let now = Date()
        let playing = AtollNowPlaying(bundleIdentifier: "x", title: "t", artist: "a", album: "b", duration: 100, elapsed: 10, playbackRate: 1, isPlaying: true, timestamp: now.timeIntervalSince1970 - 5)
        #expect(abs(playing.elapsed(at: now) - 15) < 0.01)
        let paused = AtollNowPlaying(bundleIdentifier: "x", title: "t", artist: "a", album: "b", duration: 100, elapsed: 10, playbackRate: 0, isPlaying: false, timestamp: 0)
        #expect(paused.elapsed(at: now) == 10)
    }

    @Test func capabilityRawValuesMatchSpec() {
        #expect(AtollCapability.systemVolume.rawValue == "system.volume")
        #expect(AtollCapability.mediaNowPlaying.rawValue == "media.nowPlaying")
        #expect(AtollCapability.deviceBluetoothBattery.rawValue == "device.bluetoothBattery")
    }
}

@Suite("Discovery and tokens")
struct DiscoveryTests {
    @Test func writesReadsAndOrdersCandidates() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try AtollDiscovery(edition: .appStore, port: 9023, socket: "rpc.sock").write(to: dir)
        let read = try #require(AtollDiscovery.read(from: dir))
        #expect(read.edition == .appStore && read.port == 9023)

        let all = RPCEndpoint.candidates(host: nil, port: nil, discovery: read, discoveryDirectory: dir)
        #expect(all == [.unixSocket(dir.appendingPathComponent("rpc.sock")),
                        .webSocket(host: "127.0.0.1", port: 9023),
                        .webSocket(host: "127.0.0.1", port: 9021),
                        .webSocket(host: "localhost", port: 9020)])

        // Providers: the socket first, then only the App Store edition's ports, the advertised one first.
        let ports = Array(AtollRPCAppStorePorts)
        let provider = RPCEndpoint.providerCandidates(discovery: read, discoveryDirectory: dir, webSocketPorts: ports)
        #expect(provider.first == .unixSocket(dir.appendingPathComponent("rpc.sock")))
        #expect(provider.dropFirst().map(\.description) == ([9023] + ports.filter { $0 != 9023 }).map { "ws://127.0.0.1:\($0)" })
        #expect(RPCEndpoint.providerCandidates(discovery: nil, discoveryDirectory: dir, webSocketPorts: ports).count == 9)
        #expect(RPCEndpoint.providerCandidates(discovery: read, discoveryDirectory: dir, webSocketPorts: []) == [.unixSocket(dir.appendingPathComponent("rpc.sock"))])
        #expect(RPCEndpoint.candidates(host: "localhost", port: 9020, discovery: read, discoveryDirectory: dir) == [.webSocket(host: "localhost", port: 9020)])
        #expect(RPCEndpoint.candidates(host: nil, port: nil, discovery: nil, discoveryDirectory: dir).count == 2)
    }

    @Test func tokensHashAndMatch() {
        let token = AtollToken.generate()
        #expect(token.count >= 43)
        #expect(AtollToken.generate() != token)
        let hash = AtollToken.hash(token)
        #expect(AtollToken.matches(token, hash: hash))
        #expect(!AtollToken.matches(token + "x", hash: hash))
    }
}

// MARK: - End to end over a real unix socket and the WebSocket fallback

/// Minimal Atoll stand-in: answers hello and register, then asks for volume
/// events and sends one media command. Over WebSocket it behaves like the App
/// Store edition: unknown providers must be approved before they register.
final class TestServer: @unchecked Sendable {
    enum Transport { case unixSocket, webSocket(edition: AtollEdition) }

    static let issuedToken = "token-from-atoll"

    let directory: URL
    let transport: Transport
    private(set) var port: Int = 0
    private let listener: NWListener
    private let queue = DispatchQueue(label: "test.server")
    private var decoder = AtollFrameDecoder()
    private var connection: NWConnection?
    private var isAuthorized = false
    /// Answer to `atoll.requestAuthorization` (WebSocket only).
    var approves = true
    private(set) var events: [AtollProviderEvent] = []
    private(set) var commandReply: AtollJSONValue?
    private(set) var authorizationRequests: [AtollJSONValue] = []
    private(set) var registrations = 0

    init(transport: Transport = .unixSocket) throws {
        self.transport = transport
        // Keep the path short: unix socket paths are limited to ~104 bytes.
        directory = URL(fileURLWithPath: "/tmp/arpc-\(UUID().uuidString.prefix(8))")
        switch transport {
        case .unixSocket:
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = .unix(path: directory.appendingPathComponent("rpc.sock").path)
            listener = try NWListener(using: params)
        case .webSocket:
            // No discovery directory at all, as when the app group container is unreadable.
            let params = NWParameters.tcp
            let webSocket = NWProtocolWebSocket.Options()
            webSocket.autoReplyPing = true
            params.defaultProtocolStack.applicationProtocols.insert(webSocket, at: 0)
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            listener = try NWListener(using: params)
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            self.connection?.cancel()
            self.connection = connection
            self.decoder = AtollFrameDecoder()
            self.isAuthorized = false
            connection.start(queue: self.queue)
            self.receive(connection)
        }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
        }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
        port = Int(listener.port?.rawValue ?? 0)
        if case .unixSocket = transport {
            try AtollDiscovery(edition: .appStore, port: nil, socket: "rpc.sock").write(to: directory)
        }
    }

    func stop() {
        listener.cancel()
        queue.sync { connection?.cancel() }
        try? FileManager.default.removeItem(at: directory)
    }

    /// What Atoll sends when the user revokes the app in Settings › Extensions.
    func revoke() {
        queue.async { [self] in
            guard let connection else { return }
            isAuthorized = false
            send(.object(["jsonrpc": .string("2.0"), "method": .string(AtollMethod.authorizationDidChange),
                          "params": .object(["bundleIdentifier": .string("test.provider"), "isAuthorized": .bool(false)])]), on: connection)
        }
    }

    private func receive(_ connection: NWConnection) {
        switch transport {
        case .unixSocket:
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
                guard let self else { return }
                if let data { for message in (try? self.decoder.append(data)) ?? [] { self.handle(message, on: connection) } }
                if done || error != nil { return }
                self.receive(connection)
            }
        case .webSocket:
            connection.receiveMessage { [weak self] data, context, _, error in
                guard let self else { return }
                let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
                if let data, !data.isEmpty, [.text, .binary].contains(metadata?.opcode) { self.handle(data, on: connection) }
                if error != nil { return }
                self.receive(connection)
            }
        }
    }

    private func send(_ value: AtollJSONValue, on connection: NWConnection) {
        let data = try! JSONEncoder().encode(value)
        switch transport {
        case .unixSocket:
            connection.send(content: AtollFrameCodec.encode(data), completion: .idempotent)
        case .webSocket:
            let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
            let context = NWConnection.ContentContext(identifier: "message", metadata: [metadata])
            connection.send(content: data, contentContext: context, isComplete: true, completion: .idempotent)
        }
    }

    private func reply(_ id: AtollJSONValue, _ result: AtollJSONValue, on connection: NWConnection) {
        send(.object(["jsonrpc": .string("2.0"), "id": id, "result": result]), on: connection)
    }

    private func handle(_ data: Data, on connection: NWConnection) {
        let message = try! JSONDecoder().decode(AtollJSONValue.self, from: data)
        let id = message["id"]
        switch message["method"]?.stringValue {
        case AtollMethod.hello:
            let edition: AtollEdition
            switch transport {
            case .unixSocket:
                edition = .appStore
                isAuthorized = true
            case .webSocket(let served):
                edition = served
                isAuthorized = message["params"]?["clientToken"]?.stringValue == Self.issuedToken
            }
            reply(id!, try! AtollJSONValue(encoding: AtollHelloResult(edition: edition, appVersion: "1.0.0", authorized: isAuthorized)), on: connection)
        case AtollMethod.requestAuthorization:
            authorizationRequests.append(message["params"] ?? .null)
            isAuthorized = approves
            let result = AtollAuthorizationResult(authorized: approves, clientToken: approves ? Self.issuedToken : nil)
            reply(id!, try! AtollJSONValue(encoding: result), on: connection)
        case AtollMethod.providerRegister:
            guard isAuthorized else {
                send(.object(["jsonrpc": .string("2.0"), "id": id!, "error": .object([
                    "code": .number(Double(AtollRPCErrorCode.notPaired.rawValue)), "message": .string("Not paired")])]), on: connection)
                return
            }
            registrations += 1
            reply(id!, try! AtollJSONValue(encoding: AtollProviderRegistrationResult(accepted: [.systemVolume, .mediaCommand])), on: connection)
            let status = try! AtollJSONValue(encoding: AtollProviderStatus(wantsEvents: [.systemVolume]))
            send(.object(["jsonrpc": .string("2.0"), "method": .string(AtollMethod.providerStatus), "params": status]), on: connection)
            let command = try! AtollJSONValue(encoding: AtollProviderCommand(capability: .mediaCommand, command: "seek", args: .object(["position": .number(12)])))
            send(.object(["jsonrpc": .string("2.0"), "id": .string("cmd-1"), "method": .string(AtollMethod.providerCommand), "params": command]), on: connection)
        case AtollMethod.providerEvent:
            events.append(try! message["params"]!.decode(AtollProviderEvent.self))
        case nil where id?.stringValue == "cmd-1":
            commandReply = message["result"] ?? message["error"]
        default:
            break
        }
    }
}

@Suite("Provider end to end", .serialized)
@MainActor
struct ProviderEndToEndTests {
    @Test func registersReceivesStatusAndHandlesCommands() async throws {
        let server = try TestServer()
        defer { server.stop() }
        let received = ReceivedCommands()
        let provider = AtollProvider(displayName: "Test", bundleIdentifier: "test.provider", discoveryDirectory: server.directory, tokenStore: AtollMemoryTokenStore())
        provider.onMediaCommand { command in await received.append(command) }

        let result = try await provider.register([.systemVolume, .mediaCommand, .mediaNowPlaying])
        #expect(Set(result.accepted) == [.systemVolume, .mediaCommand])
        #expect(provider.serverInfo?.edition == .appStore)
        #expect(provider.transport == .unixSocket)

        try await waitUntil { provider.isWanted(.systemVolume) }
        #expect(try await provider.sendVolumeChanged(.init(level: 0.25, muted: false, device: .init(name: "Speakers", kind: .speakers), source: .key)))
        #expect(try await provider.clearNowPlaying() == false) // not wanted → not sent

        try await waitUntil { server.events.count == 1 && server.commandReply != nil }
        #expect(server.events.first?.capability == .systemVolume)
        #expect(server.events.first?.payload["level"]?.doubleValue == 0.25)
        #expect(await received.commands == [.seek(position: 12)])
        #expect(server.commandReply == .null)
        provider.disconnect()
    }

    @Test func fallsBackToWebSocketAndAsksForApprovalOnce() async throws {
        let server = try TestServer(transport: .webSocket(edition: .appStore))
        defer { server.stop() }
        let tokens = AtollMemoryTokenStore()
        // The discovery directory doesn't exist: the app group container is unreadable.
        let provider = AtollProvider(displayName: "Test", bundleIdentifier: "test.provider", discoveryDirectory: server.directory, tokenStore: tokens, webSocketPorts: [server.port])

        let result = try await provider.register([.systemVolume, .mediaCommand])
        #expect(Set(result.accepted) == [.systemVolume, .mediaCommand])
        #expect(provider.transport == .webSocket)
        #expect(server.authorizationRequests.count == 1)
        #expect(server.authorizationRequests.first?["bundleIdentifier"]?.stringValue == "test.provider")
        #expect(server.authorizationRequests.first?["capabilities"] == .array([.string("system.volume"), .string("media.command")]))
        #expect(tokens.token(for: "test.provider@appstore") == TestServer.issuedToken)

        try await waitUntil { provider.isWanted(.systemVolume) }
        #expect(try await provider.sendVolumeChanged(.init(level: 0.5, muted: false, device: .init(name: "Speakers", kind: .speakers), source: .key)))
        try await waitUntil { server.events.count == 1 }
        provider.disconnect()

        // The token from the approval authorizes the next connection without asking again.
        let again = AtollProvider(displayName: "Test", bundleIdentifier: "test.provider", discoveryDirectory: server.directory, tokenStore: tokens, webSocketPorts: [server.port])
        _ = try await again.register([.systemVolume])
        #expect(server.authorizationRequests.count == 1)
        #expect(server.registrations == 2)

        // Revoking in Atoll forgets the token.
        server.revoke()
        try await waitUntil { tokens.token(for: "test.provider@appstore") == nil && again.acceptedCapabilities.isEmpty }
        again.disconnect()
    }

    @Test func deniedApprovalThrowsNotPaired() async throws {
        let server = try TestServer(transport: .webSocket(edition: .appStore))
        defer { server.stop() }
        server.approves = false
        let provider = AtollProvider(displayName: "Test", bundleIdentifier: "test.provider", discoveryDirectory: server.directory, tokenStore: AtollMemoryTokenStore(), webSocketPorts: [server.port])
        do {
            try await provider.register([.systemVolume])
            Issue.record("expected notPaired")
        } catch AtollRPCError.rpcError(let code, _, _) {
            #expect(code == AtollRPCErrorCode.notPaired.rawValue)
        }
        #expect(server.registrations == 0)
        provider.disconnect()
    }

    @Test func ignoresWebSocketServersOtherThanTheAppStoreEdition() async throws {
        let server = try TestServer(transport: .webSocket(edition: .openSource))
        defer { server.stop() }
        let provider = AtollProvider(displayName: "Test", bundleIdentifier: "test.provider", discoveryDirectory: server.directory, tokenStore: AtollMemoryTokenStore(), webSocketPorts: [server.port])
        await #expect(throws: AtollRPCError.self) { try await provider.register([.systemVolume]) }
        #expect(!provider.isConnected)
        #expect(server.authorizationRequests.isEmpty && server.registrations == 0)
    }

    private func waitUntil(_ condition: @escaping @MainActor () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out")
    }
}

actor ReceivedCommands {
    var commands: [AtollMediaCommand] = []
    func append(_ command: AtollMediaCommand) { commands.append(command) }
}
