import AppKit
import GliffKit

/// Connects the Mac's general pasteboard to a session's clipboard engine.
///
/// Mac -> remote: the pasteboard has no change notification, so it is polled
/// (cheaply, by change count) and each change is offered to the server.
/// Remote -> Mac: a remote copy puts a promise on the pasteboard; the data is
/// fetched only when a Mac app pastes.
final class ClipboardBridge: NSObject, NSPasteboardItemDataProvider {
    private let pasteboard = NSPasteboard.general
    private var engine: ClipboardEngine?
    private var timer: Timer?
    private var lastChange: Int
    /// The change count our own promise produced, which must not echo back.
    private var ownChange = -1

    override init() {
        lastChange = NSPasteboard.general.changeCount
        super.init()
    }

    /// Start bridging to a newly connected session. The current Mac
    /// clipboard is offered at once, so a copy made before connecting pastes.
    func attach(_ engine: ClipboardEngine) {
        // From one window's remote to another's: the old one stops here.
        self.engine?.onRemoteOffer = nil
        self.engine = engine
        engine.onRemoteOffer = { [weak self] mimes in
            DispatchQueue.main.async { self?.promise(mimes) }
        }
        offerCurrent()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in self?.poll() }
    }

    /// Detach, if attached to `engine`: another window may have it now.
    func detach(from engine: ClipboardEngine) {
        if self.engine === engine { detach() }
    }

    /// The engine bridged now, for tests.
    var attachedEngine: ClipboardEngine? { engine }

    func detach() {
        timer?.invalidate()
        timer = nil
        engine?.onRemoteOffer = nil
        engine = nil
    }

    private func poll() {
        let count = pasteboard.changeCount
        guard count != lastChange else { return }
        lastChange = count
        guard count != ownChange else { return }
        offerCurrent()
    }

    private func offerCurrent() {
        guard let engine else { return }
        lastChange = pasteboard.changeCount
        // Our own promise is the remote's data: offering it back would loop.
        if pasteboard.changeCount == ownChange { return }
        let text = pasteboard.string(forType: .string)
        engine.offerLocal(text: text, png: Self.png(from: pasteboard))
    }

    /// The pasteboard's image as PNG bytes: PNG as is, anything else
    /// AppKit can read (TIFF, for screenshots) converted.
    static func png(from pasteboard: NSPasteboard) -> [UInt8]? {
        if let data = pasteboard.data(forType: .png) { return Array(data) }
        guard pasteboard.availableType(from: [.tiff]) != nil,
              let data = pasteboard.data(forType: .tiff),
              let rep = NSBitmapImageRep(data: data),
              let png = rep.representation(using: .png, properties: [:]) else { return nil }
        return Array(png)
    }

    /// The remote clipboard changed: promise its text and image types.
    private func promise(_ mimes: [String]) {
        var types: [NSPasteboard.PasteboardType] = []
        if mimes.contains(where: { ClipboardEngine.textMimes.contains($0) }) { types.append(.string) }
        if mimes.contains(where: { $0.hasPrefix("image/") }) { types.append(.png) }
        guard !types.isEmpty else { return }
        let item = NSPasteboardItem()
        item.setDataProvider(self, forTypes: types)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        ownChange = pasteboard.changeCount
        lastChange = ownChange
    }

    // NSPasteboardItemDataProvider: a Mac app is pasting the remote data.
    // This runs on the main thread and waits for the transfer, which the
    // session thread delivers.
    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        guard let engine else { return }
        if type == .string {
            let mimes = engine.remoteOffer
            let mime = ClipboardEngine.textMimes.first(where: mimes.contains) ?? ClipboardEngine.textMime
            if let bytes = engine.fetchSync(mime: mime), let text = String(bytes: bytes, encoding: .utf8) {
                item.setString(text, forType: .string)
            }
        } else if type == .png {
            let mimes = engine.remoteOffer
            if mimes.contains(ClipboardEngine.pngMime), let bytes = engine.fetchSync(mime: ClipboardEngine.pngMime) {
                item.setData(Data(bytes), forType: .png)
            } else if let mime = mimes.first(where: { $0.hasPrefix("image/") }), let bytes = engine.fetchSync(mime: mime),
                      let rep = NSBitmapImageRep(data: Data(bytes)), let png = rep.representation(using: .png, properties: [:]) {
                item.setData(png, forType: .png)
            }
        }
    }
}
