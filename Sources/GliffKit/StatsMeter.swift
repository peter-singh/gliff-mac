import Foundation

/// What the statistics overlay shows: rates over the last interval.
public struct StatsReading: Equatable {
    public var fps: Double
    public var megabitsPerSecond: Double
    /// Average decode time per picture in the interval; nil with no pictures.
    public var decodeMs: Double?
    public var rttMs: Double?
    public var keyframes: Int
    public var decodeErrors: Int

    /// Two short lines for the overlay.
    public var lines: [String] {
        var first = [String(format: "%.0f fps", fps), String(format: "%.1f Mbit/s", megabitsPerSecond)]
        if let rttMs { first.append(String(format: "ping %.0f ms", rttMs)) }
        var second: [String] = []
        if let decodeMs { second.append(String(format: "decode %.1f ms", decodeMs)) }
        second.append("keyframes \(keyframes)")
        second.append("errors \(decodeErrors)")
        return [first.joined(separator: " · "), second.joined(separator: " · ")]
    }
}

/// Turns a session's running totals into per-second rates. Feed it a
/// snapshot every so often; each reading covers the time since the last.
public struct StatsMeter {
    private var last: (stats: SessionStats, at: TimeInterval)?

    public init() {}

    /// The rates since the previous call, or nil on the first call (or if
    /// no time has passed). Counters going backwards mean a new session:
    /// that call starts over.
    public mutating func update(_ stats: SessionStats, at time: TimeInterval) -> StatsReading? {
        defer { last = (stats, time) }
        guard let last, time > last.at, stats.frames >= last.stats.frames, stats.bytes >= last.stats.bytes else { return nil }
        let dt = time - last.at
        let frames = stats.frames - last.stats.frames
        return StatsReading(
            fps: Double(frames) / dt,
            megabitsPerSecond: Double(stats.bytes - last.stats.bytes) * 8 / dt / 1_000_000,
            decodeMs: frames > 0 ? (stats.decodeSeconds - last.stats.decodeSeconds) * 1000 / Double(frames) : nil,
            rttMs: stats.rttMs,
            keyframes: stats.keyframes,
            decodeErrors: stats.decodeErrors)
    }

    public mutating func reset() { last = nil }
}
