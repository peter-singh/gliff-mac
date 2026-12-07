import Foundation

/// A decoded CBOR data item: just the subset gliff's minicbor messages use,
/// plus enough of the rest to skip anything a newer server sends.
public indirect enum CBOR: Equatable {
    case uint(UInt64)
    /// A negative integer, stored as CBOR does: the value is `-1 - n`.
    case nint(UInt64)
    case bytes([UInt8])
    case text(String)
    case array([CBOR])
    case map([CBORPair])
    case tagged(UInt64, CBOR)
    case bool(Bool)
    case null
    case undefined
    case float(Double)

    public var isNull: Bool {
        switch self {
        case .null, .undefined: return true
        default: return false
        }
    }
}

public struct CBORPair: Equatable {
    public let key: CBOR
    public let value: CBOR
}

public struct CBORError: Error, CustomStringConvertible, Equatable {
    public let description: String
    public init(_ description: String) { self.description = description }
}

public enum CBORDecoder {
    static let maxDepth = 64

    /// Decode the first data item in `bytes`. Trailing bytes are ignored.
    public static func decode(_ bytes: [UInt8]) throws -> CBOR {
        var i = 0
        return try item(bytes, &i, depth: 0)
    }

    private static func byte(_ b: [UInt8], _ i: inout Int) throws -> UInt8 {
        guard i < b.count else { throw CBORError("unexpected end of input") }
        defer { i += 1 }
        return b[i]
    }

    private static func bigEndian(_ b: [UInt8], _ i: inout Int, _ n: Int) throws -> UInt64 {
        guard i + n <= b.count else { throw CBORError("unexpected end of input") }
        var v: UInt64 = 0
        for k in 0..<n { v = (v << 8) | UInt64(b[i + k]) }
        i += n
        return v
    }

    /// The argument of a head byte, or nil for an indefinite length.
    private static func argument(_ b: [UInt8], _ i: inout Int, _ info: UInt8) throws -> UInt64? {
        switch info {
        case 0...23: return UInt64(info)
        case 24: return UInt64(try byte(b, &i))
        case 25: return try bigEndian(b, &i, 2)
        case 26: return try bigEndian(b, &i, 4)
        case 27: return try bigEndian(b, &i, 8)
        case 31: return nil
        default: throw CBORError("reserved additional info \(info)")
        }
    }

    private static func take(_ b: [UInt8], _ i: inout Int, _ n: UInt64) throws -> [UInt8] {
        guard n <= UInt64(b.count - i) else { throw CBORError("length \(n) past end of input") }
        let out = Array(b[i..<i + Int(n)])
        i += Int(n)
        return out
    }

    private static func isBreak(_ b: [UInt8], _ i: Int) throws -> Bool {
        guard i < b.count else { throw CBORError("unterminated indefinite item") }
        return b[i] == 0xff
    }

    private static func string(_ b: [UInt8], _ i: inout Int, major: UInt8, info: UInt8) throws -> [UInt8] {
        if let n = try argument(b, &i, info) { return try take(b, &i, n) }
        var out: [UInt8] = []
        while try !isBreak(b, i) {
            let head = try byte(b, &i)
            guard head >> 5 == major, let n = try argument(b, &i, head & 0x1f) else {
                throw CBORError("bad chunk in indefinite string")
            }
            out += try take(b, &i, n)
        }
        i += 1
        return out
    }

