import Foundation

/// One BSR Kieztag: a day on which BSR collects bulky waste at a venue in a district.
struct Kieztag: Identifiable, Hashable, Sendable {
    let district: String
    /// ISO date, "2026-12-12".
    let day: String
    /// "HH:MM".
    let start: String
    let end: String
    /// Ortsteil.
    let area: String
    let plz: String
    /// Full venue text, lines joined with ", ".
    let venue: String
    let notes: String
    let cancelled: Bool
    /// "Standortänderung": the venue changed recently.
    let moved: Bool
    /// Cleaned street to geocode.
    let query: String

    /// Key of the geocode cache, the same as `bsr.py`'s `geo_key` so its cache can seed this one.
    var geoKey: String { "\(query)|\(plz)" }
    var id: String { "\(day) \(start) \(geoKey)" }

    var startsAt: Date { Self.date(day, start) }
    var endsAt: Date { Self.date(day, end) }

    static let berlin = TimeZone(identifier: "Europe/Berlin")!

    private static func date(_ day: String, _ time: String) -> Date {
        let d = day.split(separator: "-").compactMap { Int($0) }
        let t = time.split(separator: ":").compactMap { Int($0) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = berlin
        return calendar.date(from: DateComponents(year: d[0], month: d[1], day: d[2], hour: t[0], minute: t[1]))!
    }
}

/// Parses bsr.de/meinkieztag: one `<table>` per district, preceded by an `<h2>` with the district's name, five columns:
/// Datum | Uhrzeit | Ortsteil/PLZ | Veranstaltungsort | Hinweise. The cells are hand-edited, so parsing is forgiving.
/// A line-by-line port of `programming/bvg/bsr.py` (`parse_page`); keep the two in step, since the geocode cache is keyed on `query`.
enum KieztagPage {
    static let url = URL(string: "https://www.bsr.de/meinkieztag")!

    static func parse(_ html: String, today: Date = .now) -> [Kieztag] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Kieztag.berlin
        let todayParts = calendar.dateComponents([.year, .month, .day], from: today)
        var out: [Kieztag] = []
        for (district, rawCells) in tableRows(html) {
            let cells = Array((rawCells + Array(repeating: "", count: 5)).prefix(5))
            guard let day = parseDay(cells[0], today: todayParts), !cells[3].isEmpty else { continue }
            let (start, end) = parseTimes(cells[1])
            let (area, plz) = parseArea(cells[2])
            let notes = cells[4].replacingOccurrences(of: "\n", with: " ")
            let moved = movedPattern.matches(notes)
            out.append(Kieztag(
                district: district, day: day, start: start, end: end, area: area, plz: plz,
                venue: joinWrapped(lines(cells[3])).joined(separator: ", "),
                notes: notes,
                cancelled: cancelledPattern.matches(notes),
                moved: moved,
                query: geocodeQuery(cells[3], moved: moved)
            ))
        }
        // Stable, like Python's sort: same-day same-time rows keep page order.
        return out.enumerated()
            .sorted { ($0.element.day, $0.element.start, $0.offset) < ($1.element.day, $1.element.start, $1.offset) }
            .map(\.element)
    }

    // MARK: HTML → rows (the `_TableParser` state machine)

    /// (district, cell texts) for every table row with at least four cells and some text.
    /// Cell text keeps `<br>`/`<p>` breaks as newlines; each line has its whitespace collapsed, and empty lines are dropped.
    static func tableRows(_ html: String) -> [(String, [String])] {
        var rows: [(String, [String])] = []
        var h2 = "", inH2 = false, district = "", inTable = false
        var row: [String]?
        var cell: [String]?

        for token in tokens(html) {
            switch token {
            case .start(let tag):
                if tag == "h2" {
                    inH2 = true; h2 = ""
                } else if tag == "table" {
                    inTable = true; district = h2
                } else if tag == "tr", inTable {
                    row = []
                } else if tag == "td", row != nil {
                    cell = []
                } else if tag == "br" || tag == "p", cell != nil {
                    cell!.append("\n")
                }
            case .end(let tag):
                if tag == "h2" {
                    inH2 = false
                } else if tag == "table" {
                    inTable = false
                } else if tag == "td", let text = cell, row != nil {
                    let lines = text.joined().components(separatedBy: "\n").map { collapse($0) }
                    row!.append(lines.filter { !$0.isEmpty }.joined(separator: "\n"))
                    cell = nil
                } else if tag == "tr", let cells = row {
                    if cells.count >= 4, cells.contains(where: { !$0.isEmpty }) { rows.append((district, cells)) }
                    row = nil
                }
            case .text(let text):
                if inH2 { h2 += text.trimmingCharacters(in: .whitespacesAndNewlines) }
                if cell != nil { cell!.append(text) }
            }
        }
        return rows
    }

