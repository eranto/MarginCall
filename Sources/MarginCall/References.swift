import AppKit
import PDFKit
import SwiftUI

/// What the reference drawer shows: a BibTeX entry (opened from the source) or a typeset citation (opened from the PDF).
struct ReferenceDetail: Equatable {
    enum Origin { case source, pdf }
    let origin: Origin
    let title: String
    let subtitle: String
    let body: String             // empty when nothing was found; the subtitle then says why
    let scholarQuery: String?
    let doi: String?
    let bibPath: String?
    let bibLine: Int?
}

// MARK: - Finding a reference in the PDF

/// Reads one entry of the typeset reference list out of the PDF's text.
enum PDFReference {
    struct Line {
        let text: String
        let bounds: CGRect
    }

    private static let headingRe = try! NSRegularExpression(
        pattern: #"^(?:(?:\d+|[A-Z])\.?\s+)?(?:references(?: cited)?|bibliography|literature cited|works cited)$"#,
        options: [.caseInsensitive])
    private static let labelRe = try! NSRegularExpression(pattern: #"^(?:\[[^\]]{1,24}\]|\d{1,3}\.\s)"#)

    static func lines(of page: PDFPage) -> [Line] {
        guard let all = page.selection(for: page.bounds(for: .mediaBox)) else { return [] }
        let pieces = all.selectionsByLine().compactMap { s -> Line? in
            let t = (s.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let b = s.bounds(for: page)
            return t.isEmpty || b.isEmpty ? nil : Line(text: t, bounds: b)
        }
        // Some styles (acmart) set the "[12]" label in a box of its own, which PDFKit reports as a separate line.
        // Join pieces that sit on one baseline with only a small gap between them; a column gutter is wider.
        var out: [Line] = []
        for piece in pieces.sorted(by: { abs($0.bounds.midY - $1.bounds.midY) > 3 ? $0.bounds.midY > $1.bounds.midY : $0.bounds.minX < $1.bounds.minX }) {
            if let last = out.last, abs(last.bounds.midY - piece.bounds.midY) <= 3,
               piece.bounds.minX - last.bounds.maxX > -2, piece.bounds.minX - last.bounds.maxX < 12 {
                out[out.count - 1] = Line(text: last.text + " " + piece.text, bounds: last.bounds.union(piece.bounds))
            } else {
                out.append(piece)
            }
        }
        return out
    }

    private static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil
    }

    /// The heading that opens the reference list: the last "References" or "Bibliography" line of the document.
    static func listStart(in doc: PDFDocument) -> (page: Int, bounds: CGRect)? {
        for i in stride(from: doc.pageCount - 1, through: 0, by: -1) {
            guard let page = doc.page(at: i), let text = page.string,
                  text.range(of: #"references|bibliography|cited"#, options: [.regularExpression, .caseInsensitive]) != nil else { continue }
            if let heading = lines(of: page).last(where: { matches(headingRe, $0.text) }) { return (i, heading.bounds) }
        }
        return nil
    }

    /// Whether a spot lies in the reference list that starts at `start`.
    static func inList(_ start: (page: Int, bounds: CGRect), page: PDFPage, index: Int, point: CGPoint) -> Bool {
        if index != start.page { return index > start.page }
        if point.y < start.bounds.maxY { return true }
        // Two columns with the heading in the left one: the right column above the heading belongs to the list too.
        let mid = page.bounds(for: .mediaBox).midX
        guard start.bounds.maxX < mid, point.x > mid else { return false }
        let all = lines(of: page)
        let rightColumn = all.filter { $0.bounds.minX > mid - 10 && $0.bounds.width > 60 }.count
        let acrossPage = all.filter { $0.bounds.minX < mid - 40 && $0.bounds.maxX > mid + 40 }.count
        return rightColumn >= 4 && rightColumn > acrossPage
    }

    /// The entry at a spot. `linkTarget` means the spot is where a citation link lands: the top-left corner of
    /// the entry (x or y may be unspecified, a huge value). Otherwise it is a spot inside the entry.
    static func entry(on page: PDFPage, at point: CGPoint, linkTarget: Bool) -> String? {
        let all = lines(of: page)
        let hasX = abs(point.x) < 1e6, hasY = abs(point.y) < 1e6
        guard hasY else { return nil }
        let anchor: Line?
        if linkTarget {
            anchor = all.filter { $0.bounds.midY < point.y + 3 && (!hasX || (point.x < $0.bounds.maxX && point.x > $0.bounds.minX - 80)) }
                .max { a, b in
                    abs(a.bounds.maxY - b.bounds.maxY) > 3 ? a.bounds.maxY < b.bounds.maxY
                        : abs(a.bounds.minX - point.x) > abs(b.bounds.minX - point.x)
                }
        } else {
            anchor = all.first { $0.bounds.insetBy(dx: -2, dy: -2).contains(point) }
                ?? all.filter { point.x > $0.bounds.minX - 12 && point.x < $0.bounds.maxX + 12 && abs($0.bounds.midY - point.y) < 12 }
                    .min { abs($0.bounds.midY - point.y) < abs($1.bounds.midY - point.y) }
        }
        guard let anchor else { return nil }
        // The anchor's column, top to bottom.
        let column = all.filter { $0.bounds.minX < anchor.bounds.maxX && $0.bounds.maxX > anchor.bounds.minX }
            .sorted { $0.bounds.maxY > $1.bounds.maxY }
        guard let at = column.firstIndex(where: { $0.bounds == anchor.bounds }) else { return nil }
        let window = Array(column[max(0, at - 25)...min(column.count - 1, at + 25)])
        let startX = window.map { $0.bounds.minX }.min() ?? anchor.bounds.minX
        let hanging = window.filter { $0.bounds.minX > startX + 3 }.count * 5 >= window.count
        var gaps: [CGFloat] = []
        for i in 1..<max(1, column.count) { gaps.append(column[i - 1].bounds.midY - column[i].bounds.midY) }
        let typicalGap = gaps.sorted().dropLast(gaps.count / 2).last ?? 12
        func gap(_ i: Int) -> CGFloat { i > 0 ? column[i - 1].bounds.midY - column[i].bounds.midY : .infinity }
        func startsEntry(_ i: Int) -> Bool {
            if i == 0 || matches(labelRe, column[i].text) { return true }
            return hanging ? column[i].bounds.minX <= startX + 1.5 : gap(i) > typicalGap * 1.35
        }
        var first = at
        if !linkTarget { while first > 0, at - first < 15, !startsEntry(first) { first -= 1 } }
        var last = first
        while last + 1 < column.count, last - first < 15, !startsEntry(last + 1), gap(last + 1) < typicalGap * 2.5 { last += 1 }
        var out = ""
        for l in column[first...last] {
            if out.hasSuffix("-"), let c = l.text.unicodeScalars.first {
                // A word broken across lines loses its hyphen; a compound ("Human-" / "Computer") keeps it.
                if CharacterSet.lowercaseLetters.contains(c) { out.removeLast() }
                out += l.text
            } else {
                out += (out.isEmpty ? "" : " ") + l.text
            }
        }
        return out.isEmpty ? nil : out
    }

    /// The entry a numeric citation such as "[12]" points to, for PDFs without citation links.
    static func entry(numbered number: String, in doc: PDFDocument, from start: (page: Int, bounds: CGRect)) -> String? {
        for i in start.page..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            for l in lines(of: page) where l.text.hasPrefix("[\(number)]") && inList(start, page: page, index: i, point: CGPoint(x: l.bounds.minX, y: l.bounds.midY)) {
                return entry(on: page, at: CGPoint(x: l.bounds.minX + 1, y: l.bounds.midY), linkTarget: false)
            }
        }
        return nil
    }

    /// The citation without its "[12]" or "12." label, short enough for a search box.
    static func searchText(_ citation: String) -> String {
        let ns = citation as NSString
        var s = citation
        if let m = labelRe.firstMatch(in: citation, range: NSRange(location: 0, length: ns.length)) { s = ns.substring(from: NSMaxRange(m.range)) }
        return String(s.trimmingCharacters(in: .whitespaces).prefix(300))
    }
}

/// A reference found behind a spot in the PDF.
struct PDFReferenceHit {
    let text: String
    /// Where the citation's link leads, when the spot is a link.
    let destination: PDFDestination?
    /// True for a citation in the running text, false for a spot inside the reference list itself.
    let isCitation: Bool
}

extension SyncPDFView {
    /// The reference list entry behind a spot in the view: the target of a citation link, the entry itself when
    /// the spot is inside the reference list, or the entry a bracketed number stands for.
    func reference(at viewPoint: NSPoint) -> PDFReferenceHit? {
        guard let page = page(for: viewPoint, nearest: false) else { return nil }
        return reference(on: page, at: convert(viewPoint, to: page))
    }

