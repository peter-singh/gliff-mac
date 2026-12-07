import Foundation

/// The client side of gliff's clipboard (crates/gliff-proto/src/clipboard.rs).
///
/// Nothing is pushed. When the Mac's clipboard changes this offers its types;
/// the server sends a request only when an app over there pastes, and the
/// bytes then flow in chunks of at most `chunk`, with at most `window`
/// unacknowledged. The same happens the other way round when the remote
/// clipboard changes and a Mac app pastes.
///
/// Text and images travel; file lists are not supported yet, so offers carry
/// no files and remote offers of files alone are ignored.
public final class ClipboardEngine {
    public static let chunk = 256 * 1024
    public static let window = 4
    public static let maxItem = 32 * 1024 * 1024
    public static let textMime = "text/plain;charset=utf-8"
    /// Text flavours, best first; gliff treats them as interchangeable.
    public static let textMimes = ["text/plain;charset=utf-8", "text/plain", "UTF8_STRING", "STRING", "TEXT"]
    public static let pngMime = "image/png"

    public typealias Send = (_ msg: ClientMsg, _ payload: [UInt8]) -> Void

    private let send: Send
    private let lock = NSLock()

    // The Mac's selection as last offered, by mime type.
    private var localSerial: UInt32 = 0
    private var localItems: [String: [UInt8]] = [:]
    /// The newest server offer this side has taken in, echoed in our offers
    /// so the server can settle crossed copies.
    private var seenServer: UInt32 = 0

    private struct Outgoing {
        var data: [UInt8]
        var offset = 0
        var unacked: [UInt64] = []
    }
    private var outgoing: [UInt32: Outgoing] = [:]

    private struct Incoming {
        var mime: String
        var buffer: [UInt8] = []
        var completion: ([UInt8]?) -> Void
    }
    private var incoming: [UInt32: Incoming] = [:]
    /// Request ids are split by parity so the two sides never collide:
    /// the client's are odd, the server's even (gliff-transport's rule).
    private var nextId: UInt32 = 1

    private var remoteSerial: UInt32?
    private var remoteMimes: [String] = []

    /// Called (on the session thread) when the remote clipboard changes to
    /// something this side can paste: the mime types it offers.
    public var onRemoteOffer: ((_ mimeTypes: [String]) -> Void)?

    public init(send: @escaping Send) {
        self.send = send
    }

    // MARK: Mac -> remote

    /// The Mac's clipboard changed. Sends an offer for what it holds; an
    /// empty offer when it holds nothing this can forward.
    public func offerLocal(text: String?, png: [UInt8]?) {
        var items: [String: [UInt8]] = [:]
        var mimes: [String] = []
        if let text, let bytes = Optional(Array(text.utf8)), bytes.count <= Self.maxItem {
            Self.textMimes.forEach { items[$0] = bytes }
            mimes += Self.textMimes
        }
        if let png, png.count <= Self.maxItem {
            items[Self.pngMime] = png
            mimes.append(Self.pngMime)
        }
        let msg: ClientMsg = lock.withLock {
            localSerial &+= 1
            localItems = items
            return .clipboard(.offer(serial: localSerial, mimeTypes: mimes, files: [], seenServer: seenServer))
        }
        send(msg, [])
    }

    private func serve(id: UInt32, serial: UInt32, item: ClipboardItem) {
        let data: [UInt8]? = lock.withLock {
            // An odd id is ours to choose; the server never uses one.
            guard id % 2 == 0, serial == localSerial, case let .mime(m) = item else { return nil }
            if let d = localItems[m] { return d }
            // Any text flavour answers a text request.
            if Self.textMimes.contains(m) { return localItems[Self.textMime] }
            return nil
        }
        guard let data else {
            send(.clipboard(.abort(id: id)), [])
            return
        }
        lock.withLock { outgoing[id] = Outgoing(data: data) }
        pump(id)
    }

    /// Send chunks while the window allows: data chunks, then an empty one
    /// marked done, which ends the transfer (as gliff's serve loop does).
    private func pump(_ id: UInt32) {
        while true {
            let next: (ClientMsg, [UInt8])? = lock.withLock {
                guard var o = outgoing[id], o.unacked.count < Self.window else { return nil }
                let start = o.offset
                let len = min(Self.chunk, o.data.count - start)
                let done = len == 0
                let msg = ClientMsg.clipboard(.data(id: id, offset: UInt64(start), dataLen: UInt32(len), done: done))
                let payload = Array(o.data[start..<start + len])
                if done {
                    outgoing[id] = nil
                } else {
                    o.offset += len
                    o.unacked.append(UInt64(o.offset))
                    outgoing[id] = o
                }
                return (msg, payload)
            }
            guard let (msg, payload) = next else { return }
            send(msg, payload)
        }
    }

