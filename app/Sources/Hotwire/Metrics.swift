import Foundation

enum NumberStyle: String, Decodable, Sendable {
    case international   // 1,234,567 / 1.2M
    case indian          // 12,34,567 / 12.3L / 1.2Cr
}

enum ValueFormat: String, Decodable, Sendable {
    case auto, integer, number, currency, percent, text
}

/// One value shown on the Touch Bar: a single column of a query's first row.
struct Tile: Equatable, Sendable {
    enum Value: Equatable, Sendable { case number(Double), text(String) }

    let id: String          // "<file>.<column>"
    let source: String      // the .sql file this tile came from
    let label: String
    let value: Value
    let previous: Double?   // from the `<column>__prev` column, if present
    let format: ValueFormat
    let symbol: String
    let decimals: Int?
    let compact: Bool       // false: show the full figure (₹1,23,613) instead of ₹1.2L
    let style: NumberStyle

    var deltaPct: Double? {
        guard case .number(let v) = value, let p = previous, p != 0 else { return nil }
        return (v - p) / abs(p) * 100
    }

    var formattedValue: String {
        switch value {
        case .text(let s):
            return s
        case .number(let v):
            switch format {
            case .text:     return Tile.trim(v, decimals ?? 2)
            case .percent:  return Tile.fixed(v, decimals ?? 1) + "%"
            case .integer:  return Tile.grouped(v, style)
            case .currency: return symbol + (compact ? Tile.compact(v, decimals ?? 1, style)
                                                     : Tile.grouped(v, style, decimals: decimals ?? 0))
            case .number:   return compact ? Tile.compact(v, decimals ?? 1, style)
                                           : Tile.grouped(v, style, decimals: decimals ?? 0)
            case .auto:
                let whole = v == v.rounded() && abs(v) < 1e9
                return whole ? Tile.grouped(v, style) : Tile.compact(v, decimals ?? 1, style)
            }
        }
    }

    /// "▲8%" / "▼3%", nil when there is nothing to compare against.
    var formattedDelta: String? {
        guard let d = deltaPct else { return nil }
        return (d >= 0 ? "▲" : "▼") + String(format: "%.0f%%", abs(d))
    }

    // MARK: - Number formatting

    static func fixed(_ x: Double, _ decimals: Int) -> String {
        String(format: "%.\(max(0, decimals))f", x)
    }

    /// Fixed decimals, then drop trailing zeros: 12.0 -> "12", 12.50 -> "12.5".
    static func trim(_ x: Double, _ decimals: Int) -> String {
        var s = fixed(x, decimals)
        if s.contains(".") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        return s
    }

    /// 1_240_000 -> "1.2M" (international) or "12.4L" (indian).
    static func compact(_ x: Double, _ decimals: Int, _ style: NumberStyle) -> String {
        let steps: [(Double, String)] = style == .indian
            ? [(1e7, "Cr"), (1e5, "L"), (1e3, "K")]
            : [(1e9, "B"), (1e6, "M"), (1e3, "K")]
        for (divisor, suffix) in steps where abs(x) >= divisor {
            return trim(x / divisor, decimals) + suffix
        }
        return trim(x, decimals)
    }

    /// 1203456 -> "1,203,456" (international) or "12,03,456" (indian); `decimals` keeps a fraction.
    static func grouped(_ x: Double, _ style: NumberStyle, decimals: Int = 0) -> String {
        let text = fixed(abs(x), decimals)
        let parts = text.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let fraction = parts.count > 1 ? "." + parts[1] : ""
        let isZero = !text.contains(where: { $0 != "0" && $0 != "." })
        let sign = (x < 0 && !isZero) ? "-" : ""

        var rest = Substring(parts[0])
        guard rest.count > 3 else { return sign + rest + fraction }
        var groups = [String(rest.suffix(3))]
        rest = rest.dropLast(3)
        let size = style == .indian ? 2 : 3
        while !rest.isEmpty {
            groups.insert(String(rest.suffix(size)), at: 0)
            rest = rest.dropLast(min(size, rest.count))
        }
        return sign + groups.joined(separator: ",") + fraction
    }
}

enum TileParser {
    static func norm(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: " ", with: "_")
    }

    /// "refund_rate" -> "Refund Rate". Names that already contain capitals are left alone.
    static func pretty(_ name: String) -> String {
        let words = name.split(whereSeparator: { $0 == "_" || $0 == " " })
        if name.contains(where: { $0.isUppercase }) { return words.joined(separator: " ") }
        return words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// Turns the first result row into tiles, keeping column order.
    /// A column named `<x>__prev` is not shown; it feeds the ▲/▼ comparison on `<x>`.
    static func parse(query: SQLQuery, style: NumberStyle, columns: [String], row: [Any]) -> [Tile] {
        var previous: [String: Double] = [:]
        for (col, raw) in zip(columns, row) {
            let key = norm(col)
            if key.hasSuffix("__prev"), let n = number(raw) { previous[String(key.dropLast(6))] = n }
        }

        var tiles: [Tile] = []
        for (col, raw) in zip(columns, row) {
            let key = norm(col)
            if key.hasSuffix("__prev") { continue }
            let cfg = query.columns[key]
            let format = cfg?.format ?? (key.hasSuffix("_pct") || key.hasSuffix("_percent") ? .percent : .auto)
            guard let value = value(raw, format) else { continue }
            tiles.append(Tile(
                id: "\(query.file).\(key)", source: query.file,
                label: cfg?.label ?? pretty(col), value: value, previous: previous[key],
                format: format, symbol: cfg?.symbol ?? "", decimals: cfg?.decimals, compact: cfg?.compact ?? true, style: style))
        }
        return tiles
    }

    private static func value(_ raw: Any, _ format: ValueFormat) -> Tile.Value? {
        if raw is NSNull { return nil }
        if format == .text { return .text("\(raw)") }
        if let n = number(raw) { return .number(n) }
        if let s = raw as? String, !s.isEmpty { return .text(s) }
        return nil
    }

    private static func number(_ raw: Any) -> Double? {
        if let n = raw as? NSNumber { return n.doubleValue }
        if let s = raw as? String {
            let cleaned = s.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)
            return Double(cleaned)
        }
        return nil
    }
}