    private func listStart(in doc: PDFDocument) -> (page: Int, bounds: CGRect)? {
        if let cached = referenceListCache, cached.document === doc { return cached.start }
        let start = PDFReference.listStart(in: doc)
        referenceListCache = (doc, start)
        return start
    }

    func reference(on page: PDFPage, at point: CGPoint) -> PDFReferenceHit? {
        guard let doc = document else { return nil }
        let start = listStart(in: doc)
        if let link = page.annotation(at: point), link.type == "Link",
           let dest = link.destination ?? (link.action as? PDFActionGoTo)?.destination, let target = dest.page {
            let p = dest.point
            let probe = CGPoint(x: abs(p.x) < 1e6 ? p.x : target.bounds(for: .mediaBox).midX, y: p.y - 4)
            // Links to sections, figures and footnotes are not references.
            if start == nil || PDFReference.inList(start!, page: target, index: doc.index(for: target), point: probe) {
                if let text = PDFReference.entry(on: target, at: p, linkTarget: true) {
                    return PDFReferenceHit(text: text, destination: dest, isCitation: true)
                }
            }
        }
        guard let start else { return nil }
        if PDFReference.inList(start, page: page, index: doc.index(for: page), point: point) {
            return PDFReference.entry(on: page, at: point, linkTarget: false)
                .map { PDFReferenceHit(text: $0, destination: nil, isCitation: false) }
        }
        // A bare "[12]" or "[3, 12]": take the number nearest the click.
        // The text 60 points either side of the click, and where in it the click falls.
        let band = CGRect(x: point.x - 60, y: point.y - 1, width: 120, height: 2)
        guard let around = page.selection(for: band)?.string, !around.contains("\n"),
              let before = page.selection(for: CGRect(x: band.minX, y: band.minY, width: 60, height: 2))?.string else { return nil }
        let ns = around as NSString
        let index = min(ns.length, (before as NSString).length) - 1
        guard index >= 0 else { return nil }
        var open = index, close = index
        while open > 0, ns.character(at: open) != 91, ns.character(at: open) != 93 || open == index { open -= 1 }
        while close < ns.length - 1, ns.character(at: close) != 93, ns.character(at: close) != 91 || close == index { close += 1 }
        guard ns.character(at: open) == 91, ns.character(at: close) == 93, close > open + 1 else { return nil }
        let inside = ns.substring(with: NSRange(location: open + 1, length: close - open - 1))
        guard inside.range(of: #"^[\d,;\s–-]+$"#, options: .regularExpression) != nil else { return nil }
        var best: (number: String, distance: Int)?
        var offset = open + 1
        for piece in inside.components(separatedBy: CharacterSet(charactersIn: ",;–- ")) {
            let length = (piece as NSString).length
            if !piece.isEmpty {
                let d = index < offset ? offset - index : max(0, index - (offset + length - 1))
                if best == nil || d < best!.distance { best = (piece, d) }
            }
            offset += length + 1
        }
        guard let best else { return nil }
        return PDFReference.entry(numbered: best.number, in: doc, from: start)
            .map { PDFReferenceHit(text: $0, destination: nil, isCitation: true) }
    }
}

// MARK: - Model

extension ProjectModel {
    private func present(_ detail: ReferenceDetail?) {
        withAnimation(.easeOut(duration: 0.2)) { reference = detail }
    }

