@testable import GliffKit
import XCTest

final class WindowFitTests: XCTestCase {
    let room = CGSize(width: 1512, height: 920)

    func testInitialSizeIsOneToOneWhenItFits() {
        XCTAssertEqual(WindowFit.initialContentSize(stream: CGSize(width: 1920, height: 1080), backingScale: 2, room: room),
                       CGSize(width: 960, height: 540))
    }

    func testInitialSizeShrinksToFit() {
        let s = WindowFit.initialContentSize(stream: CGSize(width: 3840, height: 2160), backingScale: 1, room: room)
        XCTAssertLessThanOrEqual(s.width, room.width * 0.95)
        XCTAssertLessThanOrEqual(s.height, room.height * 0.95)
        XCTAssertEqual(s.width / s.height, 16.0 / 9.0, accuracy: 0.01)
    }

    func testRestoredSizeIsKeptWhenTheShapeMatches() {
        XCTAssertEqual(WindowFit.restoredContentSize(saved: CGSize(width: 1200, height: 675), stream: CGSize(width: 1920, height: 1080), room: room),
                       CGSize(width: 1200, height: 675))
    }

    func testRestoredSizeFollowsANewShape() {
        // The remote went from 16:9 to 16:10: keep the width.
        XCTAssertEqual(WindowFit.restoredContentSize(saved: CGSize(width: 1200, height: 675), stream: CGSize(width: 1920, height: 1200), room: room),
                       CGSize(width: 1200, height: 750))
        // Too tall for the screen then: keep the height instead.
        XCTAssertEqual(WindowFit.restoredContentSize(saved: CGSize(width: 1500, height: 900), stream: CGSize(width: 1080, height: 1920), room: room),
                       CGSize(width: 506, height: 900))
    }
}
