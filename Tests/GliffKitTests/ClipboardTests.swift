@testable import GliffKit
import XCTest

/// Records what the engine sends.
final class Wire {
    var sent: [(ClientMsg, [UInt8])] = []
    lazy var engine = ClipboardEngine { [unowned self] msg, payload in self.sent.append((msg, payload)) }

    var clipboard: [ClipboardWire] {
        sent.compactMap { if case let .clipboard(c) = $0.0 { return c } else { return nil } }
    }

    func take() -> [ClipboardWire] {
        defer { sent.removeAll() }
        return clipboard
    }
}

final class ClipboardWireTests: XCTestCase {
    /// gliff-proto's `an_offer_from_an_older_client_has_seen_nothing`:
    /// `[8, [7, ["x"], []]]`, an offer without its trailing seen_server.
    func testOfferWithoutSeenServerMatchesGliff() {
        let msg = ClientMsg.clipboard(.offer(serial: 7, mimeTypes: ["x"], files: [], seenServer: nil))
        XCTAssertEqual(hex(msg.encode()), "8208830781617880")
    }

    func testClientClipboardEncodings() {
        XCTAssertEqual(hex(ClientMsg.clipboard(.offer(serial: 1, mimeTypes: [], files: [], seenServer: 3)).encode()),
                       "82088401808003")
        // Request id 2, serial 1, item Mime("a"): [9, [2, 1, [0, ["a"]]]].
        XCTAssertEqual(hex(ClientMsg.clipboard(.request(id: 2, serial: 1, item: .mime("a"))).encode()),
                       "8209830201820081" + "6161")
        XCTAssertEqual(hex(ClientMsg.clipboard(.data(id: 2, offset: 0, dataLen: 3, done: true)).encode()), "820a84020003f5")
        XCTAssertEqual(hex(ClientMsg.clipboard(.ack(id: 2, received: 3)).encode()), "820d820203")
        XCTAssertEqual(hex(ClientMsg.clipboard(.abort(id: 2)).encode()), "820e8102")
    }

    func testServerClipboardDecodes() throws {
        // Server numbering: Offer 5, Request 6, Data 7, Ack 10, Abort 11.
        var w = CBORWriter()
        w.array(2); w.uint(5); w.array(3)
        w.uint(4); w.array(1); w.text("image/png"); w.array(1)
        w.array(3); w.text("a/b.txt"); w.uint(3); w.bool(false)
        XCTAssertEqual(try ServerMsg.decode(w.bytes), .clipboard(.offer(
            serial: 4, mimeTypes: ["image/png"], files: [ClipboardFile(path: "a/b.txt", size: 3, dir: false)], seenServer: nil)))
        XCTAssertEqual(try ServerMsg.decode(unhex("8206830201820081" + "6161")), .clipboard(.request(id: 2, serial: 1, item: .mime("a"))))
        XCTAssertEqual(try ServerMsg.decode(unhex("8206830201820181" + "05")), .clipboard(.request(id: 2, serial: 1, item: .file(5))))
        XCTAssertEqual(try ServerMsg.decode(unhex("820784020003f5")), .clipboard(.data(id: 2, offset: 0, dataLen: 3, done: true)))
        XCTAssertEqual(try ServerMsg.decode(unhex("820a820203")), .clipboard(.ack(id: 2, received: 3)))
        XCTAssertEqual(try ServerMsg.decode(unhex("820b8102")), .clipboard(.abort(id: 2)))
    }
}

final class ClipboardEngineTests: XCTestCase {
    func testOfferListsTextFlavoursAndPNG() {
        let w = Wire()
        w.engine.offerLocal(text: "hi", png: [1, 2])
        guard case let .offer(serial, mimes, files, seen)? = w.take().first else { return XCTFail() }
        XCTAssertEqual(serial, 1)
        XCTAssertEqual(mimes, ClipboardEngine.textMimes + ["image/png"])
        XCTAssertEqual(files, [])
        XCTAssertEqual(seen, 0)
    }

    /// gliff's flow control: at most four chunks unacknowledged, data
    /// chunks of 256 KiB, then an empty chunk marked done.
    func testServesInWindowedChunks() {
        let w = Wire()
        let text = String(repeating: "x", count: 3 * ClipboardEngine.chunk + 17)
        w.engine.offerLocal(text: text, png: nil)
        _ = w.take()
        w.engine.handle(.request(id: 8, serial: 1, item: .mime("UTF8_STRING")), payload: [])
        var sent = w.sent
        XCTAssertEqual(sent.count, 4, "four chunks fill the window")
        XCTAssertEqual(sent.map { $0.1.count }, [ClipboardEngine.chunk, ClipboardEngine.chunk, ClipboardEngine.chunk, 17])
        XCTAssertEqual(w.take().last, .data(id: 8, offset: UInt64(3 * ClipboardEngine.chunk), dataLen: 17, done: false))

        // Nothing more until an ack frees the window.
        w.engine.handle(.ack(id: 8, received: UInt64(ClipboardEngine.chunk)), payload: [])
        sent = w.sent
        XCTAssertEqual(w.take(), [.data(id: 8, offset: UInt64(text.utf8.count), dataLen: 0, done: true)])
        XCTAssertEqual(sent.first?.1, [])

        // The transfer is over: further acks send nothing.
        w.engine.handle(.ack(id: 8, received: UInt64(text.utf8.count)), payload: [])
        XCTAssertEqual(w.take(), [])
    }

