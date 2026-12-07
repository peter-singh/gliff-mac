import Foundation

/// macOS virtual key codes (kVK_*, physical positions) to Linux evdev
/// keycodes, which is what gliff's `Key` message carries.
public enum KeyMap {
    public static let table: [UInt16: UInt32] = [
        0x00: 30, 0x01: 31, 0x02: 32, 0x03: 33, 0x04: 35, 0x05: 34, // A S D F H G
        0x06: 44, 0x07: 45, 0x08: 46, 0x09: 47, 0x0A: 86, 0x0B: 48, // Z X C V § B
        0x0C: 16, 0x0D: 17, 0x0E: 18, 0x0F: 19, 0x10: 21, 0x11: 20, // Q W E R Y T
        0x12: 2, 0x13: 3, 0x14: 4, 0x15: 5, 0x16: 7, 0x17: 6, // 1 2 3 4 6 5
        0x18: 13, 0x19: 10, 0x1A: 8, 0x1B: 12, 0x1C: 9, 0x1D: 11, // = 9 7 - 8 0
        0x1E: 27, 0x1F: 24, 0x20: 22, 0x21: 26, 0x22: 23, 0x23: 25, // ] O U [ I P
        0x24: 28, 0x25: 38, 0x26: 36, 0x27: 40, 0x28: 37, 0x29: 39, // Return L J ' K ;
        0x2A: 43, 0x2B: 51, 0x2C: 53, 0x2D: 49, 0x2E: 50, 0x2F: 52, // \ , / N M .
        0x30: 15, 0x31: 57, 0x32: 41, 0x33: 14, 0x35: 1, // Tab Space ` Backspace Esc
        0x36: 126, 0x37: 125, // right/left Command -> Meta (Super)
        0x38: 42, 0x39: 58, 0x3A: 56, 0x3B: 29, // Shift CapsLock Option Control
        0x3C: 54, 0x3D: 100, 0x3E: 97, // right Shift, Option, Control
        0x40: 187, 0x4F: 188, 0x50: 189, 0x5A: 190, // F17-F20
        0x41: 83, 0x43: 55, 0x45: 78, 0x47: 69, 0x4B: 98, 0x4C: 96, // keypad . * + Clear / Enter
        0x4E: 74, 0x51: 117, 0x52: 82, 0x53: 79, 0x54: 80, 0x55: 81, // keypad - = 0 1 2 3
        0x56: 75, 0x57: 76, 0x58: 77, 0x59: 71, 0x5B: 72, 0x5C: 73, // keypad 4 5 6 7 8 9
        0x48: 115, 0x49: 114, 0x4A: 113, // volume up, down, mute
        0x5D: 124, 0x5E: 89, 0x5F: 121, // JIS yen, ro, keypad comma
        0x60: 63, 0x61: 64, 0x62: 65, 0x63: 61, 0x64: 66, 0x65: 67, // F5 F6 F7 F3 F8 F9
        0x67: 87, 0x69: 183, 0x6A: 186, 0x6B: 184, 0x6D: 68, 0x6F: 88, // F11 F13 F16 F14 F10 F12
        0x71: 185, 0x72: 110, 0x73: 102, 0x74: 104, 0x75: 111, // F15 Help->Insert Home PgUp Delete
        0x76: 62, 0x77: 107, 0x78: 60, 0x79: 109, 0x7A: 59, // F4 End F2 PgDn F1
        0x7B: 105, 0x7C: 106, 0x7D: 108, 0x7E: 103, // arrows: left right down up
    ]

    /// The evdev code for a Mac key. On ISO keyboards macOS reports the key
    /// left of 1 as kVK_ISO_Section and the key beside left Shift as
    /// kVK_ANSI_Grave, the reverse of their PC positions, so they swap.
    public static func evdev(_ keyCode: UInt16, iso: Bool) -> UInt32? {
        if iso {
            if keyCode == 0x0A { return 41 }
            if keyCode == 0x32 { return 86 }
        }
        return table[keyCode]
    }

    /// Modifier keys, with the device-dependent bit of NSEvent.modifierFlags
    /// that says whether that particular key is down.
    public static let modifierMasks: [UInt16: UInt] = [
        0x3B: 0x0001, // left Control
        0x38: 0x0002, // left Shift
        0x3C: 0x0004, // right Shift
        0x37: 0x0008, // left Command
        0x36: 0x0010, // right Command
        0x3A: 0x0020, // left Option
        0x3D: 0x0040, // right Option
        0x3E: 0x2000, // right Control
    ]

    public static let capsLock: UInt16 = 0x39

