@testable import GliffKit
import XCTest

func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

func unhex(_ s: String) -> [UInt8] {
    var out: [UInt8] = []
    var i = s.startIndex
    while i < s.endIndex {
        let j = s.index(i, offsetBy: 2)
        out.append(UInt8(s[i..<j], radix: 16)!)
        i = j
    }
    return out
}

/// Byte vectors from gliff-proto's `encodings_are_stable` and
/// gliff-transport's `frame_layout_is_stable` tests (gliff 0.4.3).
final class ProtocolTests: XCTestCase {
    func testClientEncodingsMatchGliff() {
        let cases: [(ClientMsg, String)] = [
            (.hello(version: 1, keymap: "k", caps: ClientCaps(codecs: [.h264], maxWidth: 3840, maxHeight: 2160,
                                                              chroma: [.dual420, .single420], features: ["f"])),
             "82008301616b858101190f00190870820102816166"),
            (.key(keycode: 30, pressed: true), "820282181ef5"),
            (.pointerMotion(x: 12.5, y: 7.25), "820382fb4029000000000000fb401d000000000000"),
            (.frameAck(frameId: 42, decodedAtMs: 1000), "820682182a1903e8"),
            (.requestKeyframe, "820780"),
        ]
        for (msg, want) in cases {
            XCTAssertEqual(hex(msg.encode()), want, "\(msg)")
        }
    }

    func testFrameLayoutMatchesGliff() {
        let frame = Framing.encode(body: ClientMsg.key(keycode: 30, pressed: true).encode(), payloads: [Array("ab".utf8)])
        XCTAssertEqual(hex(frame), "0600000002000000820282181ef56162")
    }

    func testServerVectorsDecode() throws {
        XCTAssertEqual(try ServerMsg.decode(unhex("8200840182f5616f8184616f1907801904381903e880")),
                       .helloAck(version: 1, headless: true, output: "o",
                                 outputs: [OutputInfo(name: "o", width: 1920, height: 1080, scaleMilli: 1000)], features: []))

        guard case let .streamConfig(c) = try ServerMsg.decode(unhex("82018b0101001907801904381903e840f6190780190438183c")) else {
            return XCTFail("not a StreamConfig")
        }
        XCTAssertEqual(c.codec, .h264)
        XCTAssertEqual(c.chroma, .dual420)
        XCTAssertEqual(c.pipeline, "gpu")
        XCTAssertEqual(c.width, 1920)
        XCTAssertEqual(c.height, 1080)
        XCTAssertEqual(c.scaleMilli, 1000)
        XCTAssertEqual(c.extradata, [])
        XCTAssertNil(c.auxExtradata)
        XCTAssertEqual(c.viewWidth, 1920)
        XCTAssertEqual(c.viewHeight, 1080)
        XCTAssertEqual(c.fpsCap, 60)

        XCTAssertEqual(try ServerMsg.decode(unhex("8202860102f5818400000a0a18641832")),
                       .videoFrame(frameId: 1, ptsUs: 2, keyframe: true, dataLen: 100, auxLen: 50))
        XCTAssertEqual(try ServerMsg.decode(unhex("82098301616d01")), .error(code: 1, message: "m", version: 1))
        XCTAssertEqual(try ServerMsg.decode(unhex("820983190101616d01")), .error(code: 257, message: "m", version: 1))
    }

    /// A newer server's StreamConfig: an unknown pipeline and an extra field.
    func testStreamConfigFromNewerServer() throws {
        var w = CBORWriter()
        w.array(2); w.uint(1); w.array(12)
        w.uint(1); w.uint(1); w.uint(9) // codec, chroma, unknown pipeline
        w.uint(1920); w.uint(1080); w.uint(1000)
        w.byteString([]); w.null()
        w.uint(1920); w.uint(1080); w.uint(60)
        w.bool(true) // field 11, unknown here
        guard case let .streamConfig(c) = try ServerMsg.decode(w.bytes) else { return XCTFail() }
        XCTAssertNil(c.pipeline)
        XCTAssertEqual(c.fpsCap, 60)
    }

