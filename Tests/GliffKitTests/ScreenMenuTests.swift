@testable import GliffKit
import XCTest

final class ScreenMenuTests: XCTestCase {
    // As omarchy answered, plus another session's private screen and a
    // disabled output.
    let json = """
    [{"name":"DP-3","description":"LG Electronics LG Ultra HD 0x00027043","width":3840,"height":2160,"scale":3,"focused":false,"disabled":false},
     {"name":"VNC-1","description":"","width":1920,"height":1080,"scale":1,"focused":true,"disabled":false},
     {"name":"gliff-35908","description":"","width":1920,"height":1080,"scale":2,"focused":false,"disabled":false},
     {"name":"HDMI-A-1","description":"Dell 1234","width":1920,"height":1080,"scale":1,"focused":false,"disabled":true}]
    """

    func testParsesHyprlandsList() throws {
        let screens = try XCTUnwrap(RemoteScreens.parse(json))
        XCTAssertEqual(screens.map(\.name), ["DP-3", "VNC-1"], "private screens and disabled outputs are left out")
        XCTAssertEqual(screens[0].title, "DP-3 · LG Electronics LG Ultra HD · 3840×2160")
        XCTAssertEqual(screens[1].title, "VNC-1 · 1920×1080")
        XCTAssertNil(RemoteScreens.parse("not json"))
    }

    func testModelDropsOnlyASerialNumber() {
        XCTAssertEqual(RemoteScreen(name: "a", description: "Dell U2720Q 0x1A2B", width: 1, height: 1).model, "Dell U2720Q")
        XCTAssertEqual(RemoteScreen(name: "a", description: "Dell U2720Q", width: 1, height: 1).model, "Dell U2720Q")
        XCTAssertEqual(RemoteScreen(name: "a", description: "", width: 1, height: 1).model, "")
    }

    func testItemsTickTheCurrentChoice() throws {
        let screens = RemoteScreens.parse(json)
        var s = ConnectionSettings()
        var items = ScreenMenu.items(screens: screens, settings: s)
        XCTAssertEqual(items.map(\.title), ["Focused Screen (VNC-1)", "DP-3 · LG Electronics LG Ultra HD · 3840×2160",
                                            "VNC-1 · 1920×1080", "Private Screen"])
        XCTAssertEqual(items.filter(\.checked).map(\.choice), [.focused])

        s.output = "DP-3"
        items = ScreenMenu.items(screens: screens, settings: s)
        XCTAssertEqual(items.filter(\.checked).map(\.choice), [.named("DP-3")])

        s.privateScreen = true
        items = ScreenMenu.items(screens: screens, settings: s)
        XCTAssertEqual(items.filter(\.checked).map(\.choice), [.privateScreen])
    }

    func testAChosenScreenThatIsGoneStillShows() {
        var s = ConnectionSettings()
        s.output = "DP-9"
        let items = ScreenMenu.items(screens: RemoteScreens.parse(json), settings: s)
        XCTAssertEqual(items.filter(\.checked).map(\.title), ["DP-9 (not connected)"])
        XCTAssertEqual(ScreenMenu.items(screens: nil, settings: s).map(\.title), ["Focused Screen", "DP-9", "Private Screen"])
    }

    func testChoosingChangesOnlyTheScreen() {
        var s = ConnectionSettings()
        s.host = "box"
        s.lowBandwidth = true
        s.privateScreen = true
        let named = ScreenChoice.named("DP-3").applied(to: s)
        XCTAssertEqual(named.output, "DP-3")
        XCTAssertFalse(named.privateScreen)
        XCTAssertTrue(named.lowBandwidth)
        XCTAssertEqual(named.host, "box")
        XCTAssertNil(ScreenChoice.focused.applied(to: named).output)
        XCTAssertTrue(ScreenChoice.privateScreen.applied(to: named).privateScreen)
        XCTAssertEqual(ScreenChoice(named), .named("DP-3"))
    }
}
