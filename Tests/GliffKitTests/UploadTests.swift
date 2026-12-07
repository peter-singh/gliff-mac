@testable import GliffKit
import XCTest

final class UploadTests: XCTestCase {
    func testUniqueNames() {
        XCTAssertEqual(Upload.uniqueName(for: "a.txt", taken: []), "a.txt")
        XCTAssertEqual(Upload.uniqueName(for: "a.txt", taken: ["a.txt"]), "a (2).txt")
        XCTAssertEqual(Upload.uniqueName(for: "a.txt", taken: ["a.txt", "a (2).txt"]), "a (3).txt")
        XCTAssertEqual(Upload.uniqueName(for: "photos", taken: ["photos"]), "photos (2)")
        XCTAssertEqual(Upload.uniqueName(for: "a.tar.gz", taken: ["a.tar.gz"]), "a.tar (2).gz")
        XCTAssertEqual(Upload.uniqueName(for: ".bashrc", taken: [".bashrc"]), ".bashrc (2)")
    }

    func testPlanAvoidsCollisionsWithinTheBatch() {
        XCTAssertEqual(Upload.plan(["a.txt", "a.txt", "b"], taken: ["a.txt"]), ["a (2).txt", "a (3).txt", "b"])
    }

    func testParseNames() {
        XCTAssertEqual(Upload.parseNames("a\0b c\0it's\0"), ["a", "b c", "it's"])
        XCTAssertEqual(Upload.parseNames(""), [])
    }
}
