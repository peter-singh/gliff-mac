@testable import GliffKit
import XCTest

final class SettingsTests: XCTestCase {
    var defaults: UserDefaults!
    let suite = "gliff-mac-tests-\(UUID().uuidString)"

    override func setUp() { defaults = UserDefaults(suiteName: suite) }
    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    func testRoundTripsThroughPreferences() {
        var s = ConnectionSettings()
        s.host = "me@box"
        s.privateScreen = true
        s.output = "DP-1"
        s.lowBandwidth = true
        s.keyboard = .layout("de:nodeadkeys")
        s.sendSystemShortcuts = true
        s.save(to: defaults)
        XCTAssertEqual(ConnectionSettings.load(from: defaults), s)

        s.keyboard = .us
        s.output = nil
        s.save(to: defaults)
        XCTAssertEqual(ConnectionSettings.load(from: defaults), s)
    }

    func testSystemShortcutsDoNotReconnect() {
        var old = ConnectionSettings()
        old.host = "box"
        var new = old
        new.sendSystemShortcuts = true
        XCTAssertFalse(new.needsReconnect(from: old))
        new.lockOnDisconnect = true
        XCTAssertTrue(new.needsReconnect(from: old))

        var o = SettingsOverrides()
        o.sendSystemShortcuts = true
        XCTAssertTrue(o.applied(to: old).sendSystemShortcuts)
    }

    func testEmptyPreferencesAndTheOldHostKey() {
        XCTAssertEqual(ConnectionSettings.load(from: defaults), ConnectionSettings())
        defaults.set("old-host", forKey: "lastHost")
        XCTAssertEqual(ConnectionSettings.load(from: defaults).host, "old-host")
    }

    func testServerArgs() {
        var s = ConnectionSettings()
        XCTAssertEqual(s.serverArgs, [])
        s.output = "HDMI-A-1"
        s.lowBandwidth = true
        XCTAssertEqual(s.serverArgs, ["--output", "HDMI-A-1", "--low-bandwidth"])
        s.privateScreen = true
        XCTAssertEqual(s.serverArgs, ["--headless", "--low-bandwidth"], "a private screen mirrors nothing")
    }

    func testCommandLineOverridesWin() {
        var saved = ConnectionSettings()
        saved.host = "saved"
        saved.privateScreen = true
        saved.keyboard = .us
        var o = SettingsOverrides()
        XCTAssertEqual(o.applied(to: saved), saved)
        o.host = "cli"
        o.output = "DP-2"
        o.lowBandwidth = true
        let s = o.applied(to: saved)
        XCTAssertEqual(s.host, "cli")
        XCTAssertEqual(s.output, "DP-2")
        XCTAssertFalse(s.privateScreen, "--output means mirroring")
        XCTAssertTrue(s.lowBandwidth)
        XCTAssertEqual(s.keyboard, .us)
    }

    func testKeyboardLayouts() {
        XCTAssertEqual(ConnectionSettings.Keyboard.layout("gb").xkb?.layout, "gb")
        XCTAssertNil(ConnectionSettings.Keyboard.layout("gb").xkb?.variant)
        XCTAssertEqual(ConnectionSettings.Keyboard.layout("de:nodeadkeys").xkb?.variant, "nodeadkeys")
        XCTAssertNil(ConnectionSettings.Keyboard.layout("").xkb)
        XCTAssertNil(ConnectionSettings.Keyboard.matchMac.xkb)
    }

    func testHostValidation() {
        XCTAssertTrue(ConnectionSettings.isValidHost("omarchy"))
        XCTAssertTrue(ConnectionSettings.isValidHost("me@10.0.0.2"))
        XCTAssertFalse(ConnectionSettings.isValidHost(""))
        XCTAssertFalse(ConnectionSettings.isValidHost("-oProxyCommand=x"))
        XCTAssertFalse(ConnectionSettings.isValidHost("a b"))
    }
}
