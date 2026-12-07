import Foundation

/// Turns trackpad gestures into Hyprland actions: pinch to zoom, two-finger
/// double-tap to toggle zoom, three-finger swipes between workspaces.
/// Commands go out through `run`, at most `maxRate` zoom updates a second,
/// with the last one always sent when the pinch ends.
public final class GestureMapper {
    public private(set) var zoom = 1.0
    public static let maxRate = 30.0
    private var lastSent = -Double.infinity
    private var sentZoom = 1.0
    private let run: (String) -> Void

    public init(run: @escaping (String) -> Void) {
        self.run = run
    }

    /// A pinch step: `magnification` as AppKit reports it (0.1 is 10%
    /// bigger), at `time` seconds; `ended` on the gesture's last event.
    public func pinch(_ magnification: Double, at time: TimeInterval, ended: Bool) {
        let range = Hyprland.zoomRange
        zoom = min(max(zoom * (1 + magnification), range.lowerBound), range.upperBound)
        // Close to 1 means off: snap, so a pinch back out really ends zoom.
        if ended, zoom < 1.05 { zoom = 1 }
        if ended || time - lastSent >= 1 / Self.maxRate {
            send(at: time)
        }
    }

    /// Two-finger double-tap: zoom in to 2x, or back out.
    public func toggleZoom(at time: TimeInterval) {
        zoom = zoom > 1 ? 1 : 2
        send(at: time)
    }

    /// A swipe as AppKit reports it: deltaX is +1 for fingers moving left,
    /// which (as with macOS Spaces) shows the workspace to the right.
    public func swipe(deltaX: Double, deltaY: Double) {
        guard deltaX != 0, abs(deltaX) >= abs(deltaY) else { return }
        run(Hyprland.switchWorkspace(by: deltaX > 0 ? 1 : -1))
    }

    /// Undo any zoom, e.g. when disconnecting.
    public func resetZoom() {
        guard zoom != 1 || sentZoom != 1 else { return }
        zoom = 1
        send(at: .infinity)
    }

    private func send(at time: TimeInterval) {
        guard zoom != sentZoom else { return }
        lastSent = time
        sentZoom = zoom
        run(Hyprland.setZoom(zoom))
    }
}
