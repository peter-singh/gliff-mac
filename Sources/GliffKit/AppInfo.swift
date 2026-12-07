import Foundation

/// What the About box shows. make-app.sh reads `version` from this file for
/// the bundle's Info.plist, so it is set in one place.
public enum AppInfo {
    public static let version = "0.2.0"
    public static let repository = URL(string: "https://github.com/peter-singh/gliff-mac")!

    /// "0.2.0", with the build's commit when the bundle records one (an
    /// app built by make-app.sh) or "development build" when run from
    /// `swift build`.
    public static func versionLine(bundleInfo: [String: Any]?) -> (version: String, build: String) {
        let commit = (bundleInfo?["GliffCommit"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return (version, commit.map { "commit \($0)" } ?? "development build")
    }
}
