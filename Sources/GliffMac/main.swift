import AppKit
import Carbon
import GliffKit
import ImageIO
import UniformTypeIdentifiers

let usage = """
usage: gliff-mac [options] HOST
       gliff-mac --probe [--frames N] [--png FILE] [--move X,Y] [options] HOST

Shows the Hyprland session of HOST (an ssh host or alias running gliff-server).
Without HOST, the host from Settings is used, or asked for. The options
below override Settings for one run.

options:
  --headless         a private screen sized to this window instead of a mirror
  --output NAME      mirror this output (default: the focused one)
  --low-bandwidth    one 4:2:0 stream instead of full 4:4:4 colour
  --layout L[:V]     xkb layout (and variant) for typing; default: from macOS
  --us-keymap        use the server's default keymap
  --default-host H   use H when neither HOST nor Settings name a host
  --server-arg ARG   pass ARG to gliff-server (repeatable)
  --no-wake          do not turn the remote's screens on when connecting
  --lock-on-exit     lock the remote when the session ends (always done
                     for a private screen)
  --system-shortcuts send Command-Space, Command-Tab and other shortcuts
                     macOS keeps to the remote (needs Accessibility)
  --stats            show the statistics overlay (also in the View menu)
probe options (no window; for tests):
  --frames N         decode N pictures, then stop (default 30)
  --png FILE         save the last picture as PNG
  --move X,Y         send a pointer motion to X,Y (logical coords) after the frames
  --type TEXT        then type TEXT (a-z, 0-9, space; \\b is Backspace)
  --timeout S        give up after S seconds (default 30)
window test options:
  --quit-after S     quit S seconds after the first picture is shown
  --png FILE         with --quit-after: save what the window shows as PNG
  --overlay-png FILE with --quit-after: save the overlay (statistics) as PNG
"""

struct Args {
    var host = ""
    var probe = false
    var frames = 30
    var png: String?
    var move: (Double, Double)?
    var timeout = 30.0
    /// Settings given on the command line, over the saved ones.
    var overrides = SettingsOverrides()
    /// --server-arg values, passed on as they are.
    var extraServerArgs: [String] = []
    var defaultHost: String?
    var type: String?
    var quitAfter: Double?
    var serverBin: String?
    var selfTestInput: String?
    var selfTestSettings: String?
    var selfTestDrop: [String] = []
    var selfTestGestures = false
    var selfTestMenu = false
    var selfTestFullScreen: String?
    var selfTestAbout: String?
    var selfTestScreens = false
    var selfTestSystemKeys = false
    var noWake = false
    var stats = false
    var overlayPng: String?

    static func parse(_ argv: [String]) -> Args {
        var a = Args()
        var it = argv.makeIterator()
        func value(_ flag: String) -> String {
            guard let v = it.next() else { fail("\(flag) needs a value") }
            return v
        }
        while let arg = it.next() {
            switch arg {
            case "-h", "--help": print(usage); exit(0)
            case "--probe": a.probe = true
            case "--frames": a.frames = Int(value(arg)) ?? 30
            case "--png": a.png = value(arg)
            case "--timeout": a.timeout = Double(value(arg)) ?? 30
            case "--move":
                let parts = value(arg).split(separator: ",").compactMap { Double($0) }
                guard parts.count == 2 else { fail("--move takes X,Y") }
                a.move = (parts[0], parts[1])
            case "--type": a.type = value(arg).replacingOccurrences(of: "\\b", with: "\u{8}")
            case "--quit-after": a.quitAfter = Double(value(arg))
            case "--server-bin": a.serverBin = value(arg)
            case "--self-test-input": a.selfTestInput = value(arg)
            case "--self-test-settings": a.selfTestSettings = value(arg)
            case "--self-test-drop": a.selfTestDrop.append(value(arg))
            case "--self-test-gestures": a.selfTestGestures = true
            case "--self-test-menu": a.selfTestMenu = true
            case "--self-test-full-screen": a.selfTestFullScreen = value(arg)
            case "--self-test-about": a.selfTestAbout = value(arg)
            case "--self-test-screens": a.selfTestScreens = true
            case "--self-test-system-keys": a.selfTestSystemKeys = true
            case "--headless": a.overrides.privateScreen = true
            case "--output": a.overrides.output = value(arg)
            case "--low-bandwidth": a.overrides.lowBandwidth = true
            case "--server-arg": a.extraServerArgs.append(value(arg))
            case "--layout": a.overrides.keyboard = .layout(value(arg))
            case "--us-keymap": a.overrides.keyboard = .us
            case "--default-host": a.defaultHost = value(arg)
            case "--no-wake": a.noWake = true
            case "--lock-on-exit": a.overrides.lockOnDisconnect = true
            case "--system-shortcuts": a.overrides.sendSystemShortcuts = true
            case "--stats": a.stats = true
            case "--overlay-png": a.overlayPng = value(arg)
            default:
                if arg.hasPrefix("-psn_") { continue } // added by older Finder launches
                if arg.hasPrefix("-") { fail("unknown option \(arg)\n\n\(usage)") }
                a.overrides.host = arg
            }
        }
        // The window asks for a host when none is known; a probe cannot.
        if a.probe, (a.overrides.host ?? "").isEmpty { fail(usage) }
        return a
    }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write("gliff-mac: \(message)\n".data(using: .utf8)!)
    exit(2)
}

func log(_ message: String) {
    FileHandle.standardError.write("gliff-mac: \(message)\n".data(using: .utf8)!)
}

/// The xkb layout matching the Mac's current keyboard layout. Text Input
/// Sources may only be asked on the main thread.
func macXkbLayout() -> (String, String?)? {
    dispatchPrecondition(condition: .onQueue(.main))
    guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
          let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
    let id = Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
    guard let layout = KeyMap.xkbLayout(forInputSource: id) else {
        log("no xkb layout known for \(id); using the server's default")
        return nil
    }
    return layout
}

/// The xkb layout the settings ask for; call on the main thread.
func xkbLayout(for settings: ConnectionSettings) -> (String, String?)? {
    switch settings.keyboard {
    case .us: return nil
    case .layout: return settings.keyboard.xkb.map { ($0.layout, $0.variant) }
    case .matchMac: return macXkbLayout()
    }
}

/// The XKB keymap for `layout`, compiled on the server (slow: call off the
/// main thread); "" for the server's default.
func keymap(for settings: ConnectionSettings, layout: (String, String?)?) -> String {
    guard let (name, variant) = layout else { return "" }
    let host = settings.host
    if let text = RemoteKeymap.compile(host: host, layout: name, variant: variant) {
        log("keymap: \(name)\(variant.map { "(\($0))" } ?? "")")
        return text
    }
    if variant != nil, let text = RemoteKeymap.compile(host: host, layout: name, variant: nil) {
        log("keymap: \(name)")
        return text
    }
    log("could not compile keymap \(name) on the server; using its default")
    return ""
}

