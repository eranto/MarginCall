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

extension ProjectModel {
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
        status = "Removed \(removed) note\(removed == 1 ? "" : "s")"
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
