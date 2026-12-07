import AppKit
import ApplicationServices

/// Sees keys before macOS acts on its own shortcuts (Command-Space for
/// Spotlight, Command-Tab for the app switcher), so that while the remote
/// has the keyboard they can go there instead. AppKit never delivers these
/// to an app; a session event tap gets them first, and needs Accessibility
/// permission to change what happens to them.
final class SystemKeyTap {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    /// Whether keys should be taken now: asked for every key.
    private let isActive: () -> Bool
    /// Handles a key; true when it was used and macOS must not see it.
    private let handle: (NSEvent) -> Bool

    /// Whether this app may watch and change other apps' keys.
    static var isAllowed: Bool { AXIsProcessTrusted() }

    /// Ask macOS to show its Accessibility permission prompt, which offers
    /// to open System Settings. It is shown once per app.
    static func requestPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// Nil when the tap could not be made, usually because permission has
    /// not been given.
    init?(isActive: @escaping () -> Bool, handle: @escaping (NSEvent) -> Bool) {
        self.isActive = isActive
        self.handle = handle
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged]
        let mask = types.reduce(CGEventMask(0)) { $0 | CGEventMask(1) << $1.rawValue }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, info in
                let me = Unmanaged<SystemKeyTap>.fromOpaque(info!).takeUnretainedValue()
                return me.received(type, event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return nil }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    /// Runs on the main thread, as the tap's source is on the main run loop.
    private func received(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS turns a slow tap off; turn it back on.
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        case .keyDown, .keyUp, .flagsChanged:
            guard isActive(), let ns = NSEvent(cgEvent: event), handle(ns) else {
                return Unmanaged.passUnretained(event)
            }
            return nil
        default:
            return Unmanaged.passUnretained(event)
        }
    }

    func stop() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        CFMachPortInvalidate(tap)
        self.tap = nil
        source = nil
    }

    deinit { stop() }
}
