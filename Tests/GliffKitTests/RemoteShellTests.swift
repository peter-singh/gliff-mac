@testable import GliffKit
import XCTest

final class RemoteShellTests: XCTestCase {
    func testShellQuote() {
        XCTAssertEqual(shellQuote("plain"), "'plain'")
        XCTAssertEqual(shellQuote("it's $HOME `x` \"y\""), #"'it'\''s $HOME `x` "y"'"#)
        XCTAssertEqual(shellQuote(""), "''")
    }

    /// Run the quoted words through a real shell: each must come back whole.
    func testShellQuoteSurvivesSh() throws {
        let words = ["a b", "it's", "$(touch /nonexistent)", "*", "-n", "new\nline", "ünï ✓"]
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "printf '%s\\0' " + words.map(shellQuote).joined(separator: " ")]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let got = data.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        XCTAssertEqual(got, words)
    }

    func testHyprlandCommands() {
        XCTAssertTrue(Hyprland.wakeScreens.contains(#"hl.dsp.dpms({ action = "on" })"#))
        XCTAssertTrue(Hyprland.switchWorkspace(by: 1).contains(#"workspace = "r+1""#))
        XCTAssertTrue(Hyprland.switchWorkspace(by: -1).contains(#"workspace = "r-1""#))
        XCTAssertTrue(Hyprland.setZoom(2).contains("zoom_factor = 2.000"))
        XCTAssertTrue(Hyprland.setZoom(0.2).contains("zoom_factor = 1.000"), "zoom is clamped")
        XCTAssertTrue(Hyprland.setZoom(50).contains("zoom_factor = 10.000"), "zoom is clamped")
    }
}
