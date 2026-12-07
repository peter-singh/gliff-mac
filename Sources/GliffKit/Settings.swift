import Foundation

/// What to connect to and how: the settings window edits these, and they
/// are kept in the app's preferences.
public struct ConnectionSettings: Equatable {
    public enum Keyboard: Equatable {
        /// The Mac's current layout, compiled on the server.
        case matchMac
        /// The server's default keymap (US).
        case us
        /// An xkb layout, optionally with a variant: "gb" or "de:nodeadkeys".
        case layout(String)
    }

    /// An ssh host or alias.
    public var host = ""
    /// A private screen sized to the window, instead of mirroring one.
    public var privateScreen = false
    /// The screen to mirror; nil for the focused one.
    public var output: String?
    /// One 4:2:0 stream instead of full 4:4:4 colour.
    public var lowBandwidth = false
    public var keyboard = Keyboard.matchMac
    /// Lock the remote when a mirror session ends. A private screen always
    /// does: see `locksRemoteWhenDone`.
    public var lockOnDisconnect = false
    /// Send shortcuts macOS keeps for itself (Command-Space, Command-Tab)
    /// to the remote while it has the keyboard. Needs Accessibility
    /// permission.
    public var sendSystemShortcuts = false

    public init() {}

    /// Whether going from `old` to these settings needs a new session:
    /// sending system shortcuts is decided here on the Mac.
    public func needsReconnect(from old: ConnectionSettings) -> Bool {
        var a = self, b = old
        a.sendSystemShortcuts = false
        b.sendSystemShortcuts = false
        return a != b
    }

    /// Whether the remote is locked when the session ends. Always for a
    /// private screen: it shows the desktop with no lock screen of its own,
    /// so whoever connects next would find it unlocked.
    public var locksRemoteWhenDone: Bool { privateScreen || lockOnDisconnect }

    /// gliff-server arguments for these settings.
    public var serverArgs: [String] {
        var a: [String] = []
        if privateScreen { a.append("--headless") }
        if !privateScreen, let output { a += ["--output", output] }
        if lowBandwidth { a.append("--low-bandwidth") }
        return a
    }

    // MARK: Preferences

    enum Key {
        static let host = "host"
        static let legacyHost = "lastHost"
        static let privateScreen = "privateScreen"
        static let output = "output"
        static let lowBandwidth = "lowBandwidth"
        static let keyboard = "keyboard"
        static let lockOnDisconnect = "lockOnDisconnect"
        static let sendSystemShortcuts = "sendSystemShortcuts"
    }

    public static func load(from defaults: UserDefaults) -> ConnectionSettings {
        var s = ConnectionSettings()
        s.host = defaults.string(forKey: Key.host) ?? defaults.string(forKey: Key.legacyHost) ?? ""
        s.privateScreen = defaults.bool(forKey: Key.privateScreen)
        s.output = defaults.string(forKey: Key.output).flatMap { $0.isEmpty ? nil : $0 }
        s.lowBandwidth = defaults.bool(forKey: Key.lowBandwidth)
        s.keyboard = Keyboard(stored: defaults.string(forKey: Key.keyboard))
        s.lockOnDisconnect = defaults.bool(forKey: Key.lockOnDisconnect)
        s.sendSystemShortcuts = defaults.bool(forKey: Key.sendSystemShortcuts)
        return s
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(host, forKey: Key.host)
        defaults.set(privateScreen, forKey: Key.privateScreen)
        defaults.set(output ?? "", forKey: Key.output)
        defaults.set(lowBandwidth, forKey: Key.lowBandwidth)
        defaults.set(keyboard.stored, forKey: Key.keyboard)
        defaults.set(lockOnDisconnect, forKey: Key.lockOnDisconnect)
        defaults.set(sendSystemShortcuts, forKey: Key.sendSystemShortcuts)
    }

    /// Whether a host name is usable: not empty, and not something ssh
    /// would read as an option.
    public static func isValidHost(_ host: String) -> Bool {
        let h = host.trimmingCharacters(in: .whitespaces)
        return !h.isEmpty && !h.hasPrefix("-") && !h.contains(where: { $0.isWhitespace })
    }
}

extension ConnectionSettings.Keyboard {
    init(stored: String?) {
        switch stored {
        case nil, "", "mac": self = .matchMac
        case "us": self = .us
        case let s?:
            self = s.hasPrefix("layout:") ? .layout(String(s.dropFirst(7))) : .matchMac
        }
    }

    var stored: String {
        switch self {
        case .matchMac: return "mac"
        case .us: return "us"
        case let .layout(l): return "layout:" + l
        }
    }

    /// The xkb layout and variant of `.layout`, split at ":".
    public var xkb: (layout: String, variant: String?)? {
        guard case let .layout(l) = self, !l.isEmpty else { return nil }
        let parts = l.split(separator: ":", maxSplits: 1).map(String.init)
        return (parts[0], parts.count > 1 && !parts[1].isEmpty ? parts[1] : nil)
    }
}

/// Settings given on the command line, which win over the saved ones for
/// one run.
public struct SettingsOverrides: Equatable {
    public var host: String?
    public var privateScreen: Bool?
    public var output: String?
    public var lowBandwidth: Bool?
    public var keyboard: ConnectionSettings.Keyboard?
    public var lockOnDisconnect: Bool?
    public var sendSystemShortcuts: Bool?

    public init() {}

    public func applied(to base: ConnectionSettings) -> ConnectionSettings {
        var s = base
        if let host { s.host = host }
        if let privateScreen { s.privateScreen = privateScreen }
        if let output {
            s.output = output
            if privateScreen == nil { s.privateScreen = false }
        }
        if let lowBandwidth { s.lowBandwidth = lowBandwidth }
        if let keyboard { s.keyboard = keyboard }
        if let lockOnDisconnect { s.lockOnDisconnect = lockOnDisconnect }
        if let sendSystemShortcuts { s.sendSystemShortcuts = sendSystemShortcuts }
        return s
    }
}
