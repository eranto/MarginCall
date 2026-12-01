import AppKit

/// Looking references up online. Only what the author types into the Add Citation box is sent, and only
/// to doi.org, Crossref or arXiv.
enum CitationLookup {
    enum Query: Equatable {
        case doi(String)
        case arxiv(String)
        case title(String)
    }

    struct Candidate {
        let doi: String
        let label: String
    }

    private static let doiRe = try! NSRegularExpression(pattern: #"\b(10\.\d{4,9}/[^\s"<>]+)"#)
    private static let arxivRe = try! NSRegularExpression(
        pattern: #"(?:arxiv\s*:?\s*|arxiv\.org/(?:abs|pdf)/)(\d{4}\.\d{4,5}|[a-z\-]+(?:\.[A-Z]{2})?/\d{7})|^\s*(\d{4}\.\d{4,5})(?:v\d+)?\s*$"#,
        options: [.caseInsensitive])

    static func classify(_ raw: String) -> Query {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let ns = s as NSString
        let whole = NSRange(location: 0, length: ns.length)
        if let m = arxivRe.firstMatch(in: s, range: whole) {
            let r = m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 2)
            return .arxiv(ns.substring(with: r))
        }
        if let m = doiRe.firstMatch(in: s, range: whole) {
            var doi = ns.substring(with: m.range(at: 1))
            while let last = doi.last, ".,;)".contains(last) { doi.removeLast() }
            return .doi(doi)
        }
        return .title(s)
    }

    /// Lookups keep nothing between requests: no cookies, no credentials, no cache on disk.
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCredentialStorage = nil
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = 20
        c.timeoutIntervalForResource = 40
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()
    /// A bibliography record is a few kilobytes; anything far larger is not one.
    private static let maxResponseBytes = 2_000_000

    private static func get(_ url: URL, accept: String?, done: @escaping (Data?, String?) -> Void) {
        guard url.scheme == "https" else { done(nil, "Only secure (https) lookups are made."); return }
        var request = URLRequest(url: url, timeoutInterval: 20)
        if let accept { request.setValue(accept, forHTTPHeaderField: "Accept") }
        request.setValue("MarginCall (LaTeX editor)", forHTTPHeaderField: "User-Agent")
        session.dataTask(with: request) { data, response, error in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            DispatchQueue.main.async {
                if let error { done(nil, error.localizedDescription) }
                else if code == 404 { done(nil, "Nothing is registered under that identifier.") }
                else if code >= 400 { done(nil, "The server answered with error \(code).") }
                else if let data, data.count > maxResponseBytes { done(nil, "The server's answer was too large to be a reference.") }
                else { done(data, nil) }
            }
        }.resume()
    }

