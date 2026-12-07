@testable import GliffKit
import XCTest

final class AppInfoTests: XCTestCase {
    func testVersionLine() {
        XCTAssertEqual(AppInfo.versionLine(bundleInfo: nil).build, "development build")
        XCTAssertEqual(AppInfo.versionLine(bundleInfo: ["GliffCommit": ""]).build, "development build")
        let line = AppInfo.versionLine(bundleInfo: ["GliffCommit": "c4e0d9d"])
        XCTAssertEqual(line.version, AppInfo.version)
        XCTAssertEqual(line.build, "commit c4e0d9d")
    }

    func testTheVersionIsOneMake_appShCanRead() {
        // make-app.sh takes it with sed from the source line; keep it simple.
        XCTAssertNotNil(AppInfo.version.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression))
    }
}