    func closeReference() { present(nil) }

    /// Opens the drawer under the editor with the BibTeX entry of a citation key, as it stands in the .bib file.
    func expandCitation(key: String) {
        if let path = bibEntries.first(where: { $0.entry.key == key })?.path {
            let url = URL(fileURLWithPath: path)
            // Parsed afresh, so the drawer shows the entry as it is now, not as it was at the last refresh.
            if let text = editor.fileURL?.path == path ? editor.text : readTextFile(url)?.text,
               let entry = BibTeX.parse(text).first(where: { $0.key == key }) {
                let name = entry.surnames.first ?? ""
                let title = entry.field("title").map(BibTeX.plain) ?? ""
                let query = [title, name].filter { !$0.isEmpty }.joined(separator: " ")
                present(ReferenceDetail(origin: .source, title: key, subtitle: "\(url.lastPathComponent), line \(entry.line)",
                                        body: (text as NSString).substring(with: entry.range),
                                        scholarQuery: query.isEmpty ? nil : query, doi: entry.field("doi"),
                                        bibPath: path, bibLine: entry.line))
                debugLog("reference source key=\(key) chars=\(entry.range.length) line=\(entry.line)")
                return
            }
        }
        if let item = bibitem(key: key) {
            present(item)
            debugLog("reference source key=\(key) bibitem chars=\((item.body as NSString).length) line=\(item.bibLine ?? 0) scholar=\(item.scholarQuery ?? "-")")
            return
        }
        present(ReferenceDetail(origin: .source, title: key, subtitle: "No entry with this key in the project's .bib files or \\bibitem lists",
                                body: "", scholarQuery: nil, doi: nil, bibPath: nil, bibLine: nil))
        debugLog("reference source key=\(key) not found")
    }