func isISOKeyboard() -> Bool {
    KBGetLayoutType(Int16(LMGetKbdType())) == kKeyboardISO
}

func options(for settings: ConnectionSettings, args: Args, keymap: String) -> SessionOptions {
    var o = SessionOptions(host: settings.host)
    o.serverArgs = settings.serverArgs + args.extraServerArgs
    o.keymap = keymap
    if let bin = args.serverBin { o.serverBin = bin }
    if settings.lowBandwidth { o.chroma = [.single420] }
    if settings.locksRemoteWhenDone { o.afterServer = Hyprland.lockScreen }
    return o
}

func writePNG(rgba: [UInt8], width: Int, height: Int, to path: String) -> Bool {
    var bytes = rgba
    guard let provider = CGDataProvider(data: Data(bytes: &bytes, count: bytes.count) as CFData),
          let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                              provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
          let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { return false }
    CGImageDestinationAddImage(dest, image, nil)
    return CGImageDestinationFinalize(dest)
}

// MARK: Probe

final class Probe: SessionDelegate {
    let args: Args
    /// A probe ignores saved settings: only its own options count.
    var settings: ConnectionSettings { args.overrides.applied(to: ConnectionSettings()) }
    let done = DispatchSemaphore(value: 0)
    let lock = NSLock()
    var last: RemotePicture?
    var count = 0
    var firstAt: Date?
    var config: StreamConfig?
    var ended: Error??
    var cursors = 0

    init(args: Args) { self.args = args }

    func session(_ session: Session, connected config: StreamConfig, headless: Bool) {
        lock.withLock { self.config = config }
        log("stream \(config.width)x\(config.height) chroma=\(config.chroma) scale=\(config.scaleMilli) "
            + "view=\(config.viewWidth)x\(config.viewHeight) pipeline=\(config.pipeline ?? "?") headless=\(headless) "
            + "streaming=\(session.streamedOutput) outputs=\(session.outputs.map { "\($0.name) \($0.width)x\($0.height)@\($0.scaleMilli)" })")
    }

    func session(_ session: Session, picture: RemotePicture) {
        let reached = lock.withLock { () -> Bool in
            last = picture
            count += 1
            if firstAt == nil { firstAt = Date() }
            return count == args.frames
        }
        if reached { done.signal() }
    }

    func session(_ session: Session, cursor: CursorImage) { lock.withLock { cursors += 1 } }

    func session(_ session: Session, ended error: Error?) {
        lock.withLock { ended = .some(error) }
        done.signal()
    }

    func run(keymap: String) -> Int32 {
        guard let converter = Converter() else { log("no Metal device"); return 1 }
        if !args.noWake {
            _ = RemoteCommand.run(host: settings.host, Hyprland.environment + "; " + Hyprland.wakeScreens)
        }
        let session = Session(options: options(for: settings, args: args, keymap: keymap))
        session.delegate = self
        let started = Date()
        do { try session.start() } catch { log("\(error)"); return 1 }
        _ = done.wait(timeout: .now() + args.timeout)
        let elapsed = Date().timeIntervalSince(started)

        if let err = lock.withLock({ ended }) {
            log("session ended early: \(err.map { "\($0)" } ?? "closed")")
            return 1
        }
        if let (x, y) = args.move {
            session.send(.pointerMotion(x: x, y: y))
            Thread.sleep(forTimeInterval: 1)
            log("moved pointer to \(x),\(y)")
        }
        if let text = args.type {
            for ch in text {
                guard let code = KeyMap.evdev(forCharacter: ch) else { log("cannot type \(ch.debugDescription)"); return 1 }
                session.send(.key(keycode: code, pressed: true))
                Thread.sleep(forTimeInterval: 0.03)
                session.send(.key(keycode: code, pressed: false))
                Thread.sleep(forTimeInterval: 0.03)
            }
            // Let the frames showing the typing arrive.
            Thread.sleep(forTimeInterval: 1.5)
            log("typed \(text.count) keys")
        }
        let (picture, frames, first, cursors) = lock.withLock { (last, count, firstAt, self.cursors) }
        let stats = session.stats
        session.stop()

        guard let picture, let first else {
            log("no picture decoded in \(Int(elapsed))s")
            return 1
        }
        let streaming = Date().timeIntervalSince(first)
        log(String(format: "decoded %d pictures, first after %.2fs, %.1f fps after that, decode %.2f ms avg, %d keyframes, %d errors, %.1f MB, %d cursor shapes, ping %@",
                   frames, first.timeIntervalSince(started), Double(frames - 1) / max(streaming, 0.001),
                   stats.decodeSeconds * 1000 / Double(max(stats.frames, 1)), stats.keyframes, stats.decodeErrors,
                   Double(stats.bytes) / 1e6, cursors, stats.rttMs.map { String(format: "%.1f ms", $0) } ?? "none"))
        if let png = args.png {
            guard let out = converter.convertToRGBA(main: picture.main, aux: picture.aux),
                  writePNG(rgba: out.rgba, width: out.width, height: out.height, to: png)
            else { log("could not write \(png)"); return 1 }
            log("saved \(out.width)x\(out.height) picture (\(picture.aux == nil ? "4:2:0" : "4:4:4")) to \(png)")
        }
        return frames >= args.frames ? 0 : 1
    }
}

