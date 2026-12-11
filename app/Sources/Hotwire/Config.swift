import Foundation

/// Optional app-level settings from ~/.config/hotwire/config.json. Every key has a default,
/// so the file doesn't need to exist. Database credentials do NOT go here: they live in
/// `connections.json` inside the sql folder.
struct AppConfig: Decodable, Sendable {
    let refreshMinutes: Int
    let numberStyle: NumberStyle
    let sqlDir: String?           // defaults to the repo's sql/ folder, else ~/.config/hotwire/sql

    static let defaults = AppConfig(refreshMinutes: 5, numberStyle: .international, sqlDir: nil)

    enum CodingKeys: String, CodingKey {
        case refreshMinutes = "refresh_minutes"
        case numberStyle = "number_style"
        case sqlDir = "sql_dir"
    }

    init(refreshMinutes: Int, numberStyle: NumberStyle, sqlDir: String?) {
        self.refreshMinutes = refreshMinutes
        self.numberStyle = numberStyle
        self.sqlDir = sqlDir
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let minutes = try c.decodeIfPresent(Int.self, forKey: .refreshMinutes) ?? 5
        refreshMinutes = min(max(minutes, 1), 1440)
        numberStyle = try c.decodeIfPresent(NumberStyle.self, forKey: .numberStyle) ?? .international
        sqlDir = try c.decodeIfPresent(String.self, forKey: .sqlDir)
    }

    var sqlDirectory: URL {
        if let s = sqlDir, !s.isEmpty {
            return URL(fileURLWithPath: (s as NSString).expandingTildeInPath, isDirectory: true)
        }
        // build.sh records the repo's sql/ folder in Info.plist so the app finds it after install.
        if let s = Bundle.main.object(forInfoDictionaryKey: "HotwireDefaultSQLDir") as? String, !s.isEmpty {
            return URL(fileURLWithPath: s, isDirectory: true)
        }
        return ConfigStore.directory.appendingPathComponent("sql", isDirectory: true)
    }
}

enum ConfigStore {
    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/hotwire", isDirectory: true)
    static let url = directory.appendingPathComponent("config.json")

    static let template = """
    {
      "refresh_minutes": 5,
      "number_style": "international"
    }

    """

    /// Writes a starter config (used by "Edit Config…"). Returns true if it created one.
    @discardableResult
    static func createTemplateIfMissing() -> Bool {
        guard !FileManager.default.fileExists(atPath: url.path) else { return false }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (try? template.write(to: url, atomically: true, encoding: .utf8)) != nil
    }

    /// Missing file means defaults; a file that exists but is invalid is an error.
    static func load() throws -> AppConfig {
        guard let data = try? Data(contentsOf: url) else { return .defaults }
        do { return try JSONDecoder().decode(AppConfig.self, from: data) } catch let e as DecodingError {
            throw ConfigError("config.json: " + describe(e))
        }
    }

    static func describe(_ e: DecodingError) -> String {
        switch e {
        case .keyNotFound(let key, _):          return "missing \"\(key.stringValue)\""
        case .typeMismatch(_, let ctx),
             .valueNotFound(_, let ctx),
             .dataCorrupted(let ctx):
            let path = ctx.codingPath.map(\.stringValue).joined(separator: ".")
            if path.isEmpty { return ctx.debugDescription.isEmpty ? "not valid JSON" : ctx.debugDescription }
            return "\"\(path)\": \(ctx.debugDescription)"
        @unknown default:                       return "invalid"
        }
    }
}

struct ConfigError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
