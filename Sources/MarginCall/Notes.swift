import SwiftUI
import AppKit

/// One review note found in the sources: a \todo-style command, or a "% TODO" comment.
struct NoteItem: Identifiable, Equatable {
    let path: String
    let range: NSRange      // in the file's text (UTF-16)
    let line: Int
    let raw: String         // exact source text of the note
    let text: String        // readable text, markup stripped
    let group: String       // "Eran", "Changed", "\todo", "Comments" …
    let isComment: Bool
    var id: String { "\(path)#\(range.location)#\(raw.count)" }
}

/// Enough of xcolor to show a note macro in its own colour: the base names, \definecolor, \colorlet
/// and mixes such as "violet!25" or "red!60!blue".
enum TeXColor {
    typealias RGB = (r: Double, g: Double, b: Double)

    static let base: [String: RGB] = [
        "red": (1, 0, 0), "green": (0, 1, 0), "blue": (0, 0, 1), "cyan": (0, 1, 1), "magenta": (1, 0, 1),
        "yellow": (1, 1, 0), "black": (0, 0, 0), "white": (1, 1, 1), "gray": (0.5, 0.5, 0.5),
        "darkgray": (0.25, 0.25, 0.25), "lightgray": (0.75, 0.75, 0.75), "brown": (0.75, 0.5, 0.25),
        "lime": (0.75, 1, 0), "olive": (0.5, 0.5, 0), "orange": (1, 0.5, 0), "pink": (1, 0.75, 0.75),
        "purple": (0.75, 0, 0.25), "teal": (0, 0.5, 0.5), "violet": (0.5, 0, 0.5),
    ]

    private static let defineRe = try! NSRegularExpression(
        pattern: #"\\(?:definecolor\s*\{([^}\n]+)\}\s*\{(HTML|rgb|RGB|gray)\}\s*\{([^}\n]+)\}|colorlet\s*\{([^}\n]+)\}\s*\{([^}\n]+)\})"#)

    /// Adds the colours a source file defines to `defined`, in the order they appear.
    static func collect(from text: String, into defined: inout [String: RGB]) {
        let ns = text as NSString
        for m in defineRe.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            func part(_ i: Int) -> String { ns.substring(with: m.range(at: i)).trimmingCharacters(in: .whitespaces) }
            if m.range(at: 4).location != NSNotFound {
                if let c = resolve(part(5), defined: defined) { defined[part(4)] = c }
                continue
            }
            if let c = parse(model: part(2), part(3)) { defined[part(1)] = c }
        }
    }

