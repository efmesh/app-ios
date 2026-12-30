import Foundation

/// Meshtastic stream framing (serial and TCP): 0x94 0xC3, 16-bit big-endian length, protobuf payload.
/// Same rules as efmesh-setup's framing.js. BLE does not use it (one protobuf per characteristic value).
public enum StreamFraming {
    public static let start1: UInt8 = 0x94
    public static let start2: UInt8 = 0xC3
    public static let maxPayload = 512

    public struct TooLong: Error { public let length: Int }

    public static func encode(_ payload: Data) throws -> Data {
        guard payload.count <= maxPayload else { throw TooLong(length: payload.count) }
        var out = Data([start1, start2, UInt8(payload.count >> 8), UInt8(payload.count & 0xFF)])
        out.append(payload)
        return out
    }
}

/// Incremental decoder. `push` returns complete payloads; bytes outside frames (the radio's debug log
/// text) go to `onText`.
public struct FrameDecoder {
    private var buf: [UInt8] = []
    public var onText: ((String) -> Void)?

    public init(onText: ((String) -> Void)? = nil) { self.onText = onText }

    public mutating func push(_ chunk: Data) -> [Data] {
        var frames: [Data] = []
        buf.append(contentsOf: chunk)
        while true {
            var i = -1
            if buf.count >= 2 {
                for k in 0..<(buf.count - 1) where buf[k] == StreamFraming.start1 && buf[k + 1] == StreamFraming.start2 { i = k; break }
            }
            if i < 0 {
                // keep a trailing START1 that may begin a header in the next chunk
                let keep = buf.last == StreamFraming.start1 ? 1 : 0
                text(Array(buf.prefix(buf.count - keep)))
                buf.removeFirst(buf.count - keep)
                return frames
            }
            if i > 0 { text(Array(buf.prefix(i))); buf.removeFirst(i) }
            if buf.count < 4 { return frames }
            let len = Int(buf[2]) << 8 | Int(buf[3])
            if len > StreamFraming.maxPayload { buf.removeFirst(1); continue } // false header: resync
            if buf.count < 4 + len { return frames }
            frames.append(Data(buf[4..<(4 + len)]))
            buf.removeFirst(4 + len)
        }
    }

    private func text(_ bytes: [UInt8]) {
        guard !bytes.isEmpty, let onText else { return }
        onText(String(decoding: bytes, as: UTF8.self))
    }
}
