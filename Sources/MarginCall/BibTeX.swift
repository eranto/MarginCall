import Foundation

struct BibEntry: Equatable {
    let type: String                 // lowercased: article, inproceedings, …
    let key: String
    let fields: [String: String]     // lowercased names, values without outer braces or quotes
    let line: Int                    // 1-based line of the "@"
    let range: NSRange               // whole entry, in the file's text (UTF-16)

    func field(_ name: String) -> String? {
        guard let v = fields[name]?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return nil }
        return v
    }

    /// Surnames of the authors (or editors), in order.
    var surnames: [String] {
        guard let raw = field("author") ?? field("editor") else { return [] }
        return BibTeX.plain(raw).components(separatedBy: " and ").compactMap { person -> String? in
            let p = person.trimmingCharacters(in: .whitespaces)
            if p.isEmpty { return nil }
            if let comma = p.firstIndex(of: ",") { return String(p[..<comma]).trimmingCharacters(in: .whitespaces) }
            return p.split(separator: " ").last.map(String.init)
        }
    }

    /// A one-line reference for tooltips: "Toch and Lev (2012). Title. Venue."
    var summary: String {
        let names = surnames
        var who: String
        switch names.count {
        case 0: who = ""
        case 1: who = names[0]
        case 2: who = names[0] + " and " + names[1]
        default: who = names[0] + " et al."
        }
        if let y = field("year") { who += who.isEmpty ? y : " (\(y))" }
        var parts = who.isEmpty ? [] : [who]
        if let t = field("title") { parts.append(BibTeX.plain(t)) }
        if let v = field("journal") ?? field("booktitle") ?? field("publisher") ?? field("howpublished") { parts.append(BibTeX.plain(v)) }
        return parts.joined(separator: ". ")
    }
}

