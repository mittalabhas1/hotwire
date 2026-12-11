import Foundation

/// Debug log at ~/Library/Logs/Hotwire/hotwire.log (owner-only, rotated at 1 MB to hotwire.log.1).
/// It records what Hotwire did and why: connection details WITHOUT passwords, the client command with the
/// SQL elided, timings, and the database's error text. Query output is truncated.
enum Log {
    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Hotwire/hotwire.log")

    private static let queue = DispatchQueue(label: "dev.hotwire.log")
    private static let maxBytes = 1_000_000

    static func write(_ message: String) {
        let now = Date()
        queue.async {
            let fm = FileManager.default
            let dir = url.deletingLastPathComponent()
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > maxBytes {
                let old = url.appendingPathExtension("1")
                try? fm.removeItem(at: old)
                try? fm.moveItem(at: url, to: old)
            }
            if !fm.fileExists(atPath: url.path) {
                fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }

            let line = "\(stamp(now))  \(message)\n"
            if let handle = try? FileHandle(forWritingTo: url), let data = line.data(using: .utf8) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            }
        }
    }

    /// Blocks until queued lines are on disk (used by tests and at quit).
    static func flush() { queue.sync {} }

    private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = .current
        return f
    }()

    private static func stamp(_ date: Date) -> String { formatter.string(from: date) }

    /// Truncates and flattens text for a single log line.
    static func clip(_ text: String, _ limit: Int = 300) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: "⏎")
        return flat.count > limit ? String(flat.prefix(limit)) + "…(\(flat.count) chars)" : flat
    }
}