    /// Python's `re.sub(r"\s+", " ", line).strip()`.
    private static func collapse(_ line: String) -> String {
        whitespace.replace(in: line, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private enum Token { case start(String), end(String), text(String) }

    /// Start tags, end tags and text runs (entities decoded). Comments, doctype, script and style are skipped.
    private static func tokens(_ html: String) -> [Token] {
        let cleaned = skipped.replace(in: html, with: "")
        var tokens: [Token] = []
        var last = cleaned.startIndex
        let ns = cleaned as NSString
        for match in tag.regex.matches(in: cleaned, range: NSRange(location: 0, length: ns.length)) {
            let range = Range(match.range, in: cleaned)!
            if last < range.lowerBound { tokens.append(.text(decodeEntities(String(cleaned[last..<range.lowerBound])))) }
            let name = ns.substring(with: match.range(at: 2)).lowercased()
            let isEnd = match.range(at: 1).length > 0
            let selfClosing = ns.substring(with: match.range).hasSuffix("/>")
            if isEnd {
                tokens.append(.end(name))
            } else {
                tokens.append(.start(name))
                if selfClosing { tokens.append(.end(name)) }
            }
            last = range.upperBound
        }
        if last < cleaned.endIndex { tokens.append(.text(decodeEntities(String(cleaned[last...])))) }
        return tokens
    }

    private static let skipped = Pattern(#"<!--.*?-->|<script\b.*?</script\s*>|<style\b.*?</style\s*>|<![^>]*>|<\?[^>]*>"#, [.caseInsensitive, .dotMatchesLineSeparators])
    private static let tag = Pattern(#"<(/?)([a-zA-Z][a-zA-Z0-9]*)(?:"[^"]*"|'[^']*'|[^'">])*>"#)

    private static let namedEntities: [String: String] = [
        "nbsp": "\u{A0}", "amp": "&", "quot": "\"", "lt": "<", "gt": ">", "apos": "'",
        "auml": "ä", "ouml": "ö", "uuml": "ü", "Auml": "Ä", "Ouml": "Ö", "Uuml": "Ü", "szlig": "ß",
        "ndash": "–", "mdash": "—", "shy": "\u{AD}", "bdquo": "„", "ldquo": "“", "rdquo": "”", "sbquo": "‚", "lsquo": "‘", "rsquo": "’",
    ]
    private static let entity = Pattern(#"&(#[xX][0-9a-fA-F]+|#[0-9]+|[a-zA-Z]+);"#)

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let ns = text as NSString
        var out = "", last = 0
        for match in entity.regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            let name = ns.substring(with: match.range(at: 1))
            var decoded: String?
            if name.hasPrefix("#x") || name.hasPrefix("#X") {
                decoded = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String($0) }
            } else if name.hasPrefix("#") {
                decoded = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String($0) }
            } else {
                decoded = namedEntities[name]
            }
            out += decoded ?? ns.substring(with: match.range)
            last = match.range.location + match.range.length
        }
        return out + ns.substring(from: last)
    }

    // MARK: Cell parsing

    private static let dayPattern = Pattern(#"(\d{1,2})\.(\d{1,2})\.(\d{2,4})"#)

    /// "12.12.2026" → "2026-12-12". Typos like "24.10.206" get the year that puts the date closest to today.
    static func parseDay(_ cell: String, today: DateComponents) -> String? {
        guard let m = dayPattern.firstMatch(cell), let d = Int(m[1]), let mo = Int(m[2]) else { return nil }
        let y = m[3]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Kieztag.berlin
        func valid(_ year: Int) -> Date? {
            let components = DateComponents(year: year, month: mo, day: d)
            guard components.isValidDate(in: calendar) else { return nil }
            return calendar.date(from: components)
        }
        let year: Int
        if y.count == 4 {
            year = Int(y)!
            guard valid(year) != nil else { return nil }
        } else {
            let now = calendar.date(from: today)!
            let options = (-1...1).compactMap { k in valid(today.year! + k).map { (today.year! + k, $0) } }
            guard let best = options.min(by: { abs($0.1.timeIntervalSince(now)) < abs($1.1.timeIntervalSince(now)) }) else { return nil }
            year = best.0
        }
        return String(format: "%04d-%02d-%02d", year, mo, d)
    }

    private static let timePattern = Pattern(#"(\d{1,2})[:.](\d{1,2})"#)

    /// "10:00 - 13:00 Uhr" → ("10:00", "13:00"); "13:0" means 13:00. Without two times, 08:00–18:00.
    static func parseTimes(_ cell: String) -> (String, String) {
        let times = timePattern.allMatches(cell)
        guard times.count >= 2 else { return ("08:00", "18:00") }
        func format(_ m: [String]) -> String {
            let minutes = m[2].count < 2 ? m[2] + String(repeating: "0", count: 2 - m[2].count) : m[2]
            return String(format: "%02d:%02d", Int(m[1])!, Int(minutes)!)
        }
        return (format(times[0]), format(times[1]))
    }

    private static func lines(_ cell: String) -> [String] {
        cell.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    /// Joins "Neu-Hohen-" + "schönhausen" style hyphenated line breaks.
    static func joinWrapped(_ lines: [String]) -> [String] {
        var out: [String] = []
        for line in lines {
            if let previous = out.last, previous.hasSuffix("-"), line.first?.isLowercase == true {
                out[out.count - 1] = String(previous.dropLast()) + line
            } else {
                out.append(line)
            }
        }
        return out
    }

    private static let plzPattern = Pattern(#"\b\d{5}\b"#)

    static func parseArea(_ cell: String) -> (area: String, plz: String) {
        let lines = joinWrapped(lines(cell))
        let plz = lines.lazy.compactMap { plzPattern.firstMatch($0)?[0] }.first ?? ""
        let area = lines.map { plzPattern.replace(in: $0, with: "").trimmingCharacters(in: .whitespacesAndNewlines) }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (area, plz)
    }

    private static let notStreet = Pattern(#"^(?:Parkplatz|Parkhafen|Wendehammer)\b"#)
    private static let houseNumberLine = Pattern(#"^\d+[\w\s\-–/]*$"#)
    private static let parenthesis = Pattern(#"\(.*?\)"#)
    private static let opposite = Pattern(#"\s+(?:ggü\.?|gegenüber)\s*"#, [.caseInsensitive])
    private static let cut = Pattern(#"\s+(?:ggü\.?|gegenüber|Ecke|zw\.|zwischen|vor|neben|am|auf)\b.*$|,.*$"#, [.caseInsensitive])
    private static let numberRange = Pattern(#"(\d+)\s*[a-z]?\s*[-–/]\s*\d+\s*[a-z]?"#)
    private static let slashTail = Pattern(#"\s*/.*$"#)
    private static let brokenHyphen = Pattern(#"(?<=\w)- (?=\w)"#)
    private static let whitespace = Pattern(#"\s+"#)

    private static func isStreetLine(_ line: String) -> Bool {
        guard let first = line.first, first.isUppercase else { return false }
        return !notStreet.matches(line)
    }

    /// The street (and house number) to geocode from the venue cell.
    static func geocodeQuery(_ venueCell: String, moved: Bool = false) -> String {
        let lines = joinWrapped(lines(venueCell))
        let starts = lines.indices.filter { isStreetLine(lines[$0]) }
        // On "Standortänderung" the cell lists old + new address; the new one comes last.
        let i = (moved ? starts.last : starts.first) ?? 0
        var first = lines[i]
        // "Ahrenshooper Str." + "12-16" on the next line
        if i + 1 < lines.count, houseNumberLine.matches(lines[i + 1]) {
            first = "\(first) \(lines[i + 1])"
        }
        var q = parenthesis.replace(in: first, with: "")
        q = opposite.replace(in: q, with: " ")  // "Soldiner Str. ggü. 89" → "Soldiner Str. 89"
        q = cut.replace(in: q, with: "")
        q = numberRange.replace(in: q, with: "$1")  // "12-16" → "12"
        q = slashTail.replace(in: q, with: "")  // "Prinzenallee 39/ Soldiner Straße" → "Prinzenallee 39"
        q = brokenHyphen.replace(in: q, with: "-")  // "Erich-Lodemann- Straße"
        return whitespace.replace(in: q, with: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,-–"))
    }

    private static let cancelledPattern = Pattern(#"abgesagt|fällt\b.*\baus|entfällt|storniert"#, [.caseInsensitive, .dotMatchesLineSeparators])
    private static let movedPattern = Pattern(#"Standort\s*änderung|Standortwechsel|neuer Standort"#, [.caseInsensitive])
}

/// NSRegularExpression (ICU) wrapper: unlike Swift Regex literals it has lookbehind and the same Unicode `\w`/`\b`/`\s` as Python's `re`.
struct Pattern: @unchecked Sendable {
    let regex: NSRegularExpression

    init(_ pattern: String, _ options: NSRegularExpression.Options = []) {
        regex = try! NSRegularExpression(pattern: pattern, options: options)
    }

    private func whole(_ s: String) -> NSRange { NSRange(location: 0, length: (s as NSString).length) }

    func matches(_ s: String) -> Bool { regex.firstMatch(in: s, range: whole(s)) != nil }

    /// Group 0 and every capture group; a group that didn't take part is "".
    func firstMatch(_ s: String) -> [String]? {
        regex.firstMatch(in: s, range: whole(s)).map { groups($0, in: s) }
    }

    func allMatches(_ s: String) -> [[String]] {
        regex.matches(in: s, range: whole(s)).map { groups($0, in: s) }
    }

    func replace(in s: String, with template: String) -> String {
        regex.stringByReplacingMatches(in: s, range: whole(s), withTemplate: template)
    }

    private func groups(_ match: NSTextCheckingResult, in s: String) -> [String] {
        let ns = s as NSString
        return (0..<match.numberOfRanges).map { i in
            let range = match.range(at: i)
            return range.location == NSNotFound ? "" : ns.substring(with: range)
        }
    }
}