    private func onAck(id: UInt32, received: UInt64) {
        let ok: Bool = lock.withLock {
            guard var o = outgoing[id] else { return true } // finished or aborted
            guard received <= UInt64(o.offset) else { return false }
            o.unacked.removeAll { $0 <= received }
            outgoing[id] = o
            return true
        }
        if ok {
            pump(id)
        } else {
            lock.withLock { outgoing[id] = nil }
            send(.clipboard(.abort(id: id)), [])
        }
    }

    // MARK: Remote -> Mac

    /// Fetch the remote clipboard as `mime`. The completion gets nil when
    /// the remote no longer offers it, refuses, or the transfer breaks.
    public func fetch(mime: String, completion: @escaping ([UInt8]?) -> Void) {
        let msg: ClientMsg? = lock.withLock {
            guard let serial = remoteSerial else { return nil }
            let id = nextId
            nextId &+= 2
            incoming[id] = Incoming(mime: mime, completion: completion)
            return .clipboard(.request(id: id, serial: serial, item: .mime(mime)))
        }
        guard let msg else {
            completion(nil)
            return
        }
        send(msg, [])
    }

    /// `fetch`, waiting up to `timeout` seconds. Must not run on the
    /// session's own thread, which delivers the data.
    public func fetchSync(mime: String, timeout: TimeInterval = 10) -> [UInt8]? {
        let done = DispatchSemaphore(value: 0)
        let box = Box()
        fetch(mime: mime) { data in
            box.data = data
            done.signal()
        }
        guard done.wait(timeout: .now() + timeout) == .success else { return nil }
        return box.data
    }

    private func onData(id: UInt32, offset: UInt64, dataLen: UInt32, done: Bool, payload: [UInt8]) {
        enum Outcome { case ack(UInt64), complete([UInt8], ([UInt8]?) -> Void, UInt64), fail(([UInt8]?) -> Void), ignore }
        let outcome: Outcome = lock.withLock {
            guard var t = incoming[id] else { return .ignore }
            let len = Int(dataLen)
            guard offset == UInt64(t.buffer.count), len <= Self.chunk, len <= payload.count,
                  t.buffer.count + len <= Self.maxItem else {
                incoming[id] = nil
                return .fail(t.completion)
            }
            t.buffer += payload[0..<len]
            let received = UInt64(t.buffer.count)
            if done {
                incoming[id] = nil
                return .complete(t.buffer, t.completion, received)
            }
            incoming[id] = t
            return .ack(received)
        }
        switch outcome {
        case let .ack(received):
            send(.clipboard(.ack(id: id, received: received)), [])
        case let .complete(data, completion, received):
            send(.clipboard(.ack(id: id, received: received)), [])
            completion(data)
        case let .fail(completion):
            send(.clipboard(.abort(id: id)), [])
            completion(nil)
        case .ignore:
            break
        }
    }

    private func onRemoteOffer(serial: UInt32, mimeTypes: [String]) {
        let usable = mimeTypes.filter { Self.textMimes.contains($0) || $0.hasPrefix("image/") }
        lock.withLock {
            remoteSerial = serial
            remoteMimes = mimeTypes
            seenServer = serial
        }
        if !usable.isEmpty { onRemoteOffer?(mimeTypes) }
    }

    // MARK: Plumbing

    /// A clipboard message from the server, with its payload.
    public func handle(_ msg: ClipboardWire, payload: [UInt8]) {
        switch msg {
        case let .offer(serial, mimeTypes, _, _):
            onRemoteOffer(serial: serial, mimeTypes: mimeTypes)
        case let .request(id, serial, item):
            serve(id: id, serial: serial, item: item)
        case let .data(id, offset, dataLen, done):
            onData(id: id, offset: offset, dataLen: dataLen, done: done, payload: payload)
        case let .ack(id, received):
            onAck(id: id, received: received)
        case let .abort(id):
            let completion: (([UInt8]?) -> Void)? = lock.withLock {
                outgoing[id] = nil
                return incoming.removeValue(forKey: id)?.completion
            }
            completion?(nil)
        }
    }

    /// The connection is gone: fail any paste still waiting.
    public func close() {
        let waiting = lock.withLock { () -> [([UInt8]?) -> Void] in
            defer { incoming.removeAll(); outgoing.removeAll(); remoteSerial = nil }
            return incoming.values.map(\.completion)
        }
        waiting.forEach { $0(nil) }
    }

    /// The remote offer's mime types, for the Mac side to advertise.
    public var remoteOffer: [String] { lock.withLock { remoteMimes } }
}

private final class Box {
    var data: [UInt8]?
}