    /// BibTeX for a DOI, from doi.org.
    static func bibtex(doi: String, done: @escaping (String?, String?) -> Void) {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "?#%"))
        guard let path = doi.addingPercentEncoding(withAllowedCharacters: allowed),
              let url = URL(string: "https://doi.org/" + path) else { done(nil, "That does not look like a DOI."); return }
        get(url, accept: "application/x-bibtex; charset=utf-8") { data, error in
            guard let data, let text = String(data: data, encoding: .utf8), text.contains("@") else {
                done(nil, error ?? "No BibTeX came back for that DOI.")
                return
            }
            done(text, nil)
        }
    }

    private static func xmlText(_ tag: String, in xml: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: "<\(tag)[^>]*>(.*?)</\(tag)>", options: [.dotMatchesLineSeparators]) else { return [] }
        let ns = xml as NSString
        return re.matches(in: xml, range: NSRange(location: 0, length: ns.length)).map {
            ns.substring(with: $0.range(at: 1))
                .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&apos;", with: "'")
                .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        }
    }

    /// BibTeX for an arXiv identifier, built from the arXiv API's record.
    static func bibtex(arxiv id: String, done: @escaping (String?, String?) -> Void) {
        guard let q = id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://export.arxiv.org/api/query?id_list=" + q) else { done(nil, "That does not look like an arXiv identifier."); return }
        get(url, accept: nil) { data, error in
            guard let data, let xml = String(data: data, encoding: .utf8), let entryStart = xml.range(of: "<entry>") else {
                done(nil, error ?? "arXiv has no paper with that identifier.")
                return
            }
            let entry = String(xml[entryStart.lowerBound...])
            guard let title = xmlText("title", in: entry).first, !title.isEmpty, title != "Error" else {
                done(nil, "arXiv has no paper with that identifier.")
                return
            }
            let authors = xmlText("name", in: entry)
            let year = String((xmlText("published", in: entry).first ?? "").prefix(4))
            var fields: [(String, String)] = [
                ("author", authors.joined(separator: " and ")), ("title", title), ("year", year),
                ("eprint", id), ("archiveprefix", "arXiv"),
            ]
            if let m = entry.range(of: #"primary_category[^>]*term="([^"]+)""#, options: .regularExpression) {
                let tag = String(entry[m])
                if let t = tag.range(of: #"term="[^"]+""#, options: .regularExpression) {
                    fields.append(("primaryclass", String(tag[t].dropFirst(6).dropLast())))
                }
            }
            fields.append(("url", "https://arxiv.org/abs/" + id))
            done(format(type: "misc", key: "arxiv", fields: fields), nil)
        }
    }

    /// Papers matching a title, from Crossref.
    static func search(title: String, done: @escaping ([Candidate], String?) -> Void) {
        var c = URLComponents(string: "https://api.crossref.org/works")!
        c.queryItems = [
            URLQueryItem(name: "query.bibliographic", value: title), URLQueryItem(name: "rows", value: "6"),
            URLQueryItem(name: "select", value: "DOI,title,author,issued,container-title"),
        ]
        guard let url = c.url else { done([], "Could not build the search."); return }
        get(url, accept: "application/json") { data, error in
            guard let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let items = (json["message"] as? [String: Any])?["items"] as? [[String: Any]] else {
                done([], error ?? "The search did not return anything readable.")
                return
            }
            var out: [Candidate] = []
            for item in items {
                guard let doi = item["DOI"] as? String, let t = (item["title"] as? [String])?.first else { continue }
                let authors = (item["author"] as? [[String: Any]] ?? []).compactMap { $0["family"] as? String }
                let who = authors.isEmpty ? "" : (authors.count > 2 ? authors[0] + " et al." : authors.joined(separator: " and "))
                let year = (((item["issued"] as? [String: Any])?["date-parts"] as? [[Any]])?.first?.first as? Int).map(String.init) ?? ""
                let venue = (item["container-title"] as? [String])?.first ?? ""
                let head = [who, year].filter { !$0.isEmpty }.joined(separator: " ")
                out.append(Candidate(doi: doi, label: [head, t, venue].filter { !$0.isEmpty }.joined(separator: " · ")))
            }
            done(out, out.isEmpty ? "No paper with a DOI matched that title." : nil)
        }
    }

    private static let fieldOrder = ["author", "editor", "title", "journal", "booktitle", "series", "year", "month", "volume", "number",
                                     "pages", "publisher", "address", "school", "institution", "eprint", "archiveprefix",
                                     "primaryclass", "doi", "isbn", "issn", "url"]

    static func format(type: String, key: String, fields: [(String, String)]) -> String {
        var lines: [String] = []
        for (name, value) in fields where !value.isEmpty { lines.append("  \(name) = {\(value)}") }
        return "@\(type){\(key),\n" + lines.joined(separator: ",\n") + "\n}"
    }

    /// Tidies an entry fetched from a registry: one field per line in a familiar order, a readable key,
    /// and text that BibTeX can digest.
    static func tidy(_ raw: String, taken: Set<String>) -> String? {
        guard let e = BibTeX.parse(raw).first else { return nil }
        var fields = e.fields
        fields["collection"] = nil
        if let doi = fields["doi"], let url = fields["url"], url.lowercased().contains("doi.org/"),
           url.lowercased().hasSuffix(doi.lowercased()) { fields["url"] = nil }
        var ordered: [(String, String)] = []
        func clean(_ name: String, _ v: String) -> String {
            var s = v.split(whereSeparator: { $0.isNewline }).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            if name == "pages" { s = s.replacingOccurrences(of: "–", with: "--").replacingOccurrences(of: "—", with: "--") }
            if name != "url", name != "doi", name != "eprint" {
                s = s.replacingOccurrences(of: "&amp;", with: "&")
                s = s.replacingOccurrences(of: #"(?<!\\)&"#, with: "\\\\&", options: .regularExpression)
                s = s.replacingOccurrences(of: #"(?<!\\)%"#, with: "\\\\%", options: .regularExpression)
                s = s.replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "‘", with: "`")
                    .replacingOccurrences(of: "“", with: "``").replacingOccurrences(of: "”", with: "''")
            }
            return s
        }
        for name in fieldOrder { if let v = fields[name] { ordered.append((name, clean(name, v))); fields[name] = nil } }
        for name in fields.keys.sorted() { ordered.append((name, clean(name, fields[name]!))) }
        let key = BibTeX.makeKey(surname: e.surnames.first, year: e.field("year") ?? e.field("date"), title: e.field("title"), taken: taken)
        return format(type: e.type, key: key, fields: ordered)
    }
}

