@testable import GliffKit
import XCTest

final class HostsTests: XCTestCase {
    var defaults: UserDefaults!
    let suite = "gliff-mac-hosts-tests-\(UUID().uuidString)"

    override func setUp() { defaults = UserDefaults(suiteName: suite) }
    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    func testSshAliases() {
        let config = """
        # comment
        Host omarchy laptop
          HostName 192.168.1.20
        Host *.example.com !bad
        host=work-box
        Host "quoted" dev?  # trailing
        Match host foo
        Host *
          ServerAliveInterval 30
        HOST laptop
        """
        XCTAssertEqual(HostList.sshAliases(config: config), ["omarchy", "laptop", "work-box", "quoted"])
    }

    func testRecentHosts() {
        HostList.noteUsed("a", in: defaults)
        HostList.noteUsed("b", in: defaults)
        HostList.noteUsed("a", in: defaults)
        XCTAssertEqual(HostList.recent(from: defaults), ["a", "b"])
        for i in 0..<20 { HostList.noteUsed("h\(i)", in: defaults) }
        XCTAssertEqual(HostList.recent(from: defaults).count, HostList.maxRecent)
        XCTAssertEqual(HostList.recent(from: defaults).first, "h19")
        XCTAssertEqual(HostList.merged(recent: ["b", "a"], aliases: ["a", "c"]), ["b", "a", "c"])
    }

    func testOpenWindowsRoundTrip() {
        XCTAssertEqual(OpenWindows.load(from: defaults), [])
        let list = [OpenWindow(host: "omarchy"), OpenWindow(host: "box", screen: .named("DP-3")),
                    OpenWindow(host: "me@other", screen: .privateScreen), OpenWindow(host: "x", screen: .focused)]
        OpenWindows.save(list, to: defaults)
        XCTAssertEqual(OpenWindows.load(from: defaults), list)
        // A host ssh would read as an option is dropped.
        OpenWindows.save([OpenWindow(host: "-oProxyCommand=x"), OpenWindow(host: "ok")], to: defaults)
        XCTAssertEqual(OpenWindows.load(from: defaults), [OpenWindow(host: "ok")])
    }

    func testWindowSettings() {
        var shared = ConnectionSettings()
        shared.host = "default"
        shared.output = "DP-1"
        shared.lowBandwidth = true
        let plain = OpenWindow(host: "box").settings(shared: shared)
        XCTAssertEqual(plain.host, "box")
        XCTAssertEqual(plain.output, "DP-1")
        XCTAssertTrue(plain.lowBandwidth)
        let own = OpenWindow(host: "box", screen: .focused).settings(shared: shared)
        XCTAssertNil(own.output)
        XCTAssertTrue(OpenWindow(host: "box", screen: .privateScreen).settings(shared: shared).privateScreen)
    }
}