    func testUnknownServerMessageIsOther() throws {
        var w = CBORWriter()
        w.array(2); w.uint(99); w.array(1); w.uint(5)
        XCTAssertEqual(try ServerMsg.decode(w.bytes), .other(variant: 99))
        // A clipboard offer from a server that sends no seen_server.
        XCTAssertEqual(try ServerMsg.decode(unhex("8205830781617880")),
                       .clipboard(.offer(serial: 7, mimeTypes: ["x"], files: [], seenServer: nil)))
    }

    func testOtherClientMessages() {
        XCTAssertEqual(hex(ClientMsg.pong(t: 7).encode()), "82108107")
        XCTAssertEqual(hex(ClientMsg.bye.encode()), "820c80")
        // Resize carries an f32 scale.
        XCTAssertEqual(hex(ClientMsg.resize(width: 1280, height: 800, scale: 2).encode()), "8201831905001903 20fa40000000".replacingOccurrences(of: " ", with: ""))
        // A null discrete in the middle of PointerAxis, negative when present.
        XCTAssertEqual(hex(ClientMsg.pointerAxis(axis: .vertical, value: 0, discrete: nil, stop: true).encode()),
                       "82058400fb0000000000000000f6f5")
        XCTAssertEqual(hex(ClientMsg.pointerAxis(axis: .horizontal, value: -15, discrete: -1, stop: false).encode()),
                       "82058401fbc02e00000000000020f4")
        XCTAssertEqual(hex(ClientMsg.pointerButton(button: 0x110, pressed: true).encode()), "820482190110f5")
    }

    func testFramesReadAcrossPartialReads() throws {
        var stream: [UInt8] = []
        stream += Framing.encode(body: [0x82, 0x0c, 0x80], payloads: [[1, 2, 3], [4]])
        stream += Framing.encode(body: [0x82, 0x07, 0x80])
        let reader = FrameReader(source: BufferSource(stream, chunk: 1))
        let first = try reader.next()
        XCTAssertEqual(first.body, [0x82, 0x0c, 0x80])
        XCTAssertEqual(first.payload, [1, 2, 3, 4])
        let second = try reader.next()
        XCTAssertEqual(second.body, [0x82, 0x07, 0x80])
        XCTAssertEqual(second.payload, [])
        XCTAssertThrowsError(try reader.next()) { XCTAssertEqual($0 as? TransportError, .closed) }
    }

    func testOversizedHeadersAreRefused() {
        var header: [UInt8] = []
        Framing.appendLE(&header, 6)
        Framing.appendLE(&header, UInt32(Framing.maxFramePayload + 1))
        XCTAssertThrowsError(try FrameReader(source: BufferSource(header)).next()) {
            XCTAssertEqual($0 as? TransportError, .payloadTooLarge(UInt32(Framing.maxFramePayload + 1)))
        }
        header = []
        Framing.appendLE(&header, UInt32(Framing.maxBody + 1))
        Framing.appendLE(&header, 0)
        XCTAssertThrowsError(try FrameReader(source: BufferSource(header)).next()) {
            XCTAssertEqual($0 as? TransportError, .bodyTooLarge(UInt32(Framing.maxBody + 1)))
        }
    }

    func testCBORDecodesIndefiniteAndOddItems() throws {
        XCTAssertEqual(try CBORDecoder.decode([0x9f, 0x01, 0x09, 0xff]), .array([.uint(1), .uint(9)]))
        XCTAssertEqual(try CBORDecoder.decode([0x5f, 0x41, 0x61, 0x41, 0x62, 0xff]), .bytes([0x61, 0x62]))
        XCTAssertEqual(try CBORDecoder.decode([0xa1, 0x01, 0x02]), .map([CBORPair(key: .uint(1), value: .uint(2))]))
        XCTAssertEqual(try CBORDecoder.decode([0xf9, 0x3c, 0x00]), .float(1.0))
        XCTAssertEqual(try CBORDecoder.decode([0x38, 0x63]), .nint(99)) // -100
        XCTAssertThrowsError(try CBORDecoder.decode([0x9b, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff]))
        XCTAssertThrowsError(try CBORDecoder.decode([0x82, 0x01]))
        XCTAssertThrowsError(try CBORDecoder.decode(Array(repeating: 0x81, count: 100) + [0x01]))
    }

