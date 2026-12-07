import CoreVideo
import Foundation

public struct SessionOptions {
    /// `user@host` or an ssh config alias.
    public var host: String
    /// Extra arguments for gliff-server after `--stdio`, such as `--headless`.
    public var serverArgs: [String] = []
    /// XKB keymap text sent in Hello; empty means the server's default (us).
    public var keymap: String = ""
    public var chroma: [ChromaMode] = [.dual420, .single420]
    public var maxSize: (width: UInt32, height: UInt32) = (3840, 2160)
    public var sshPath = "/usr/bin/ssh"
    public var serverBin = "gliff-server"
    public var sshArgs: [String] = []
    /// A shell command the remote runs once gliff-server exits, however the
    /// session ended (quit, disconnect, or a dropped link: ssh's remote
    /// shell outlives the client). Its output is discarded.
    public var afterServer: String?

    public init(host: String) { self.host = host }

    /// The ssh command line, matching gliff-transport's ssh.rs.
    public var sshArguments: [String] {
        var remote = [serverBin, "--stdio"] + serverArgs
        // `sh -c` so that this works whatever the login shell; the
        // server's own output must stay the only thing on stdout.
        if let afterServer { remote += [";", "sh", "-c", shellQuote("{ \(afterServer); } >/dev/null 2>&1")] }
        return ["-T", "-o", "Compression=no", "-o", "IPQoS=lowdelay"] + sshArgs + ["--", host] + remote
    }
}

/// A decoded picture ready for the converter.
public struct RemotePicture {
    public let main: CVPixelBuffer
    public let aux: CVPixelBuffer?
    public let config: StreamConfig
    public let frameId: UInt64
}

public struct CursorImage {
    public let width: Int
    public let height: Int
    public let hotX: Int
    public let hotY: Int
    /// Straight-alpha BGRA, as the server captures it.
    public let bgra: [UInt8]

    public init(width: Int, height: Int, hotX: Int, hotY: Int, bgra: [UInt8]) {
        self.width = width
        self.height = height
        self.hotX = hotX
        self.hotY = hotY
        self.bgra = bgra
    }

    /// Whether this can be a pointer image, by gliff's rules: a sane size, a
    /// hotspot inside it, and a visible shape (Hyprland sends a transparent
    /// or flat image when it has no cursor to share).
    public var isUsable: Bool {
        guard width > 0, height > 0, width <= 1024, height <= 1024,
              (0..<width).contains(hotX), (0..<height).contains(hotY),
              bgra.count >= width * height * 4 else { return false }
        return hasVisibleShape
    }

    public var hasVisibleShape: Bool {
        let n = width * height
        guard n > 0, bgra.count >= n * 4 else { return false }
        var opaque = false
        var uniform = true
        for i in 0..<n {
            let p = i * 4
            if bgra[p + 3] != 0 { opaque = true }
            if uniform, bgra[p] != bgra[0] || bgra[p + 1] != bgra[1] || bgra[p + 2] != bgra[2] || bgra[p + 3] != bgra[3] {
                uniform = false
            }
            if opaque, !uniform { return true }
        }
        return false
    }
}

public struct SessionStats {
    public var frames = 0
    public var bytes = 0
    public var decodeSeconds = 0.0
    public var decodeErrors = 0
    public var keyframes = 0
    /// Round-trip time to the server, smoothed; nil until the first pong.
    public var rttMs: Double?
    public init() {}
}

public enum SessionError: Error, CustomStringConvertible {
    case server(code: UInt16, message: String)
    case protocolMismatch(UInt16)
    case unsupportedCodec(Codec)
    case launch(String)
    case unexpected(String)

    public var description: String {
        switch self {
        case let .server(code, message): return "server error \(code): \(message)"
        case let .protocolMismatch(v): return "server speaks protocol \(v), this client \(protocolVersion)"
        case let .unsupportedCodec(c): return "server chose codec \(c), which this client cannot decode"
        case let .launch(m): return "could not start ssh: \(m)"
        case let .unexpected(m): return m
        }
    }
}

/// Whether a session that ended this way is worth starting again: a dropped
/// link or a failed setup is; a server that ended it on purpose, or one this
/// client cannot work with, is not.
public func shouldReconnect(after error: Error?) -> Bool {
    guard let error else { return false }
    switch error {
    case let SessionError.server(code, _):
        return code != errorEndedByHost && !isIncompatible(code)
    case SessionError.protocolMismatch, SessionError.unsupportedCodec, SessionError.launch:
        return false
    default:
        return true
    }
}

/// Callbacks arrive on the session's reader thread.
public protocol SessionDelegate: AnyObject {
    func session(_ session: Session, connected config: StreamConfig, headless: Bool)
    func session(_ session: Session, picture: RemotePicture)
    func session(_ session: Session, cursor: CursorImage)
    func session(_ session: Session, cursorVisible: Bool)
    func session(_ session: Session, ended error: Error?)
}

