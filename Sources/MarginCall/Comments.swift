import AppKit
import PDFKit

/// A way of writing a review note into the source: \todo{…}, \todo[inline]{…}, or a macro the document defines.
struct NoteStyle: Equatable {
    let label: String
    let open: String
    let inline: Bool
    var id: String { open }

    static let margin = NoteStyle(label: "Margin note   \\todo{…}", open: "\\todo{", inline: false)
    static let inlineNote = NoteStyle(label: "Inline note   \\todo[inline]{…}", open: "\\todo[inline]{", inline: true)

    private static let macroRe = try! NSRegularExpression(
        pattern: #"\\(?:re)?newcommand\*?\s*\{?\\([A-Za-z]+)\}?\s*\[1\]\s*\{([^\n]*\\todo[^\n]*)"#)

    /// The document's own one-argument wrappers around \todo come first: they are the project's convention.
    static func available(in preamble: String) -> [NoteStyle] {
        var out: [NoteStyle] = []
        let ns = preamble as NSString
        macroRe.enumerateMatches(in: preamble, range: NSRange(location: 0, length: ns.length)) { m, _, _ in
            guard let m else { return }
            let name = ns.substring(with: m.range(at: 1))
            let isInline = ns.substring(with: m.range(at: 2)).contains("inline")
            out.append(NoteStyle(label: "\(isInline ? "Inline" : "Margin") note   \\\(name){…}", open: "\\\(name){", inline: isInline))
        }
        return out + [.margin, .inlineNote]
    }
}

extension SyncPDFView {
    /// Where a comment should attach: the end of the selected text, or failing that the last click.
    func commentAnchor() -> (page: Int, point: CGPoint, quote: String?)? {
        if let sel = currentSelection, let s = sel.string, let doc = document,
           !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let last = sel.selectionsByLine().last ?? sel
            if let page = last.pages.first {
                let r = last.bounds(for: page)
                let b = page.bounds(for: .mediaBox)
                let p = CGPoint(x: max(r.minX, r.maxX - 2) - b.minX, y: b.maxY - r.midY)
                return (doc.index(for: page) + 1, p, s)
            }
        }
        if let c = lastClick, let doc = document, let page = doc.page(at: c.page - 1), visiblePages.contains(page) {
            return (c.page, c.point, nil)
        }
        return nil
    }
}