    func testStaleOrUnknownRequestsAreRefused() {
        let w = Wire()
        w.engine.offerLocal(text: "a", png: nil)
        w.engine.offerLocal(text: "b", png: nil)
        _ = w.take()
        w.engine.handle(.request(id: 2, serial: 1, item: .mime(ClipboardEngine.textMime)), payload: []) // stale
        w.engine.handle(.request(id: 4, serial: 2, item: .mime("image/png")), payload: []) // not offered
        w.engine.handle(.request(id: 6, serial: 2, item: .file(0)), payload: []) // no files
        w.engine.handle(.request(id: 7, serial: 2, item: .mime("TEXT")), payload: []) // client parity
        XCTAssertEqual(w.take(), [.abort(id: 2), .abort(id: 4), .abort(id: 6), .abort(id: 7)])
        w.engine.handle(.request(id: 4, serial: 2, item: .mime("TEXT")), payload: [])
        XCTAssertEqual(w.take(), [.data(id: 4, offset: 0, dataLen: 1, done: false), .data(id: 4, offset: 1, dataLen: 0, done: true)])
    }

    func testFetchAssemblesChunksAndAcks() {
        let w = Wire()
        var offered: [String]?
        w.engine.onRemoteOffer = { offered = $0 }
        w.engine.handle(.offer(serial: 5, mimeTypes: ["text/plain", "image/png"], files: [], seenServer: nil), payload: [])
        XCTAssertEqual(offered, ["text/plain", "image/png"])

        var got: [UInt8]?
        w.engine.fetch(mime: "text/plain") { got = $0 }
        XCTAssertEqual(w.take(), [.request(id: 1, serial: 5, item: .mime("text/plain"))])
        w.engine.handle(.data(id: 1, offset: 0, dataLen: 3, done: false), payload: Array("abc".utf8))
        w.engine.handle(.data(id: 1, offset: 3, dataLen: 2, done: false), payload: Array("de".utf8))
        XCTAssertNil(got)
        w.engine.handle(.data(id: 1, offset: 5, dataLen: 0, done: true), payload: [])
        XCTAssertEqual(got, Array("abcde".utf8))
        XCTAssertEqual(w.take(), [.ack(id: 1, received: 3), .ack(id: 1, received: 5), .ack(id: 1, received: 5)])

        // Our next offer tells the server which of its offers we saw.
        w.engine.offerLocal(text: "x", png: nil)
        guard case let .offer(_, _, _, seen)? = w.take().first else { return XCTFail() }
        XCTAssertEqual(seen, 5)
    }

    func testBadChunksAbortTheFetch() {
        let w = Wire()
        w.engine.handle(.offer(serial: 1, mimeTypes: ["text/plain"], files: [], seenServer: nil), payload: [])
        var result: [UInt8]? = [0]
        w.engine.fetch(mime: "text/plain") { result = $0 }
        _ = w.take()
        w.engine.handle(.data(id: 1, offset: 4, dataLen: 1, done: false), payload: [1]) // wrong offset
        XCTAssertNil(result)
        XCTAssertEqual(w.take(), [.abort(id: 1)])
    }

    func testServerAbortAndCloseFailWaitingPastes() {
        let w = Wire()
        w.engine.handle(.offer(serial: 1, mimeTypes: ["text/plain"], files: [], seenServer: nil), payload: [])
        var first: [UInt8]? = [0], second: [UInt8]? = [0]
        w.engine.fetch(mime: "text/plain") { first = $0 }
        w.engine.fetch(mime: "text/plain") { second = $0 }
        XCTAssertEqual(w.take(), [.request(id: 1, serial: 1, item: .mime("text/plain")),
                                  .request(id: 3, serial: 1, item: .mime("text/plain"))], "client request ids are odd")
        w.engine.handle(.abort(id: 1), payload: [])
        XCTAssertNil(first)
        XCTAssertNotNil(second)
        w.engine.close()
        XCTAssertNil(second)
        // With no remote offer left, a fetch fails at once.
        var third: [UInt8]? = [0]
        w.engine.fetch(mime: "text/plain") { third = $0 }
        XCTAssertNil(third)
    }

    func testFilesOnlyOfferIsNotPasteable() {
        let w = Wire()
        var called = false
        w.engine.onRemoteOffer = { _ in called = true }
        w.engine.handle(.offer(serial: 1, mimeTypes: [], files: [ClipboardFile(path: "a", size: 1, dir: false)], seenServer: nil), payload: [])
        XCTAssertFalse(called)
    }
}

final class SessionRuleTests: XCTestCase {
    func testReconnectRules() {
        XCTAssertTrue(shouldReconnect(after: TransportError.closed))
        XCTAssertTrue(shouldReconnect(after: SessionError.server(code: errorSetup, message: "")))
        XCTAssertTrue(shouldReconnect(after: SessionError.unexpected("x")))
        XCTAssertFalse(shouldReconnect(after: nil))
        XCTAssertFalse(shouldReconnect(after: SessionError.server(code: errorEndedByHost, message: "")))
        XCTAssertFalse(shouldReconnect(after: SessionError.server(code: 1, message: "")))
        XCTAssertFalse(shouldReconnect(after: SessionError.protocolMismatch(2)))
    }

    func testReleaseHotkeyIsShiftEscapeAlone() {
        let shift: UInt = 1 << 17, command: UInt = 1 << 20
        XCTAssertTrue(KeyMap.isReleaseHotkey(keyCode: 0x35, modifierFlags: shift))
        XCTAssertFalse(KeyMap.isReleaseHotkey(keyCode: 0x35, modifierFlags: 0))
        XCTAssertFalse(KeyMap.isReleaseHotkey(keyCode: 0x35, modifierFlags: shift | command))
        XCTAssertFalse(KeyMap.isReleaseHotkey(keyCode: 0x00, modifierFlags: shift))
    }

    func testLocksMessageMatchesGliff() {
        XCTAssertEqual(hex(ClientMsg.locks(caps: false, num: true).encode()), "821182f4f5")
    }
}