public extension SessionDelegate {
    func session(_ session: Session, cursor: CursorImage) {}
    func session(_ session: Session, cursorVisible: Bool) {}
}

/// One connection: ssh runs `gliff-server --stdio` on the host, and the
/// protocol runs over its stdin/stdout. Reads and decodes happen on a
/// dedicated thread; writes go through a serial queue, so reading never
/// waits on a write.
public final class Session {
    public let options: SessionOptions
    public weak var delegate: SessionDelegate?

    private let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private let writeQueue = DispatchQueue(label: "gliff.write")
    private let lock = NSLock()
    private var stopped = false
    private var _stats = SessionStats()
    private var _config: StreamConfig?
    private var _serverFeatures: [String] = []
    private var _outputs: [OutputInfo] = []
    private var _streamedOutput = ""
    private var pingTimer: DispatchSourceTimer?
    /// How often the round-trip time is measured.
    public static let pingInterval: TimeInterval = 2

    /// The clipboard, bridged to the server's.
    public private(set) lazy var clipboard = ClipboardEngine { [weak self] msg, payload in
        self?.send(msg, payload: payload)
    }

    /// The remote's screens, as the server listed them on connecting.
    public var outputs: [OutputInfo] { lock.withLock { _outputs } }
    /// The screen being streamed (for a private screen, its own name).
    public var streamedOutput: String { lock.withLock { _streamedOutput } }

    /// Whether the server takes `ClientMsg.locks`.
    public var supportsLocks: Bool { lock.withLock { _serverFeatures.contains(lockStateFeature) } }

    public var stats: SessionStats { lock.withLock { _stats } }
    public var config: StreamConfig? { lock.withLock { _config } }

    public init(options: SessionOptions) {
        self.options = options
    }

    public func start() throws {
        signal(SIGPIPE, SIG_IGN)
        process.executableURL = URL(fileURLWithPath: options.sshPath)
        process.arguments = options.sshArguments
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.standardError
        do {
            try process.run()
        } catch {
            throw SessionError.launch(error.localizedDescription)
        }
        // Hello must be the first message: queue it before start() returns,
        // so input sent from the caller's thread can only follow it.
        send(.hello(version: protocolVersion, keymap: options.keymap, caps: ClientCaps(
            codecs: [.h264], maxWidth: options.maxSize.width, maxHeight: options.maxSize.height,
            chroma: options.chroma, features: [lockStateFeature])))
        let thread = Thread { [weak self] in self?.run() }
        thread.name = "gliff.read"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    public func send(_ msg: ClientMsg, payload: [UInt8] = []) {
        if case .locks = msg, !supportsLocks { return }
        if case let .clipboard(c) = msg { debugLog("clipboard -> \(c)") }
        let frame = Framing.encode(body: msg.encode(), payloads: payload.isEmpty ? [] : [payload])
        let handle = stdinPipe.fileHandleForWriting
        writeQueue.async { [weak self] in
            guard let self, !self.lock.withLock({ self.stopped }) else { return }
            do {
                try handle.write(contentsOf: Data(frame))
            } catch {
                // The reader sees the connection close and reports it.
            }
        }
    }

    public func stop() {
        let first = lock.withLock { () -> Bool in
            defer { stopped = true }
            return !stopped
        }
        guard first else { return }
        pingTimer?.cancel()
        writeQueue.sync {
            try? stdinPipe.fileHandleForWriting.write(contentsOf: Data(Framing.encode(body: ClientMsg.bye.encode())))
            try? stdinPipe.fileHandleForWriting.close()
        }
        if process.isRunning {
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [process] in
                if process.isRunning { process.terminate() }
            }
        }
    }

