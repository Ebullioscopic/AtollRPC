import Foundation

/// Contents of `rpc.json`, the file Atoll writes so clients can find it.
public struct AtollDiscovery: Codable, Sendable, Equatable {
    public var version: Int
    public var app: String
    public var edition: AtollEdition
    public var port: Int?
    /// File name of the unix socket, relative to the discovery directory.
    public var socket: String?
    public var pid: Int32?

    public init(version: Int = AtollProtocolVersion, app: String = "Atoll", edition: AtollEdition, port: Int?, socket: String?, pid: Int32? = ProcessInfo.processInfo.processIdentifier) {
        self.version = version
        self.app = app
        self.edition = edition
        self.port = port
        self.socket = socket
        self.pid = pid
    }

    public static let appGroupIdentifier = "9Y64TRM77N.com.ebullioscopic.atoll"
    public static let fileName = "rpc.json"
    public static let socketFileName = "rpc.sock"

    /// `~/Library/Group Containers/<group>` for the current user, resolved without
    /// the sandbox redirect so non-sandboxed clients find the same place.
    public static var defaultDirectory: URL {
        let home = URL(fileURLWithPath: NSHomeDirectoryForUser(NSUserName()) ?? NSHomeDirectory())
        return home.appendingPathComponent("Library/Group Containers/\(appGroupIdentifier)", isDirectory: true)
    }

    public static func read(from directory: URL = defaultDirectory) -> AtollDiscovery? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(fileName)) else { return nil }
        return try? JSONDecoder().decode(AtollDiscovery.self, from: data)
    }

    /// Writes atomically, so a client never reads a half-written file.
    public func write(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(self).write(to: directory.appendingPathComponent(Self.fileName), options: .atomic)
    }

    public static func remove(from directory: URL) {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(fileName))
    }

    public func socketURL(in directory: URL = defaultDirectory) -> URL? {
        socket.map { directory.appendingPathComponent($0) }
    }
}
