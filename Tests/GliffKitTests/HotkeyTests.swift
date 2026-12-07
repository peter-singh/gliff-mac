import XCTest
@testable import GliffKit

final class HotkeyTests: XCTestCase {
    let shift: UInt = 1 << 17, control: UInt = 1 << 18, option: UInt = 1 << 19, command: UInt = 1 << 20
    let capsLock: UInt = 1 << 16, function: UInt = 1 << 23

    func testFullScreenIsControlCommandF() {
        XCTAssertTrue(KeyMap.isFullScreenHotkey(keyCode: 0x03, modifierFlags: control | command))
        // Caps Lock and the Fn key do not change it.
        XCTAssertTrue(KeyMap.isFullScreenHotkey(keyCode: 0x03, modifierFlags: control | command | capsLock | function))
    }

    func testCommandQQuits() {
        XCTAssertTrue(KeyMap.isQuitHotkey(keyCode: 0x0C, modifierFlags: command))
        XCTAssertTrue(KeyMap.isQuitHotkey(keyCode: 0x0C, modifierFlags: command | capsLock))
        // Super+Shift+Q and friends are the remote's.
        XCTAssertFalse(KeyMap.isQuitHotkey(keyCode: 0x0C, modifierFlags: command | shift))
        XCTAssertFalse(KeyMap.isQuitHotkey(keyCode: 0x0C, modifierFlags: command | option))
        XCTAssertFalse(KeyMap.isQuitHotkey(keyCode: 0x0C, modifierFlags: command | control))
        XCTAssertFalse(KeyMap.isQuitHotkey(keyCode: 0x0C, modifierFlags: 0))
        XCTAssertFalse(KeyMap.isQuitHotkey(keyCode: 0x0D, modifierFlags: command))
    }

    func testOtherShortcutsGoToTheRemote() {
        XCTAssertFalse(KeyMap.isFullScreenHotkey(keyCode: 0x03, modifierFlags: command))
        XCTAssertFalse(KeyMap.isFullScreenHotkey(keyCode: 0x03, modifierFlags: control))
        XCTAssertFalse(KeyMap.isFullScreenHotkey(keyCode: 0x03, modifierFlags: control | command | shift))
        XCTAssertFalse(KeyMap.isFullScreenHotkey(keyCode: 0x03, modifierFlags: control | command | option))
        XCTAssertFalse(KeyMap.isFullScreenHotkey(keyCode: 0x02, modifierFlags: control | command))
    }
}