    static func item(_ b: [UInt8], _ i: inout Int, depth: Int) throws -> CBOR {
        guard depth < maxDepth else { throw CBORError("nesting too deep") }
        let head = try byte(b, &i)
        let major = head >> 5
        let info = head & 0x1f
        switch major {
        case 0:
            guard let v = try argument(b, &i, info) else { throw CBORError("indefinite integer") }
            return .uint(v)
        case 1:
            guard let v = try argument(b, &i, info) else { throw CBORError("indefinite integer") }
            return .nint(v)
        case 2:
            return .bytes(try string(b, &i, major: 2, info: info))
        case 3:
            let raw = try string(b, &i, major: 3, info: info)
            guard let s = String(bytes: raw, encoding: .utf8) else { throw CBORError("invalid UTF-8 text") }
            return .text(s)
        case 4:
            var items: [CBOR] = []
            if let n = try argument(b, &i, info) {
                // Each item takes at least one byte, which bounds a hostile count.
                guard n <= UInt64(b.count - i) else { throw CBORError("array length \(n) past end of input") }
                items.reserveCapacity(Int(n))
                for _ in 0..<n { items.append(try item(b, &i, depth: depth + 1)) }
            } else {
                while try !isBreak(b, i) { items.append(try item(b, &i, depth: depth + 1)) }
                i += 1
            }
            return .array(items)
        case 5:
            var pairs: [CBORPair] = []
            if let n = try argument(b, &i, info) {
                guard n <= UInt64(b.count - i) else { throw CBORError("map length \(n) past end of input") }
                for _ in 0..<n {
                    let k = try item(b, &i, depth: depth + 1)
                    pairs.append(CBORPair(key: k, value: try item(b, &i, depth: depth + 1)))
                }
            } else {
                while try !isBreak(b, i) {
                    let k = try item(b, &i, depth: depth + 1)
                    pairs.append(CBORPair(key: k, value: try item(b, &i, depth: depth + 1)))
                }
                i += 1
            }
            return .map(pairs)
        case 6:
            guard let tag = try argument(b, &i, info) else { throw CBORError("indefinite tag") }
            return .tagged(tag, try item(b, &i, depth: depth + 1))
        default:
            switch info {
            case 20: return .bool(false)
            case 21: return .bool(true)
            case 22: return .null
            case 23: return .undefined
            case 24: _ = try byte(b, &i); return .undefined
            case 25: return .float(Double(halfToFloat(UInt16(try bigEndian(b, &i, 2)))))
            case 26: return .float(Double(Float(bitPattern: UInt32(try bigEndian(b, &i, 4)))))
            case 27: return .float(Double(bitPattern: try bigEndian(b, &i, 8)))
            case 0...19: return .undefined
            default: throw CBORError("unexpected simple value \(info)")
            }
        }
    }

    static func halfToFloat(_ h: UInt16) -> Float {
        let sign: Float = (h & 0x8000) != 0 ? -1 : 1
        let exp = Int((h >> 10) & 0x1f)
        let mant = Float(h & 0x3ff)
        switch exp {
        case 0: return sign * mant * powf(2, -24)
        case 31: return mant == 0 ? sign * .infinity : .nan
        default: return sign * (1 + mant / 1024) * powf(2, Float(exp - 15))
        }
    }
}

/// Writes CBOR the way minicbor does: shortest integer heads, definite
/// lengths, and f32/f64 floats at their own width.
public struct CBORWriter {
    public private(set) var bytes: [UInt8] = []

    public init() {}

    mutating func head(_ major: UInt8, _ v: UInt64) {
        let m = major << 5
        switch v {
        case 0..<24:
            bytes.append(m | UInt8(v))
        case 24...0xff:
            bytes += [m | 24, UInt8(v)]
        case 0x100...0xffff:
            bytes.append(m | 25)
            appendBigEndian(v, 2)
        case 0x1_0000...0xffff_ffff:
            bytes.append(m | 26)
            appendBigEndian(v, 4)
        default:
            bytes.append(m | 27)
            appendBigEndian(v, 8)
        }
    }

    mutating func appendBigEndian(_ v: UInt64, _ n: Int) {
        for k in stride(from: n - 1, through: 0, by: -1) {
            bytes.append(UInt8(truncatingIfNeeded: v >> (8 * UInt64(k))))
        }
    }

    public mutating func uint(_ v: UInt64) { head(0, v) }

    public mutating func int(_ v: Int64) {
        if v >= 0 {
            head(0, UInt64(v))
        } else {
            head(1, UInt64(-1 - v))
        }
    }

    public mutating func text(_ s: String) {
        let utf8 = Array(s.utf8)
        head(3, UInt64(utf8.count))
        bytes += utf8
    }

    public mutating func byteString(_ b: [UInt8]) {
        head(2, UInt64(b.count))
        bytes += b
    }

    public mutating func array(_ count: Int) { head(4, UInt64(count)) }

    public mutating func bool(_ v: Bool) { bytes.append(v ? 0xf5 : 0xf4) }

    public mutating func null() { bytes.append(0xf6) }

    public mutating func f64(_ v: Double) {
        bytes.append(0xfb)
        appendBigEndian(v.bitPattern, 8)
    }

    public mutating func f32(_ v: Float) {
        bytes.append(0xfa)
        appendBigEndian(UInt64(v.bitPattern), 4)
    }
}
