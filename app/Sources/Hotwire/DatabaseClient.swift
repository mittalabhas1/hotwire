import Foundation

enum FetchError: LocalizedError {
    case unknownConnection(String), noDefaultConnection
    case clientMissing(name: String, hint: String)
    case sqliteMissing(String)
    case timedOut, queryFailed(String), noRows

    var errorDescription: String? {
        switch self {
        case .unknownConnection(let n):     return "No connection named \"\(n)\" in connections.json"
        case .noDefaultConnection:          return "Several connections: add \"default\" or `-- connection:`"
        case .clientMissing(let n, let h):  return "\(n) not found — \(h)"
        case .sqliteMissing(let p):         return "SQLite file not found: \(p)"
        case .timedOut:                     return "Query timed out"
        case .queryFailed(let m):           return m
        case .noRows:                       return "Query returned no rows"
        }
    }
}

/// Runs a query by invoking the database's own command-line client (psql, mysql, sqlite3), so Hotwire
/// needs no database drivers. Arguments are passed directly (no shell), and the password goes in an
/// environment variable rather than on the command line.
enum DatabaseClient {
    static let timeout: TimeInterval = 30

    static func run(_ query: SQLQuery, on conn: Connection, style: NumberStyle) async throws -> [Tile] {
        let started = Date()
        func ms() -> Int { Int(Date().timeIntervalSince(started) * 1000) }
        Log.write("[\(query.file)] start: \(conn.logDescription)")
        do {
            let tiles = try await execute(query, on: conn, style: style)
            Log.write("[\(query.file)] OK in \(ms()) ms: " + tiles.map { "\($0.label)=\($0.formattedValue)" }.joined(separator: ", "))
            return tiles
        } catch {
            let why = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            Log.write("[\(query.file)] FAILED in \(ms()) ms: \(why)")
            throw error
        }
    }

    private static func execute(_ query: SQLQuery, on conn: Connection, style: NumberStyle) async throws -> [Tile] {
        let call = try Invocation.make(conn, sql: query.sql)
        let shownArgs = call.args.map { $0 == query.sql ? "<sql \(query.sql.count) chars>" : $0 }
        Log.write("[\(query.file)] run: \(call.exe) \(shownArgs.joined(separator: " ")) (env: \(call.env.keys.sorted().joined(separator: ",")))")
        let result = try await Shell.run(exe: call.exe, args: call.args, env: call.env, input: call.stdin, timeout: timeout)

        let secret = conn.password
        func scrub(_ s: String) -> String {
            guard let secret, secret.count >= 4 else { return s }
            return s.replacingOccurrences(of: secret, with: "•••")
        }
        let text = String(decoding: result.stdout, as: UTF8.self)
        Log.write("[\(query.file)] exit=\(result.status) timed_out=\(result.timedOut) stdout=\(result.stdout.count)B stderr=\(result.stderr.count)B")
        if !result.stderr.isEmpty { Log.write("[\(query.file)] stderr: " + Log.clip(scrub(String(decoding: result.stderr, as: UTF8.self)), 1500)) }
        if !text.isEmpty { Log.write("[\(query.file)] stdout: " + Log.clip(scrub(text))) }

        if result.timedOut { throw FetchError.timedOut }
        guard result.status == 0 else { throw FetchError.queryFailed(cleanError(result.stderr, secret: conn.password)) }

        let rows = call.tabSeparated ? parseTSV(text) : CSV.parse(text)
        guard rows.count >= 2 else {
            Log.write("[\(query.file)] parsed \(rows.count) row(s) incl. header: need a header and one data row")
            throw FetchError.noRows
        }

        let row: [Any] = rows[1].map { field -> Any in
            if field.isEmpty || (call.tabSeparated && field == "NULL") { return NSNull() }
            return field
        }
        let tiles = TileParser.parse(query: query, style: style, columns: rows[0], row: row)
        if tiles.isEmpty {
            Log.write("[\(query.file)] row had no usable values. columns=\(rows[0])")
            throw FetchError.noRows
        }
        return tiles
    }

    static func parseTSV(_ text: String) -> [[String]] {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        return lines.map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
    }

    /// First non-empty stderr line, minus client prefixes.
    private static func cleanError(_ data: Data, secret: String?) -> String {
        var text = String(decoding: data, as: UTF8.self)
        if let secret, secret.count >= 4 { text = text.replacingOccurrences(of: secret, with: "•••") }
        let line = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? "Query failed"
        let trimmed = line
            .replacingOccurrences(of: "psql: error: ", with: "")
            .replacingOccurrences(of: "ERROR:  ", with: "")
            .replacingOccurrences(of: "ERROR: ", with: "")
        return String(trimmed.prefix(100))
    }
}

// MARK: - Building the client command

struct Invocation {
    let exe: String
    let args: [String]
    let env: [String: String]
    let tabSeparated: Bool
    var stdin: Data? = nil      // sqlite3 reads the SQL here: an argument starting with "--" would look like an option

    private static let searchDirs = [
        "/opt/homebrew/bin", "/usr/local/bin",
        "/opt/homebrew/opt/libpq/bin", "/usr/local/opt/libpq/bin",
        "/opt/homebrew/opt/mysql-client/bin", "/usr/local/opt/mysql-client/bin",
        "/Applications/Postgres.app/Contents/Versions/latest/bin",
        "/usr/bin",
    ]

