import Foundation

/// Copies local files and folders into a folder on the remote (Downloads by
/// default) with scp. Nothing there is overwritten: a name already taken
/// gets a number, as Finder does ("notes (2).txt").
public enum Upload {
    public struct Result: Equatable {
        /// Each local file's name on the remote, in order.
        public var remoteNames: [String]
        public var failed: [String]
    }

    /// `name`, or "name (2).ext", "name (3).ext"... whichever is not in `taken`.
    public static func uniqueName(for name: String, taken: Set<String>) -> String {
        guard taken.contains(name) else { return name }
        let ns = name as NSString
        var ext = ns.pathExtension
        var stem = ns.deletingPathExtension
        // A dotfile like ".bashrc" has no extension to keep apart.
        if stem.isEmpty { stem = name; ext = "" }
        var n = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)"
            if !taken.contains(candidate) { return candidate }
            n += 1
        }
    }

    /// Remote names for `names`, avoiding `taken` and each other.
    public static func plan(_ names: [String], taken: Set<String>) -> [String] {
        var taken = taken
        return names.map { name in
            let unique = uniqueName(for: name, taken: taken)
            taken.insert(unique)
            return unique
        }
    }

    /// Splits NUL-separated output (GNU find's -printf '%f\0').
    public static func parseNames(_ output: String) -> Set<String> {
        Set(output.split(separator: "\0").map(String.init).filter { !$0.isEmpty })
    }

    /// Upload `files` into `folder` (relative to the remote home). Blocks:
    /// call off the main thread. `progress` gets each file's name as it starts.
    public static func run(_ files: [URL], host: String, folder: String = "Downloads",
                           progress: (Int, String) -> Void = { _, _ in }) -> Result {
        let list = RemoteCommand.run(host: host,
            "mkdir -p -- \(shellQuote(folder)) && find \(shellQuote(folder)) -mindepth 1 -maxdepth 1 -printf '%f\\0'")
        let names = files.map(\.lastPathComponent)
        let remote = plan(names, taken: list.status == 0 ? parseNames(list.output) : [])
        var failed: [String] = []
        for (i, file) in files.enumerated() {
            progress(i, names[i])
            // -s: SFTP mode, so the remote path is taken literally, never by a shell.
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/scp")
            p.arguments = ["-s", "-q", "-r", "-p", "-o", "BatchMode=yes", "--", file.path, "\(host):\(folder)/\(remote[i])"]
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            if (try? p.run()) == nil {
                failed.append(names[i])
                continue
            }
            p.waitUntilExit()
            if p.terminationStatus != 0 { failed.append(names[i]) }
        }
        return Result(remoteNames: remote, failed: failed)
    }
}
