@testable import GliffKit
import XCTest

final class GestureTests: XCTestCase {
    var commands: [String] = []
    lazy var g = GestureMapper { [unowned self] in self.commands.append($0) }

    func zooms() -> [String] {
        commands.compactMap { c in
            guard let r = c.range(of: "zoom_factor = ") else { return nil }
            return String(c[r.upperBound...].prefix(while: { $0 != " " }))
        }
    }

    func testPinchIsThrottledAndTheEndIsAlwaysSent() {
        // 20 steps of +5% within a tenth of a second.
        for i in 0..<20 { g.pinch(0.05, at: Double(i) * 0.005, ended: false) }
        g.pinch(0, at: 0.1, ended: true)
        XCTAssertEqual(g.zoom, pow(1.05, 20), accuracy: 0.001)
        XCTAssertEqual(zooms().first, "1.050")
        XCTAssertLessThanOrEqual(zooms().count, 5, "at most 30 updates a second")
        XCTAssertEqual(zooms().last, String(format: "%.3f", pow(1.05, 20)))
    }

    func testZoomIsClampedAndSnapsBackToOne() {
        g.pinch(50, at: 0, ended: true)
        XCTAssertEqual(g.zoom, 10)
        g.pinch(-0.9, at: 1, ended: false)
        g.pinch(-0.97, at: 2, ended: true)
        XCTAssertEqual(g.zoom, 1)
        XCTAssertEqual(zooms(), ["10.000", "1.000"])
        g.pinch(0.02, at: 3, ended: true)
        XCTAssertEqual(g.zoom, 1, "a tiny pinch ends at 1 and sends nothing new")
        XCTAssertEqual(zooms().count, 2)
    }

    func testDoubleTapTogglesAndResetUndoes() {
        g.toggleZoom(at: 0)
        g.toggleZoom(at: 1)
        g.toggleZoom(at: 2)
        XCTAssertEqual(zooms(), ["2.000", "1.000", "2.000"])
        g.resetZoom()
        g.resetZoom()
        XCTAssertEqual(zooms(), ["2.000", "1.000", "2.000", "1.000"])
    }

    func testSwipes() {
        g.swipe(deltaX: 1, deltaY: 0)
        g.swipe(deltaX: -1, deltaY: 0)
        g.swipe(deltaX: 0, deltaY: 1)
        XCTAssertEqual(commands.count, 2, "vertical swipes do nothing")
        XCTAssertTrue(commands[0].contains(#"workspace = "r+1""#))
        XCTAssertTrue(commands[1].contains(#"workspace = "r-1""#))
    }
}