enum BibTeX {
    private static let markupRe = try! NSRegularExpression(pattern: #"\\[a-zA-Z]+\s*|\\.|[{}~]"#)

    /// Field text with TeX markup removed, for display and comparison.
    static func plain(_ s: String) -> String {
        let t = s.replacingOccurrences(of: "~", with: " ")
        let stripped = markupRe.stringByReplacingMatches(in: t, range: NSRange(location: 0, length: (t as NSString).length), withTemplate: "")
        return stripped.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Parses the entries of a .bib file. Tolerant: anything it cannot read is skipped.
    static func parse(_ text: String) -> [BibEntry] {
        let u = Array(text.utf16)
        let n = u.count
        var out: [BibEntry] = []
        var i = 0
        var line = 1
        func ch(_ c: Character) -> UInt16 { c.utf16.first! }
        let at = ch("@"), lbrace = ch("{"), rbrace = ch("}"), lparen = ch("("), rparen = ch(")")
        let comma = ch(","), equals = ch("="), quote = ch("\""), hash = ch("#"), backslash = ch("\\"), newline = ch("\n"), percent = ch("%")
        func isSpace(_ c: UInt16) -> Bool { c == 32 || c == 9 || c == 10 || c == 13 }
        func isNameChar(_ c: UInt16) -> Bool {
            (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c == 45
        }
        func str(_ a: Int, _ b: Int) -> String { String(utf16CodeUnits: Array(u[a..<b]), count: b - a) }

        while i < n {
            let c = u[i]
            if c == newline { line += 1; i += 1; continue }
            if c == percent {                       // comment line
                while i < n, u[i] != newline { i += 1 }
                continue
            }
            guard c == at else { i += 1; continue }
            let entryStart = i
            let entryLine = line
            i += 1
            let typeStart = i
            while i < n, isNameChar(u[i]) { i += 1 }
            let type = str(typeStart, i).lowercased()
            while i < n, isSpace(u[i]) { if u[i] == newline { line += 1 }; i += 1 }
            guard i < n, u[i] == lbrace || u[i] == lparen, !type.isEmpty else { continue }
            let close = u[i] == lbrace ? rbrace : rparen
            i += 1
            if type == "comment" || type == "preamble" || type == "string" {
                var depth = 1
                while i < n, depth > 0 {
                    if u[i] == newline { line += 1 }
                    if u[i] == lbrace || u[i] == lparen { depth += 1 } else if u[i] == rbrace || u[i] == rparen { depth -= 1 }
                    i += 1
                }
                continue
            }
            // Key
            while i < n, isSpace(u[i]) { if u[i] == newline { line += 1 }; i += 1 }
            let keyStart = i
            while i < n, u[i] != comma, u[i] != close, !isSpace(u[i]) { i += 1 }
            let key = str(keyStart, i)
            var fields: [String: String] = [:]
            var ok = false
            // Fields
            while i < n {
                while i < n, isSpace(u[i]) || u[i] == comma { if u[i] == newline { line += 1 }; i += 1 }
                if i < n, u[i] == close { i += 1; ok = true; break }
                let nameStart = i
                while i < n, isNameChar(u[i]) { i += 1 }
                let name = str(nameStart, i).lowercased()
                while i < n, isSpace(u[i]) { if u[i] == newline { line += 1 }; i += 1 }
                guard i < n, u[i] == equals, !name.isEmpty else { break }
                i += 1
                var value = ""
                // A value is one or more pieces joined by '#': {braced}, "quoted", or a bare word or number.
                while i < n {
                    while i < n, isSpace(u[i]) { if u[i] == newline { line += 1 }; i += 1 }
                    guard i < n else { break }
                    if u[i] == lbrace {
                        var depth = 0
                        let s = i + 1
                        while i < n {
                            if u[i] == newline { line += 1 }
                            if u[i] == backslash { i += 2; continue }
                            if u[i] == lbrace { depth += 1 } else if u[i] == rbrace { depth -= 1; if depth == 0 { break } }
                            i += 1
                        }
                        value += str(s, min(i, n))
                        i = min(i + 1, n)
                    } else if u[i] == quote {
                        var depth = 0
                        let s = i + 1
                        i += 1
                        while i < n {
                            if u[i] == newline { line += 1 }
                            if u[i] == backslash { i += 2; continue }
                            if u[i] == lbrace { depth += 1 } else if u[i] == rbrace { depth -= 1 }
                            else if u[i] == quote, depth == 0 { break }
                            i += 1
                        }
                        value += str(s, min(i, n))
                        i = min(i + 1, n)
                    } else {
                        let s = i
                        while i < n, u[i] != comma, u[i] != close, u[i] != hash, !isSpace(u[i]) { i += 1 }
                        value += str(s, i)
                    }
                    while i < n, isSpace(u[i]) { if u[i] == newline { line += 1 }; i += 1 }
                    if i < n, u[i] == hash { i += 1; continue }
                    break
                }
                if fields[name] == nil { fields[name] = value }
            }
            if ok, !key.isEmpty {
                out.append(BibEntry(type: type, key: key, fields: fields, line: entryLine,
                                    range: NSRange(location: entryStart, length: i - entryStart)))
            }
        }
        return out
    }

    /// Fields BibTeX styles expect for the common entry types.
    static func missingFields(_ e: BibEntry) -> [String] {
        var need: [String]
        switch e.type {
        case "article": need = ["author", "title", "journal", "year"]
        case "inproceedings", "conference": need = ["author", "title", "booktitle", "year"]
        case "book": need = ["title", "publisher", "year"]
        case "incollection": need = ["author", "title", "booktitle", "year"]
        case "phdthesis", "mastersthesis": need = ["author", "title", "school", "year"]
        case "techreport": need = ["author", "title", "institution", "year"]
        default: need = ["title"]
        }
        var missing = need.filter { e.field($0) == nil }
        if e.type == "book", e.field("author") == nil, e.field("editor") == nil { missing.insert("author", at: 0) }
        // biblatex writes the year as "date" and the journal as "journaltitle".
        if e.field("date") != nil { missing.removeAll { $0 == "year" } }
        if e.field("journaltitle") != nil { missing.removeAll { $0 == "journal" } }
        return missing
    }

    private static let stopWords: Set<String> = ["a", "an", "the", "on", "of", "for", "to", "in", "and", "towards", "toward", "is", "are", "do", "does", "how", "why", "what", "with", "from", "at", "by"]

    /// Lowercase ASCII letters and digits only.
    static func slug(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        return String(folded.unicodeScalars.filter { $0.isASCII && (CharacterSet.alphanumerics.contains($0)) }).lowercased()
    }

    /// "toch2012privacy": first surname, year, first meaningful title word. Made unique against `taken`.
    static func makeKey(surname: String?, year: String?, title: String?, taken: Set<String>) -> String {
        let name = slug(surname ?? "")
        let y = String((year ?? "").filter { $0.isNumber }.prefix(4))
        let word = plain(title ?? "").split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map { slug(String($0)) }.first { !$0.isEmpty && !stopWords.contains($0) } ?? ""
        var base = name + y + word
        if base.isEmpty { base = "ref" }
        if !taken.contains(base) { return base }
        for suffix in "bcdefghijklmnopqrstuvwxyz" where !taken.contains(base + String(suffix)) { return base + String(suffix) }
        return base + "-\(taken.count)"
    }

    /// Rewrites the citation key of a single BibTeX entry.
    static func replacingKey(in entry: String, with key: String) -> String {
        guard let re = try? NSRegularExpression(pattern: #"^(\s*@\w+\s*[{(]\s*)[^,\s]*"#) else { return entry }
        let ns = entry as NSString
        guard let m = re.firstMatch(in: entry, range: NSRange(location: 0, length: ns.length)) else { return entry }
        return ns.substring(with: m.range(at: 1)) + key + ns.substring(from: NSMaxRange(m.range))
    }

    /// Titles reduced to a form in which the same paper compares equal.
    static func normalizedTitle(_ e: BibEntry) -> String? {
        guard let t = e.field("title") else { return nil }
        let s = slug(plain(t))
        return s.count >= 12 ? s : nil
    }

    private static let citeRe = try! NSRegularExpression(
        pattern: #"\\(?:[a-zA-Z]*cite[a-zA-Z]*|nocite)\*?(?:\s*\[[^\]]*\])*\s*\{([^}]*)\}"#)

    /// Every key cited in a TeX source, ignoring commented-out text. "*" appears when \nocite{*} is used.
    static func citedKeys(in tex: String) -> [(key: String, line: Int)] {
        var out: [(String, Int)] = []
        var lineNo = 0
        for raw in tex.components(separatedBy: "\n") {
            lineNo += 1
            guard raw.contains("cite") else { continue }
            var line = raw
            if let r = line.range(of: #"(?<!\\)%"#, options: .regularExpression) { line = String(line[..<r.lowerBound]) }
            let ns = line as NSString
            for m in citeRe.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                for k in ns.substring(with: m.range(at: 1)).split(separator: ",") {
                    let key = k.trimmingCharacters(in: .whitespaces)
                    if !key.isEmpty { out.append((key, lineNo)) }
                }
            }
        }
        return out
    }
}
