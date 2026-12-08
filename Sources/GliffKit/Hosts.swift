import Foundation

/// A window showing one host. The other settings are shared by every
/// window; the screen it shows may be its own, chosen from the Screen menu.
public struct OpenWindow: Codable, Equatable {
    public var host: String
    /// Set from the Screen menu; nil follows Settings.
    public var screen: ScreenChoice?

    public init(host: String, screen: ScreenChoice? = nil) {
        self.host = host
        self.screen = screen
    }

    /// What this window connects with.
    public func settings(shared: ConnectionSettings) -> ConnectionSettings {
        var s = shared
        s.host = host
        if let screen { s = screen.applied(to: s) }
        return s
    }
}

/// The windows open when the app last ran, reopened at launch.
public enum OpenWindows {
    static let key = "openWindows"

    public static func load(from defaults: UserDefaults) -> [OpenWindow] {
        guard let data = defaults.data(forKey: key),
              let list = try? JSONDecoder().decode([OpenWindow].self, from: data) else { return [] }
        return list.filter { ConnectionSettings.isValidHost($0.host) }
    }

    public static func save(_ list: [OpenWindow], to defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(list), forKey: key)
    }
}

/// Hosts to offer when opening a window: those used lately, then the
/// aliases in ~/.ssh/config.
public enum HostList {
    static let recentKey = "recentHosts"
    public static let maxRecent = 10

    /// The concrete names of `Host` lines; patterns (`*`, `?`, `!`) are
    /// left out, as ssh cannot connect to them.
    public static func sshAliases(config: String) -> [String] {
        var found: [String] = []
        for line in config.split(whereSeparator: \.isNewline) {
            var words = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" }).map(String.init)
            guard let first = words.first, first.lowercased() == "host" else { continue }
            words.removeFirst()
            for w in words {
                if w.hasPrefix("#") { break }
                let name = w.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                if name.contains(where: { "*?!".contains($0) }) || !ConnectionSettings.isValidHost(name) { continue }
                if !found.contains(name) { found.append(name) }
            }
        }
        return found
    }

    public static func sshAliases(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String] {
        let url = home.appendingPathComponent(".ssh/config")
        return (try? String(contentsOf: url, encoding: .utf8)).map { sshAliases(config: $0) } ?? []
    }

    public static func recent(from defaults: UserDefaults) -> [String] {
        defaults.stringArray(forKey: recentKey) ?? []
    }

    /// Put `host` first in the recent list.
    public static func noteUsed(_ host: String, in defaults: UserDefaults) {
        var list = recent(from: defaults).filter { $0 != host }
        list.insert(host, at: 0)
        defaults.set(Array(list.prefix(maxRecent)), forKey: recentKey)
    }

    /// Recent hosts first, then the ssh aliases not among them.
    public static func merged(recent: [String], aliases: [String]) -> [String] {
        var out: [String] = []
        for h in recent + aliases where !out.contains(h) { out.append(h) }
        return out
    }
}
