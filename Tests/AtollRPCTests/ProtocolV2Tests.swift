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
        #expect(RPCEndpoint.candidates(host: nil, port: nil, discovery: read, discoveryDirectory: dir, allowWebSocket: false) == [.unixSocket(dir.appendingPathComponent("rpc.sock"))])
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

// MARK: - End to end over a real unix socket

/// Minimal Atoll stand-in: answers hello and register, then asks for volume
/// events and sends one media command.
final class TestServer: @unchecked Sendable {
    let directory: URL
    private let listener: NWListener
    private let queue = DispatchQueue(label: "test.server")
    private var decoder = AtollFrameDecoder()
    private var connection: NWConnection?
    private(set) var events: [AtollProviderEvent] = []
    private(set) var commandReply: AtollJSONValue?

    init() throws {
        // Keep the path short: unix socket paths are limited to ~104 bytes.
        directory = URL(fileURLWithPath: "/tmp/arpc-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .unix(path: directory.appendingPathComponent("rpc.sock").path)
        listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            self.connection = connection
            connection.start(queue: self.queue)
            self.receive(connection)
        }
        listener.start(queue: queue)
        try AtollDiscovery(edition: .appStore, port: nil, socket: "rpc.sock").write(to: directory)
    }

    func stop() {
        listener.cancel()
        connection?.cancel()
        try? FileManager.default.removeItem(at: directory)
    }

    private func receive(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self else { return }
            if let data { for message in (try? self.decoder.append(data)) ?? [] { self.handle(message, on: connection) } }
            if done || error != nil { return }
            self.receive(connection)
        }
    }

    private func send(_ value: AtollJSONValue, on connection: NWConnection) {
        connection.send(content: AtollFrameCodec.encode(try! JSONEncoder().encode(value)), completion: .idempotent)
    }

    private func handle(_ data: Data, on connection: NWConnection) {
        let message = try! JSONDecoder().decode(AtollJSONValue.self, from: data)
        let id = message["id"]
        switch message["method"]?.stringValue {
        case AtollMethod.hello:
            let result = try! AtollJSONValue(encoding: AtollHelloResult(edition: .appStore, appVersion: "1.0.0", authorized: true))
            send(.object(["jsonrpc": .string("2.0"), "id": id!, "result": result]), on: connection)
        case AtollMethod.providerRegister:
            let result = try! AtollJSONValue(encoding: AtollProviderRegistrationResult(accepted: [.systemVolume, .mediaCommand]))
            send(.object(["jsonrpc": .string("2.0"), "id": id!, "result": result]), on: connection)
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
