import AppKit
import GliffKit
import MetalKit

/// Shows the remote screen and turns local mouse, scroll and keyboard input
/// into gliff messages.
final class RemoteView: MTKView, MTKViewDelegate {
    weak var session: Session?
    private let converter: Converter
    private let renderPipeline: MTLRenderPipelineState
    private let sampler: MTLSamplerState
    private var rgba: MTLTexture?
    private let lock = NSLock()
    private var pending: RemotePicture?
    private(set) var config: StreamConfig?
    private var remoteCursor: NSCursor = .arrow
    private var cursorVisible = true
    private lazy var hiddenCursor: NSCursor = {
        NSCursor(image: NSImage(size: NSSize(width: 1, height: 1)), hotSpot: .zero)
    }()
    private var pressedButtons = Set<UInt32>()
    var iso = false
    var headless = false
    /// After Shift+Escape, keys go to the Mac until the picture is clicked.
    private(set) var released = false
    var onReleaseChanged: (() -> Void)?

    init?(converter: Converter) {
        self.converter = converter
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = converter.library.makeFunction(name: "quad_vertex")
        d.fragmentFunction = converter.library.makeFunction(name: "quad_fragment")
        d.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipeline = try? converter.device.makeRenderPipelineState(descriptor: d) else { return nil }
        renderPipeline = pipeline
        let s = MTLSamplerDescriptor()
        s.minFilter = .linear
        s.magFilter = .linear
        guard let sampler = converter.device.makeSamplerState(descriptor: s) else { return nil }
        self.sampler = sampler
        super.init(frame: .zero, device: converter.device)
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        // Readable, so a test can capture what the window shows.
        framebufferOnly = false
        isPaused = true
        enableSetNeedsDisplay = true
        delegate = self
        registerForDraggedTypes([.fileURL])
    }

    // MARK: Trackpad gestures

    /// Set while gestures are on; nil leaves the events to AppKit.
    var gestures: GestureMapper?

    override func magnify(with event: NSEvent) {
        guard let gestures else { return super.magnify(with: event) }
        gestures.pinch(Double(event.magnification), at: event.timestamp,
                       ended: event.phase == .ended || event.phase == .cancelled)
    }

    override func smartMagnify(with event: NSEvent) {
        guard let gestures else { return super.smartMagnify(with: event) }
        gestures.toggleZoom(at: event.timestamp)
    }

    override func swipe(with event: NSEvent) {
        guard let gestures else { return super.swipe(with: event) }
        gestures.swipe(deltaX: Double(event.deltaX), deltaY: Double(event.deltaY))
    }

    // MARK: Dropped files

    /// Files and folders dropped on the picture, to upload to the remote.
    var onDropFiles: (([URL]) -> Void)?

    private func fileURLs(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        onDropFiles != nil && !fileURLs(sender).isEmpty ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = fileURLs(sender)
        guard let onDropFiles, !urls.isEmpty else { return false }
        onDropFiles(urls)
        return true
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }

    // MARK: Pictures

    /// Called from the session thread; the newest picture wins.
    func show(_ picture: RemotePicture) {
        lock.withLock { pending = picture }
        DispatchQueue.main.async { self.needsDisplay = true }
    }

    func setConfig(_ c: StreamConfig) {
        config = c
        needsDisplay = true
    }

