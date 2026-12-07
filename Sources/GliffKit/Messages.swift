import Foundation

// The gliff wire messages, mirroring crates/gliff-proto/src/msg.rs. A message
// is `[variant, [field 0, field 1, ...]]`; field and variant numbers are
// positions and never change. See that file for the compatibility rules.

public let protocolVersion: UInt16 = 1

/// `ServerMsg::Error` codes 1 to 255 mean the two ends cannot work together.
public let errorSetup: UInt16 = 256
public let errorEndedByHost: UInt16 = 257

public func isIncompatible(_ code: UInt16) -> Bool { (1..<256).contains(code) }

/// The handshake feature for `ClientMsg.locks`.
public let lockStateFeature = "lock-state"

public enum Codec: UInt64, Equatable {
    case rawBgra = 0, h264, h265, av1
}

public enum ChromaMode: UInt64, Equatable {
    /// Single stream, encoder produced 4:4:4.
    case native444 = 0
    /// Main 4:2:0 stream plus an auxiliary 4:2:0 stream with the chroma the
    /// main stream dropped (AVC444).
    case dual420
    /// Low-bandwidth single 4:2:0 stream.
    case single420
}

public enum Axis: UInt64, Equatable {
    case vertical = 0, horizontal
}

public struct ClientCaps: Equatable {
    public var codecs: [Codec]
    public var maxWidth: UInt32
    public var maxHeight: UInt32
    public var chroma: [ChromaMode]
    public var features: [String]

    public init(codecs: [Codec], maxWidth: UInt32, maxHeight: UInt32, chroma: [ChromaMode], features: [String]) {
        self.codecs = codecs
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        self.chroma = chroma
        self.features = features
    }
}

public enum ClientMsg: Equatable {
    case hello(version: UInt16, keymap: String, caps: ClientCaps)
    case resize(width: UInt32, height: UInt32, scale: Float)
    /// `keycode` is an evdev keycode (xkb keycode minus 8).
    case key(keycode: UInt32, pressed: Bool)
    /// Absolute position in the remote output's logical coordinates.
    case pointerMotion(x: Double, y: Double)
    /// `button` is an evdev `BTN_*` code.
    case pointerButton(button: UInt32, pressed: Bool)
    case pointerAxis(axis: Axis, value: Double, discrete: Int32?, stop: Bool)
    case frameAck(frameId: UInt64, decodedAtMs: UInt64)
    case requestKeyframe
    case ping(t: UInt64)
    case bye
    case keymap(String)
    case pong(t: UInt64)
    case locks(caps: Bool, num: Bool)
    case clipboard(ClipboardWire)

    public var variant: UInt64 {
        switch self {
        case .hello: return 0
        case .resize: return 1
        case .key: return 2
        case .pointerMotion: return 3
        case .pointerButton: return 4
        case .pointerAxis: return 5
        case .frameAck: return 6
        case .requestKeyframe: return 7
        case .ping: return 11
        case .bye: return 12
        case .keymap: return 15
        case .pong: return 16
        case .locks: return 17
        case let .clipboard(c):
            switch c {
            case .offer: return 8
            case .request: return 9
            case .data: return 10
            case .ack: return 13
            case .abort: return 14
            }
        }
    }