    /// The \bibitem of a key, for documents whose reference list is written out (thebibliography) in a .tex file
    /// or in the .bbl that BibTeX produced.
    private func bibitem(key: String) -> ReferenceDetail? {
        var files = allFiles(withExtensions: ["tex"])
        if let main = mainFile { files.append(main.deletingPathExtension().appendingPathExtension("bbl").path) }
        let escaped = NSRegularExpression.escapedPattern(for: key)
        guard let re = try? NSRegularExpression(pattern: #"\\bibitem\s*(?:\[[^\]]*\])?\s*(?:%[^\n]*\n)?\s*\{"# + escaped + #"\}"#) else { return nil }
        for path in files.prefix(200) {
            let url = URL(fileURLWithPath: path)
            guard let text = editor.fileURL?.path == path ? editor.text : readTextFile(url)?.text, text.contains("\\bibitem") else { continue }
            let ns = text as NSString
            guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { continue }
            let rest = NSRange(location: NSMaxRange(m.range), length: ns.length - NSMaxRange(m.range))
            let end = [ns.range(of: "\\bibitem", range: rest).location, ns.range(of: "\\end{thebibliography}", range: rest).location]
                .filter { $0 != NSNotFound }.min() ?? ns.length
            let body = ns.substring(with: NSRange(location: m.range.location, length: end - m.range.location))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let content = ns.substring(with: NSRange(location: NSMaxRange(m.range), length: end - NSMaxRange(m.range)))
            func first(_ pattern: String) -> String? {
                guard let r = try? NSRegularExpression(pattern: pattern),
                      let hit = r.firstMatch(in: content, range: NSRange(location: 0, length: (content as NSString).length)) else { return nil }
                return (content as NSString).substring(with: hit.range(at: 1))
            }
            let braced = #"\{((?:[^{}]|\{[^{}]*\})*)\}"#
            // The title as acmart and natbib styles mark it, else the second \newblock, which is the title in most styles.
            var title = first(#"\\showarticletitle"# + braced) ?? first(#"\\bibinfo\{(?:title|booktitle)\}"# + braced)
            if title == nil {
                let blocks = content.components(separatedBy: "\\newblock")
                if blocks.count > 1 { title = blocks[1] }
            }
            var query = BibTeX.plain(title ?? "")
            if let person = first(#"\\bibinfo\{person\}"# + braced), let surname = BibTeX.plain(person).split(separator: " ").last {
                query += " " + surname
            }
            let line = ns.substring(to: m.range.location).components(separatedBy: "\n").count
            return ReferenceDetail(origin: .source, title: key, subtitle: "\(url.lastPathComponent), line \(line)", body: body,
                                   scholarQuery: query.trimmingCharacters(in: .whitespaces).isEmpty ? nil : String(query.prefix(300)),
                                   doi: first(#"doi\.org/(10\.[^\s{}]+)"#), bibPath: path, bibLine: line)
        }
        return nil
    }

    /// Opens the drawer under the PDF with a citation as the reference list prints it.
    func expandPDFReference(_ citation: String) {
        present(ReferenceDetail(origin: .pdf, title: "Reference", subtitle: "As printed in the PDF", body: citation,
                                scholarQuery: PDFReference.searchText(citation), doi: nil, bibPath: nil, bibLine: nil))
        debugLog("reference pdf \(citation)")
    }

    /// Hands a search to the default browser. The app itself makes no request.
    func searchScholar(_ query: String) {
        var parts = URLComponents(string: "https://scholar.google.com/scholar")
        parts?.queryItems = [URLQueryItem(name: "q", value: query)]
        if let url = parts?.url { NSWorkspace.shared.open(url) }
    }

    func openDOI(_ doi: String) {
        var id = doi.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://doi.org/", "http://doi.org/", "https://dx.doi.org/", "http://dx.doi.org/", "doi:"]
        where id.lowercased().hasPrefix(prefix) { id = String(id.dropFirst(prefix.count)) }
        guard let path = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://doi.org/" + path) else { return }
        NSWorkspace.shared.open(url)
    }

    func showReferenceInBib(_ detail: ReferenceDetail) {
        guard let path = detail.bibPath else { return }
        openFile(URL(fileURLWithPath: path), allowExternal: false)
        if let line = detail.bibLine, currentFile?.path == path { editor.goTo(line: line) }
    }
}

// MARK: - Drawer

struct ReferenceDrawer: View {
    @ObservedObject var model: ProjectModel
    let detail: ReferenceDetail

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Theme.border).frame(height: 1)
            HStack(spacing: 4) {
                Image(systemName: detail.origin == .source ? "curlybraces" : "text.quote").foregroundStyle(Theme.accent)
                Text(detail.title)
                    .font(detail.origin == .source ? .system(size: 12.5, weight: .semibold, design: .monospaced) : Theme.font(13, .semibold))
                    .foregroundStyle(Theme.text).lineLimit(1)
                Text(detail.subtitle).font(Theme.font(12)).foregroundStyle(Theme.secondary).lineLimit(1).padding(.leading, 4)
                Spacer(minLength: 8)
                if let query = detail.scholarQuery {
                    Button { model.searchScholar(query) } label: {
                        HStack(spacing: 4) { Image(systemName: "magnifyingglass"); Text("Google Scholar") }
                    }
                    .buttonStyle(GhostButtonStyle()).help("Search Google Scholar for this reference in your browser")
                }
                if let doi = detail.doi {
                    Button { model.openDOI(doi) } label: {
                        HStack(spacing: 4) { Image(systemName: "link"); Text("DOI") }
                    }
                    .buttonStyle(GhostButtonStyle()).help("Open doi.org/\(doi) in your browser")
                }
                if detail.bibPath != nil {
                    Button { model.showReferenceInBib(detail) } label: {
                        HStack(spacing: 4) { Image(systemName: "arrow.up.right"); Text("Show entry") }
                    }
                    .buttonStyle(GhostButtonStyle()).help("Open the file that holds this entry, at the entry")
                }
                if !detail.body.isEmpty {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(detail.body, forType: .string)
                    } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(GhostButtonStyle()).help("Copy")
                }
                Button { model.closeReference() } label: { Image(systemName: "xmark") }
                    .buttonStyle(GhostButtonStyle()).help("Close")
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            if !detail.body.isEmpty {
                ScrollView {
                    Text(detail.body)
                        .font(detail.origin == .source ? .system(size: 12, design: .monospaced) : Theme.font(13.5))
                        .foregroundStyle(Theme.text).lineSpacing(detail.origin == .source ? 2 : 4)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16).padding(.bottom, 12)
                }
                .frame(height: detail.origin == .source ? 190 : 110)
            }
        }
        .background(Theme.background)
    }
}
