@testable import GliffKit
import XCTest

final class StatsMeterTests: XCTestCase {
    func stats(frames: Int, bytes: Int, decode: Double, rtt: Double? = nil, keyframes: Int = 1, errors: Int = 0) -> SessionStats {
        var s = SessionStats()
        s.frames = frames
        s.bytes = bytes
        s.decodeSeconds = decode
        s.rttMs = rtt
        s.keyframes = keyframes
        s.decodeErrors = errors
        return s
    }

    func testRatesOverTheInterval() throws {
        var m = StatsMeter()
        XCTAssertNil(m.update(stats(frames: 10, bytes: 1_000_000, decode: 0.03), at: 100))
        let r = try XCTUnwrap(m.update(stats(frames: 70, bytes: 2_000_000, decode: 0.21, rtt: 12.4), at: 102))
        XCTAssertEqual(r.fps, 30, accuracy: 0.001)
        XCTAssertEqual(r.megabitsPerSecond, 4, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(r.decodeMs), 3, accuracy: 0.001)
        XCTAssertEqual(r.lines, ["30 fps · 4.0 Mbit/s · ping 12 ms", "decode 3.0 ms · keyframes 1 · errors 0"])
    }

    func testIdleStreamHasNoDecodeTime() throws {
        var m = StatsMeter()
        _ = m.update(stats(frames: 5, bytes: 100, decode: 0.01), at: 1)
        let r = try XCTUnwrap(m.update(stats(frames: 5, bytes: 100, decode: 0.01), at: 2))
        XCTAssertEqual(r.fps, 0)
        XCTAssertNil(r.decodeMs)
        XCTAssertEqual(r.lines, ["0 fps · 0.0 Mbit/s", "keyframes 1 · errors 0"])
    }

    func testANewSessionStartsOver() {
        var m = StatsMeter()
        _ = m.update(stats(frames: 500, bytes: 9_000_000, decode: 1), at: 1)
        XCTAssertNil(m.update(stats(frames: 3, bytes: 1000, decode: 0.01), at: 2), "counters went back: a reconnect")
        XCTAssertNotNil(m.update(stats(frames: 33, bytes: 2000, decode: 0.1), at: 3))
    }
}