    public func encode() -> [UInt8] {
        var w = CBORWriter()
        w.array(2)
        w.uint(variant)
        switch self {
        case let .hello(version, keymap, caps):
            w.array(3)
            w.uint(UInt64(version))
            w.text(keymap)
            w.array(5)
            w.array(caps.codecs.count)
            caps.codecs.forEach { w.uint($0.rawValue) }
            w.uint(UInt64(caps.maxWidth))
            w.uint(UInt64(caps.maxHeight))
            w.array(caps.chroma.count)
            caps.chroma.forEach { w.uint($0.rawValue) }
            w.array(caps.features.count)
            caps.features.forEach { w.text($0) }
        case let .resize(width, height, scale):
            w.array(3)
            w.uint(UInt64(width))
            w.uint(UInt64(height))
            w.f32(scale)
        case let .key(keycode, pressed):
            w.array(2)
            w.uint(UInt64(keycode))
            w.bool(pressed)
        case let .pointerMotion(x, y):
            w.array(2)
            w.f64(x)
            w.f64(y)
        case let .pointerButton(button, pressed):
            w.array(2)
            w.uint(UInt64(button))
            w.bool(pressed)
        case let .pointerAxis(axis, value, discrete, stop):
            w.array(4)
            w.uint(axis.rawValue)
            w.f64(value)
            if let discrete { w.int(Int64(discrete)) } else { w.null() }
            w.bool(stop)
        case let .frameAck(frameId, decodedAtMs):
            w.array(2)
            w.uint(frameId)
            w.uint(decodedAtMs)
        case .requestKeyframe, .bye:
            w.array(0)
        case let .ping(t), let .pong(t):
            w.array(1)
            w.uint(t)
        case let .keymap(text):
            w.array(1)
            w.text(text)
        case let .locks(caps, num):
            w.array(2)
            w.bool(caps)
            w.bool(num)
        case let .clipboard(c):
            c.encodeFields(&w)
        }
        return w.bytes
    }
}

public struct OutputInfo: Equatable {
    public let name: String
    public let width: UInt32
    public let height: UInt32
    public let scaleMilli: UInt32
}

public struct StreamConfig: Equatable {
    public let codec: Codec
    public let chroma: ChromaMode
    /// "gpu" or "cpu" when the server says which pipeline encodes.
    public let pipeline: String?
    /// Stream size in physical pixels.
    public let width: UInt32
    public let height: UInt32
    /// The remote's logical size is `width * 1000 / scaleMilli`; pointer
    /// coordinates are sent in that space.
    public let scaleMilli: UInt32
    public let extradata: [UInt8]
    public let auxExtradata: [UInt8]?
    /// The box the stream is stretched to before it is fitted to the window.
    public let viewWidth: UInt32
    public let viewHeight: UInt32
    public let fpsCap: UInt32

    /// The remote output's logical size, the space pointer positions use.
    public var logicalSize: (width: Double, height: Double) {
        let scale = Double(max(scaleMilli, 1)) / 1000
        return (Double(width) / scale, Double(height) / scale)
    }
}

public enum ServerMsg: Equatable {
    case helloAck(version: UInt16, headless: Bool, output: String, outputs: [OutputInfo], features: [String])
    case streamConfig(StreamConfig)
    case videoFrame(frameId: UInt64, ptsUs: UInt64, keyframe: Bool, dataLen: UInt32, auxLen: UInt32)
    case cursorShape(id: UInt32, width: UInt32, height: UInt32, hotX: Int32, hotY: Int32, argbLen: UInt32)
    case cursorPos(x: Double, y: Double, shapeId: UInt32, visible: Bool)
    case pong(t: UInt64, serverNowMs: UInt64)
    case error(code: UInt16, message: String, version: UInt16?)
    case ping(t: UInt64)
    case clipboard(ClipboardWire)
    /// A message this client does not know.
    case other(variant: UInt64)

