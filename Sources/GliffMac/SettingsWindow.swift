import AppKit
import GliffKit

/// Edits the connection settings. Saving hands them to `onSave`, which
/// reconnects if they changed.
final class SettingsWindow: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    let window: NSWindow
    private let onSave: (ConnectionSettings) -> Void

    let host = NSTextField()
    let screen = NSPopUpButton()
    let output = NSTextField()
    let quality = NSPopUpButton()
    let keyboard = NSPopUpButton()
    let layout = NSTextField()
    let lock = NSButton(checkboxWithTitle: "Lock the remote on disconnect", target: nil, action: nil)
    let systemKeys = NSButton(checkboxWithTitle: "Send ⌘Space, ⌘Tab to the remote", target: nil, action: nil)
    /// The checkbox's choice for mirroring; a private screen always locks.
    private var lockMirror = false
    private let problem = NSTextField(labelWithString: "")
    private let saveButton = NSButton(title: "Save", target: nil, action: nil)

    enum ScreenChoice: Int { case mirror, privateScreen }
    enum QualityChoice: Int { case full, low }
    enum KeyboardChoice: Int { case matchMac, us, other }

    init(onSave: @escaping (ConnectionSettings) -> Void) {
        self.onSave = onSave
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 300),
                          styleMask: [.titled, .closable], backing: .buffered, defer: true)
        super.init()
        window.title = "gliff-mac Settings"
        window.isReleasedWhenClosed = false
        window.delegate = self
        build()
    }

    private func build() {
        host.placeholderString = "user@host or an ssh alias"
        screen.addItems(withTitles: ["Mirror a screen", "Private screen, sized to the window"])
        output.placeholderString = "the focused screen"
        quality.addItems(withTitles: ["Full colour (4:4:4)", "Low bandwidth (4:2:0)"])
        keyboard.addItems(withTitles: ["Match this Mac", "US (the server's default)", "Other xkb layout:"])
        layout.placeholderString = "e.g. gb or de:nodeadkeys"
        for c in [screen, keyboard] {
            c.target = self
            c.action = #selector(choiceChanged(_:))
        }
        for f in [host, output, layout] { f.delegate = self }
        lock.target = self
        lock.action = #selector(lockChanged(_:))
        problem.textColor = .systemRed
        problem.font = .systemFont(ofSize: NSFont.smallSystemFontSize)

        let note = NSTextField(wrappingLabelWithString:
            "A private screen always locks the remote when it disconnects, as it is not covered by a lock screen otherwise. "
            + "Sending system shortcuts needs Accessibility permission; Shift+Esc gives the keyboard back to the Mac. "
            + "⌘Q always quits gliff-mac. Saving reconnects the window if the connection changed.")
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = 380

        func label(_ s: String) -> NSTextField {
            let l = NSTextField(labelWithString: s)
            l.alignment = .right
            return l
        }
        let grid = NSGridView(views: [
            [label("Host:"), host],
            [label("Screen:"), screen],
            [label("Mirror:"), output],
            [label("Colour:"), quality],
            [label("Keyboard:"), keyboard],
            [NSGridCell.emptyContentView, layout],
            [label("Shortcuts:"), systemKeys],
            [label("When done:"), lock],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 10
        grid.columnSpacing = 8
        grid.column(at: 1).width = 280

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"
        saveButton.target = self
        saveButton.action = #selector(save(_:))
        saveButton.keyEquivalent = "\r"
        let buttons = NSStackView(views: [problem, NSView(), cancel, saveButton])
        buttons.setHuggingPriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [grid, note, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            buttons.widthAnchor.constraint(equalTo: grid.widthAnchor),
        ])
        window.contentView = content
        content.layoutSubtreeIfNeeded()
        window.setContentSize(content.fittingSize)
    }

    /// Show the window filled in from `settings`.
    func show(_ settings: ConnectionSettings) {
        fill(settings)
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(host)
        NSApp.activate(ignoringOtherApps: true)
    }

    func fill(_ s: ConnectionSettings) {
        host.stringValue = s.host
        screen.selectItem(at: (s.privateScreen ? ScreenChoice.privateScreen : .mirror).rawValue)
        output.stringValue = s.output ?? ""
        quality.selectItem(at: (s.lowBandwidth ? QualityChoice.low : .full).rawValue)
        switch s.keyboard {
        case .matchMac: keyboard.selectItem(at: KeyboardChoice.matchMac.rawValue); layout.stringValue = ""
        case .us: keyboard.selectItem(at: KeyboardChoice.us.rawValue); layout.stringValue = ""
        case let .layout(l): keyboard.selectItem(at: KeyboardChoice.other.rawValue); layout.stringValue = l
        }
        lockMirror = s.lockOnDisconnect
        systemKeys.state = s.sendSystemShortcuts ? .on : .off
        updateEnabled()
        validate()
    }

    /// The settings as entered, or nil with the reason shown if they are not usable.
    func read() -> ConnectionSettings? {
        var s = ConnectionSettings()
        s.host = host.stringValue.trimmingCharacters(in: .whitespaces)
        s.privateScreen = screen.indexOfSelectedItem == ScreenChoice.privateScreen.rawValue
        let out = output.stringValue.trimmingCharacters(in: .whitespaces)
        s.output = out.isEmpty ? nil : out
        s.lowBandwidth = quality.indexOfSelectedItem == QualityChoice.low.rawValue
        switch KeyboardChoice(rawValue: keyboard.indexOfSelectedItem) ?? .matchMac {
        case .matchMac: s.keyboard = .matchMac
        case .us: s.keyboard = .us
        case .other: s.keyboard = .layout(layout.stringValue.trimmingCharacters(in: .whitespaces))
        }
        s.lockOnDisconnect = lockMirror
        s.sendSystemShortcuts = systemKeys.state == .on
        guard ConnectionSettings.isValidHost(s.host) else { return nil }
        if let o = s.output, o.contains(where: { $0.isWhitespace }) || o.hasPrefix("-") { return nil }
        if case .layout = s.keyboard, s.keyboard.xkb == nil { return nil }
        return s
    }

    @discardableResult
    private func validate() -> Bool {
        let host = self.host.stringValue.trimmingCharacters(in: .whitespaces)
        if !ConnectionSettings.isValidHost(host) {
            problem.stringValue = host.isEmpty ? "Enter a host." : "That is not a usable host name."
        } else if read() == nil {
            problem.stringValue = keyboard.indexOfSelectedItem == KeyboardChoice.other.rawValue && layout.stringValue.isEmpty
                ? "Enter an xkb layout." : "A screen name has no spaces."
        } else {
            problem.stringValue = ""
        }
        saveButton.isEnabled = problem.stringValue.isEmpty
        return saveButton.isEnabled
    }

    private func updateEnabled() {
        output.isEnabled = screen.indexOfSelectedItem == ScreenChoice.mirror.rawValue
        layout.isEnabled = keyboard.indexOfSelectedItem == KeyboardChoice.other.rawValue
        let mirror = screen.indexOfSelectedItem == ScreenChoice.mirror.rawValue
        lock.isEnabled = mirror
        lock.state = !mirror || lockMirror ? .on : .off
    }

    @objc private func lockChanged(_ sender: Any?) {
        lockMirror = lock.state == .on
    }

    @objc private func choiceChanged(_ sender: Any?) {
        updateEnabled()
        validate()
    }

    func controlTextDidChange(_ obj: Notification) { validate() }

    @objc func save(_ sender: Any?) {
        guard validate(), let s = read() else { return }
        window.orderOut(nil)
        onSave(s)
    }

    @objc private func cancel(_ sender: Any?) { window.orderOut(nil) }

    /// The window as an image, for tests.
    func pngSnapshot() -> Data? {
        guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }
}
