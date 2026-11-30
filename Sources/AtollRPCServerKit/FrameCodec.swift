import Foundation

/// Length-prefixed framing used on the unix-domain-socket transport.
///
/// Each JSON-RPC message is preceded by its byte length as a 4-byte
/// big-endian unsigned integer. WebSocket transports don't use this — the
/// WebSocket frame already delimits messages.
public enum AtollFrameCodec {
    /// Largest message either side accepts. Larger frames close the connection.
    public static let maximumFrameLength = 4 * 1024 * 1024

    public static func encode(_ payload: Data) -> Data {
        var length = UInt32(payload.count).bigEndian
        var frame = Data(bytes: &length, count: 4)
        frame.append(payload)
        return frame
    }
}

public enum AtollFrameError: Error, Equatable, Sendable {
    case frameTooLarge(Int)
}

/// Incremental decoder: feed it bytes as they arrive, get complete messages back.
public struct AtollFrameDecoder: Sendable {
    private var buffer = Data()

    public init() {}

    public mutating func append(_ bytes: Data) throws -> [Data] {
        buffer.append(bytes)
        var messages: [Data] = []
        while buffer.count >= 4 {
            let start = buffer.startIndex
            let length = buffer[start..<start + 4].reduce(0) { ($0 << 8) | Int($1) }
            guard length <= AtollFrameCodec.maximumFrameLength else {
                buffer.removeAll()
                throw AtollFrameError.frameTooLarge(length)
            }
            guard buffer.count >= 4 + length else { break }
            messages.append(Data(buffer[start + 4 ..< start + 4 + length]))
            buffer.removeFirst(4 + length)
        }
        return messages
    }
}