    public static func decode(_ body: [UInt8]) throws -> ServerMsg {
        guard case let .array(top) = try CBORDecoder.decode(body), top.count == 2,
              case let .uint(variant) = top[0]
        else { throw CBORError("message is not [variant, fields]") }
        guard case let .array(raw) = top[1] else { throw CBORError("message fields are not an array") }
        let f = Fields(raw)
        switch variant {
        case 0:
            let session = try f.array(1)
            let s = Fields(session)
            let outputs = try f.array(2).map { item -> OutputInfo in
                guard case let .array(o) = item else { throw CBORError("output is not an array") }
                let of = Fields(o)
                return OutputInfo(name: try of.text(0), width: try of.u32(1), height: try of.u32(2), scaleMilli: try of.u32(3))
            }
            let features = try f.array(3).compactMap { item -> String? in
                if case let .text(t) = item { return t }
                return nil
            }
            return .helloAck(version: try f.u16(0), headless: try s.bool(0), output: try s.text(1),
                             outputs: outputs, features: features)
        case 1:
            guard let codec = Codec(rawValue: try f.uint(0)) else { throw CBORError("unknown codec") }
            guard let chroma = ChromaMode(rawValue: try f.uint(1)) else { throw CBORError("unknown chroma mode") }
            var pipeline: String?
            if let p = f.optional(2), case let .uint(v) = p { pipeline = v == 0 ? "gpu" : v == 1 ? "cpu" : nil }
            var aux: [UInt8]?
            if let a = f.optional(7), case let .bytes(b) = a { aux = b }
            return .streamConfig(StreamConfig(
                codec: codec, chroma: chroma, pipeline: pipeline,
                width: try f.u32(3), height: try f.u32(4), scaleMilli: try f.u32(5),
                extradata: try f.bytes(6), auxExtradata: aux,
                viewWidth: try f.u32(8), viewHeight: try f.u32(9), fpsCap: try f.u32(10)))
        case 2:
            return .videoFrame(frameId: try f.uint(0), ptsUs: try f.uint(1), keyframe: try f.bool(2),
                               dataLen: try f.u32(4), auxLen: try f.u32(5))
        case 3:
            return .cursorShape(id: try f.u32(0), width: try f.u32(1), height: try f.u32(2),
                                hotX: try f.i32(3), hotY: try f.i32(4), argbLen: try f.u32(5))
        case 4:
            return .cursorPos(x: try f.double(0), y: try f.double(1), shapeId: try f.u32(2), visible: try f.bool(3))
        case 8:
            return .pong(t: try f.uint(0), serverNowMs: try f.uint(1))
        case 9:
            var version: UInt16?
            if let v = f.optional(2), case let .uint(n) = v { version = UInt16(truncatingIfNeeded: n) }
            return .error(code: try f.u16(0), message: try f.text(1), version: version)
        case 12:
            return .ping(t: try f.uint(0))
        case 5, 6, 7, 10, 11:
            return .clipboard(try ClipboardWire.decode(variant: variant, f))
        default:
            return .other(variant: variant)
        }
    }
}

/// Positional access to a message's fields.
struct Fields {
    let items: [CBOR]
    init(_ items: [CBOR]) { self.items = items }

    func get(_ i: Int) throws -> CBOR {
        guard i < items.count else { throw CBORError("missing field \(i)") }
        return items[i]
    }

    /// A field that may be absent or null.
    func optional(_ i: Int) -> CBOR? {
        guard i < items.count, !items[i].isNull else { return nil }
        return items[i]
    }

    func uint(_ i: Int) throws -> UInt64 {
        guard case let .uint(v) = try get(i) else { throw CBORError("field \(i) is not an unsigned integer") }
        return v
    }

    func u32(_ i: Int) throws -> UInt32 {
        let v = try uint(i)
        guard v <= UInt64(UInt32.max) else { throw CBORError("field \(i) overflows u32") }
        return UInt32(v)
    }

    func u16(_ i: Int) throws -> UInt16 {
        let v = try uint(i)
        guard v <= UInt64(UInt16.max) else { throw CBORError("field \(i) overflows u16") }
        return UInt16(v)
    }

    func i32(_ i: Int) throws -> Int32 {
        switch try get(i) {
        case let .uint(v) where v <= UInt64(Int32.max): return Int32(v)
        case let .nint(n) where n <= UInt64(Int32.max): return Int32(-1 - Int64(n))
        default: throw CBORError("field \(i) is not an i32")
        }
    }

    func double(_ i: Int) throws -> Double {
        switch try get(i) {
        case let .float(v): return v
        case let .uint(v): return Double(v)
        case let .nint(n): return -1 - Double(n)
        default: throw CBORError("field \(i) is not a number")
        }
    }

    func bool(_ i: Int) throws -> Bool {
        guard case let .bool(v) = try get(i) else { throw CBORError("field \(i) is not a bool") }
        return v
    }

    func text(_ i: Int) throws -> String {
        guard case let .text(v) = try get(i) else { throw CBORError("field \(i) is not text") }
        return v
    }

    func bytes(_ i: Int) throws -> [UInt8] {
        guard case let .bytes(v) = try get(i) else { throw CBORError("field \(i) is not bytes") }
        return v
    }

