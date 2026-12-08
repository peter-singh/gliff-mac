import Foundation

/// One of the remote's screens, as Hyprland lists it.
public struct RemoteScreen: Equatable, Decodable {
    public let name: String
    public let description: String
    public let width: Int
    public let height: Int
    public let focused: Bool
    public let disabled: Bool

    public init(name: String, description: String = "", width: Int, height: Int, focused: Bool = false, disabled: Bool = false) {
        self.name = name
        self.description = description
        self.width = width
        self.height = height
        self.focused = focused
        self.disabled = disabled
    }

    /// The monitor's model without the serial number Hyprland appends
    /// ("LG Electronics LG Ultra HD 0x00027043" → "LG Electronics LG Ultra HD").
    public var model: String {
        var words = description.split(separator: " ")
        if let last = words.last, last.hasPrefix("0x") || last.allSatisfy(\.isHexDigit) && last.count >= 6 { words.removeLast() }
        return words.joined(separator: " ")
    }

    /// "DP-3 · LG Electronics LG Ultra HD · 3840×2160"
    public var title: String {
        ([name, model].filter { !$0.isEmpty } + ["\(width)×\(height)"]).joined(separator: " · ")
    }

    /// gliff-server's own private screens ("gliff-1234"): another
    /// session's, not something to mirror.
    public var isPrivateScreen: Bool { name.hasPrefix("gliff-") }
}

public enum RemoteScreens {
    /// Lists the remote's screens as JSON. gliff-server's HelloAck names
    /// only the screen it streams (0.4.3), so this asks Hyprland.
    public static let listCommand = Hyprland.environment + "; hyprctl -j monitors"

    /// The screens in `hyprctl -j monitors` output that can be mirrored.
    public static func parse(_ json: String) -> [RemoteScreen]? {
        guard let screens = try? JSONDecoder().decode([RemoteScreen].self, from: Data(json.utf8)) else { return nil }
        return screens.filter { !$0.disabled && !$0.isPrivateScreen }
    }

    /// Asks `host` over ssh; nil when that fails.
    public static func fetch(host: String) -> [RemoteScreen]? {
        let r = RemoteCommand.run(host: host, listCommand)
        return r.status == 0 ? parse(r.output) : nil
    }
}

/// What the Screen menu offers: the focused screen, each screen by name,
/// or a private screen.
public enum ScreenChoice: Equatable, Codable {
    case focused
    case named(String)
    case privateScreen

    public init(_ settings: ConnectionSettings) {
        if settings.privateScreen { self = .privateScreen } else if let o = settings.output { self = .named(o) } else { self = .focused }
    }

    /// `settings` changed to show this screen.
    public func applied(to settings: ConnectionSettings) -> ConnectionSettings {
        var s = settings
        switch self {
        case .focused: s.privateScreen = false; s.output = nil
        case let .named(name): s.privateScreen = false; s.output = name
        case .privateScreen: s.privateScreen = true
        }
        return s
    }
}

public struct ScreenMenuItem: Equatable {
    public let title: String
    public let choice: ScreenChoice
    public let checked: Bool
}

public enum ScreenMenu {
    /// The menu's items, the current choice ticked. `screens` is nil until
    /// the list has been fetched. A named screen the remote no longer
    /// lists is still shown, so the menu says what is chosen.
    public static func items(screens: [RemoteScreen]?, settings: ConnectionSettings) -> [ScreenMenuItem] {
        let current = ScreenChoice(settings)
        let focusedName = screens?.first(where: \.focused)?.name
        var items = [ScreenMenuItem(title: "Focused Screen" + (focusedName.map { " (\($0))" } ?? ""),
                                    choice: .focused, checked: current == .focused)]
        for s in screens ?? [] {
            items.append(ScreenMenuItem(title: s.title, choice: .named(s.name), checked: current == .named(s.name)))
        }
        if case let .named(name) = current, !(screens ?? []).contains(where: { $0.name == name }) {
            items.append(ScreenMenuItem(title: name + (screens == nil ? "" : " (not connected)"), choice: current, checked: true))
        }
        items.append(ScreenMenuItem(title: "Private Screen", choice: .privateScreen, checked: current == .privateScreen))
        return items
    }
}