    /// The part of the view the picture fills, aspect-fit, in view points.
    var pictureRect: NSRect {
        guard let c = config, c.viewWidth > 0, c.viewHeight > 0 else { return bounds }
        let aspect = Double(c.viewWidth) / Double(c.viewHeight)
        var w = bounds.width, h = bounds.width / aspect
        if h > bounds.height {
            h = bounds.height
            w = h * aspect
        }
        return NSRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h).integral
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let cb = converter.queue.makeCommandBuffer() else { return }
        if let p = lock.withLock({ () -> RemotePicture? in defer { pending = nil }; return pending }) {
            let w = CVPixelBufferGetWidth(p.main), h = CVPixelBufferGetHeight(p.main)
            if rgba?.width != w || rgba?.height != h { rgba = converter.makeOutput(width: w, height: h) }
            if let rgba { converter.encode(main: p.main, aux: p.aux, into: rgba, commandBuffer: cb) }
        }
        guard let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let enc = cb.makeRenderCommandEncoder(descriptor: pass) else {
            // Still convert the picture, so the next draw shows it.
            cb.commit()
            needsDisplay = true
            return
        }
        if let rgba {
            let r = pictureRect
            let s = drawableSize.width / max(bounds.width, 1)
            enc.setViewport(MTLViewport(originX: r.minX * s, originY: (bounds.height - r.maxY) * s,
                                        width: r.width * s, height: r.height * s, znear: 0, zfar: 1))
            enc.setRenderPipelineState(renderPipeline)
            enc.setFragmentTexture(rgba, index: 0)
            enc.setFragmentSamplerState(sampler, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        enc.endEncoding()
        if let request = snapshotRequest, rgba != nil {
            snapshotRequest = nil
            encodeSnapshot(of: drawable.texture, into: cb, then: request)
        }
        cb.present(drawable)
        cb.commit()
        if rgba != nil, let shown = onFirstPicture {
            onFirstPicture = nil
            shown()
        }
    }

    // MARK: Testing hooks

    /// Called once, after the first remote picture is drawn.
    var onFirstPicture: (() -> Void)?
    /// Set to capture what the window shows on the next draw (RGBA bytes).
    var snapshotRequest: ((_ width: Int, _ height: Int, _ rgba: [UInt8]) -> Void)?

    private func encodeSnapshot(of texture: MTLTexture, into cb: MTLCommandBuffer,
                                then done: @escaping (Int, Int, [UInt8]) -> Void) {
        let w = texture.width, h = texture.height
        guard let buffer = converter.device.makeBuffer(length: w * h * 4, options: .storageModeShared),
              let blit = cb.makeBlitCommandEncoder() else { return }
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: w, height: h, depth: 1), to: buffer, destinationOffset: 0,
                  destinationBytesPerRow: w * 4, destinationBytesPerImage: w * h * 4)
        blit.endEncoding()
        cb.addCompletedHandler { _ in
            // The drawable is BGRA; swap to RGBA.
            let p = buffer.contents().bindMemory(to: UInt8.self, capacity: w * h * 4)
            var rgba = [UInt8](repeating: 255, count: w * h * 4)
            for i in 0..<w * h {
                rgba[i * 4] = p[i * 4 + 2]
                rgba[i * 4 + 1] = p[i * 4 + 1]
                rgba[i * 4 + 2] = p[i * 4]
            }
            DispatchQueue.main.async { done(w, h, rgba) }
        }
    }

    // MARK: Cursor

    /// The server streams the cursor inside the picture too. As gliff's own
    /// client does, show its shape as the local pointer, which moves with no
    /// lag; an image with no visible shape falls back to the arrow, or to no
    /// pointer on a private screen, whose frames draw the cursor.
    func setCursor(_ c: CursorImage) {
        guard c.isUsable else {
            remoteCursor = headless ? hiddenCursor : .arrow
            window?.invalidateCursorRects(for: self)
            return
        }
        var bytes = c.bgra
        let provider = CGDataProvider(data: Data(bytes: &bytes, count: bytes.count) as CFData)!
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.first.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let image = CGImage(width: c.width, height: c.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: c.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info,
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return }
        // Stream pixels to view points, so the cursor matches the picture.
        var scale = 1.0
        if let config, config.width > 0 { scale = Double(pictureRect.width) / Double(config.width) }
        let size = NSSize(width: Double(c.width) * scale, height: Double(c.height) * scale)
        remoteCursor = NSCursor(image: NSImage(cgImage: image, size: size),
                                hotSpot: NSPoint(x: Double(c.hotX) * scale, y: Double(c.hotY) * scale))
        window?.invalidateCursorRects(for: self)
    }

    func setCursorVisible(_ visible: Bool) {
        guard visible != cursorVisible else { return }
        cursorVisible = visible
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        addCursorRect(pictureRect, cursor: cursorVisible ? remoteCursor : hiddenCursor)
    }

    // MARK: Mouse

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .cursorUpdate],
                                       owner: self, userInfo: nil))
        super.updateTrackingAreas()
    }

    /// A view point in the remote output's logical coordinates.
    func remotePoint(_ p: NSPoint) -> (x: Double, y: Double)? {
        guard let c = config else { return nil }
        let r = pictureRect
        let fx = min(max((p.x - r.minX) / r.width, 0), 1)
        let fy = min(max((r.maxY - p.y) / r.height, 0), 1)
        let logical = c.logicalSize
        return (fx * logical.width, fy * logical.height)
    }

    private func move(_ event: NSEvent) {
        guard let p = remotePoint(convert(event.locationInWindow, from: nil)) else { return }
        session?.send(.pointerMotion(x: p.x, y: p.y))
    }

    private func button(_ event: NSEvent, pressed: Bool) {
        guard let b = KeyMap.button(event.buttonNumber) else { return }
        move(event)
        if pressed { pressedButtons.insert(b) } else { pressedButtons.remove(b) }
        session?.send(.pointerButton(button: b, pressed: pressed))
    }

    override func mouseMoved(with event: NSEvent) { move(event) }
    override func mouseDragged(with event: NSEvent) { move(event) }
    override func rightMouseDragged(with event: NSEvent) { move(event) }
    override func otherMouseDragged(with event: NSEvent) { move(event) }
    override func mouseDown(with event: NSEvent) {
        if released {
            released = false
            onReleaseChanged?()
        }
        button(event, pressed: true)
    }
    override func mouseUp(with event: NSEvent) { button(event, pressed: false) }
    override func rightMouseDown(with event: NSEvent) { button(event, pressed: true) }
    override func rightMouseUp(with event: NSEvent) { button(event, pressed: false) }
    override func otherMouseDown(with event: NSEvent) { button(event, pressed: true) }
    override func otherMouseUp(with event: NSEvent) { button(event, pressed: false) }

    override func scrollWheel(with event: NSEvent) {
        // Wayland scrolls down for a positive value; NSEvent deltas already
        // include the user's natural-scrolling choice, pointing the other way.
        let precise = event.hasPreciseScrollingDeltas
        for (axis, delta) in [(Axis.vertical, event.scrollingDeltaY), (Axis.horizontal, event.scrollingDeltaX)] where delta != 0 {
            if precise {
                session?.send(.pointerAxis(axis: axis, value: -delta, discrete: nil, stop: false))
            } else {
                let notches = delta > 0 ? -1 : 1
                session?.send(.pointerAxis(axis: axis, value: Double(notches) * 15 * max(abs(delta), 1), discrete: Int32(notches), stop: false))
            }
        }
        let ended = event.phase == .ended || event.phase == .cancelled
            || (event.momentumPhase == .ended && event.phase == [])
        if precise, ended {
            session?.send(.pointerAxis(axis: .vertical, value: 0, discrete: nil, stop: true))
            session?.send(.pointerAxis(axis: .horizontal, value: 0, discrete: nil, stop: true))
        }
    }

    // MARK: Keyboard

    private var pressedKeys = Set<UInt32>()

    /// Handles a key event while the window is key. Returns true when it
    /// went to the remote.
    func handleKey(_ event: NSEvent) -> Bool {
        guard let session, config != nil, !released else { return false }
        if event.type == .keyDown,
           KeyMap.isReleaseHotkey(keyCode: event.keyCode, modifierFlags: event.modifierFlags.rawValue) {
            released = true
            releaseAll()
            onReleaseChanged?()
            return true
        }
        switch event.type {
        case .keyDown, .keyUp:
            // The remote compositor repeats held keys itself.
            if event.type == .keyDown, event.isARepeat { return true }
            guard let code = KeyMap.evdev(event.keyCode, iso: iso) else { return true }
            let down = event.type == .keyDown
            if down { pressedKeys.insert(code) } else { pressedKeys.remove(code) }
            session.send(.key(keycode: code, pressed: down))
            return true
        case .flagsChanged:
            guard let code = KeyMap.evdev(event.keyCode, iso: iso) else { return true }
            if event.keyCode == KeyMap.capsLock {
                session.send(.key(keycode: code, pressed: true))
                session.send(.key(keycode: code, pressed: false))
            } else if let mask = KeyMap.modifierMasks[event.keyCode] {
                let down = event.modifierFlags.rawValue & mask != 0
                guard down != pressedKeys.contains(code) else { return true }
                if down { pressedKeys.insert(code) } else { pressedKeys.remove(code) }
                session.send(.key(keycode: code, pressed: down))
            }
            return true
        default:
            return false
        }
    }

    /// Lift every key and button the remote thinks is held, for when the
    /// window loses focus mid-press.
    func releaseAll() {
        pressedKeys.forEach { session?.send(.key(keycode: $0, pressed: false)) }
        pressedButtons.forEach { session?.send(.pointerButton(button: $0, pressed: false)) }
        pressedKeys.removeAll()
        pressedButtons.removeAll()
    }
}