extension ProjectModel {
    /// Reads every .bib file of the project, for citation tooltips, completion and the submission checks.
    func refreshBibliography() {
        guard root != nil else { return }
        let files = allFiles(withExtensions: ["bib"]).prefix(40)
        let openPath = editor.fileURL?.path
        let openText = editor.text
        bibGeneration += 1
        let generation = bibGeneration
        DispatchQueue.global(qos: .utility).async {
            var found: [(path: String, entry: BibEntry)] = []
            for f in files {
                guard let t = f == openPath ? openText : readTextFile(URL(fileURLWithPath: f))?.text, t.utf16.count < 8_000_000 else { continue }
                for e in BibTeX.parse(t) { found.append((f, e)) }
            }
            var summaries: [String: String] = [:]
            for (_, e) in found where summaries[e.key] == nil { summaries[e.key] = e.summary }
            DispatchQueue.main.async {
                guard generation == self.bibGeneration else { return }
                let changed = summaries != self.bibSummaries
                self.bibEntries = found
                self.bibSummaries = summaries
                if changed, self.currentFile?.pathExtension.lowercased() == "tex" { self.editor.rehighlight() }
                debugLog("bibliography entries=\(found.count)")
            }
        }
    }

    private static let bibResourceRe = try! NSRegularExpression(
        pattern: #"\\(?:bibliography|addbibresource)(?:\[[^\]]*\])?\{([^}]+)\}"#)

    /// The .bib file new entries go into: the one the document loads, else any in the project, else a new references.bib.
    func targetBibFile() -> (url: URL, exists: Bool)? {
        guard let root else { return nil }
        let main = effectiveMain()
        let dir = main?.deletingLastPathComponent() ?? root
        if let main, let text = main.path == editor.fileURL?.path ? editor.text : readTextFile(main)?.text {
            let ns = text as NSString
            for m in Self.bibResourceRe.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                for name in ns.substring(with: m.range(at: 1)).split(separator: ",") {
                    var n = name.trimmingCharacters(in: .whitespaces)
                    if !n.lowercased().hasSuffix(".bib") { n += ".bib" }
                    let u = normURL(URL(fileURLWithPath: n, relativeTo: dir).standardizedFileURL)
                    if FileManager.default.fileExists(atPath: u.path), u.path.hasPrefix(root.path + "/") { return (u, true) }
                }
            }
        }
        if let first = allFiles(withExtensions: ["bib"]).first { return (URL(fileURLWithPath: first), true) }
        return (dir.appendingPathComponent("references.bib"), false)
    }