    private func startPinging() {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now(), repeating: Self.pingInterval)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.send(.ping(t: self.now()))
        }
        lock.withLock {
            pingTimer?.cancel()
            pingTimer = timer
        }
        timer.resume()
    }

    private func now() -> UInt64 { UInt64(Date().timeIntervalSince1970 * 1000) }

    private func run() {
        var error: Error?
        do {
            try loop()
        } catch TransportError.closed {
            error = lock.withLock { stopped } ? nil : TransportError.closed
        } catch let e {
            error = e
        }
        if !lock.withLock({ stopped }) {
            lock.withLock { stopped = true }
            if process.isRunning { process.terminate() }
        }
        pingTimer?.cancel()
        clipboard.close()
        delegate?.session(self, ended: error)
    }

    private func loop() throws {
        let reader = FrameReader(source: FileDescriptorSource(fd: stdoutPipe.fileHandleForReading.fileDescriptor))
        var headless = false
        var config: StreamConfig?
        var main = H264Decoder()
        var aux = H264Decoder()
        var waitingForKeyframe = true

        while true {
            let (body, payload) = try reader.next()
            switch try ServerMsg.decode(body) {
            case let .helloAck(version, isHeadless, output, outputs, features):
                guard version == protocolVersion else { throw SessionError.protocolMismatch(version) }
                headless = isHeadless
                lock.withLock {
                    _serverFeatures = features
                    _outputs = outputs
                    _streamedOutput = output
                }
                startPinging()
            case let .ping(t):
                send(.pong(t: t))
            case let .streamConfig(c):
                guard c.codec == .h264 else { throw SessionError.unsupportedCodec(c.codec) }
                let coded = config.map { $0.width != c.width || $0.height != c.height || $0.chroma != c.chroma } ?? true
                if coded {
                    main = H264Decoder()
                    aux = H264Decoder()
                    if config != nil { send(.requestKeyframe) }
                    waitingForKeyframe = true
                }
                config = c
                lock.withLock { _config = c }
                delegate?.session(self, connected: c, headless: headless)
            case let .videoFrame(frameId, _, keyframe, dataLen, auxLen):
                guard let c = config else { throw SessionError.unexpected("video before StreamConfig") }
                let end = Int(dataLen) + Int(auxLen)
                guard end <= payload.count else { throw SessionError.unexpected("frame payload shorter than declared") }
                if keyframe { waitingForKeyframe = false }
                let t0 = Date()
                var picture: RemotePicture?
                var failed = false
                if !waitingForKeyframe {
                    do {
                        let m = try main.decode(Array(payload[0..<Int(dataLen)]))
                        let a = auxLen > 0 ? try aux.decode(Array(payload[Int(dataLen)..<end])) : nil
                        if let m, c.chroma != .dual420 || a != nil {
                            picture = RemotePicture(main: m, aux: c.chroma == .dual420 ? a : nil, config: c, frameId: frameId)
                        }
                    } catch {
                        FileHandle.standardError.write("gliff-mac: \(error); requesting a keyframe\n".data(using: .utf8)!)
                        failed = true
                    }
                }
                // Ack at once so the server keeps pacing, as gliff's client does.
                send(.frameAck(frameId: frameId, decodedAtMs: now()))
                if failed {
                    waitingForKeyframe = true
                    send(.requestKeyframe)
                }
                lock.withLock {
                    _stats.bytes += end
                    _stats.decodeSeconds += Date().timeIntervalSince(t0)
                    if keyframe { _stats.keyframes += 1 }
                    if failed { _stats.decodeErrors += 1 }
                    if picture != nil { _stats.frames += 1 }
                }
                if let picture { delegate?.session(self, picture: picture) }
            case let .cursorShape(_, width, height, hotX, hotY, argbLen):
                let n = Int(width) * Int(height) * 4
                if Int(argbLen) == n, n <= payload.count {
                    delegate?.session(self, cursor: CursorImage(
                        width: Int(width), height: Int(height), hotX: Int(hotX), hotY: Int(hotY),
                        bgra: Array(payload[0..<n])))
                }
            case let .cursorPos(_, _, _, visible):
                delegate?.session(self, cursorVisible: visible)
            case let .error(code, message, _):
                throw SessionError.server(code: code, message: message)
            case let .clipboard(c):
                debugLog("clipboard <- \(c)")
                clipboard.handle(c, payload: payload)
            case let .pong(t, _):
                let sample = Double(now()) - Double(t)
                if sample >= 0, sample < 60_000 {
                    lock.withLock {
                        // Smoothed like TCP's estimate, so one slow reply does not jump.
                        _stats.rttMs = _stats.rttMs.map { $0 * 0.75 + sample * 0.25 } ?? sample
                    }
                }
            case .other:
                break
            }
        }
    }
}

/// Fetches an XKB keymap for a layout by compiling it on the server, which
/// has the xkb data a Mac lacks.
public enum RemoteKeymap {
    public static func compile(host: String, layout: String, variant: String?, sshPath: String = "/usr/bin/ssh") -> String? {
        var args = ["-T", "--", host, "xkbcli", "compile-keymap", "--layout", layout]
        if let variant { args += ["--variant", variant] }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: sshPath)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0, let text = String(data: data, encoding: .utf8),
              text.hasPrefix("xkb_keymap"), data.count < Framing.maxBody / 2 else { return nil }
        return text
    }
}

let debugEnabled = ProcessInfo.processInfo.environment["GLIFF_MAC_DEBUG"] != nil

/// Logs to stderr when GLIFF_MAC_DEBUG is set.
public func debugLog(_ message: @autoclosure () -> String) {
    guard debugEnabled else { return }
    FileHandle.standardError.write("gliff-mac[debug]: \(message())\n".data(using: .utf8)!)
}