    /// gliff's default release hotkey, Shift+Escape: it hands the keyboard
    /// back to the Mac until the picture is clicked. `modifierFlags` is
    /// NSEvent.modifierFlags.rawValue.
    public static func isReleaseHotkey(keyCode: UInt16, modifierFlags: UInt) -> Bool {
        let shift: UInt = 1 << 17, control: UInt = 1 << 18, option: UInt = 1 << 19, command: UInt = 1 << 20
        return keyCode == 0x35 && modifierFlags & shift != 0 && modifierFlags & (control | option | command) == 0
    }

    /// macOS's full-screen shortcut, Control-Command-F: the Mac keeps it
    /// even while the remote has the keyboard. Shift and Option make it
    /// another shortcut, which goes to the remote.
    public static func isFullScreenHotkey(keyCode: UInt16, modifierFlags: UInt) -> Bool {
        let shift: UInt = 1 << 17, control: UInt = 1 << 18, option: UInt = 1 << 19, command: UInt = 1 << 20
        return keyCode == 0x03 && modifierFlags & (control | command) == control | command
            && modifierFlags & (shift | option) == 0
    }

    /// Command-Q quits gliff-mac even while the remote has the keyboard:
    /// Omarchy closes windows with Super+W, so the remote rarely needs it.
    public static func isQuitHotkey(keyCode: UInt16, modifierFlags: UInt) -> Bool {
        let shift: UInt = 1 << 17, control: UInt = 1 << 18, option: UInt = 1 << 19, command: UInt = 1 << 20
        return keyCode == 0x0C && modifierFlags & command != 0 && modifierFlags & (shift | control | option) == 0
    }

    /// evdev codes for typing plain text in tests: letters, digits, space,
    /// plus "\u{8}" for Backspace and "\u{1b}" for Escape.
    public static func evdev(forCharacter ch: Character) -> UInt32? {
        let letters: [Character: UInt32] = [
            "a": 30, "b": 48, "c": 46, "d": 32, "e": 18, "f": 33, "g": 34, "h": 35, "i": 23,
            "j": 36, "k": 37, "l": 38, "m": 50, "n": 49, "o": 24, "p": 25, "q": 16, "r": 19,
            "s": 31, "t": 20, "u": 22, "v": 47, "w": 17, "x": 45, "y": 21, "z": 44,
            "1": 2, "2": 3, "3": 4, "4": 5, "5": 6, "6": 7, "7": 8, "8": 9, "9": 10, "0": 11,
            " ": 57, "\u{8}": 14, "\u{1b}": 1,
        ]
        return letters[ch]
    }

    /// evdev pointer buttons for NSEvent.buttonNumber.
    public static func button(_ number: Int) -> UInt32? {
        switch number {
        case 0: return 0x110 // BTN_LEFT
        case 1: return 0x111 // BTN_RIGHT
        case 2: return 0x112 // BTN_MIDDLE
        case 3: return 0x113 // BTN_SIDE (back)
        case 4: return 0x114 // BTN_EXTRA (forward)
        default: return nil
        }
    }

    /// The xkb layout matching a macOS input source ID, such as
    /// "com.apple.keylayout.British" -> "gb".
    public static func xkbLayout(forInputSource id: String) -> (layout: String, variant: String?)? {
        let name = id.components(separatedBy: ".").last ?? id
        let map: [String: (String, String?)] = [
            "US": ("us", nil), "ABC": ("us", nil), "USInternational-PC": ("us", "intl"),
            "British": ("gb", nil), "British-PC": ("gb", nil), "Irish": ("ie", nil),
            "Dvorak": ("us", "dvorak"), "Colemak": ("us", "colemak"),
            "German": ("de", "mac"), "Austrian": ("at", "mac"), "Swiss German": ("ch", "de_mac"),
            "French": ("fr", "mac"), "French-PC": ("fr", nil), "Belgian": ("be", nil),
            "Spanish": ("es", "mac"), "Spanish-ISO": ("es", nil), "Italian": ("it", "mac"),
            "Portuguese": ("pt", "mac"), "Brazilian": ("br", nil),
            "Danish": ("dk", "mac"), "Swedish": ("se", "mac"), "Swedish-Pro": ("se", "mac"),
            "Norwegian": ("no", "mac"), "Finnish": ("fi", "mac"), "Dutch": ("nl", "mac"),
            "Polish": ("pl", nil), "PolishPro": ("pl", nil), "Czech": ("cz", nil),
            "Canadian": ("ca", nil), "Canadian-CSA": ("ca", "multix"), "Russian": ("ru", "mac"),
            "Japanese": ("jp", nil),
        ]
        guard let hit = map[name] else { return nil }
        return (hit.0, hit.1)
    }
}