    func array(_ i: Int) throws -> [CBOR] {
        guard case let .array(v) = try get(i) else { throw CBORError("field \(i) is not an array") }
        return v
    }
}

public struct ClipboardFile: Equatable {
    public let path: String
    public let size: UInt64
    public let dir: Bool
}

public enum ClipboardItem: Equatable {
    case mime(String)
    /// Index into the offer's files.
    case file(UInt32)
}

/// gliff's clipboard messages, the same shape in both directions
/// (crates/gliff-proto/src/clipboard.rs). Client and server number them
/// differently; see `ClientMsg.variant` and `ServerMsg.decode`.
public enum ClipboardWire: Equatable {
    case offer(serial: UInt32, mimeTypes: [String], files: [ClipboardFile], seenServer: UInt32?)
    case request(id: UInt32, serial: UInt32, item: ClipboardItem)
    /// `dataLen` payload bytes follow on the wire.
    case data(id: UInt32, offset: UInt64, dataLen: UInt32, done: Bool)
    case ack(id: UInt32, received: UInt64)
    case abort(id: UInt32)

    func encodeFields(_ w: inout CBORWriter) {
        switch self {
        case let .offer(serial, mimeTypes, files, seenServer):
            // A trailing None is left out, as minicbor does.
            w.array(seenServer == nil ? 3 : 4)
            w.uint(UInt64(serial))
            w.array(mimeTypes.count)
            mimeTypes.forEach { w.text($0) }
            w.array(files.count)
            for f in files {
                w.array(3)
                w.text(f.path)
                w.uint(f.size)
                w.bool(f.dir)
            }
            if let seenServer { w.uint(UInt64(seenServer)) }
        case let .request(id, serial, item):
            w.array(3)
            w.uint(UInt64(id))
            w.uint(UInt64(serial))
            w.array(2)
            switch item {
            case let .mime(m):
                w.uint(0); w.array(1); w.text(m)
            case let .file(i):
                w.uint(1); w.array(1); w.uint(UInt64(i))
            }
        case let .data(id, offset, dataLen, done):
            w.array(4)
            w.uint(UInt64(id))
            w.uint(offset)
            w.uint(UInt64(dataLen))
            w.bool(done)
        case let .ack(id, received):
            w.array(2)
            w.uint(UInt64(id))
            w.uint(received)
        case let .abort(id):
            w.array(1)
            w.uint(UInt64(id))
        }
    }

    /// Decode the fields of a server clipboard message.
    static func decode(variant: UInt64, _ f: Fields) throws -> ClipboardWire {
        switch variant {
        case 5:
            let mimes = try f.array(1).compactMap { item -> String? in
                if case let .text(t) = item { return t }
                return nil
            }
            let files = try f.array(2).map { item -> ClipboardFile in
                guard case let .array(a) = item else { throw CBORError("clipboard file is not an array") }
                let ff = Fields(a)
                return ClipboardFile(path: try ff.text(0), size: try ff.uint(1), dir: try ff.bool(2))
            }
            var seen: UInt32?
            if let v = f.optional(3), case let .uint(n) = v { seen = UInt32(truncatingIfNeeded: n) }
            return .offer(serial: try f.u32(0), mimeTypes: mimes, files: files, seenServer: seen)
        case 6:
            guard case let .array(top) = try f.get(2), top.count == 2, case let .uint(kind) = top[0],
                  case let .array(fields) = top[1], let first = fields.first
            else { throw CBORError("bad clipboard item") }
            let item: ClipboardItem
            switch (kind, first) {
            case let (0, .text(m)): item = .mime(m)
            case let (1, .uint(i)) where i <= UInt64(UInt32.max): item = .file(UInt32(i))
            default: throw CBORError("bad clipboard item")
            }
            return .request(id: try f.u32(0), serial: try f.u32(1), item: item)
        case 7:
            return .data(id: try f.u32(0), offset: try f.uint(1), dataLen: try f.u32(2), done: try f.bool(3))
        case 10:
            return .ack(id: try f.u32(0), received: try f.uint(1))
        default:
            return .abort(id: try f.u32(0))
        }
    }
}