    func testNegativeIntsRoundTrip() throws {
        for v: Int64 in [-1, -24, -25, -256, -257, -70000, 0, 23, 24, 70000] {
            var w = CBORWriter()
            w.int(v)
            let decoded = try CBORDecoder.decode(w.bytes)
            switch decoded {
            case let .uint(u): XCTAssertEqual(Int64(u), v)
            case let .nint(n): XCTAssertEqual(-1 - Int64(n), v)
            default: XCTFail("\(decoded)")
            }
        }
    }
}

final class AnnexBTests: XCTestCase {
    /// The vector from gliff-va's annexb.rs tests.
    func testSplitsAtStartCodes() {
        let stream: [UInt8] = [0, 0, 0, 1, 0x67, 1, 2, 0, 0, 1, 0x68, 3, 0, 0, 0, 1, 0x65, 9, 9]
        let units = AnnexB.nalUnits(stream).map(Array.init)
        XCTAssertEqual(units, [[0x67, 1, 2], [0x68, 3], [0x65, 9, 9]])
    }

    func testDropsTrailingZerosAndEmptyUnits() {
        let stream: [UInt8] = [0, 0, 1, 0x41, 5, 0, 0, 0, 0, 0, 1, 0, 0, 1, 0x41, 6]
        XCTAssertEqual(AnnexB.nalUnits(stream).map(Array.init), [[0x41, 5], [0x41, 6]])
    }
}

final class KeyMapTests: XCTestCase {
    func testLettersAndModifiers() {
        XCTAssertEqual(KeyMap.evdev(0x00, iso: false), 30) // A
        XCTAssertEqual(KeyMap.evdev(0x24, iso: false), 28) // Return
        XCTAssertEqual(KeyMap.evdev(0x37, iso: false), 125) // Command -> Super
        XCTAssertEqual(KeyMap.evdev(0x3A, iso: false), 56) // Option -> Alt
        XCTAssertEqual(KeyMap.evdev(0x7E, iso: false), 103) // Up
    }

    func testISOKeysSwap() {
        XCTAssertEqual(KeyMap.evdev(0x32, iso: false), 41)
        XCTAssertEqual(KeyMap.evdev(0x0A, iso: true), 41) // left of 1 -> grave
        XCTAssertEqual(KeyMap.evdev(0x32, iso: true), 86) // beside left Shift -> 102nd key
    }

    func testEveryCodeIsDistinct() {
        let codes = Array(KeyMap.table.values)
        XCTAssertEqual(Set(codes).count, codes.count)
    }

    func testLayouts() {
        XCTAssertEqual(KeyMap.xkbLayout(forInputSource: "com.apple.keylayout.British")?.layout, "gb")
        XCTAssertEqual(KeyMap.xkbLayout(forInputSource: "com.apple.keylayout.ABC")?.layout, "us")
        XCTAssertNil(KeyMap.xkbLayout(forInputSource: "com.apple.keylayout.Klingon"))
    }
}

/// gliff's `remote_cursor` rules (crates/gliff/src/main.rs).
final class CursorTests: XCTestCase {
    func image(_ w: Int, _ h: Int, hot: (Int, Int) = (0, 0), _ fill: (Int) -> [UInt8]) -> CursorImage {
        CursorImage(width: w, height: h, hotX: hot.0, hotY: hot.1, bgra: (0..<w * h).flatMap(fill))
    }

    func testVisibleShapeIsUsed() {
        XCTAssertTrue(image(2, 2) { $0 == 0 ? [0, 0, 0, 255] : [0, 0, 0, 0] }.isUsable)
    }

    func testTransparentOrFlatImagesAreNotCursors() {
        XCTAssertFalse(image(2, 2) { _ in [0, 0, 0, 0] }.isUsable)
        XCTAssertFalse(image(2, 2) { _ in [9, 9, 9, 255] }.isUsable)
    }

    func testHotspotMustBeInside() {
        for hot in [(2, 0), (0, 2), (-1, 0), (0, -1)] {
            XCTAssertFalse(image(2, 2, hot: hot) { $0 == 0 ? [0, 0, 0, 255] : [0, 0, 0, 0] }.isUsable, "\(hot)")
        }
    }
}
