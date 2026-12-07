import Foundation

/// Hyprland commands run on the remote through `RemoteShell`, for actions
/// gliff's protocol has no message for.
public enum Hyprland {
    /// Points hyprctl at the running Hyprland, which a plain ssh login lacks.
    public static let environment =
        "export HYPRLAND_INSTANCE_SIGNATURE=\"$(ls -t \"/run/user/$(id -u)/hypr/\" 2>/dev/null | head -1)\""

    /// Turns powered-off screens back on, so a session does not start on a
    /// black picture. The first form is for Lua configs, the second for
    /// classic hyprland.conf setups.
    public static let wakeScreens =
        #"hyprctl dispatch 'hl.dsp.dpms({ action = "on" })' >/dev/null 2>&1 || hyprctl dispatch dpms on >/dev/null 2>&1"#

    /// Locks the session as its own lock shortcut does: Omarchy's lock
    /// command if there is one, else logind's lock signal, which hypridle
    /// and similar idle daemons act on. Run through the user's systemd
    /// manager, which has the session's environment that an ssh login
    /// lacks.
    public static let lockScreen =
        "systemd-run --user --quiet --collect omarchy-system-lock || loginctl lock-session"

    /// Moves to the neighbouring workspace on the focused monitor (`by` is
    /// +1 or -1), as Hyprland's own workspace swipe does.
    public static func switchWorkspace(by step: Int) -> String {
        let target = step >= 0 ? "r+\(step)" : "r\(step)"
        return #"hyprctl dispatch 'hl.dsp.focus({ workspace = "\#(target)" })' >/dev/null 2>&1 || hyprctl dispatch workspace \#(target) >/dev/null 2>&1"#
    }

    /// The range Hyprland's cursor zoom is kept in.
    public static let zoomRange = 1.0...10.0

    /// Sets Hyprland's screen zoom around the cursor (1 is off).
    public static func setZoom(_ factor: Double) -> String {
        let f = min(max(factor, zoomRange.lowerBound), zoomRange.upperBound)
        let v = String(format: "%.3f", f)
        return #"hyprctl eval 'hl.config({ cursor = { zoom_factor = \#(v) } })' >/dev/null 2>&1 || hyprctl keyword cursor:zoom_factor \#(v) >/dev/null 2>&1"#
    }
}

/// Quotes `s` for a POSIX shell, so it reaches the command as one word
/// whatever it contains.
public func shellQuote(_ s: String) -> String {
    "'" + s.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
}

/// A long-lived `ssh HOST sh` that runs commands without paying for a new
/// ssh connection each time. Commands are fire-and-forget; their output is
/// discarded. If the shell has died (the link dropped), the next command
/// starts a new one.
public final class RemoteShell {
    public let host: String
    private let sshPath: String
    private let queue = DispatchQueue(label: "gliff.remote-shell")
    private var process: Process?
    private var input: FileHandle?

    public init(host: String, sshPath: String = "/usr/bin/ssh") {
        self.host = host
        self.sshPath = sshPath
    }

    /// Runs one line of shell on the remote, in order with earlier lines.
    public func run(_ line: String) {
        queue.async { [weak self] in self?.write(line) }
    }

    /// Ends the shell after the commands already given have run: its input
    /// closes, so the remote sh exits when done. Waits up to `timeout` for
    /// that, then stops ssh.
    public func close(timeout: TimeInterval = 2) {
        queue.sync {
            try? input?.close()
            if let p = process {
                let deadline = Date().addingTimeInterval(timeout)
                while p.isRunning, Date() < deadline { usleep(20_000) }
                if p.isRunning { p.terminate() }
            }
            process = nil
            input = nil
        }
    }

    deinit {
        try? input?.close()
        process?.terminate()
    }

    private func write(_ line: String) {
        if process?.isRunning != true { launch() }
        guard let input else { return }
        do {
            try input.write(contentsOf: Data((line + "\n").utf8))
        } catch {
            // The shell went away mid-write: try once more on a fresh one.
            launch()
            try? self.input?.write(contentsOf: Data((line + "\n").utf8))
        }
    }

    private func launch() {
        signal(SIGPIPE, SIG_IGN)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: sshPath)
        p.arguments = ["-T", "-o", "BatchMode=yes", "--", host, "sh"]
        let pipe = Pipe()
        p.standardInput = pipe
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
        } catch {
            process = nil
            input = nil
            return
        }
        process = p
        input = pipe.fileHandleForWriting
        try? input?.write(contentsOf: Data((Hyprland.environment + "\n").utf8))
    }
}

/// Runs a shell command on the remote once and returns its exit status and
/// standard output; for commands whose answer matters.
public enum RemoteCommand {
    public static func run(host: String, _ script: String, sshPath: String = "/usr/bin/ssh") -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: sshPath)
        p.arguments = ["-T", "-o", "BatchMode=yes", "--", host, script]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return (-1, "") }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
