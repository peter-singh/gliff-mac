// Draws gliff-mac's icon at every size macOS wants and builds AppIcon.icns
// with iconutil. Usage: swift scripts/make-icon.swift OUT.icns [PREVIEW.png]
// The icon: a display on a dark violet tile, showing a warm gradient
// desktop tiled into three windows (as Hyprland would lay them out).
import AppKit

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

func gradient(_ colors: [CGColor], _ locations: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: locations)!
}

/// The icon on a 1024-unit canvas, scaled to `pixels`.
func render(pixels: Int) -> Data {
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    ctx.interpolationQuality = .high

    // The tile, on Apple's icon grid: 824 units with a soft shadow.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: color(0x000000, 0.35))
    ctx.addPath(tilePath)
    ctx.setFillColor(color(0x1A1433))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()
    ctx.drawLinearGradient(gradient([color(0x3A2A6B), color(0x161028)], [0, 1]),
                           start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    ctx.restoreGState()

    // The stand.
    ctx.setFillColor(color(0xB9B3D6))
    ctx.fill(CGRect(x: 476, y: 252, width: 72, height: 70))
    ctx.addPath(CGPath(roundedRect: CGRect(x: 372, y: 222, width: 280, height: 40), cornerWidth: 20, cornerHeight: 20, transform: nil))
    ctx.fillPath()

    // The display: a bezel, then the remote desktop's gradient.
    let bezel = CGRect(x: 196, y: 312, width: 632, height: 440)
    ctx.addPath(CGPath(roundedRect: bezel, cornerWidth: 44, cornerHeight: 44, transform: nil))
    ctx.setFillColor(color(0xE4E0F5))
    ctx.fillPath()
    let screen = bezel.insetBy(dx: 22, dy: 22)
    let screenPath = CGPath(roundedRect: screen, cornerWidth: 26, cornerHeight: 26, transform: nil)
    ctx.saveGState()
    ctx.addPath(screenPath)
    ctx.clip()
    ctx.drawLinearGradient(gradient([color(0x7A3C9C), color(0xD64C7F), color(0xF08A62), color(0xF4C66B)], [0, 0.4, 0.75, 1]),
                           start: CGPoint(x: screen.minX, y: screen.maxY), end: CGPoint(x: screen.maxX, y: screen.minY), options: [])

    // Three tiled windows: one tall on the left, two stacked on the right.
    let gap: CGFloat = 18
    let inner = screen.insetBy(dx: gap, dy: gap)
    let leftWidth = (inner.width - gap) * 0.56
    let rightX = inner.minX + leftWidth + gap
    let rightWidth = inner.maxX - rightX
    let half = (inner.height - gap) / 2
    let panes = [
        CGRect(x: inner.minX, y: inner.minY, width: leftWidth, height: inner.height),
        CGRect(x: rightX, y: inner.minY + half + gap, width: rightWidth, height: half),
        CGRect(x: rightX, y: inner.minY, width: rightWidth, height: half),
    ]
    for (i, pane) in panes.enumerated() {
        let p = CGPath(roundedRect: pane, cornerWidth: 14, cornerHeight: 14, transform: nil)
        ctx.addPath(p)
        ctx.setFillColor(color(0x140F26, i == 0 ? 0.55 : 0.32))
        ctx.fillPath()
        ctx.addPath(p)
        ctx.setStrokeColor(color(0xFFFFFF, i == 0 ? 0.85 : 0.35))
        ctx.setLineWidth(i == 0 ? 6 : 4)
        ctx.strokePath()
    }
    // A prompt in the focused window.
    ctx.setStrokeColor(color(0xF4C66B))
    ctx.setLineWidth(14)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    let o = CGPoint(x: panes[0].minX + 48, y: panes[0].maxY - 64)
    ctx.move(to: CGPoint(x: o.x, y: o.y))
    ctx.addLine(to: CGPoint(x: o.x + 30, y: o.y - 26))
    ctx.addLine(to: CGPoint(x: o.x, y: o.y - 52))
    ctx.strokePath()
    ctx.setStrokeColor(color(0xFFFFFF, 0.8))
    ctx.move(to: CGPoint(x: o.x + 62, y: o.y - 52))
    ctx.addLine(to: CGPoint(x: o.x + 120, y: o.y - 52))
    ctx.strokePath()
    ctx.restoreGState()

    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

let args = CommandLine.arguments.dropFirst()
guard let out = args.first else {
    FileHandle.standardError.write(Data("usage: make-icon.swift OUT.icns [PREVIEW.png]\n".utf8))
    exit(2)
}
let fm = FileManager.default
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon-\(getpid()).iconset")
try? fm.removeItem(at: iconset)
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: iconset) }
for size in [16, 32, 128, 256, 512] {
    try render(pixels: size).write(to: iconset.appendingPathComponent("icon_\(size)x\(size).png"))
    try render(pixels: size * 2).write(to: iconset.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
if args.count > 1 { try render(pixels: 1024).write(to: URL(fileURLWithPath: args[args.startIndex + 1])) }
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", "-o", out, iconset.path]
try p.run()
p.waitUntilExit()
exit(p.terminationStatus)
