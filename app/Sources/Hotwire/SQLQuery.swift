import Foundation

struct ColumnConfig: Sendable {
    var label: String?
    var format: ValueFormat?
    var symbol: String?
    var decimals: Int?
    var compact: Bool?
}

/// One `.sql` file from the sql folder. Display options live in `-- key: value`
/// comment lines at the top of the file:
///
///     -- title: Revenue today
///     -- strip: revenue                  (column shown on the Control Strip button)
///     -- connection: warehouse           (a name from connections.json; default if omitted)
///     -- url: https://…                  (opened when you tap the tile)
///     -- format.revenue: currency $      (auto | integer | number | currency | percent | text)
///     -- label.revenue: Revenue
///     -- decimals.revenue: 1
///     -- compact.revenue: off            (full figure, ₹1,23,613, instead of ₹1.2L)
///
/// The query must return one row; every column becomes a tile.
struct SQLQuery: Sendable {
    let file: String
    let title: String
    let sql: String
    let connection: String?
    let strip: String?
    let url: URL?
    let columns: [String: ColumnConfig]   // keyed by normalised column name

    static func load(directory: URL) -> [SQLQuery] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return files
            .filter { $0.pathExtension.lowercased() == "sql" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .compactMap(parse)
    }

    static func parse(_ fileURL: URL) -> SQLQuery? {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return nil }

        // Header directives: leading "-- key: value" comment lines.
        var meta: [String: String] = [:]
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { continue }
            guard t.hasPrefix("--") else { break }
            let body = t.dropFirst(2).trimmingCharacters(in: .whitespaces)
            guard let colon = body.firstIndex(of: ":") else { continue }
            let key = body[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = body[body.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if key.range(of: #"^[a-z_]+(\.[a-z0-9_]+)?$"#, options: .regularExpression) != nil {
                meta[key] = value
            }
        }

        var columns: [String: ColumnConfig] = [:]
        for (key, value) in meta {
            let parts = key.split(separator: ".", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let column = TileParser.norm(parts[1])
            var cfg = columns[column] ?? ColumnConfig()
            switch parts[0] {
            case "format":
                let words = value.split(separator: " ", maxSplits: 1).map(String.init)
                cfg.format = ValueFormat(rawValue: words.first?.lowercased() ?? "")
                if words.count > 1 { cfg.symbol = words[1].trimmingCharacters(in: .whitespaces) }
            case "symbol":   cfg.symbol = value
            case "label":    cfg.label = value
            case "decimals": cfg.decimals = Int(value)
            case "compact":  cfg.compact = !["off", "false", "no", "0"].contains(value.lowercased())
            default: continue
            }
            columns[column] = cfg
        }

        var sql = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while sql.hasSuffix(";") {
            sql.removeLast()
            sql = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !sql.isEmpty else { return nil }

        let name = fileURL.deletingPathExtension().lastPathComponent
        let link = meta["url"].flatMap { $0.hasPrefix("http") ? URL(string: $0) : nil }
        return SQLQuery(
            file: fileURL.lastPathComponent,
            title: meta["title"].flatMap { $0.isEmpty ? nil : $0 } ?? TileParser.pretty(name),
            sql: sql,
            connection: meta["connection"].flatMap { $0.isEmpty ? nil : $0 },
            strip: meta["strip"].flatMap { $0.isEmpty ? nil : $0 },
            url: link,
            columns: columns)
    }
}
