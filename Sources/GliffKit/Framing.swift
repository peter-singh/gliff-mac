import Foundation

/// gliff's wire framing (crates/gliff-proto/src/frame.rs), little-endian:
/// `u32 body_len | u32 payload_len | CBOR body | payload bytes`.
public enum Framing {
    public static let headerLen = 8
    public static let maxBody = 1 << 20
    public static let maxPayload = 64 * 1024 * 1024
    public static let maxFramePayload = 2 * maxPayload

    public static func encode(body: [UInt8], payloads: [[UInt8]] = []) -> [UInt8] {
        let payloadLen = payloads.reduce(0) { $0 + $1.count }
        var out: [UInt8] = []
        out.reserveCapacity(headerLen + body.count + payloadLen)
        appendLE(&out, UInt32(body.count))
        appendLE(&out, UInt32(payloadLen))
        out += body
        payloads.forEach { out += $0 }
        return out
    }

    static func appendLE(_ out: inout [UInt8], _ v: UInt32) {
        for k in 0..<4 { out.append(UInt8(truncatingIfNeeded: v >> (8 * UInt32(k)))) }
    }
}

public enum TransportError: Error, CustomStringConvertible, Equatable {
    case closed
    case bodyTooLarge(UInt32)
    case payloadTooLarge(UInt32)
    case io(Int32)

    public var description: String {
        switch self {
        case .closed: return "connection closed"
        case let .bodyTooLarge(n): return "frame body of \(n) bytes exceeds the limit"
        case let .payloadTooLarge(n): return "payload of \(n) bytes exceeds the limit"
        case let .io(e): return "read failed: \(String(cString: strerror(e)))"
        }
    }
}

/// Anything frames can be read from.
public protocol ByteSource {
    /// Read up to `buffer.count` bytes; 0 means end of stream.
    func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int
}

public struct FileDescriptorSource: ByteSource {
    public let fd: Int32
    public init(fd: Int32) { self.fd = fd }

    public func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
        while true {
            let n = Darwin.read(fd, buffer.baseAddress, buffer.count)
            if n >= 0 { return n }
            if errno == EINTR { continue }
            throw TransportError.io(errno)
        }
    }
}

public final class BufferSource: ByteSource {
    private let data: [UInt8]
    private var offset = 0
    /// Hands out at most this many bytes per read, to exercise partial reads.
    private let chunk: Int

    public init(_ data: [UInt8], chunk: Int = .max) {
        self.data = data
        self.chunk = chunk
    }

    public func read(into buffer: UnsafeMutableRawBufferPointer) throws -> Int {
        let n = min(buffer.count, data.count - offset, chunk)
        guard n > 0 else { return 0 }
        data.withUnsafeBytes { src in
            buffer.baseAddress!.copyMemory(from: src.baseAddress! + offset, byteCount: n)
        }
        offset += n
        return n
    }
}

/// Reads whole frames: the CBOR body and every payload byte behind it.
public final class FrameReader {
    private let source: ByteSource

    public init(source: ByteSource) { self.source = source }

    public func readExact(_ n: Int) throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: n)
        var done = 0
        while done < n {
            let got = try out.withUnsafeMutableBytes { buf in
                try source.read(into: UnsafeMutableRawBufferPointer(rebasing: buf[done...]))
            }
            if got == 0 { throw TransportError.closed }
            done += got
        }
        return out
    }

    public func next() throws -> (body: [UInt8], payload: [UInt8]) {
        let h = try readExact(Framing.headerLen)
        let bodyLen = UInt32(h[0]) | UInt32(h[1]) << 8 | UInt32(h[2]) << 16 | UInt32(h[3]) << 24
        let payloadLen = UInt32(h[4]) | UInt32(h[5]) << 8 | UInt32(h[6]) << 16 | UInt32(h[7]) << 24
        guard Int(bodyLen) <= Framing.maxBody else { throw TransportError.bodyTooLarge(bodyLen) }
        guard Int(payloadLen) <= Framing.maxFramePayload else { throw TransportError.payloadTooLarge(payloadLen) }
        let body = try readExact(Int(bodyLen))
        let payload = try readExact(Int(payloadLen))
        return (body, payload)
    }
}
