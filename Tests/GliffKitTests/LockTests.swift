@testable import GliffKit
import XCTest

final class LockTests: XCTestCase {
    func testPrivateScreensAlwaysLock() {
        var s = ConnectionSettings()
        XCTAssertFalse(s.locksRemoteWhenDone, "mirroring leaves the remote as it was by default")
        s.lockOnDisconnect = true
        XCTAssertTrue(s.locksRemoteWhenDone)
        s.lockOnDisconnect = false
        s.privateScreen = true
        XCTAssertTrue(s.locksRemoteWhenDone)
    }

    func testTheChoiceIsSavedAndOverridable() {
        let suite = "gliff-mac-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var s = ConnectionSettings()
        s.host = "box"
        s.lockOnDisconnect = true
        s.save(to: defaults)
        XCTAssertEqual(ConnectionSettings.load(from: defaults), s)

        var o = SettingsOverrides()
        o.lockOnDisconnect = true
        XCTAssertTrue(o.applied(to: ConnectionSettings()).lockOnDisconnect)
    }

    func testNoAfterCommandByDefault() {
        var o = SessionOptions(host: "box")
        o.serverArgs = ["--headless"]
        XCTAssertEqual(Array(o.sshArguments.suffix(5)), ["--", "box", "gliff-server", "--stdio", "--headless"])
    }

    /// ssh joins the remote words with spaces and hands them to the login
    /// shell: do the same with sh, with `printf` standing in for the server.
    func testTheAfterCommandRunsOnceTheServerExitsAndPrintsNothing() throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("gliff-lock-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: marker) }
        var o = SessionOptions(host: "box")
        o.serverBin = "printf"
        o.serverArgs = ["server-output"]
        o.afterServer = "echo noise; echo noise >&2; touch \(marker.path) && false || echo fallback"
        let words = o.sshArguments
        let remote = words[(words.firstIndex(of: "box")! + 1)...].joined(separator: " ")

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        // printf prints "%s" literally without a format argument: give it one.
        p.arguments = ["-c", remote.replacingOccurrences(of: "printf --stdio", with: "printf %s")]
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), "server-output")
        XCTAssertEqual(err.fileHandleForReading.readDataToEndOfFile().count, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path), "the after command ran")
    }

    func testTheLockCommandFallsBackToLogind() {
        XCTAssertTrue(Hyprland.lockScreen.hasPrefix("systemd-run --user"))
        XCTAssertTrue(Hyprland.lockScreen.hasSuffix("|| loginctl lock-session"))
    }
}