extension SyncPDFView {
    /// What the reader pointed at when asking to delete notes: the selected text, or else the page around a spot.
    /// The ways to read what was right-clicked, best first: the selection, when there is one, then the spot itself.
    /// A selection left somewhere else in the document must not stand in the way of the note under the pointer.
    func noteProbes(at viewPoint: NSPoint) -> [NoteProbe] {
        var out: [NoteProbe] = []
        if let sel = currentSelection, let s = sel.string, let page = sel.pages.first,
           !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let top = sel.bounds(for: page).maxY
            out.append(NoteProbe(text: s, under: nil, before: { [weak self] in self?.text(before: page, above: top + 1) ?? "" }))
        }
        if let page = page(for: viewPoint, nearest: false) { out += noteProbes(on: page, at: convert(viewPoint, to: page)) }
        return out
    }

    /// One reading of a spot for each word the pointer may be meant for: the word under it, then the nearest ones
    /// when it is between two words or two lines. A note's box is larger than its text.
    func noteProbes(on page: PDFPage, at point: CGPoint) -> [NoteProbe] {
        guard let text = page.string else { return [] }
        // The lines around the pointer, read one at a time: read together they come back glued to each other.
        let around = page.selection(for: CGRect(x: point.x - 45, y: point.y - 16, width: 90, height: 32))
        let near = around?.selectionsByLine().compactMap { $0.string }.joined(separator: "\n")
        var out: [NoteProbe] = []
        var seen: [CGRect] = []
        for (dx, dy) in [(0, 0), (0, -3), (0, 3), (0, -6), (0, 6), (-6, 0), (6, 0)] as [(CGFloat, CGFloat)] {
            let p = CGPoint(x: point.x + dx, y: point.y + dy)
            guard let word = page.selectionForWord(at: p), let under = word.string,
                  under.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else { continue }
            let b = word.bounds(for: page)
            guard b.insetBy(dx: -2, dy: -2).contains(p), !seen.contains(b) else { continue }
            seen.append(b)
            // What stands on the same line right before and after that word.
            let left = page.selection(for: CGRect(x: b.minX - 41, y: b.midY - 1, width: 40, height: 2))?.string ?? ""
            let right = page.selection(for: CGRect(x: b.maxX + 1, y: b.midY - 1, width: 40, height: 2))?.string ?? ""
            // One line up, so that the line under the pointer is not part of what came before.
            out.append(NoteProbe(text: text, under: under, left: left.split(whereSeparator: \.isWhitespace).last.map(String.init) ?? "",
                                 right: right.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? "", near: near,
                                 before: { [weak self] in self?.text(before: page, above: point.y + 12) ?? "" }))
        }
        return out
    }

    /// The document's text up to a height on a page: the earlier pages, and what lies above on this one.
    private func text(before page: PDFPage, above y: CGFloat) -> String {
        guard let doc = document else { return "" }
        var out = (0..<doc.index(for: page)).compactMap { doc.page(at: $0)?.string }
        let b = page.bounds(for: .mediaBox)
        if y < b.maxY, let s = page.selection(for: CGRect(x: b.minX, y: y, width: b.width, height: b.maxY - y))?.string { out.append(s) }
        return out.joined(separator: "\n")
    }
}

extension ProjectModel {
    private static let tagKey = "commentTag"
    private static let styleKey = "commentStyles"

    private var preambleText: String {
        guard let main = effectiveMain() else { return "" }
        let text = main.path == editor.fileURL?.path ? editor.text : (readTextFile(main)?.text ?? "")
        return String(text.prefix(60_000))
    }

