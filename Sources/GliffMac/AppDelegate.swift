import AppKit
import GliffKit

/// The app: what its windows share. Menus, Settings, the host list, the
/// Mac's clipboard and keyboard. Each window shows one host
/// (`SessionWindow`); the windows open at quit are reopened at launch.
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
    var args: Args
    /// The settings every window shares: saved ones, with command-line
    /// options over them until Settings are saved. Its host is the last one
    /// used, for when no window is remembered.
    var shared = ConnectionSettings()
    private(set) var windows: [SessionWindow] = []
    var settingsWindow: SettingsWindow?
    /// The window Settings was opened for: its host is the one shown.
    weak var settingsTarget: SessionWindow?
    /// Bridged to the remote of the window in front.
    let clipboard = ClipboardBridge()
    var keyMonitor: Any?
    var quitting = false
    var screenMenu: NSMenu?
    var hostsMenu: NSMenu?

    init(args: Args) { self.args = args }

    /// The window with the keyboard.
    var keyWindow: SessionWindow? { windows.first { $0.window?.isKeyWindow == true } }

    /// The window menus act on: the one in front, or the one behind
    /// Settings or About.
    var current: SessionWindow? {
        keyWindow ?? windows.first { $0.window?.isMainWindow == true } ?? windows.last
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        var saved = ConnectionSettings.load(from: .standard)
        // A host built into the app (make-app.sh HOST) is a default too.
        let bundleHost = (Bundle.main.object(forInfoDictionaryKey: "GliffDefaultHost") as? String).flatMap { $0.isEmpty ? nil : $0 }
        if saved.host.isEmpty, let host = args.defaultHost ?? bundleHost { saved.host = host }
        shared = args.overrides.applied(to: saved)

        // A host on the command line opens just that one; otherwise the
        // windows open at the last quit, or the last host used.
        var entries: [OpenWindow]
        if let host = args.overrides.host {
            entries = [OpenWindow(host: host)]
        } else {
            entries = OpenWindows.load(from: .standard)
            if entries.isEmpty, !shared.host.isEmpty { entries = [OpenWindow(host: shared.host)] }
        }
        if entries.isEmpty {
            NSApp.activate(ignoringOtherApps: true)
            guard let host = askForHost(cancelTitle: "Quit") else { NSApp.terminate(nil); return }
            entries = [OpenWindow(host: host)]
        }
        if args.isTest { entries = Array(entries.prefix(1)) }
        for entry in entries { open(entry) }

        // Every key goes to the remote while its window is key, including
        // Command shortcuts, which AppKit would otherwise swallow (and whose
        // key-up it never delivers to the view).
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            guard let w = self?.windows.first(where: { $0.window != nil && $0.window === event.window }) else { return event }
            return w.routeKey(event) ? nil : event
        }
        updateSystemKeyTap()
    }

    // MARK: Windows

    /// Open a window for `entry` and start connecting.
    @discardableResult
    func open(_ entry: OpenWindow) -> SessionWindow? {
        let w = SessionWindow(app: self, entry: entry, args: args)
        windows.append(w)
        guard w.open() else {
            windows.removeAll { $0 === w }
            if windows.isEmpty { NSApp.terminate(nil) }
            return nil
        }
        noteHost(entry.host)
        return w
    }

    /// A window closed: forget it, unless the app is quitting (then it is
    /// reopened next time).
    func closed(_ w: SessionWindow) {
        guard !quitting else { return }
        windows.removeAll { $0 === w }
        saveOpenWindows()
    }

    func saveOpenWindows() {
        guard !quitting else { return }
        OpenWindows.save(windows.map(\.entry), to: .standard)
    }

    /// `host` was just chosen: first in the host list, the default when no
    /// window is remembered, and kept with the open windows.
    func noteHost(_ host: String) {
        HostList.noteUsed(host, in: .standard)
        if shared.host != host {
            shared.host = host
            var saved = ConnectionSettings.load(from: .standard)
            saved.host = host
            saved.save(to: .standard)
        }
        saveOpenWindows()
    }

    @objc func newWindow(_ sender: Any?) {
        guard let host = askForHost(cancelTitle: "Cancel") else { return }
        open(OpenWindow(host: host))
    }

    @objc func openHost(_ sender: NSMenuItem) {
        guard let host = sender.representedObject as? String else { return }
        open(OpenWindow(host: host))
    }

    /// Recent hosts, then the aliases in ~/.ssh/config.
    func hostChoices() -> [String] {
        HostList.merged(recent: HostList.recent(from: .standard), aliases: HostList.sshAliases())
    }

    /// Ask which machine to show, offering `current` (by default the last
    /// one) and the host list.
    func askForHost(current: String? = nil, cancelTitle: String) -> String? {
        let a = NSAlert()
        a.messageText = "Connect to a Hyprland machine"
        a.informativeText = "An ssh host or alias (such as user@host) that has gliff-server installed."
        a.addButton(withTitle: "Connect")
        a.addButton(withTitle: cancelTitle)
        let field = NSComboBox(frame: NSRect(x: 0, y: 0, width: 280, height: 26))
        field.addItems(withObjectValues: hostChoices())
        field.numberOfVisibleItems = 12
        field.completes = true
        field.stringValue = current ?? shared.host
        field.placeholderString = "user@host"
        a.accessoryView = field
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let host = field.stringValue.trimmingCharacters(in: .whitespaces)
        return ConnectionSettings.isValidHost(host) ? host : nil
    }

    // MARK: Settings

    @objc func showSettings(_ sender: Any?) {
        let w = settingsWindow ?? SettingsWindow { [weak self] new in self?.apply(new) }
        settingsWindow = w
        settingsTarget = current
        w.show(settingsTarget?.settings ?? shared)
    }

    /// Save new settings and apply them to every window. The host, and the
    /// screen as Settings has it, go to the window Settings was opened for.
    func apply(_ new: ConnectionSettings) {
        new.save(to: .standard)
        args.overrides = SettingsOverrides()
        shared = new
        if let target = settingsTarget ?? current { target.entry = OpenWindow(host: new.host) }
        HostList.noteUsed(new.host, in: .standard)
        saveOpenWindows()
        for w in windows { w.update(to: w.entry.settings(shared: shared)) }
        updateSystemKeyTap()
    }

    // MARK: Statistics and gestures, for every window

    /// Shown when chosen in the View menu (remembered), or for this run
    /// with --stats.
    var showStats: Bool {
        get { args.stats || UserDefaults.standard.bool(forKey: "showStats") }
        set {
            args.stats = false
            UserDefaults.standard.set(newValue, forKey: "showStats")
        }
    }

    /// Trackpad gestures drive Hyprland unless turned off in the View menu.
    var gesturesOn: Bool {
        get { !UserDefaults.standard.bool(forKey: "gesturesOff") }
        set { UserDefaults.standard.set(!newValue, forKey: "gesturesOff") }
    }

    @objc func toggleStats(_ sender: Any?) {
        showStats.toggle()
        windows.forEach { $0.updateStatsTimer() }
    }

    @objc func toggleGestures(_ sender: Any?) {
        gesturesOn.toggle()
        windows.forEach { $0.updateGestures() }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleStats(_:)): item.state = showStats ? .on : .off
        case #selector(toggleGestures(_:)): item.state = gesturesOn ? .on : .off
        default: break
        }
        return true
    }

    // MARK: System shortcuts

    /// Takes keys before macOS does, while the setting is on.
    var systemKeyTap: SystemKeyTap?
    var askedForAccessibility = false
    /// For the self-test: what the tap did with each key.
    var tapLog: [String]?

    /// Start or stop the tap to match the setting. Without permission,
    /// asks for it once and tries again when the app is next activated.
    func updateSystemKeyTap() {
        guard shared.sendSystemShortcuts else {
            if systemKeyTap != nil { log("system shortcuts stay on the Mac") }
            systemKeyTap?.stop()
            systemKeyTap = nil
            return
        }
        guard systemKeyTap == nil else { return }
        systemKeyTap = SystemKeyTap(isActive: { [weak self] in self?.keyWindow?.takesSystemKeys ?? false }) { [weak self] event in
            guard let self, let w = self.keyWindow else { return false }
            let used = w.routeKey(event)
            self.tapLog?.append("\(event.type == .flagsChanged ? "flags" : event.type == .keyDown ? "down" : "up") \(event.keyCode)\(used ? "" : " passed")")
            return used
        }
        if systemKeyTap != nil {
            log("system shortcuts (Command-Space, Command-Tab) go to the remote")
        } else if !askedForAccessibility {
            askedForAccessibility = true
            log("system shortcuts need Accessibility permission: System Settings ▸ Privacy & Security ▸ Accessibility")
            SystemKeyTap.requestPermission()
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if !windows.isEmpty { updateSystemKeyTap() }
    }

    // MARK: About

    @objc func showAbout(_ sender: Any?) {
        let (version, build) = AppInfo.versionLine(bundleInfo: Bundle.main.infoDictionary)
        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let text: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: centred]
        let credits = NSMutableAttributedString(
            string: "A native macOS viewer for gliff: a Hyprland desktop, streamed over ssh.\n\n", attributes: text)
        var link = text
        link[.link] = AppInfo.repository
        credits.append(NSAttributedString(string: AppInfo.repository.host! + AppInfo.repository.path, attributes: link))
        credits.append(NSAttributedString(string: "\nMIT License", attributes: text))
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "gliff-mac",
            .applicationVersion: version,
            .version: build,
            .credits: credits,
        ])
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Menus

    /// While a window has the keyboard, shortcuts go to the remote: these
    /// work once it is released (Shift-Esc), or from the menu bar. Items
    /// with no target act on the window in front.
    func buildMenu() {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        menu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About gliff-mac", action: #selector(showAbout(_:)), keyEquivalent: "").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings(_:)), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide gliff-mac", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit gliff-mac", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let connectionItem = NSMenuItem()
        menu.addItem(connectionItem)
        let connectionMenu = NSMenu(title: "Connection")
        connectionMenu.addItem(withTitle: "New Window…", action: #selector(newWindow(_:)), keyEquivalent: "n").target = self
        let hostsItem = connectionMenu.addItem(withTitle: "Open Host", action: nil, keyEquivalent: "")
        let hostsMenu = NSMenu(title: "Open Host")
        hostsMenu.delegate = self
        hostsItem.submenu = hostsMenu
        self.hostsMenu = hostsMenu
        connectionMenu.addItem(.separator())
        for (title, action, key) in [("Reconnect", #selector(SessionWindow.reconnect(_:)), "r"),
                                     ("Disconnect", #selector(SessionWindow.disconnect(_:)), ""),
                                     ("Switch Host…", #selector(SessionWindow.switchHost(_:)), "")] {
            connectionMenu.addItem(withTitle: title, action: action, keyEquivalent: key)
        }
        connectionMenu.addItem(.separator())
        let screenItem = connectionMenu.addItem(withTitle: "Screen", action: nil, keyEquivalent: "")
        let screenMenu = NSMenu(title: "Screen")
        screenMenu.delegate = self
        screenItem.submenu = screenMenu
        self.screenMenu = screenMenu
        connectionItem.submenu = connectionMenu

        let viewItem = NSMenuItem()
        menu.addItem(viewItem)
        let viewMenu = NSMenu(title: "View")
        // NSWindow retitles this "Exit Full Screen" while in full screen.
        let fullScreen = viewMenu.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullScreen.keyEquivalentModifierMask = [.control, .command]
        viewMenu.addItem(.separator())
        viewMenu.addItem(withTitle: "Show Statistics", action: #selector(toggleStats(_:)), keyEquivalent: "").target = self
        viewMenu.addItem(withTitle: "Trackpad Gestures", action: #selector(toggleGestures(_:)), keyEquivalent: "").target = self
        viewItem.submenu = viewMenu

        // No Command-W or Command-M: Omarchy uses Super+W and Super+M.
        let windowItem = NSMenuItem()
        menu.addItem(windowItem)
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "")
        windowMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        windowItem.submenu = windowMenu
        NSApp.windowsMenu = windowMenu
        NSApp.mainMenu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === screenMenu {
            if let w = current { w.fillScreenMenu(menu) } else { menu.removeAllItems() }
        } else if menu === hostsMenu {
            menu.removeAllItems()
            let hosts = hostChoices()
            if hosts.isEmpty { menu.addItem(withTitle: "No hosts yet", action: nil, keyEquivalent: "").isEnabled = false }
            for host in hosts {
                let item = menu.addItem(withTitle: host, action: #selector(openHost(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = host
            }
        }
    }

    // MARK: Quitting

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        if tapLog != nil { log("system-keys self-test: quitting") }
        saveOpenWindows()
        quitting = true
        systemKeyTap?.stop()
        clipboard.detach()
        windows.forEach { $0.shutdown() }
    }
}