    static func make(_ c: Connection, sql: String) throws -> Invocation {
        switch c.kind {
        case .postgres:
            let exe = try locate(["psql"], override: c.client, hint: "brew install libpq")
            var args = ["--csv", "-X", "-q", "-v", "ON_ERROR_STOP=1", "-h", c.host]
            if let p = c.port { args += ["-p", String(p)] }
            if let u = c.user { args += ["-U", u] }
            if let d = c.database { args += ["-d", d] }
            args += ["-c", sql]
            var env = ["PGCONNECT_TIMEOUT": "10", "PGAPPNAME": "hotwire"]
            if let pw = c.password { env["PGPASSWORD"] = pw }
            // Remote servers get TLS unless the connection says otherwise ("sslmode": "disable").
            if let s = c.sslmode { env["PGSSLMODE"] = s } else if !c.isLocalHost { env["PGSSLMODE"] = "require" }
            var opts = "-c statement_timeout=\(Int(DatabaseClient.timeout) * 1000)"
            if c.readOnly { opts += " -c default_transaction_read_only=on" }
            env["PGOPTIONS"] = opts
            return Invocation(exe: exe, args: args, env: env, tabSeparated: false)

        case .mysql:
            let exe = try locate(["mysql", "mariadb"], override: c.client, hint: "brew install mysql-client")
            var args = ["--batch", "--raw", "--connect-timeout=10", "-h", c.host]
            if let p = c.port { args += ["-P", String(p)] }
            if let u = c.user { args += ["-u", u] }
            if c.readOnly { args.append("--init-command=SET SESSION TRANSACTION READ ONLY") }
            args += ["-e", sql]
            if let d = c.database { args.append(d) }
            var env: [String: String] = [:]
            if let pw = c.password { env["MYSQL_PWD"] = pw }
            return Invocation(exe: exe, args: args, env: env, tabSeparated: true)

        case .sqlite:
            let exe = try locate(["sqlite3"], override: c.client, hint: "it ships with macOS")
            guard let raw = c.path ?? c.database else { throw FetchError.sqliteMissing("(no \"path\")") }
            let path = (raw as NSString).expandingTildeInPath
            guard FileManager.default.fileExists(atPath: path) else { throw FetchError.sqliteMissing(path) }
            var args = c.readOnly ? ["-readonly"] : []
            args += ["-csv", "-header", path]
            return Invocation(exe: exe, args: args, env: [:], tabSeparated: false, stdin: Data(sql.utf8))
        }
    }

    /// A GUI app has a minimal PATH, so look in the usual Homebrew / Postgres.app locations.
    private static func locate(_ names: [String], override: String?, hint: String) throws -> String {
        let fm = FileManager.default
        if let o = override {
            let p = (o as NSString).expandingTildeInPath
            if fm.isExecutableFile(atPath: p) { return p }
            throw FetchError.clientMissing(name: o, hint: "check \"client\" in connections.json")
        }
        for dir in searchDirs {
            for name in names where fm.isExecutableFile(atPath: dir + "/" + name) { return dir + "/" + name }
        }
        throw FetchError.clientMissing(name: names[0], hint: hint)
    }
}

// MARK: - Running a process

enum Shell {
    struct Result: Sendable {
        let stdout: Data
        let stderr: Data
        let status: Int32
        let timedOut: Bool
    }

    private final class Flag: @unchecked Sendable { var value = false }

    static func run(exe: String, args: [String], env: [String: String], input: Data? = nil, timeout: TimeInterval) async throws -> Result {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global().async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: exe)
                p.arguments = args
                p.environment = ProcessInfo.processInfo.environment.merging(env) { _, new in new }
                let out = Pipe(), err = Pipe()
                p.standardOutput = out
                p.standardError = err
                let inPipe = Pipe()
                p.standardInput = input == nil ? FileHandle.nullDevice : inPipe
                do { try p.run() } catch {
                    cont.resume(throwing: FetchError.clientMissing(name: (exe as NSString).lastPathComponent, hint: error.localizedDescription))
                    return
                }

                if let input {
                    DispatchQueue.global().async {
                        try? inPipe.fileHandleForWriting.write(contentsOf: input)
                        try? inPipe.fileHandleForWriting.close()
                    }
                }

                let timedOut = Flag()
                let killer = DispatchWorkItem { if p.isRunning { timedOut.value = true; p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)

                // Drain stderr on its own thread so a chatty client can't fill the pipe and deadlock.
                let errBox = DataBox()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global().async {
                    errBox.data = err.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                let stdout = out.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                p.waitUntilExit()
                killer.cancel()
                cont.resume(returning: Result(stdout: stdout, stderr: errBox.data,
                                              status: p.terminationStatus, timedOut: timedOut.value))
            }
        }
    }

    private final class DataBox: @unchecked Sendable { var data = Data() }
}

// MARK: - CSV

enum CSV {
    /// RFC 4180: quoted fields, doubled quotes, newlines inside quotes.
    static func parse(_ text: String) -> [[String]] {
        let s = Array(text.unicodeScalars)
        var rows: [[String]] = [], row: [String] = [], field = ""
        var inQuotes = false
        var i = 0
        while i < s.count {
            let c = s[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < s.count && s[i + 1] == "\"" { field.unicodeScalars.append(c); i += 1 } else { inQuotes = false }
                } else {
                    field.unicodeScalars.append(c)
                }
            } else {
                switch c {
                case "\"": inQuotes = true
                case ",":  row.append(field); field = ""
                case "\n": row.append(field); rows.append(row); row = []; field = ""
                case "\r": break
                default:   field.unicodeScalars.append(c)
                }
            }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }
}