    /// A colour given in an explicit model: \definecolor{x}{HTML}{FF8800}, \textcolor[rgb]{1,0.5,0}{…}.
    static func parse(model: String, _ spec: String) -> RGB? {
        let spec = spec.trimmingCharacters(in: .whitespaces)
        let numbers = spec.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        switch model.trimmingCharacters(in: .whitespaces) {
        case "HTML":
            guard spec.count == 6, let v = Int(spec, radix: 16) else { return nil }
            return (Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
        case "rgb": return numbers.count == 3 ? (numbers[0], numbers[1], numbers[2]) : nil
        case "RGB": return numbers.count == 3 ? (numbers[0] / 255, numbers[1] / 255, numbers[2] / 255) : nil
        case "gray": return numbers.count == 1 ? (numbers[0], numbers[0], numbers[0]) : nil
        default: return nil
        }
    }

    /// The colour of a colour argument, with the optional model of \textcolor[model]{spec}.
    static func resolve(model: String?, _ spec: String, defined: [String: RGB]) -> RGB? {
        guard let model, !model.trimmingCharacters(in: .whitespaces).isEmpty else { return resolve(spec, defined: defined) }
        return parse(model: model, spec)
    }

    /// The colour an xcolor expression names, or nil when it uses a name this does not know.
    static func resolve(_ expression: String, defined: [String: RGB]) -> RGB? {
        let parts = expression.components(separatedBy: "!").map { $0.trimmingCharacters(in: .whitespaces) }
        func named(_ n: String) -> RGB? { defined[n] ?? base[n] }
        guard var cur = named(parts[0]) else { return nil }
        var i = 1
        while i < parts.count {
            guard let pct = Double(parts[i]), (0...100).contains(pct) else { return nil }
            var other: RGB = (1, 1, 1)
            if i + 1 < parts.count {
                guard let o = named(parts[i + 1]) else { return nil }
                other = o
            }
            let t = pct / 100
            cur = (cur.r * t + other.r * (1 - t), cur.g * t + other.g * (1 - t), cur.b * t + other.b * (1 - t))
            i += 2
        }
        return cur
    }
}

enum NoteScanner {
    private static let macroRe = try! NSRegularExpression(
        pattern: #"\\(?:re)?newcommand\*?\s*\{?\\([A-Za-z]+)\}?\s*\[\d\](?:\[[^\]\n]*\])?\s*\{[^\n]*\\todo"#)
    private static let commentRe = try! NSRegularExpression(pattern: #"(?m)(?<!\\)%+[ \t]*(?:TODO|FIXME|XXX)\b:?[ \t]*(.*)$"#)
    private static let markupRe = try! NSRegularExpression(pattern: #"\\[a-zA-Z]+\*?(?:\[[^\]]*\])?|[{}]"#)
    private static let labelRe = try! NSRegularExpression(pattern: #"^([A-Za-z]{2,14})\s*:\s*(\S.*)$"#, options: [.dotMatchesLineSeparators])

    /// Names of the document's own macros that wrap \todo (for example \mnote).
    static func wrapperMacros(in text: String) -> [String] {
        let ns = text as NSString
        return macroRe.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
    }

    private static let wrapperOptionsRe = try! NSRegularExpression(
        pattern: #"\\(?:re)?newcommand\*?\s*\{?\\([A-Za-z]+)\}?\s*\[\d\](?:\[[^\]\n]*\])?\s*\{[^\n]*?\\todo\s*\[([^\]\n]*)\]"#)
    private static let colorOptionRe = try! NSRegularExpression(pattern: #"(?:^|,)\s*(?:background)?color\s*=\s*([^,]+)"#)

    /// The colour each wrapper macro gives its notes, as written: "violet!25" for \todo[color=violet!25]{#1}.
    static func wrapperColorExpressions(in text: String) -> [String: String] {
        let ns = text as NSString
        var out: [String: String] = [:]
        for m in wrapperOptionsRe.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let options = ns.substring(with: m.range(at: 2))
            guard let c = colorOptionRe.firstMatch(in: options, range: NSRange(location: 0, length: (options as NSString).length)) else { continue }
            out[ns.substring(with: m.range(at: 1))] = (options as NSString).substring(with: c.range(at: 1)).trimmingCharacters(in: .whitespaces)
        }
        return out
    }

    private static let wrapperPrefixRe = try! NSRegularExpression(
        pattern: #"\\(?:re)?newcommand\*?\s*\{?\\([A-Za-z]+)\}?\s*\[\d\](?:\[[^\]\n]*\])?\s*\{[^\n]*?\\todo\s*(?:\[[^\]\n]*\])?\s*\{([^#\n]*)#1"#)

    /// What each wrapper macro prints in front of its note: "Eran: " for \todo{Eran: #1}.
    static func wrapperPrefixes(in text: String) -> [String: String] {
        let ns = text as NSString
        var out: [String: String] = [:]
        for m in wrapperPrefixRe.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let prefix = ns.substring(with: m.range(at: 2))
            out[ns.substring(with: m.range(at: 1))] = markupRe.stringByReplacingMatches(
                in: prefix, range: NSRange(location: 0, length: (prefix as NSString).length), withTemplate: " ")
        }
        return out
    }

    static func scan(_ text: String, path: String, macros: [String]) -> [NoteItem] {
        let ns = text as NSString
        var out: [NoteItem] = []
        var lineStarts = [0]
        var i = 0
        for u in text.utf16 { i += 1; if u == 10 { lineStarts.append(i) } }
        func lineNumber(_ offset: Int) -> Int {
            var lo = 0, hi = lineStarts.count - 1
            while lo < hi { let mid = (lo + hi + 1) / 2; if lineStarts[mid] <= offset { lo = mid } else { hi = mid - 1 } }
            return lo + 1
        }
        func display(_ s: String) -> String {
            let stripped = markupRe.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: " ")
            return stripped.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
                .replacingOccurrences(of: "\\%", with: "%").replacingOccurrences(of: "\\&", with: "&")
        }
        func grouped(_ shown: String, fallback: String) -> (group: String, text: String) {
            let sn = shown as NSString
            if let m = labelRe.firstMatch(in: shown, range: NSRange(location: 0, length: sn.length)) {
                let label = sn.substring(with: m.range(at: 1)).lowercased()
                return (label.prefix(1).uppercased() + label.dropFirst(), sn.substring(with: m.range(at: 2)))
            }
            return (fallback, shown)
        }

        let names = (["todo", "fixme", "missingfigure"] + macros).map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        if let re = try? NSRegularExpression(pattern: "\\\\(" + names + ")(?![A-Za-z@])\\*?") {
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let lineRange = ns.lineRange(for: NSRange(location: m.range.location, length: 0))
                let before = ns.substring(with: NSRange(location: lineRange.location, length: m.range.location - lineRange.location))
                // Skip definitions and commented-out notes.
                if before.range(of: #"\\(re)?newcommand|\\def\b|\\providecommand|\\DeclareRobustCommand"#, options: .regularExpression) != nil { continue }
                if before.range(of: #"(?<!\\)%"#, options: .regularExpression) != nil { continue }
                var p = NSMaxRange(m.range)
                func balanced(open: unichar, close: unichar) -> NSRange? {
                    guard p < ns.length, ns.character(at: p) == open else { return nil }
                    var depth = 0
                    var q = p
                    while q < ns.length {
                        let c = ns.character(at: q)
                        if c == 92 { q += 2; continue }           // backslash escapes the next character
                        if c == open { depth += 1 } else if c == close { depth -= 1; if depth == 0 { return NSRange(location: p, length: q - p + 1) } }
                        q += 1
                    }
                    return nil
                }
                if let opt = balanced(open: 91, close: 93) { p = NSMaxRange(opt) }
                var parts: [String] = []
                while let g = balanced(open: 123, close: 125) {
                    parts.append(ns.substring(with: NSRange(location: g.location + 1, length: g.length - 2)))
                    p = NSMaxRange(g)
                }
                guard !parts.isEmpty, !parts.contains(where: { $0.contains("#1") }) else { continue }
                let range = NSRange(location: m.range.location, length: p - m.range.location)
                let shown = display(parts.joined(separator: " — "))
                guard !shown.isEmpty else { continue }
                let g = grouped(shown, fallback: "\\" + ns.substring(with: m.range(at: 1)))
                out.append(NoteItem(path: path, range: range, line: lineNumber(range.location), raw: ns.substring(with: range),
                                    text: g.text, group: g.group, isComment: false))
            }
        }
        for m in commentRe.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let rest = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
            out.append(NoteItem(path: path, range: m.range, line: lineNumber(m.range.location), raw: ns.substring(with: m.range),
                                text: rest.isEmpty ? "TODO" : rest, group: "Comments", isComment: true))
        }
        return out.sorted { $0.range.location < $1.range.location }
    }

    /// The range to delete so that removing a note leaves tidy text: its whole line if it stands alone, else one spare space.
    static func removalRange(for range: NSRange, in ns: NSString) -> NSRange {
        let lineRange = ns.lineRange(for: range)
        let before = ns.substring(with: NSRange(location: lineRange.location, length: range.location - lineRange.location))
        let after = ns.substring(with: NSRange(location: NSMaxRange(range), length: NSMaxRange(lineRange) - NSMaxRange(range)))
        if before.trimmingCharacters(in: .whitespaces).isEmpty, after.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           NSMaxRange(lineRange) > NSMaxRange(range) || lineRange.location == range.location {
            return lineRange
        }
        if before.hasSuffix(" "), after.hasPrefix(" ") { return NSRange(location: range.location - 1, length: range.length + 1) }
        return range
    }
}

/// A piece of PDF text the reader pointed at, to be matched against the notes of the sources.
struct NoteProbe {
    /// The selected text, or the text of the whole page when nothing is selected.
    let text: String
    /// With nothing selected, the word under the pointer, or the nearest one.
    let under: String?
    /// What stands right before and right after that word on its line; empty at the end of a line. Beside a
    /// margin note this can be the last word of the body's line.
    var left = "", right = ""
    /// The text a little to each side of the pointer and on the lines just above and below it.
    var near: String? = nil
    /// The document's text before that place. Only needed to tell apart notes with the same wording.
    let before: () -> String
}

/// Finds the text of a source note in text read from the PDF.
enum PDFNotes {
    /// PDF text in the two forms notes are looked up in.
    struct Text {
        let squeezed: NSString
        let words: String
        init(_ s: String) { squeezed = PDFNotes.squeeze(s); words = PDFNotes.words(s) }
    }

    /// Letters and digits only, lower case: what line breaks, hyphenation and punctuation leave alone.
    static func squeeze(_ s: String) -> NSString {
        var out = String.UnicodeScalarView()
        for u in s.decomposedStringWithCompatibilityMapping.lowercased().unicodeScalars where CharacterSet.alphanumerics.contains(u) { out.append(u) }
        return String(out) as NSString
    }

    /// The words, lower case, each with a space on both sides.
    static func words(_ s: String) -> String {
        let folded = s.decomposedStringWithCompatibilityMapping.lowercased()
        let tokens = folded.unicodeScalars.split(whereSeparator: { !CharacterSet.alphanumerics.contains($0) }).map { String(String.UnicodeScalarView($0)) }
        return " " + tokens.joined(separator: " ") + " "
    }

    private static let piece = 5      // shortest run of characters that counts as part of a note
    private static let gap = 240      // most text that may sit between two parts (a line of the body beside a margin note)
    private static let shortNote = 8  // below this a note is looked up as whole words

    /// How many times a note's text appears.
    static func count(_ note: String, in text: Text) -> Int {
        let key = squeeze(note)
        guard key.length > 0 else { return 0 }
        var n = 0
        if key.length < shortNote {
            let w = words(note)
            var from = text.words.startIndex
            while let r = text.words.range(of: w, range: from..<text.words.endIndex) {
                n += 1
                from = text.words.index(before: r.upperBound)
            }
            return n
        }
        var from = 0
        while let r = find(key, in: text.squeezed, from: from) {
            n += 1
            from = NSMaxRange(r)
        }
        return n
    }

    /// Where the key appears, whole or cut into parts that follow each other closely. A margin note beside a
    /// paragraph is read out of the PDF line by line, with the lines of the paragraph in between.
    static func find(_ key: NSString, in text: NSString, from: Int = 0) -> NSRange? {
        guard key.length > 0 else { return nil }
        let seed = key.substring(to: min(piece, key.length))
        var start = from
        while start < text.length {
            let r = text.range(of: seed, options: .literal, range: NSRange(location: start, length: text.length - start))
            guard r.location != NSNotFound else { return nil }
            if let end = cover(key, from: 0, in: text, at: r.location) { return NSRange(location: r.location, length: end - r.location) }
            start = r.location + 1
        }
        return nil
    }

    /// Matches the key from `k` on against the text at `at`, then the rest of it a little further along.
    private static func cover(_ key: NSString, from k: Int, in text: NSString, at: Int) -> Int? {
        var n = 0
        while k + n < key.length, at + n < text.length, key.character(at: k + n) == text.character(at: at + n) { n += 1 }
        guard n >= min(piece, key.length - k) else { return nil }
        let done = k + n, end = at + n
        if done == key.length { return end }
        let seed = key.substring(with: NSRange(location: done, length: min(piece, key.length - done)))
        let limit = min(text.length, end + gap)
        var start = end
        while start < limit {
            let r = text.range(of: seed, options: .literal, range: NSRange(location: start, length: limit - start))
            guard r.location != NSNotFound else { return nil }
            if let e = cover(key, from: done, in: text, at: r.location) { return e }
            start = r.location + 1
        }
        return nil
    }
}

extension ProjectModel {
    /// The notes of the sources that a piece of PDF text shows. Comments in the source ("% TODO") are not in the PDF.
    func notes(shownIn probe: NoteProbe) -> [NoteItem] {
        let text = PDFNotes.Text(probe.text)
        // Notes with the same wording form one group, in the order they stand in the sources.
        var order: [String] = []
        var groups: [String: [NoteItem]] = [:]
        for note in notes where !note.isComment {
            let key = PDFNotes.squeeze(note.text) as String
            if key.isEmpty { continue }
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(note)
        }
        let prefixes = effectiveMain().flatMap { currentText(of: $0.path) }.map { NoteScanner.wrapperPrefixes(in: $0) } ?? [:]
        /// The note's text with what the PDF shows in front of it: its label ("Eran: …"), or what its macro prints.
        func labelled(_ key: String) -> NSString {
            guard let first = groups[key]?.first else { return key as NSString }
            let front = first.group.hasPrefix("\\") ? prefixes[String(first.group.dropFirst())] ?? "" : first.group
            return PDFNotes.squeeze(front + " " + first.text)
        }
        var before: PDFNotes.Text?
        /// `count` notes of a group: when it holds more, the ones that come after those already seen earlier in the PDF.
        func pick(_ key: String, _ count: Int) -> [NoteItem] {
            let items = groups[key] ?? []
            guard items.count > count else { return items }
            if before == nil { before = PDFNotes.Text(probe.before()) }
            let start = min(PDFNotes.count(items[0].text, in: before!), items.count - count)
            return Array(items[start..<start + count])
        }

        if let under = probe.under {
            // Nothing selected: the note the pointer is on. Its word under the pointer has to be part of the note
            // together with the word before or after it, unless it ends its line; a word of the body that a note
            // happens to hold as well ("the") fails that. Some more of the text around the pointer has to belong
            // to the note too. PDFKit joins lines with a space as often as with a line break, so those surroundings
            // are taken word by word.
            let word = PDFNotes.squeeze(under) as String
            guard !word.isEmpty else { return [] }
            let left = PDFNotes.squeeze(probe.left) as String, right = PDFNotes.squeeze(probe.right) as String
            let nearby = Set((probe.near ?? "").split(whereSeparator: \.isWhitespace).map { PDFNotes.squeeze(String($0)) as String }.filter { $0.utf16.count > 2 })
            func score(_ key: String) -> (Int, Int) {
                let whole = labelled(key)
                return (nearby.filter { whole.range(of: $0).location != NSNotFound }.count, key.utf16.count)
            }
            let hits = order.filter { key in
                let whole = labelled(key)
                func holds(_ s: String) -> Bool { whole.range(of: s).location != NSNotFound }
                guard holds(word), left.isEmpty || right.isEmpty || holds(left + word) || holds(word + right) else { return false }
                // A note of one or two words cannot have more around the pointer than itself.
                let needed = min(2, max(1, PDFNotes.words(String(whole)).split(separator: " ").count))
                return score(key).0 >= needed && PDFNotes.count(groups[key]![0].text, in: text) > 0
            }
            guard let best = hits.max(by: { score($0) < score($1) }) else { return [] }
            return pick(best, 1)
        }
        var found: [NoteItem] = []
        for key in order {
            let n = PDFNotes.count(groups[key]![0].text, in: text)
            if n > 0 { found += pick(key, n) }
        }
        if !found.isEmpty { return found }
        // Part of one note is selected.
        guard text.squeezed.length >= 4 else { return [] }
        let partly = order.filter { labelled($0).range(of: text.squeezed as String).location != NSNotFound }
        return partly.count == 1 ? pick(partly[0], 1) : []
    }

    /// What the PDF's menu offers for the notes at a place: delete the one, or ask before deleting several.
    func noteDeletion(for probe: NoteProbe) -> (title: String, run: () -> Void)? {
        let found = notes(shownIn: probe)
        guard let first = found.first else { return nil }
        if found.count == 1 {
            let shown = first.text.count > 34 ? String(first.text.prefix(32)) + "…" : first.text
            return ("Delete Note “\(shown)”", { [weak self] in self?.removeNotes(found) })
        }
        return ("Delete \(found.count) Notes…", { [weak self] in self?.confirmRemove(found) })
    }

    private func confirmRemove(_ items: [NoteItem]) {
        let alert = NSAlert()
        alert.messageText = "Delete \(items.count) notes?"
        var lines = items.prefix(8).map { "• " + ($0.text.count > 70 ? String($0.text.prefix(68)) + "…" : $0.text) }
        if items.count > 8 { lines.append("and \(items.count - 8) more") }
        alert.informativeText = lines.joined(separator: "\n") + "\n\nThe notes are deleted from the .tex files. The text around them is not changed."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { removeNotes(items) }
    }

    private func relativePath(_ path: String) -> String {
        guard let root, path.hasPrefix(root.path + "/") else { return (path as NSString).lastPathComponent }
        return String(path.dropFirst(root.path.count + 1))
    }

    private func currentText(of path: String) -> String? {
        path == editor.fileURL?.path ? editor.text : readTextFile(URL(fileURLWithPath: path))?.text
    }

    /// Rescans every .tex file of the project for review notes, off the main thread.
    func refreshNotes() {
        guard root != nil else { notes = []; return }
        refreshPointStates()
        let files = allFiles(withExtensions: ["tex", "ltx"]).prefix(300)
        let openPath = editor.fileURL?.path
        let openText = editor.text
        let mainPath = effectiveMain()?.path
        notesGeneration += 1
        let generation = notesGeneration
        DispatchQueue.global(qos: .utility).async {
            var texts: [(String, String)] = []
            for f in files {
                if let t = f == openPath ? openText : readTextFile(URL(fileURLWithPath: f))?.text, t.utf16.count < 3_000_000 { texts.append((f, t)) }
            }
            var macros = Set<String>()
            for (f, t) in texts where f == mainPath || t.contains("newcommand") { NoteScanner.wrapperMacros(in: t).forEach { macros.insert($0) } }
            let found = texts.flatMap { NoteScanner.scan($0.1, path: $0.0, macros: Array(macros)) }
            // The colour each wrapper macro is highlighted with in the source: its own, or the \todo yellow.
            var defined: [String: TeXColor.RGB] = [:]
            var expressions: [String: String] = [:]
            for (f, t) in texts where f == mainPath || t.contains("color") {
                TeXColor.collect(from: t, into: &defined)
                expressions.merge(NoteScanner.wrapperColorExpressions(in: t)) { _, new in new }
            }
            var colors: [String: NSColor] = [:]
            for name in macros {
                if let e = expressions[name], let c = TeXColor.resolve(e, defined: defined) {
                    colors[name] = NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1)
                } else {
                    colors[name] = Theme.nsTodo
                }
            }
            DispatchQueue.main.async {
                guard generation == self.notesGeneration else { return }
                self.editor.setNoteMacros(colors)
                if found != self.notes { self.notes = found }
            }
        }
    }

    func jump(to note: NoteItem) {
        openFile(URL(fileURLWithPath: note.path), allowExternal: false)
        guard currentFile?.path == note.path else { return }
        // The file may have moved on since the scan: find the note again by its text.
        let fresh = NoteScanner.scan(editor.text, path: note.path, macros: noteMacros)
        let hit = fresh.filter { $0.raw == note.raw }.min { abs($0.range.location - note.range.location) < abs($1.range.location - note.range.location) }
        editor.goTo(line: hit?.line ?? note.line)
    }

    private var noteMacros: [String] {
        guard let main = effectiveMain(), let t = currentText(of: main.path) else { return [] }
        return NoteScanner.wrapperMacros(in: t)
    }

    /// Deletes notes from the sources. The open file is edited through the editor (undoable); others on disk.
    func removeNotes(_ items: [NoteItem]) {
        let macros = noteMacros
        var removed = 0
        for (path, group) in Dictionary(grouping: items, by: { $0.path }) {
            guard let text = currentText(of: path) else { continue }
            let ns = text as NSString
            var fresh = NoteScanner.scan(text, path: path, macros: macros)
            var ranges: [NSRange] = []
            for item in group {
                guard let i = fresh.indices.filter({ fresh[$0].raw == item.raw })
                    .min(by: { abs(fresh[$0].range.location - item.range.location) < abs(fresh[$1].range.location - item.range.location) }) else { continue }
                ranges.append(NoteScanner.removalRange(for: fresh[i].range, in: ns))
                fresh.remove(at: i)
            }
            ranges.sort { $0.location > $1.location }
            removed += ranges.count
            if path == editor.fileURL?.path {
                editor.delete(ranges)
            } else {
                let m = NSMutableString(string: text)
                ranges.forEach { m.deleteCharacters(in: $0) }
                _ = writeOwn(m as String, to: path)
            }
        }
        debugLog("notes removed=\(removed)")
        status = "Removed \(removed) note\(removed == 1 ? "" : "s")" + (hasPDF && !autoCompile ? " · Recompile to update the PDF" : "")
        refreshNotes()
    }

    func confirmRemoveGroup(_ group: String) {
        let items = notes.filter { $0.group == group }
        guard !items.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = "Remove all \(items.count) “\(group)” note\(items.count == 1 ? "" : "s")?"
        alert.informativeText = "The notes are deleted from the .tex files. The text around them is not changed."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { removeNotes(items) }
    }

    func claudePrompt(for note: NoteItem) -> String {
        "There is a review note in \(relativePath(note.path)) at line \(note.line): “\(note.text)”. "
            + "Revise the text around that line to address it, then delete the note itself (\(note.raw.prefix(40))…). "
            + "Do not change anything else, and tell me briefly what you changed."
    }

    func copyClaudePrompt(for note: NoteItem) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(claudePrompt(for: note), forType: .string)
        status = "Prompt copied. Paste it into your Claude Code session."
    }

    func resolveWithClaude(_ note: NoteItem) {
        editor.saveNow()
        openClaudeCode(prompt: claudePrompt(for: note))
    }
}

// MARK: - Sidebar panel

struct NotesPanel: View {
    @ObservedObject var model: ProjectModel

    private var groups: [(name: String, items: [NoteItem])] {
        let d = Dictionary(grouping: model.notes, by: { $0.group })
        return d.keys.sorted { a, b in
            // Signed and labelled groups first, bare commands and comments last.
            let ra = a.hasPrefix("\\") ? 1 : (a == "Comments" ? 2 : 0), rb = b.hasPrefix("\\") ? 1 : (b == "Comments" ? 2 : 0)
            return ra != rb ? ra < rb : a.localizedCaseInsensitiveCompare(b) == .orderedAscending
        }.map { ($0, d[$0]!) }
    }

    var body: some View {
        if model.notes.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("No notes yet").font(Theme.font(13, .medium)).foregroundStyle(Theme.text)
                Text("Every \\todo in the project shows up here. Select text in the PDF and press Comment to add one.")
                    .font(Theme.font(12)).foregroundStyle(Theme.secondary)
            }
            .padding(.horizontal, 8).padding(.top, 10)
        } else {
            ForEach(groups, id: \.name) { group in
                HStack(spacing: 4) {
                    Text("\(group.name) · \(group.items.count)")
                        .font(Theme.font(11, .semibold)).foregroundStyle(Theme.secondary)
                    Spacer(minLength: 0)
                    Button { model.confirmRemoveGroup(group.name) } label: { Text("Remove all").font(Theme.font(11)) }
                        .buttonStyle(GhostButtonStyle()).help("Delete every note in this group from the sources")
                }
                .padding(.leading, 8).padding(.top, 10)
                ForEach(group.items) { note in NoteRow(model: model, note: note) }
            }
        }
    }
}

struct NoteRow: View {
    @ObservedObject var model: ProjectModel
    let note: NoteItem
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(note.text).font(Theme.font(12.5)).foregroundStyle(Theme.text).lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 2) {
                Text("\((note.path as NSString).lastPathComponent):\(note.line)")
                    .font(Theme.font(11)).foregroundStyle(Theme.tertiary).lineLimit(1)
                Spacer(minLength: 0)
                if hovering {
                    Button { model.resolveWithClaude(note) } label: { Image(systemName: "sparkles") }
                        .buttonStyle(GhostButtonStyle()).help("Open Claude Code with a request to address this note")
                    Button { model.removeNotes([note]) } label: { Image(systemName: "trash") }
                        .buttonStyle(GhostButtonStyle()).help("Delete this note from the source")
                }
            }
            .frame(height: 22)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(hovering ? Theme.hover : Color.clear, in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { model.jump(to: note) }
        .contextMenu {
            Button("Resolve with Claude Code (New Session)") { model.resolveWithClaude(note) }
            Button("Copy Prompt for Claude Code") { model.copyClaudePrompt(for: note) }
            Divider()
            Button("Remove Note") { model.removeNotes([note]) }
        }
    }
}