    /// Asks for a comment on the PDF selection (or last click) and writes it into the source there.
    func beginComment() {
        guard hasPDF, let anchor = pdf.view.commentAnchor() else {
            NSSound.beep()
            status = "Select text in the PDF, or click a spot, then add a comment"
            return
        }
        let styles = NoteStyle.available(in: preambleText)
        let saved = (UserDefaults.standard.dictionary(forKey: Self.styleKey) as? [String: String])?[root?.path ?? ""]
        let defaultTag = UserDefaults.standard.string(forKey: Self.tagKey)
            ?? NSFullUserName().split(separator: " ").first.map(String.init) ?? ""

        let alert = NSAlert()
        alert.messageText = "Add comment"
        if let q = anchor.quote {
            let one = q.split(whereSeparator: \.isNewline).joined(separator: " ")
            alert.informativeText = "On: “" + (one.count > 140 ? String(one.prefix(138)) + "…" : one) + "”"
        } else {
            alert.informativeText = "At the spot you clicked on page \(anchor.page)."
        }
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")

        let width: CGFloat = 400
        let box = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 138))
        let field = NSTextField(frame: NSRect(x: 0, y: 62, width: width, height: 76))
        field.placeholderString = "Your comment (Return to add, Option-Return for a new line)"
        field.usesSingleLineMode = false
        field.cell?.wraps = true
        field.cell?.isScrollable = false
        field.font = Theme.nsFont(13)
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 30, width: width, height: 26))
        styles.forEach { popup.addItem(withTitle: $0.label) }
        if let i = styles.firstIndex(where: { $0.id == saved }) { popup.selectItem(at: i) }
        let tagLabel = NSTextField(labelWithString: "Signed as")
        tagLabel.frame = NSRect(x: 0, y: 3, width: 66, height: 18)
        tagLabel.textColor = .secondaryLabelColor
        let tagField = NSTextField(frame: NSRect(x: 70, y: 0, width: 150, height: 22))
        tagField.stringValue = defaultTag
        tagField.placeholderString = "no signature"
        [field, popup, tagLabel, tagField].forEach { box.addSubview($0) }
        alert.accessoryView = box
        alert.window.initialFirstResponder = field

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let style = styles[max(0, popup.indexOfSelectedItem)]
        let tag = tagField.stringValue.trimmingCharacters(in: .whitespaces)
        UserDefaults.standard.set(tag, forKey: Self.tagKey)
        if let root {
            var d = UserDefaults.standard.dictionary(forKey: Self.styleKey) as? [String: String] ?? [:]
            d[root.path] = style.id
            UserDefaults.standard.set(d, forKey: Self.styleKey)
        }
        placeComment(text, tag: tag, style: style, anchor: anchor)
    }

    /// Resolves the PDF anchor to a place in the source and inserts the note there, as one undoable edit.
    func placeComment(_ text: String, tag: String, style: NoteStyle, anchor: (page: Int, point: CGPoint, quote: String?)) {
        guard let main = effectiveMain(), let pdfURL, let synctex = TeX.find("synctex") else { NSSound.beep(); return }
        let dir = main.deletingLastPathComponent()
        let snippet = pdf.view.textAround(page: anchor.page, point: anchor.point)
        let body = (tag.isEmpty ? "" : tag + ": ") + Self.escapeForNote(text)
        let note = style.open + body + "}"
        let usesTodo = preambleText.contains("todonotes") || preambleText.range(of: #"\\(newcommand|def|providecommand)\*?\{?\\todo\b"#, options: .regularExpression) != nil

        DispatchQueue.global(qos: .userInitiated).async {
            let r = runTool(synctex, ["edit", "-o", "\(anchor.page):\(anchor.point.x):\(anchor.point.y):\(pdfURL.path)"], cwd: dir, env: TeX.environment)
            var input: String?
            var line: Int?
            for l in r.output.split(separator: "\n") {
                if l.hasPrefix("Input:"), input == nil { input = String(l.dropFirst(6)) }
                if l.hasPrefix("Line:"), line == nil { line = Int(l.dropFirst(5)) }
            }
            var url: URL?
            var target = line ?? 0
            if let input, target > 0 {
                let u = URL(fileURLWithPath: input, relativeTo: dir).standardizedFileURL
                let ext = u.pathExtension.lowercased()
                if FileManager.default.fileExists(atPath: u.path), Self.textExtensions.contains(ext), !Self.auxExtensions.contains(ext) {
                    url = u
                }
            }
            if url == nil, let hit = Self.locate(snippet, in: main) {
                // SyncTeX pointed at a temporary file, or nowhere: find the same words in the main source.
                url = main
                target = hit
            }
            DispatchQueue.main.async {
                guard let url else {
                    NSSound.beep()
                    self.status = "Could not find this part of the PDF in the source. Recompile and try again."
                    return
                }
                self.openFile(url, allowExternal: false)
                guard self.currentFile?.path == normPath(url.path) else { NSSound.beep(); return }
                let place = Self.insertionPoint(in: self.editor.text, nearLine: target, quote: anchor.quote, inline: style.inline)
                self.editor.insert((place.newlineFirst ? "\n" : "") + note, at: place.offset)
                let at = self.editor.lineIndex(forCharacter: place.offset) + 1
                debugLog("comment placed \(url.lastPathComponent):\(at) exact=\(place.exact) \(note)")
                if !usesTodo && style.open.hasPrefix("\\todo") {
                    self.showBanner(Banner(text: "Comment added, but this document does not load todonotes. Add \\usepackage{todonotes} to the preamble or it will not compile."))
                } else {
                    self.status = "Comment added at \(url.lastPathComponent), line \(at)" + (self.autoCompile ? "" : " · Recompile to see it")
                }
            }
        }
    }

    /// Keeps a typed comment from breaking the build: a bare % would swallow the closing brace.
    static func escapeForNote(_ raw: String) -> String {
        var s = raw.split(whereSeparator: \.isNewline).joined(separator: " ")
        let hasMath = s.contains("$")
        var out = ""
        var prev: Character = " "
        for c in s {
            let special = c == "%" || c == "#" || c == "&" || (c == "_" && !hasMath)
            if special && prev != "\\" { out.append("\\") }
            out.append(c)
            prev = c
        }
        s = out
        if s.filter({ $0 == "{" }).count != s.filter({ $0 == "}" }).count {
            s = s.replacingOccurrences(of: "{", with: "(").replacingOccurrences(of: "}", with: ")")
        }
        return s
    }

    /// Character offset for the note. With a quote, right after the quoted words nearest the SyncTeX line;
    /// otherwise the end of that line. Inline notes go after the end of the paragraph instead.
    static func insertionPoint(in text: String, nearLine line: Int, quote: String?, inline: Bool) -> (offset: Int, newlineFirst: Bool, exact: Bool) {
        let ns = text as NSString
        var starts = [0]
        var i = 0
        for u in text.utf16 { i += 1; if u == 10 { starts.append(i) } }
        let lineIndex = max(0, min(line - 1, starts.count - 1))
        func lineOf(_ offset: Int) -> Int {
            var lo = 0, hi = starts.count - 1
            while lo < hi { let mid = (lo + hi + 1) / 2; if starts[mid] <= offset { lo = mid } else { hi = mid - 1 } }
            return lo
        }
        func contentEnd(ofLine l: Int) -> Int {
            let r = ns.lineRange(for: NSRange(location: starts[l], length: 0))
            var end = NSMaxRange(r)
            while end > r.location, let s = Unicode.Scalar(ns.character(at: end - 1)), CharacterSet.whitespacesAndNewlines.contains(s) { end -= 1 }
            return end
        }
        var offset = contentEnd(ofLine: lineIndex)
        var exact = false

        if let quote {
            var words: [String] = []
            var skipNext = false
            for token in quote.split(whereSeparator: { $0.isWhitespace }) {
                if skipNext { skipNext = false; words.append(""); continue }
                if token.hasSuffix("-") { skipNext = true; words.append(""); continue }
                let t = token.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.symbols))
                words.append(t.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) } ? t : "")
            }
            search: for size in [5, 4, 3, 2, 1] where words.count >= size {
                let run = Array(words.suffix(size))
                if run.contains(where: { $0.isEmpty }) { continue }
                if size == 1 && run[0].count < 4 { continue }
                let pattern = run.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "[^\\p{L}\\p{N}\\n]+")
                guard let re = try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}])" + pattern + "(?![\\p{L}\\p{N}])", options: [.caseInsensitive]) else { continue }
                let found = re.matches(in: text, range: NSRange(location: 0, length: ns.length))
                let limit = size == 1 ? 1 : 8
                if let best = found.min(by: { abs(lineOf($0.range.location) - lineIndex) < abs(lineOf($1.range.location) - lineIndex) }),
                   abs(lineOf(best.range.location) - lineIndex) <= limit {
                    var end = NSMaxRange(best.range)
                    let trailing = CharacterSet(charactersIn: ".,;:!?)”’'\"")
                    while end < ns.length, let s = Unicode.Scalar(ns.character(at: end)), trailing.contains(s) { end += 1 }
                    offset = end
                    exact = true
                    break search
                }
            }
        }
        guard inline else { return (offset, false, exact) }
        // Inline notes are blocks: put them on their own line after the paragraph.
        var l = lineOf(offset)
        while l + 1 < starts.count {
            let next = ns.substring(with: ns.lineRange(for: NSRange(location: starts[l + 1], length: 0)))
            if next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { break }
            l += 1
        }
        return (contentEnd(ofLine: l), true, exact)
    }
}