    /// Asks for a DOI, an arXiv identifier or a title, looks the paper up and adds it to the bibliography.
    func addCitation() {
        guard root != nil else { return }
        let alert = NSAlert()
        alert.messageText = "Add citation"
        alert.informativeText = "Paste a DOI, an arXiv identifier or link, or type a title. What you enter is sent to doi.org, Crossref or arXiv to look the paper up."
        alert.addButton(withTitle: "Look Up")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 420, height: 24))
        field.placeholderString = "10.1145/…   ·   arXiv:2301.01234   ·   a title"
        field.font = Theme.nsFont(13)
        if let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           clip.count < 200, !clip.contains("\n"), CitationLookup.classify(clip) != .title(clip) {
            field.stringValue = clip           // a DOI or arXiv link already on the clipboard
        }
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let input = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return }
        let query = CitationLookup.classify(input)
        status = "Looking up the reference…"
        debugLog("citation lookup \(query)")
        switch query {
        case .doi(let doi):
            CitationLookup.bibtex(doi: doi) { [weak self] text, error in self?.citationFetched(text, error: error) }
        case .arxiv(let id):
            CitationLookup.bibtex(arxiv: id) { [weak self] text, error in self?.citationFetched(text, error: error) }
        case .title(let title):
            CitationLookup.search(title: title) { [weak self] candidates, error in
                guard let self else { return }
                guard !candidates.isEmpty else { self.citationFailed(error ?? "Nothing found."); return }
                self.status = ""
                let pick = NSAlert()
                pick.messageText = "Which paper?"
                pick.informativeText = "Crossref's best matches for “\(title.prefix(80))”."
                pick.addButton(withTitle: "Use This One")
                pick.addButton(withTitle: "Cancel")
                let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 520, height: 26))
                for c in candidates {
                    popup.addItem(withTitle: "")
                    popup.lastItem?.title = c.label.count > 110 ? String(c.label.prefix(108)) + "…" : c.label
                }
                pick.accessoryView = popup
                guard pick.runModal() == .alertFirstButtonReturn else { return }
                let chosen = candidates[max(0, popup.indexOfSelectedItem)]
                self.status = "Looking up the reference…"
                CitationLookup.bibtex(doi: chosen.doi) { [weak self] text, error in self?.citationFetched(text, error: error) }
            }
        }
    }

    private func citationFailed(_ message: String) {
        status = ""
        let alert = NSAlert()
        alert.messageText = "Could not find that reference"
        alert.informativeText = message
        alert.runModal()
    }

    private func citationFetched(_ raw: String?, error: String?) {
        guard let raw else { citationFailed(error ?? "Nothing came back."); return }
        guard let target = targetBibFile() else { return }
        let existing = bibEntries.map { $0.entry }
        guard let tidy = CitationLookup.tidy(raw, taken: Set(existing.map { $0.key })), let fresh = BibTeX.parse(tidy).first else {
            citationFailed("The registry's answer could not be read as BibTeX.")
            return
        }
        status = ""
        // Already in the bibliography? Then cite the entry that is there.
        let doi = fresh.field("doi")?.lowercased()
        let title = BibTeX.normalizedTitle(fresh)
        if let dup = existing.first(where: { (doi != nil && $0.field("doi")?.lowercased() == doi) || (title != nil && BibTeX.normalizedTitle($0) == title) }) {
            let alert = NSAlert()
            alert.messageText = "Already in the bibliography"
            alert.informativeText = "This paper is there as “\(dup.key)”:\n\(dup.summary)"
            alert.addButton(withTitle: "Insert \\cite{\(dup.key)}")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn, currentFile?.pathExtension.lowercased() == "tex" { editor.insertCitation(dup.key) }
            return
        }

        let alert = NSAlert()
        alert.messageText = "Add to \(target.url.lastPathComponent)?"
        alert.informativeText = target.exists ? fresh.summary
            : fresh.summary + "\n\nThe project has no .bib file yet: \(target.url.lastPathComponent) will be created. Load it with \\bibliography{\(target.url.deletingPathExtension().lastPathComponent)}."
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        let width: CGFloat = 520
        let box = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 236))
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 30, width: width, height: 206))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: width - 4, height: 206))
        textView.isRichText = false
        textView.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.autoresizingMask = [.width]
        textView.string = tidy
        scroll.documentView = textView
        let canInsert = currentFile?.pathExtension.lowercased() == "tex"
        let check = NSButton(checkboxWithTitle: "Insert the \\cite at the cursor", target: nil, action: nil)
        check.frame = NSRect(x: 0, y: 2, width: width, height: 20)
        check.state = canInsert ? .on : .off
        check.isEnabled = canInsert
        box.addSubview(scroll)
        box.addSubview(check)
        alert.accessoryView = box
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let entryText = textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let final = BibTeX.parse(entryText).first else {
            citationFailed("The entry is no longer valid BibTeX, so it was not added.")
            return
        }
        guard appendBibEntry(entryText, to: target.url) else { NSSound.beep(); return }
        if check.state == .on, canInsert { editor.insertCitation(final.key) }
        status = "Added \(final.key) to \(target.url.lastPathComponent)"
        debugLog("citation added \(final.key)")
        refreshBibliography()
        if autoCompile { scheduleCompile(after: 1.0) }
    }

    /// Appends an entry to a .bib file: through the editor when that file is open, on disk otherwise.
    func appendBibEntry(_ entry: String, to url: URL) -> Bool {
        if url.path == editor.fileURL?.path {
            let text = editor.text
            let lead = text.isEmpty ? "" : (text.hasSuffix("\n\n") ? "" : (text.hasSuffix("\n") ? "\n" : "\n\n"))
            editor.insert(lead + entry + "\n", at: (text as NSString).length)
            editor.saveNow()
            return true
        }
        let old = readTextFile(url)?.text ?? ""
        let lead = old.isEmpty ? "" : (old.hasSuffix("\n\n") ? "" : (old.hasSuffix("\n") ? "\n" : "\n\n"))
        guard writeOwn(old + lead + entry + "\n", to: url.path) else { return false }
        if let root { tree = Self.buildTree(root.path) }
        return true
    }
}
