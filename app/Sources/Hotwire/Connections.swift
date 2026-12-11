import Foundation

/// One database, described in `<sql folder>/connections.json`. That folder is git-ignored and the file is
/// kept owner-only (0600). Passwords are not stored in it: they live in the macOS Keychain.
struct Connection: Decodable, Sendable {
    enum Kind: String, Sendable { case postgres, mysql, sqlite }

    let kind: Kind
    let host: String
    let port: Int?
    let database: String?
    let user: String?
    let password: String?
    let sslmode: String?        // postgres only: require, verify-full, …
    let path: String?           // sqlite only
    let client: String?         // optional absolute path to psql / mysql / sqlite3
    let readOnly: Bool          // ask the server for a read-only session (default true)

    enum CodingKeys: String, CodingKey {
        case type, host, port, database, user, password, sslmode, path, client
        case readOnly = "read_only"
    }

    private init(_ c: Connection, password: String?) {
        kind = c.kind; host = c.host; port = c.port; database = c.database; user = c.user
        self.password = password
        sslmode = c.sslmode; path = c.path; client = c.client; readOnly = c.readOnly
    }

    func withPassword(_ password: String?) -> Connection { Connection(self, password: password) }

    /// For the debug log: everything except the password itself.
    var logDescription: String {
        "\(kind.rawValue) host=\(host) port=\(port.map(String.init) ?? "default") db=\(database ?? path ?? "-") "
            + "user=\(user ?? "-") sslmode=\(sslmode ?? "default") read_only=\(readOnly) "
            + "password=\((password ?? "").isEmpty ? "NONE" : "set")"
    }

    /// Plain-text `password` in connections.json is only read so it can be moved into the Keychain.
    var isLocalHost: Bool { ["127.0.0.1", "localhost", "::1"].contains(host) }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type).lowercased() {
        case "postgres", "postgresql", "pg": kind = .postgres
        case "mysql", "mariadb":             kind = .mysql
        case "sqlite", "sqlite3":            kind = .sqlite
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type, in: c, debugDescription: "type must be postgres, mysql or sqlite")
        }
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? "127.0.0.1"
        port = try c.decodeIfPresent(Int.self, forKey: .port)
        database = try c.decodeIfPresent(String.self, forKey: .database)
        user = try c.decodeIfPresent(String.self, forKey: .user)
        password = try c.decodeIfPresent(String.self, forKey: .password)
        sslmode = try c.decodeIfPresent(String.self, forKey: .sslmode)
        path = try c.decodeIfPresent(String.self, forKey: .path)
        client = try c.decodeIfPresent(String.self, forKey: .client)
        readOnly = try c.decodeIfPresent(Bool.self, forKey: .readOnly) ?? true
    }
}

struct ConnectionsFile: Decodable, Sendable {
    let defaultName: String?
    let connections: [String: Connection]

    enum CodingKeys: String, CodingKey { case defaultName = "default", connections }

    /// The connection a query uses: its `-- connection:` name, else "default", else the only one.
    /// The password comes from the Keychain (a leftover plain-text one in the file is a fallback).
    func resolve(_ name: String?) throws -> Connection {
        let key = name ?? defaultName ?? (connections.count == 1 ? connections.keys.first : nil)
        guard let key else { throw FetchError.noDefaultConnection }
        guard let c = connections[key] else { throw FetchError.unknownConnection(key) }
        return c.withPassword(Keychain.get(ConnectionStore.account(key)) ?? c.password)
    }
}

enum ConnectionStore {
    static let fileName = "connections.json"

    static func url(in directory: URL) -> URL { directory.appendingPathComponent(fileName) }

    /// Keychain account holding a connection's password.
    static func account(_ connection: String) -> String { "connection:\(connection)" }

    static let template = """
    {
      "default": "main",
      "connections": {
        "main": {
          "type": "postgres",
          "host": "db.example.com",
          "port": 5432,
          "database": "app",
          "user": "readonly",
          "sslmode": "require"
        }
      }
    }

    """

    /// Writes a placeholder connections file on first run. Returns true if it created one.
    @discardableResult
    static func createTemplateIfMissing(in directory: URL) -> Bool {
        let file = url(in: directory)
        guard !FileManager.default.fileExists(atPath: file.path) else { return false }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard (try? template.write(to: file, atomically: true, encoding: .utf8)) != nil else { return false }
        restrictPermissions(file)
        return true
    }

    static func load(in directory: URL) throws -> ConnectionsFile {
        let file = url(in: directory)
        guard let data = try? Data(contentsOf: file) else {
            throw ConfigError("No connections.json — choose Edit Connections…")
        }
        restrictPermissions(file)
        let parsed: ConnectionsFile
        do { parsed = try JSONDecoder().decode(ConnectionsFile.self, from: data) } catch let e as DecodingError {
            throw ConfigError("connections.json: " + ConfigStore.describe(e))
        }
        if parsed.connections.values.contains(where: { $0.host == "db.example.com" }) {
            throw ConfigError("Fill in connections.json — choose Edit Connections…")
        }
        migratePasswords(parsed, file: file, data: data)
        return parsed
    }

    /// Moves any plain-text password out of connections.json into the Keychain, then rewrites the
    /// file without it. A password is only removed from the file once the Keychain has it.
    private static func migratePasswords(_ parsed: ConnectionsFile, file: URL, data: Data) {
        let pending = parsed.connections.filter { !($0.value.password ?? "").isEmpty }
        guard !pending.isEmpty,
              var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var conns = root["connections"] as? [String: Any] else { return }
        var changed = false
        for (name, c) in pending {
            guard let password = c.password, Keychain.set(account(name), password),
                  var entry = conns[name] as? [String: Any] else { continue }
            entry.removeValue(forKey: "password")
            conns[name] = entry
            changed = true
        }
        guard changed else { return }
        root["connections"] = conns
        if let out = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) {
            try? out.write(to: file, options: .atomic)
            restrictPermissions(file)
        }
    }

    /// The file holds passwords: make it readable by you only.
    private static func restrictPermissions(_ file: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
