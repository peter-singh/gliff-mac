import CoreGraphics

/// Window sizing for a mirror of the remote screen.
public enum WindowFit {
    /// The first-time size: one stream pixel per screen pixel when it fits in
    /// 95% of `room`, otherwise scaled down, keeping the stream's shape.
    public static func initialContentSize(stream: CGSize, backingScale: CGFloat, room: CGSize) -> CGSize {
        var size = CGSize(width: stream.width / backingScale, height: stream.height / backingScale)
        let fit = min(room.width * 0.95 / size.width, room.height * 0.95 / size.height, 1)
        size = CGSize(width: (size.width * fit).rounded(), height: (size.height * fit).rounded())
        if size.width < 480 { size = CGSize(width: stream.width / 2, height: stream.height / 2) }
        return size
    }

    /// A remembered size, corrected to the stream's shape (the remote's
    /// resolution may have changed since): the width is kept and the height
    /// follows, unless that would not fit in `room`, in which case the height
    /// is kept and the width follows.
    public static func restoredContentSize(saved: CGSize, stream: CGSize, room: CGSize) -> CGSize {
        guard stream.width > 0, stream.height > 0, saved.width > 0, saved.height > 0 else { return saved }
        let aspect = stream.width / stream.height
        var size = CGSize(width: saved.width, height: (saved.width / aspect).rounded())
        if size.height > room.height {
            size = CGSize(width: (saved.height * aspect).rounded(), height: saved.height)
        }
        return size
    }
}
