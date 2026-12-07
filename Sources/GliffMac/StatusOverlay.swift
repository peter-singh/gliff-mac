import AppKit
import GliffKit

/// Drawn over the remote picture: statistics in a corner, and a banner in
/// the middle while connecting or reconnecting. It never takes mouse
/// events, so input passes through to the picture.
final class StatusOverlay: NSView {
    private let stats = StatusOverlay.label(size: 11, weight: .medium)
    private let statsBox = StatusOverlay.box()
    private let banner = StatusOverlay.label(size: 15, weight: .semibold)
    private let bannerBox = StatusOverlay.box()

    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        for (box, label) in [(statsBox, stats), (bannerBox, banner)] {
            box.addSubview(label)
            addSubview(box)
            box.isHidden = true
        }
        banner.alignment = .center
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isFlipped: Bool { true }

    /// Statistics lines, or nil to hide them.
    var statsText: String? {
        didSet { set(stats, in: statsBox, to: statsText) }
    }

    /// A centred message, or nil to hide it.
    var bannerText: String? {
        didSet {
            guard bannerText != oldValue else { return }
            set(banner, in: bannerBox, to: bannerText)
            debugLog("banner: \(bannerText ?? "(none)")")
        }
    }

    private func set(_ label: NSTextField, in box: NSView, to text: String?) {
        box.isHidden = text == nil
        label.stringValue = text ?? ""
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let pad: CGFloat = 8
        if !statsBox.isHidden {
            let size = stats.fittingSize
            stats.frame = NSRect(x: pad, y: 5, width: size.width, height: size.height)
            statsBox.frame = NSRect(x: 10, y: 10, width: size.width + pad * 2, height: size.height + 10)
        }
        if !bannerBox.isHidden {
            let size = banner.fittingSize
            let w = size.width + 32, h = size.height + 20
            banner.frame = NSRect(x: 16, y: 10, width: size.width, height: size.height)
            bannerBox.frame = NSRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h).integral
        }
    }

    private static func label(size: CGFloat, weight: NSFont.Weight) -> NSTextField {
        let l = NSTextField(labelWithString: "")
        l.font = .monospacedDigitSystemFont(ofSize: size, weight: weight)
        l.textColor = .white
        l.maximumNumberOfLines = 0
        return l
    }

    private static func box() -> NSView { Box() }

    /// A translucent rounded panel, drawn rather than layer-styled so that
    /// it also shows in snapshots.
    private final class Box: NSView {
        override func draw(_ dirtyRect: NSRect) {
            NSColor.black.withAlphaComponent(0.6).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
    }

    /// The overlay drawn over mid grey, for tests.
    func pngSnapshot() -> Data? {
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        guard let image = rep.cgImage,
              let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        let all = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ctx.setFillColor(gray: 0.5, alpha: 1)
        ctx.fill(all)
        ctx.draw(image, in: all)
        guard let out = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: out).representation(using: .png, properties: [:])
    }
}
