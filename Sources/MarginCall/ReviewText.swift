import Foundation

/// Text handling for referee reports: splitting a pasted report into points and finding the part of the
/// paper each one is about. Everything here is a best guess that the author can correct.
enum ReviewText {
    struct RawPoint: Equatable {
        let reviewer: String
        let text: String
    }

    private static let reviewerRe = try! NSRegularExpression(
        pattern: #"^[\s#*=_>-]*(reviewer|review|referee|meta[- ]?review(?:er)?|associate editor|area chair|editor|AE|AC)\b\s*#?\s*([0-9]{1,2}|[A-Z])?\b[\s*_]*[:.\-–—]?[\s*_]*(.*)$"#,
        options: [.caseInsensitive])
    private static let itemRe = try! NSRegularExpression(
        pattern: #"^\s*(?:\d{1,2}[.)]|\(\d{1,2}\)|\([a-z]\)|[-*•–]|[A-Z]{1,2}\d{1,2}(?:\.\d{1,2})?[.:)])\s+(\S.*)$"#)

    /// Splits a pasted report into points. A point is a numbered or bulleted item, or a paragraph.
    static func split(_ text: String) -> [RawPoint] {
        var out: [RawPoint] = []
        var reviewer = "Reviewer"
        var block: [String] = []
        func flush() {
            let joined = block.joined(separator: " ").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            block = []
            guard joined.count >= 25 else { return }
            // Form headings such as "Weaknesses:" or "Detailed comments for the authors:".
            if joined.count < 70, joined.hasSuffix(":") { return }
            out.append(RawPoint(reviewer: reviewer, text: joined))
        }
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flush(); continue }
            let ns = line as NSString
            let whole = NSRange(location: 0, length: ns.length)
            if let m = reviewerRe.firstMatch(in: line, range: whole) {
                let kind = ns.substring(with: m.range(at: 1))
                let id = m.range(at: 2).location == NSNotFound ? "" : ns.substring(with: m.range(at: 2))
                var rest = ns.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespaces)
                if rest.hasPrefix("("), rest.hasSuffix(")") || rest.hasSuffix("):") { rest = "" }
                // "Review of related work is thin" is prose, not a header: a header names a reviewer or stands alone.
                if !id.isEmpty || rest.count <= 3 {
                    flush()
                    let k = kind.lowercased()
                    let name: String
                    if k.hasPrefix("meta") { name = "Meta-review" }
                    else if k == "ae" || k == "associate editor" { name = "Associate Editor" }
                    else if k == "ac" || k == "area chair" { name = "Area Chair" }
                    else if k == "editor" { name = "Editor" }
                    else { name = "Reviewer" }
                    reviewer = id.isEmpty ? name : name + " " + id.uppercased()
                    if rest.count > 3 { block.append(rest) }
                    continue
                }
            }
            if let m = itemRe.firstMatch(in: line, range: whole) {
                flush()
                block.append(ns.substring(with: m.range(at: 1)))
            } else {
                block.append(line)
            }
        }
        flush()
        return out
    }

    // MARK: Explicit references ("Section 3.2", "Fig. 4")

    enum RefKind: String { case section, figure, table, equation, appendix, algorithm }

    private static let refRe = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z])(sections?|secs?\.?|§|figures?|figs?\.?|tables?|tabs?\.|equations?|eqs?\.?|appendix|appendices|algorithms?|algs?\.)\s*~?\s*\(?([0-9]{1,2}(?:\.[0-9]{1,2}){0,2}|[A-H])\b"#,
        options: [.caseInsensitive])

    static func explicitRefs(in text: String) -> [(kind: RefKind, number: String)] {
        let ns = text as NSString
        var out: [(RefKind, String)] = []
        for m in refRe.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let word = ns.substring(with: m.range(at: 1)).lowercased()
            let number = ns.substring(with: m.range(at: 2))
            let kind: RefKind
            if word.hasPrefix("sec") || word == "§" { kind = .section }
            else if word.hasPrefix("fig") { kind = .figure }
            else if word.hasPrefix("tab") { kind = .table }
            else if word.hasPrefix("eq") { kind = .equation }
            else if word.hasPrefix("app") { kind = .appendix }
            else { kind = .algorithm }
            // A bare letter is only a number for appendices and sections ("Appendix B"); "Table A" is rare prose.
            if number.first?.isLetter == true, kind != .appendix, kind != .section { continue }
            out.append((kind, number))
        }
        return out
    }

    /// What the .aux file says about numbered things: "figure.3" → its label, "section.2" → its title.
    struct AuxIndex {
        var labels: [String: String] = [:]      // anchor ("figure.3", "subsection.2.1") → label key
        var titles: [String: String] = [:]      // anchor → heading text
    }

    private static let newlabelRe = try! NSRegularExpression(pattern: #"\\newlabel\{([^}]+)\}\{\{[^{}]*\}\{[^{}]*\}\{(?:[^{}]|\{[^{}]*\})*\}\{([A-Za-z]+\*?\.[^}]*)\}"#)
    private static let tocRe = try! NSRegularExpression(pattern: #"\\contentsline\s*\{(?:sub)*section\}\{(?:\\numberline\s*\{[^}]*\})?(.*?)\}\{[^{}]*\}\{((?:sub)*section\.[^}]*)\}"#)

    static func parseAux(_ aux: String) -> AuxIndex {
        var index = AuxIndex()
        let ns = aux as NSString
        let whole = NSRange(location: 0, length: ns.length)
        for m in newlabelRe.matches(in: aux, range: whole) {
            let key = ns.substring(with: m.range(at: 1))
            let anchor = ns.substring(with: m.range(at: 2))
            if key.hasSuffix("@cref") { continue }
            if index.labels[anchor] == nil { index.labels[anchor] = key }
        }
        for m in tocRe.matches(in: aux, range: whole) {
            index.titles[ns.substring(with: m.range(at: 2))] = BibTeX.plain(ns.substring(with: m.range(at: 1)))
        }
        return index
    }

    /// The hyperref anchors a reference could have, most likely first.
    static func anchors(for kind: RefKind, number: String) -> [String] {
        switch kind {
        case .section, .appendix:
            let depth = number.split(separator: ".").count
            let names = depth == 1 ? ["section", "appendix", "chapter"] : (depth == 2 ? ["subsection", "section"] : ["subsubsection"])
            return names.map { $0 + "." + number }
        case .figure: return ["figure." + number]
        case .table: return ["table." + number]
        case .equation: return ["equation." + number]
        case .algorithm: return ["algorithm." + number, "algocf." + number]
        }
    }

    // MARK: Finding text in the sources

    private static let stop: Set<String> = [
        "about", "above", "after", "again", "against", "also", "although", "another", "authors", "author", "because",
        "before", "being", "below", "better", "between", "could", "paper", "papers", "section", "figure", "table",
        "there", "their", "these", "those", "which", "while", "would", "should", "where", "other", "further",
        "however", "think", "seems", "clear", "unclear", "please", "explain", "provide", "discuss", "discussion",
        "results", "result", "work", "works", "reader", "readers", "really", "rather", "since", "still", "things",
        "using", "used", "more", "most", "much", "many", "some", "such", "than", "that", "this", "they", "them",
        "then", "what", "when", "with", "without", "have", "having", "from", "does", "been", "were", "will", "into",
        "only", "very", "make", "makes", "need", "needs", "your", "like", "just", "them", "main", "might", "given",
    ]

    /// Distinct content words (four letters or more) of a text, lowercased.
    static func keywords(_ text: String) -> Set<String> {
        var out = Set<String>()
        for w in text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) where w.count >= 4 {
            let s = String(w)
            if !stop.contains(s), !s.allSatisfy({ $0.isNumber }) { out.insert(s) }
        }
        return out
    }

    struct Paragraph: Equatable {
        let line: Int        // 1-based line of its first line
        let text: String
    }

    /// Runs of consecutive non-blank lines. Comment-only lines are dropped.
    static func paragraphs(of text: String) -> [Paragraph] {
        var out: [Paragraph] = []
        var current: [String] = []
        var start = 0
        var n = 0
        func flush() {
            if !current.isEmpty { out.append(Paragraph(line: start, text: current.joined(separator: "\n"))) }
            current = []
        }
        for line in text.components(separatedBy: "\n") {
            n += 1
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { flush(); continue }
            if t.hasPrefix("%") { continue }
            if current.isEmpty { start = n }
            current.append(line)
        }
        flush()
        return out
    }

    static func paragraph(containing line: Int, in text: String) -> Paragraph? {
        let all = paragraphs(of: text)
        return all.last { $0.line <= line } ?? all.first
    }

    /// How alike two passages are, by shared content words (0…1).
    static func similarity(_ a: String, _ b: String) -> Double {
        let ka = keywords(a), kb = keywords(b)
        if ka.isEmpty || kb.isEmpty { return a == b ? 1 : 0 }
        return Double(ka.intersection(kb).count) / Double(ka.union(kb).count)
    }

    /// The paragraph of `text` most like `snapshot`, with its similarity.
    static func closestParagraph(to snapshot: String, in text: String) -> (paragraph: Paragraph, similarity: Double)? {
        var best: (Paragraph, Double)?
        for p in paragraphs(of: text) {
            if p.text == snapshot { return (p, 1) }
            let s = similarity(p.text, snapshot)
            if s > (best?.1 ?? 0) { best = (p, s) }
        }
        return best
    }

    private static let quoteRe = try! NSRegularExpression(pattern: #"["“”']([^"“”']{12,160})["“”']"#)

    /// The place in the sources a point most likely concerns, from the words it shares with the text.
    /// `sources` are (path, text) pairs. Returns nil when nothing stands out.
    static func bestMatch(for point: String, in sources: [(path: String, text: String)]) -> (path: String, line: Int)? {
        // A phrase the reviewer quoted, found verbatim, beats everything.
        let pns = point as NSString
        for m in quoteRe.matches(in: point, range: NSRange(location: 0, length: pns.length)) {
            let phrase = pns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
            guard phrase.split(separator: " ").count >= 3 else { continue }
            for (path, text) in sources {
                if let r = text.range(of: phrase, options: [.caseInsensitive]) {
                    return (path, text[..<r.lowerBound].components(separatedBy: "\n").count)
                }
            }
        }
        let words = keywords(point)
        guard words.count >= 3 else { return nil }
        var paras: [(path: String, para: Paragraph, words: Set<String>)] = []
        for (path, text) in sources {
            var body = text
            var skipped = 0
            if let r = text.range(of: "\\begin{document}") {     // never link into the preamble
                skipped = text[..<r.upperBound].components(separatedBy: "\n").count - 1
                body = String(text[r.upperBound...])
            }
            for p in paragraphs(of: body) {
                paras.append((path, Paragraph(line: p.line + skipped, text: p.text), keywords(p.text)))
            }
        }
        guard !paras.isEmpty else { return nil }
        // Rare words say more: weight each by how few paragraphs contain it.
        var frequency: [String: Int] = [:]
        for p in paras { for w in p.words where words.contains(w) { frequency[w, default: 0] += 1 } }
        var best: (score: Double, hits: Int, index: Int) = (0, 0, -1)
        var second = 0.0
        for (i, p) in paras.enumerated() {
            let shared = p.words.intersection(words)
            if shared.count < 2 { continue }
            let score = shared.reduce(0.0) { $0 + 1.0 / Double(frequency[$1] ?? 1).squareRoot() }
            if score > best.score { second = best.score; best = (score, shared.count, i) } else if score > second { second = score }
        }
        guard best.index >= 0, best.hits >= 3 || (best.hits == 2 && best.score >= 1.6), best.score >= second * 1.1 else { return nil }
        return (paras[best.index].path, paras[best.index].para.line)
    }
}