// MARK: App

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation, NSMenuDelegate, SessionDelegate {
    var args: Args
    var window: NSWindow!
    var view: RemoteView!
    var session: Session?
    var keyMonitor: Any?
    var sizedToStream = false
    /// Whether the window came back at a size and place remembered for this
    /// host, which then wins over fitting it to the stream.
    var restoredFrame = false
    /// That remembered frame, read before anything (such as a tiling window
    /// manager) moves the new window.
    var savedFrame: NSRect?
    /// What this window connects to: saved settings, with command-line
    /// options over them until settings are saved.
    var settings = ConnectionSettings()
    var headless: Bool { settings.privateScreen }
    var settingsWindow: SettingsWindow?
    var connectGeneration = 0
    var resizeWork: DispatchWorkItem?
    let clipboard = ClipboardBridge()
    var keymapText = ""
    /// Whether any session has streamed: before that, a failure is a setup
    /// problem worth reporting; after it, a dropped link is retried.
    var everConnected = false
    var reconnectAttempt = 0
    /// Whether any session in this run has streamed. Until then a failure
    /// quits; after it, the window stays open, disconnected.
    var everStreamed = false
    var quitting = false
    /// The session whose clipboard is attached, so a repeated StreamConfig
    /// does not attach it twice.
    weak var attached: Session?
    var titleBase = ""
    /// For Hyprland actions gliff's protocol has no message for.
    var shell = RemoteShell(host: "")
    let overlay = StatusOverlay(frame: .zero)
    var statsMeter = StatsMeter()
    var statsTimer: Timer?
    var statsItem: NSMenuItem?
    var streamSummary = ""
    /// Shown when chosen in the View menu (remembered) or for this run
    /// with --stats.
    lazy var gestures = GestureMapper { [weak self] command in self?.shell.run(command) }
    var gesturesItem: NSMenuItem?
    /// Trackpad gestures drive Hyprland unless turned off in the View menu.
    var gesturesOn: Bool {
        get { !UserDefaults.standard.bool(forKey: "gesturesOff") }
        set {
            UserDefaults.standard.set(!newValue, forKey: "gesturesOff")
            updateGestures()
        }
    }

    func updateGestures() {
        gesturesItem?.state = gesturesOn ? .on : .off
        view.gestures = gesturesOn ? gestures : nil
        if !gesturesOn { gestures.resetZoom() }
    }

    @objc func toggleGestures(_ sender: Any?) { gesturesOn.toggle() }

    var showStats: Bool {
        get { args.stats || UserDefaults.standard.bool(forKey: "showStats") }
        set {
            args.stats = false
            UserDefaults.standard.set(newValue, forKey: "showStats")
        }
    }

    init(args: Args) { self.args = args }

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        var saved = ConnectionSettings.load(from: .standard)
        // A host built into the app (make-app.sh HOST) is a default too.
        let bundleHost = Bundle.main.object(forInfoDictionaryKey: "GliffDefaultHost") as? String
        if saved.host.isEmpty, let host = args.defaultHost ?? bundleHost.flatMap({ $0.isEmpty ? nil : $0 }) { saved.host = host }
        settings = args.overrides.applied(to: saved)
        if settings.host.isEmpty {
            NSApp.activate(ignoringOtherApps: true)
            guard let host = askForHost() else { NSApp.terminate(nil); return }
            settings.host = host
        }
        shell = RemoteShell(host: settings.host)
        guard let converter = Converter(), let view = RemoteView(converter: converter) else {
            alert("This Mac has no usable Metal device.")
            NSApp.terminate(nil)
            return
        }
        self.view = view
        view.onReleaseChanged = { [weak self] in
            guard let self else { return }
            self.setTitle(self.titleBase)
            if !view.released { self.sendLocks() }
        }
        view.onDropFiles = { [weak self] urls in self?.upload(urls) }
        updateGestures()
        view.iso = isISOKeyboard()
        view.headless = headless
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        titleBase = "\(settings.host) — connecting…"
        window.title = titleBase
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.contentView = view
        overlay.frame = view.bounds
        view.addSubview(overlay)
        overlay.bannerText = "Connecting to \(settings.host)…"
        updateStatsTimer()
        window.delegate = self
        window.acceptsMouseMovedEvents = true
        window.center()
        restoreFrame()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        NSApp.activate(ignoringOtherApps: true)

        if let dir = args.selfTestInput {
            view.onFirstPicture = { [weak self] in
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.runInputSelfTest(dir: dir) }
            }
        }

        if let dir = args.selfTestSettings {
            view.onFirstPicture = { [weak self] in
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.runSettingsSelfTest(dir: dir) }
            }
        }

        if !args.selfTestDrop.isEmpty {
            view.onFirstPicture = { [weak self] in
                guard let self else { return }
                log("drop self-test: dropping \(self.args.selfTestDrop.count) item(s)")
                self.view.onDropFiles?(self.args.selfTestDrop.map { URL(fileURLWithPath: $0) })
            }
        }

        if args.selfTestGestures {
            view.onFirstPicture = { [weak self] in self?.runGestureSelfTest() }
        }

        if args.selfTestSystemKeys {
            view.onFirstPicture = { [weak self] in
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.runSystemKeysSelfTest() }
            }
        }

        if args.selfTestScreens {
            view.onFirstPicture = { [weak self] in
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self?.runScreensSelfTest() }
            }
        }

        if let dir = args.selfTestAbout {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.runAboutSelfTest(dir: dir) }
        }

        if let dir = args.selfTestFullScreen {
            view.onFirstPicture = { [weak self] in
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.runFullScreenSelfTest(dir: dir) }
            }
        }

        if args.selfTestMenu {
            view.onFirstPicture = { [weak self] in
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.runMenuSelfTest() }
            }
        }

        if let seconds = args.quitAfter {
            view.onFirstPicture = { [weak self] in
                log("first picture shown in a \(Int(view.bounds.width))x\(Int(view.bounds.height))pt window")
                DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
                    if let self, let path = self.args.overlayPng {
                        let ok = (try? self.overlay.pngSnapshot()?.write(to: URL(fileURLWithPath: path))) != nil
                        log(ok ? "saved overlay to \(path)" : "could not write \(path)")
                    }
                    guard let self, let png = self.args.png else { NSApp.terminate(nil); return }
                    self.view.snapshotRequest = { w, h, rgba in
                        log(writePNG(rgba: rgba, width: w, height: h, to: png) ? "saved window (\(w)x\(h) px) to \(png)" : "could not write \(png)")
                        NSApp.terminate(nil)
                    }
                    self.view.needsDisplay = true
                }
            }
        }

        // Every key goes to the remote while the window is key, including
        // Command shortcuts, which AppKit would otherwise swallow (and whose
        // key-up it never delivers to the view).
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            return self.routeKey(event) ? nil : event
        }
        updateSystemKeyTap()

        startConnecting()
    }

    /// Where a key goes: a shortcut the Mac keeps, else the remote while it
    /// has the keyboard. True when the key was used.
    func routeKey(_ event: NSEvent) -> Bool {
        handleLocalShortcut(event) || view.handleKey(event)
    }

    /// The key of a shortcut the Mac kept that is still down: its key-up is
    /// the Mac's too.
    var localShortcutKey: UInt16?

    /// Control-Command-F toggles full screen and Command-Q quits, even while
    /// the remote has the keyboard. (The remote does see Control and Command
    /// go down and up, as it does for any shortcut.)
    func handleLocalShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.rawValue
        switch event.type {
        case .keyDown where KeyMap.isFullScreenHotkey(keyCode: event.keyCode, modifierFlags: flags):
            if !event.isARepeat { window.toggleFullScreen(nil) }
            localShortcutKey = event.keyCode
            return true
        case .keyDown where KeyMap.isQuitHotkey(keyCode: event.keyCode, modifierFlags: flags):
            localShortcutKey = event.keyCode
            // Not from inside the event tap's callback.
            DispatchQueue.main.async { NSApp.terminate(nil) }
            return true
        case .keyUp where event.keyCode == localShortcutKey:
            localShortcutKey = nil
            return true
        default:
            return false
        }
    }

    // MARK: System shortcuts

    /// Takes keys before macOS does, while the setting is on.
    var systemKeyTap: SystemKeyTap?
    var askedForAccessibility = false
    /// For the self-test: what the tap did with each key.
    var tapLog: [String]?

    /// Whether the tap takes keys now: only while this window has the
    /// keyboard and the remote has it, so Shift+Esc gives Command-Tab back.
    var takesSystemKeys: Bool {
        NSApp.isActive && window.isKeyWindow && !view.released && view.session != nil
    }

    /// Start or stop the tap to match the setting. Without permission,
    /// asks for it once and tries again when the app is next activated.
    func updateSystemKeyTap() {
        guard settings.sendSystemShortcuts else {
            if systemKeyTap != nil { log("system shortcuts stay on the Mac") }
            systemKeyTap?.stop()
            systemKeyTap = nil
            return
        }
        guard systemKeyTap == nil else { return }
        systemKeyTap = SystemKeyTap(isActive: { [weak self] in self?.takesSystemKeys ?? false }) { [weak self] event in
            guard let self else { return false }
            let used = self.routeKey(event)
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
        if window != nil { updateSystemKeyTap() }
    }

    /// Remembered per host, and separately for a private screen, whose
    /// window size is the remote's size.
    func restoreFrame() {
        let frameName = "gliff-mac \(settings.host)" + (headless ? " private" : "")
        // Stop saving under the old name first, or loading the new frame
        // would be saved as the old one.
        window.setFrameAutosaveName("")
        restoredFrame = window.setFrameUsingName(frameName)
        savedFrame = restoredFrame ? window.frame : nil
        window.setFrameAutosaveName(frameName)
        log("window: \(restoredFrame ? "restored" : "new") at \(describe(window.frame))")
    }

    /// Compile the keymap (on the server, so off the main thread), then
    /// connect. `generation` drops the result if settings changed meanwhile.
    func startConnecting() {
        connectGeneration += 1
        let generation = connectGeneration
        let settings = self.settings
        let layout = xkbLayout(for: settings)
        DispatchQueue.global(qos: .userInitiated).async {
            let km = keymap(for: settings, layout: layout)
            DispatchQueue.main.async {
                guard generation == self.connectGeneration, !self.quitting else { return }
                self.connect(keymap: km)
            }
        }
    }

    func connect(keymap: String) {
        keymapText = keymap
        // A screen that powered off would otherwise stream black.
        if !args.noWake { shell.run(Hyprland.wakeScreens) }
        let s = Session(options: options(for: settings, args: args, keymap: keymap))
        s.delegate = self
        session = s
        view.session = s
        do { try s.start() } catch {
            alert("\(error)")
            NSApp.terminate(nil)
        }
    }

    /// Try again after a dropped connection, backing off to 30 seconds.
    /// A reconnect, disconnect or settings change since it was scheduled
    /// (`connectGeneration` moved on) cancels it.
    func scheduleReconnect(after error: Error?) {
        let delay = min(30.0, pow(2.0, Double(reconnectAttempt)))
        reconnectAttempt += 1
        let generation = connectGeneration
        log("connection lost (\(error.map { "\($0)" } ?? "closed")); reconnecting in \(Int(delay))s")
        setTitle("\(settings.host) — reconnecting…")
        countDownReconnect(at: Date().addingTimeInterval(delay), generation: generation)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.quitting, generation == self.connectGeneration else { return }
            self.overlay.bannerText = "Reconnecting to \(self.settings.host)…"
            self.connect(keymap: self.keymapText)
        }
    }

    // MARK: Settings self-test

    /// Drives the settings window as a user would: low bandwidth, then a
    /// private screen, each saved (which reconnects), then the original
    /// settings back. Logs what each connection streams.
    func runSettingsSelfTest(dir: String) {
        let original = settings
        func report(_ what: String) {
            let c = session?.config
            log("settings self-test: \(what): host=\(settings.host) private=\(settings.privateScreen) "
                + "stream=\(c.map { "\($0.width)x\($0.height) \($0.chroma)" } ?? "none") headless=\(headless)")
        }
        var steps: [(String, () -> Void)] = [
            ("open settings", {
                self.showSettings(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    let ok = (try? self.settingsWindow?.pngSnapshot()?.write(to: URL(fileURLWithPath: "\(dir)/settings.png"))) != nil
                    log("settings self-test: \(ok ? "saved" : "could not save") \(dir)/settings.png")
                }
            }),
            ("choose low bandwidth and save", {
                guard let w = self.settingsWindow else { return }
                w.quality.selectItem(at: SettingsWindow.QualityChoice.low.rawValue)
                w.save(nil)
            }),
            ("check", { report("after low bandwidth") }),
            ("choose a private screen and save", {
                guard let w = self.settingsWindow else { return }
                self.showSettings(nil)
                w.screen.selectItem(at: SettingsWindow.ScreenChoice.privateScreen.rawValue)
                w.save(nil)
            }),
            ("check", { report("after private screen") }),
            ("restore the original settings", { self.apply(original) }),
            ("check", { report("restored") }),
            ("done", { NSApp.terminate(nil) }),
        ]
        steps.reverse()
        func next() {
            guard let (name, step) = steps.popLast() else { return }
            log("settings self-test: \(name)")
            step()
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { next() }
        }
        next()
    }

    // MARK: Screen menu

    /// The remote's screens, fetched over ssh after each connection; nil
    /// until then.
    var screens: [RemoteScreen]?
    var screenMenu: NSMenu?

    /// Refresh `screens` in the background.
    func fetchScreens() {
        let host = settings.host
        DispatchQueue.global(qos: .utility).async {
            let found = RemoteScreens.fetch(host: host)
            DispatchQueue.main.async {
                guard host == self.settings.host, let found else { return }
                if found != self.screens { log("remote screens: \(found.map(\.title).joined(separator: "; "))") }
                self.screens = found
            }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === screenMenu else { return }
        menu.removeAllItems()
        let items = ScreenMenu.items(screens: screens, settings: settings)
        for entry in items {
            if entry.choice == .privateScreen { menu.addItem(.separator()) }
            let item = menu.addItem(withTitle: entry.title, action: #selector(chooseScreen(_:)), keyEquivalent: "")
            item.target = self
            item.state = entry.checked ? .on : .off
            item.representedObject = entry.title
        }
        if screens == nil {
            let note = menu.insertItem(withTitle: "Listing screens…", action: nil, keyEquivalent: "", at: 1)
            note.isEnabled = false
        }
        // For the next time it opens: screens come and go.
        fetchScreens()
    }

    @objc func chooseScreen(_ sender: NSMenuItem) {
        let items = ScreenMenu.items(screens: screens, settings: settings)
        guard let entry = items.first(where: { $0.title == sender.representedObject as? String }) else { return }
        log("screen chosen: \(entry.title)")
        apply(entry.choice.applied(to: settings))
    }

    /// Picks each screen from the Screen menu as a user would and logs
    /// what streams: another screen by name, then the focused one; then
    /// puts the settings back.
    // MARK: System shortcuts self-test

    /// Presses Command-Space and Command-Tab as the keyboard would, through
    /// the system, and checks the remote got them: this app stays in front
    /// and Spotlight stays shut. Escape then closes whatever Super+Space
    /// opened on the remote, and Command-Q should quit.
    func runSystemKeysSelfTest() {
        log("system-keys self-test: allowed=\(SystemKeyTap.isAllowed) tap=\(systemKeyTap != nil) active=\(takesSystemKeys)")
        guard systemKeyTap != nil else { NSApp.terminate(nil); return }
        tapLog = []
        func spotlightWindows() -> Int {
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
            return list.filter { ($0[kCGWindowOwnerName as String] as? String) == "Spotlight" }.count
        }
        let source = CGEventSource(stateID: .hidSystemState)
        func press(_ key: CGKeyCode, command: Bool = true) {
            let cmd: CGKeyCode = 0x37
            var events: [CGEvent] = []
            if command { events.append(CGEvent(keyboardEventSource: source, virtualKey: cmd, keyDown: true)!) }
            events.append(CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true)!)
            events.append(CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)!)
            if command { events.append(CGEvent(keyboardEventSource: source, virtualKey: cmd, keyDown: false)!) }
            tapLog?.append("|press \(key)|")
            for (i, e) in events.enumerated() {
                e.flags = command && i < events.count - 1 ? .maskCommand : []
                e.post(tap: .cghidEventTap)
            }
        }
        let spotlightBefore = spotlightWindows()
        let me = NSRunningApplication.current
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        func report(_ what: String) {
            let front = NSWorkspace.shared.frontmostApplication
            log("system-keys self-test: after \(what): front=\(front == me ? "gliff-mac" : front?.localizedName ?? "none") "
                + "spotlightWindows=\(spotlightWindows()) (before \(spotlightBefore)) tap=[\(tapLog!.joined(separator: ", "))]")
            tapLog = []
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { press(0x31) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            report("Command-Space")
            press(0x35, command: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                report("Escape")
                press(0x30)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    report("Command-Tab")
                    log("system-keys self-test: press Command-Q")
                    press(0x0C)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                        log("system-keys self-test: Command-Q did not quit")
                        NSApp.terminate(nil)
                    }
                }
            }
        }
    }

    func runScreensSelfTest() {
        let original = settings
        guard let menu = screenMenu else { return }
        func open() -> [NSMenuItem] {
            menuNeedsUpdate(menu)
            return menu.items.filter { $0.action != nil }
        }
        func choose(_ item: NSMenuItem?) {
            guard let item, let i = menu.items.firstIndex(of: item) else { log("screens self-test: nothing to choose"); return }
            log("screens self-test: choose \(item.title)")
            menu.performActionForItem(at: i)
        }
        func report(_ what: String) {
            log("screens self-test: \(what): streaming \(session?.streamedOutput ?? "nothing") "
                + "(\(session?.config.map { "\($0.width)x\($0.height)" } ?? "-")), ticked: \(open().filter { $0.state == .on }.map(\.title))")
        }
        var steps: [(() -> Void, Double)] = [
            ({ log("screens self-test: menu: \(open().map { ($0.state == .on ? "✓ " : "  ") + $0.title })") }, 0),
            ({ choose(open().first { $0.state == .off && $0.title.contains("·") && !$0.title.hasPrefix(self.session?.streamedOutput ?? "-") }) }, 6),
            ({ report("after choosing another screen") }, 0),
            ({ choose(open().first { $0.title.hasPrefix("Focused Screen") }) }, 6),
            ({ report("after choosing the focused screen") }, 0),
            ({ self.apply(original); NSApp.terminate(nil) }, 0),
        ]
        steps.reverse()
        func next() {
            guard let (step, wait) = steps.popLast() else { return }
            step()
            DispatchQueue.main.asyncAfter(deadline: .now() + max(wait, 0.2)) { next() }
        }
        next()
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

    /// Opens the About box, logs what it says and saves it as an image.
    func runAboutSelfTest(dir: String) {
        showAbout(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            guard let panel = NSApp.windows.first(where: { $0 !== self.window && $0 !== self.settingsWindow?.window && $0.isVisible }),
                  let view = panel.contentView else {
                log("about self-test: no About box")
                NSApp.terminate(nil)
                return
            }
            func texts(_ v: NSView) -> [String] {
                var found: [String] = []
                if let f = v as? NSTextField, !f.stringValue.isEmpty { found.append(f.stringValue) }
                if let t = v as? NSTextView { found.append(t.string) }
                return found + v.subviews.flatMap(texts)
            }
            log("about self-test: says \(texts(view).map { $0.replacingOccurrences(of: "\n", with: " / ") })")
            if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                let path = "\(dir)/about.png"
                let ok = (try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))) != nil
                log("about self-test: \(ok ? "saved" : "could not save") \(path)")
            }
            NSApp.terminate(nil)
        }
    }

    // MARK: Full-screen self-test

    /// Presses Control-Command-F as the keyboard would (while the remote has
    /// it), checks the window went full screen and saves what it shows,
    /// then presses it again to come back.
    func runFullScreenSelfTest(dir: String) {
        let w = window!
        func press() {
            for down in [true, false] {
                let e = NSEvent.keyEvent(with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: [.control, .command],
                                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                                         characters: "\u{6}", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 0x03)!
                NSApp.postEvent(e, atStart: false)
            }
        }
        func report(_ what: String) {
            let c = session?.config
            log("full-screen self-test: \(what): fullScreen=\(w.styleMask.contains(.fullScreen)) "
                + "view=\(Int(view.bounds.width))x\(Int(view.bounds.height))pt screen=\(Int(w.screen?.frame.width ?? 0))x\(Int(w.screen?.frame.height ?? 0))pt "
                + "stream=\(c.map { "\($0.width)x\($0.height)" } ?? "none") captured=\(!view.released)")
        }
        report("before")
        log("full-screen self-test: press Control-Command-F")
        press()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            report("after the first press")
            let png = "\(dir)/full-screen.png"
            self.view.snapshotRequest = { width, height, rgba in
                log(writePNG(rgba: rgba, width: width, height: height, to: png) ? "full-screen self-test: saved \(png) (\(width)x\(height) px)" : "could not write \(png)")
                log("full-screen self-test: press Control-Command-F again")
                press()
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    report("after the second press")
                    NSApp.terminate(nil)
                }
            }
            self.view.needsDisplay = true
        }
    }

    // MARK: Menu self-test

    /// Uses the Connection menu as a user would: Disconnect, Reconnect,
    /// then Switch Host (to the same host), checking the connection after
    /// each.
    func runMenuSelfTest() {
        guard let connection = NSApp.mainMenu?.item(at: 1)?.submenu else {
            log("menu self-test: no Connection menu")
            NSApp.terminate(nil)
            return
        }
        func choose(_ title: String) {
            let i = connection.indexOfItem(withTitle: title)
            connection.update()
            let enabled = i >= 0 && connection.item(at: i)!.isEnabled
            log("menu self-test: choose \(title) (enabled: \(enabled))")
            if enabled { connection.performActionForItem(at: i) }
        }
        func report(_ what: String) {
            log("menu self-test: \(what): title=\"\(window.title)\" connected=\(attached != nil) "
                + "banner=\"\(overlay.bannerText ?? "")\"")
        }
        // Each step, then how long to wait before the next.
        var steps: [(() -> Void, Double)] = [
            ({ choose("Disconnect") }, 2),
            ({ report("after disconnect") }, 0),
            ({ choose("Disconnect") }, 0),
            ({ choose("Reconnect") }, 5),
            ({ report("after reconnect") }, 0),
            ({ self.switchHost(to: self.settings.host) }, 5),
            ({ report("after switching host") }, 0),
            ({ NSApp.terminate(nil) }, 0),
        ]
        steps.reverse()
        func next() {
            guard let (step, wait) = steps.popLast() else { return }
            step()
            DispatchQueue.main.asyncAfter(deadline: .now() + max(wait, 0.2)) { next() }
        }
        next()
    }

    // MARK: Gesture self-test

    /// Feeds the gesture mapper as the trackpad would and reads back what
    /// Hyprland did: zoom after a pinch, double-tap and reset; the
    /// workspace after a swipe each way.
    func runGestureSelfTest() {
        let host = settings.host
        func remote(_ what: String) -> String {
            let r = RemoteCommand.run(host: host, Hyprland.environment
                + "; hyprctl getoption cursor:zoom_factor | head -1; hyprctl activeworkspace | head -1")
            let out = r.output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " | ")
            log("gesture self-test: \(what): \(out)")
            return out
        }
        DispatchQueue.global().async {
            _ = remote("before")
            DispatchQueue.main.sync {
                let t = ProcessInfo.processInfo.systemUptime
                for i in 0..<12 { self.view.gestures?.pinch(0.06, at: t + Double(i) * 0.01, ended: false) }
                self.view.gestures?.pinch(0, at: t + 0.2, ended: true)
            }
            Thread.sleep(forTimeInterval: 1)
            _ = remote("after pinching out ~2x (mapper zoom \(String(format: "%.3f", self.gestures.zoom)))")
            DispatchQueue.main.sync { self.view.gestures?.toggleZoom(at: ProcessInfo.processInfo.systemUptime) }
            Thread.sleep(forTimeInterval: 1)
            _ = remote("after a double-tap")
            DispatchQueue.main.sync { self.view.gestures?.swipe(deltaX: 1, deltaY: 0) }
            Thread.sleep(forTimeInterval: 1)
            _ = remote("after swiping left")
            DispatchQueue.main.sync { self.view.gestures?.swipe(deltaX: -1, deltaY: 0) }
            Thread.sleep(forTimeInterval: 1)
            _ = remote("after swiping right")
            DispatchQueue.main.sync { self.view.gestures?.toggleZoom(at: ProcessInfo.processInfo.systemUptime) }
            Thread.sleep(forTimeInterval: 1)
            _ = remote("zoomed in again before quitting")
            DispatchQueue.main.sync { NSApp.terminate(nil) }
        }
    }

    // MARK: Input self-test

    /// Posts real AppKit key and mouse events into this window, so they take
    /// the same path as typing does, and saves what the window shows after
    /// each step into `dir`. Meant for an unattended lock screen: it types
    /// three letters, releases the keyboard with Shift+Escape, types one more
    /// (which must not arrive), clicks to recapture, then clears the field.
    /// It never presses Return.
    func runInputSelfTest(dir: String) {
        var steps: [(String, () -> Void)] = []
        let w = window!
        func key(_ code: UInt16, _ down: Bool, _ flags: NSEvent.ModifierFlags = [], type: NSEvent.EventType? = nil) {
            let t = type ?? (down ? .keyDown : .keyUp)
            let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: w.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                                     isARepeat: false, keyCode: code)!
            NSApp.postEvent(e, atStart: false)
        }
        func tap(_ code: UInt16) { key(code, true); key(code, false) }
        func click() {
            let r = view.convert(view.pictureRect, to: nil)
            let p = NSPoint(x: r.midX, y: r.minY + r.height * 0.75)
            for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                NSApp.postEvent(e, atStart: false)
            }
        }
        func snap(_ name: String) {
            view.snapshotRequest = { width, height, rgba in
                let path = "\(dir)/\(name).png"
                _ = writePNG(rgba: rgba, width: width, height: height, to: path)
                log("self-test: saved \(path)")
            }
            view.needsDisplay = true
        }
        let shiftDown = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.shift.rawValue | 0x2)
        steps.append(("type a b c", { tap(0x00); tap(0x0B); tap(0x08) }))
        steps.append(("snapshot", { snap("1-typed-abc") }))
        steps.append(("Shift+Escape", {
            key(0x38, true, shiftDown, type: .flagsChanged)
            key(0x35, true, .shift)
            key(0x35, false, .shift)
            key(0x38, false, [], type: .flagsChanged)
        }))
        steps.append(("check released", { log("self-test: released=\(self.view.released) title=\"\(w.title)\"") }))
        steps.append(("type d while released", { tap(0x02) }))
        steps.append(("snapshot", { snap("2-after-release") }))
        steps.append(("click to recapture", { click() }))
        steps.append(("check captured", { log("self-test: released=\(self.view.released) title=\"\(w.title)\"") }))
        steps.append(("Backspace x5", { for _ in 0..<5 { tap(0x33) } }))
        steps.append(("snapshot", { snap("3-cleared") }))
        steps.append(("done", { NSApp.terminate(nil) }))
        func run(_ i: Int) {
            guard i < steps.count else { return }
            log("self-test: \(steps[i].0)")
            steps[i].1()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { run(i + 1) }
        }
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        run(0)
    }

    /// "Connection lost", counting down to the next attempt.
    func countDownReconnect(at deadline: Date, generation: Int) {
        let left = Int(deadline.timeIntervalSinceNow.rounded(.up))
        guard left > 0, attached == nil, !quitting, generation == connectGeneration else { return }
        overlay.bannerText = "Connection lost — reconnecting in \(left)s"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.countDownReconnect(at: deadline, generation: generation)
        }
    }

    // MARK: Dropped files

    var uploading = false

    /// Copy dropped files into the remote's Downloads, saying how it goes
    /// in the banner. One batch at a time.
    func upload(_ urls: [URL]) {
        guard !uploading else {
            flash("Still uploading — drop again when it finishes")
            return
        }
        uploading = true
        let host = settings.host
        let what = urls.count == 1 ? "“\(urls[0].lastPathComponent)”" : "\(urls.count) items"
        overlay.bannerText = "Uploading \(what) to ~/Downloads…"
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Upload.run(urls, host: host) { i, name in
                guard urls.count > 1 else { return }
                DispatchQueue.main.async { self.overlay.bannerText = "Uploading \(i + 1) of \(urls.count): \(name)…" }
            }
            DispatchQueue.main.async {
                self.uploading = false
                let ok = urls.count - result.failed.count
                for (url, name) in zip(urls, result.remoteNames) where !result.failed.contains(url.lastPathComponent) {
                    log("uploaded \(url.path) to \(host):Downloads/\(name)")
                }
                if result.failed.isEmpty {
                    self.flash(urls.count == 1 ? "Uploaded to ~/Downloads/\(result.remoteNames[0])" : "Uploaded \(ok) items to ~/Downloads")
                } else {
                    log("upload failed for: \(result.failed.joined(separator: ", "))")
                    self.flash("Could not upload \(result.failed.joined(separator: ", "))", seconds: 6)
                }
                if !self.args.selfTestDrop.isEmpty {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { NSApp.terminate(nil) }
                }
            }
        }
    }

    /// A banner that goes away by itself, unless something else replaced it.
    func flash(_ text: String, seconds: Double = 3) {
        overlay.bannerText = text
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            if self?.overlay.bannerText == text { self?.overlay.bannerText = nil }
        }
    }

    // MARK: Settings

    @objc func showSettings(_ sender: Any?) {
        let w = settingsWindow ?? SettingsWindow { [weak self] new in self?.apply(new) }
        settingsWindow = w
        w.show(settings)
    }

    /// Save new settings and, if they change the connection, reconnect with
    /// them. Command-line options stop applying once settings are saved.
    func apply(_ new: ConnectionSettings) {
        new.save(to: .standard)
        args.overrides = SettingsOverrides()
        defer { updateSystemKeyTap() }
        guard new.needsReconnect(from: settings) else { settings = new; return }
        log("settings changed; reconnecting to \(new.host)")
        restart(with: new)
    }

    /// Drop the current session and connect afresh with `new`.
    func restart(with new: ConnectionSettings) {
        endSession()
        if new.host != settings.host {
            screens = nil
            gestures.resetZoom()
            shell.close()
            shell = RemoteShell(host: new.host)
        }
        let frameChanged = new.host != settings.host || new.privateScreen != settings.privateScreen
        settings = new
        disconnected = false
        everConnected = false
        reconnectAttempt = 0
        sizedToStream = false
        view.headless = headless
        if frameChanged { restoreFrame() }
        setTitle("\(settings.host) — connecting…")
        overlay.bannerText = "Connecting to \(settings.host)…"
        startConnecting()
    }

    /// Stop the current session, if any, so that its end is not reported
    /// or retried, and cancel any reconnect waiting to happen.
    func endSession() {
        connectGeneration += 1
        let old = session
        session = nil
        view.session = nil
        attached = nil
        clipboard.detach()
        view.releaseAll()
        old?.stop()
    }

    // MARK: Connection menu

    /// After Disconnect, until Reconnect or another host.
    var disconnected = false

    @objc func reconnect(_ sender: Any?) {
        log("reconnecting to \(settings.host)")
        restart(with: settings)
    }

    @objc func disconnect(_ sender: Any?) {
        guard !disconnected else { return }
        log("disconnecting from \(settings.host)")
        endSession()
        disconnected = true
        streamSummary = ""
        setTitle("\(settings.host) — disconnected")
        overlay.bannerText = "Disconnected — choose Connection ▸ Reconnect"
    }

    @objc func switchHost(_ sender: Any?) {
        guard let host = askForHost(current: settings.host, cancelTitle: "Cancel") else { return }
        switchHost(to: host)
    }

    /// Connect to `host` with the other settings unchanged.
    func switchHost(to host: String) {
        var new = settings
        new.host = host
        log("switching to \(host)")
        restart(with: new)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(disconnect(_:)): return !disconnected
        default: return true
        }
    }

    // MARK: Statistics

    @objc func toggleStats(_ sender: Any?) {
        showStats.toggle()
        updateStatsTimer()
    }

    func updateStatsTimer() {
        statsItem?.state = showStats ? .on : .off
        statsTimer?.invalidate()
        statsTimer = nil
        statsMeter.reset()
        overlay.statsText = nil
        guard showStats else { return }
        overlay.statsText = streamSummary.isEmpty ? "waiting for the stream…" : streamSummary
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refreshStats() }
    }

    func refreshStats() {
        guard let session, attached === session else {
            statsMeter.reset()
            return
        }
        guard let reading = statsMeter.update(session.stats, at: ProcessInfo.processInfo.systemUptime) else { return }
        let text = ([streamSummary] + reading.lines).joined(separator: "\n")
        overlay.statsText = text
        debugLog("stats: \(text.replacingOccurrences(of: "\n", with: " | "))")
    }

    func setTitle(_ base: String) {
        titleBase = base
        window.title = base + (view.released ? " · keyboard released (click to capture)" : "")
    }

    /// The remote's virtual keyboard starts with no locks: hand it the
    /// Mac's Caps Lock. A Mac keypad always types digits, so Num Lock is on.
    func sendLocks() {
        session?.send(.locks(caps: NSEvent.modifierFlags.contains(.capsLock), num: true))
    }

    /// Ask which machine to show, offering `current` (by default the last
    /// one). The answer is saved as the host to use from now on.
    func askForHost(current: String? = nil, cancelTitle: String = "Quit") -> String? {
        let a = NSAlert()
        a.messageText = "Connect to a Hyprland machine"
        a.informativeText = "An ssh host or alias (such as user@host) that has gliff-server installed."
        a.addButton(withTitle: "Connect")
        a.addButton(withTitle: cancelTitle)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = current ?? ConnectionSettings.load(from: .standard).host
        field.placeholderString = "user@host"
        a.accessoryView = field
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let host = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard ConnectionSettings.isValidHost(host) else { return nil }
        var saved = ConnectionSettings.load(from: .standard)
        saved.host = host
        saved.save(to: .standard)
        return host
    }

    func buildMenu() {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        menu.addItem(appItem)
        // While the window has the keyboard, shortcuts go to the remote: these
        // work once it is released (Shift-Esc), or from the menu bar.
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About gliff-mac", action: #selector(showAbout(_:)), keyEquivalent: "").target = self
        appMenu.addItem(.separator())
        let settingsItem = appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings(_:)), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide gliff-mac", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit gliff-mac", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        let connectionItem = NSMenuItem()
        menu.addItem(connectionItem)
        let connectionMenu = NSMenu(title: "Connection")
        for (title, action, key) in [("Reconnect", #selector(reconnect(_:)), "r"),
                                     ("Disconnect", #selector(disconnect(_:)), ""),
                                     ("Switch Host…", #selector(switchHost(_:)), "")] {
            connectionMenu.addItem(withTitle: title, action: action, keyEquivalent: key).target = self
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
        let stats = viewMenu.addItem(withTitle: "Show Statistics", action: #selector(toggleStats(_:)), keyEquivalent: "")
        stats.target = self
        statsItem = stats
        let gestureItem = viewMenu.addItem(withTitle: "Trackpad Gestures", action: #selector(toggleGestures(_:)), keyEquivalent: "")
        gestureItem.target = self
        gesturesItem = gestureItem
        viewItem.submenu = viewMenu
        NSApp.mainMenu = menu
    }

    func alert(_ text: String) {
        let a = NSAlert()
        a.messageText = "gliff-mac"
        a.informativeText = text
        a.runModal()
    }

    // SessionDelegate (session thread)

    func session(_ session: Session, connected config: StreamConfig, headless: Bool) {
        DispatchQueue.main.async {
            guard session === self.session else { return }
            if self.attached !== session {
                self.attached = session
                self.everConnected = true
                self.everStreamed = true
                self.reconnectAttempt = 0
                self.fetchScreens()
                self.clipboard.attach(session.clipboard)
                if self.window.isKeyWindow { self.sendLocks() }
                log("connected: \(config.width)x\(config.height) \(config.chroma), lock sync: \(session.supportsLocks)"
                    + (self.settings.locksRemoteWhenDone ? "; the remote locks when this session ends" : ""))
            }
            self.view.setConfig(config)
            self.overlay.bannerText = nil
            let mode = config.chroma == .dual420 ? "4:4:4" : "4:2:0"
            self.streamSummary = "\(config.width)×\(config.height) \(mode)" + (config.pipeline.map { " · \($0) encoder" } ?? "")
            self.setTitle("\(self.settings.host) — \(config.width)×\(config.height) \(mode)"
                + (headless ? " · private screen" : ""))
            if !self.headless, !self.sizedToStream {
                self.sizedToStream = true
                self.fitWindowToStream(config)
            }
            if self.headless { self.sendResize() }
        }
    }

    func session(_ session: Session, picture: RemotePicture) { view.show(picture) }

    func session(_ session: Session, cursor: CursorImage) {
        DispatchQueue.main.async { self.view.setCursor(cursor) }
    }

    func session(_ session: Session, cursorVisible: Bool) {
        // As in gliff's client: the pointer stays local, so its position and
        // visibility reports need no action.
    }

    func session(_ session: Session, ended error: Error?) {
        DispatchQueue.main.async {
            guard session === self.session, !self.quitting else { return }
            self.attached = nil
            self.clipboard.detach()
            self.view.releaseAll()
            if self.everConnected, shouldReconnect(after: error) {
                self.scheduleReconnect(after: error)
                return
            }
            if case let SessionError.server(code, _)? = error, code == errorEndedByHost {
                log("the host ended the session")
                self.alert("\(self.settings.host) ended the session.")
            } else if let error {
                log("session ended: \(error)")
                self.alert(self.everConnected ? "The session ended: \(error)"
                    : "Could not connect to \(self.settings.host): \(error)\n\nCheck that ssh \(self.settings.host) works and that gliff-server is installed there.")
            }
            if self.everStreamed {
                self.disconnect(nil)
            } else {
                NSApp.terminate(nil)
            }
        }
    }

    /// Size a mirror window to the stream: the first time, at one stream
    /// pixel per screen pixel when it fits; after that, the remembered size
    /// and place, reshaped if the remote's resolution changed.
    func fitWindowToStream(_ c: StreamConfig) {
        guard let screen = window.screen ?? NSScreen.main else { return }
        let stream = CGSize(width: Double(c.viewWidth), height: Double(c.viewHeight))
        let room = window.contentRect(forFrameRect: screen.visibleFrame).size
        if restoredFrame, let savedFrame {
            let saved = window.contentRect(forFrameRect: savedFrame)
            let size = WindowFit.restoredContentSize(saved: saved.size, stream: stream, room: room)
            // Keep the top-left corner where it was.
            var frame = window.frameRect(forContentRect: NSRect(origin: saved.origin, size: size))
            frame.origin.y = savedFrame.maxY - frame.height
            window.setFrame(frame, display: true)
        } else {
            window.setContentSize(WindowFit.initialContentSize(stream: stream, backingScale: screen.backingScaleFactor, room: room))
            window.center()
        }
        window.contentAspectRatio = stream
        log("window: \(restoredFrame ? "kept" : "fitted") at \(describe(window.frame))")
    }

    func describe(_ r: NSRect) -> String {
        "\(Int(r.width))x\(Int(r.height))pt at \(Int(r.minX)),\(Int(r.minY))"
    }

    func windowDidResize(_ notification: Notification) {
        window.invalidateCursorRects(for: view)
        guard headless else { return }
        resizeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.sendResize() }
        resizeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    /// A private screen follows the window: its size in points at this
    /// display's scale, so the remote draws at native resolution.
    func sendResize() {
        let b = view.bounds.size
        guard b.width >= 64, b.height >= 64 else { return }
        let scale = window.backingScaleFactor
        debugLog("resize: \(Int(b.width))x\(Int(b.height)) at scale \(scale)")
        session?.send(.resize(width: UInt32(b.width), height: UInt32(b.height), scale: Float(scale)))
    }

    func windowDidResignKey(_ notification: Notification) { view.releaseAll() }

    func windowDidBecomeKey(_ notification: Notification) {
        if attached != nil { sendLocks() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        if tapLog != nil { log("system-keys self-test: quitting") }
        systemKeyTap?.stop()
        quitting = true
        clipboard.detach()
        gestures.resetZoom()
        shell.close()
        view?.releaseAll()
        session?.stop()
    }
}

// MARK: Entry

let args = Args.parse(Array(CommandLine.arguments.dropFirst()))
if args.probe {
    let probe = Probe(args: args)
    exit(probe.run(keymap: keymap(for: probe.settings, layout: xkbLayout(for: probe.settings))))
}
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let appDelegate = AppDelegate(args: args)
app.delegate = appDelegate
app.run()
