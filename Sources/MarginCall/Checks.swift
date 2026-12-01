import SwiftUI
import AppKit
import PDFKit

struct CheckResult: Identifiable {
    enum Level: Int { case fail = 0, warn = 1, info = 2, pass = 3 }
    let id = UUID()
    let level: Level
    let title: String
    var detail: String?
    var file: String?       // absolute path to jump to
    var line: Int?
    var page: Int?          // 1-based PDF page to show
}

struct CheckSettings: Equatable {
    var pageLimit = 0               // 0: no limit
    var limitExcludesReferences = true
    var doubleBlind = false
}

/// Checks that read the compiled PDF. They run off the main thread on their own copy of the document.
enum PDFChecks {
    struct FontInfo: Hashable {
        let name: String
        let embedded: Bool
        let type3: Bool
    }

    /// Every font the PDF uses, and whether its program is embedded.
    static func fonts(in url: URL) -> [FontInfo] {
        guard let doc = CGPDFDocument(url as CFURL) else { return [] }
        var seen = Set<FontInfo>()
        var visited = Set<Int>()

        func name(_ dict: CGPDFDictionaryRef, _ key: String) -> String? {
            var n: UnsafePointer<CChar>?
            return CGPDFDictionaryGetName(dict, key, &n) ? n.map { String(cString: $0) } : nil
        }
        func sub(_ dict: CGPDFDictionaryRef, _ key: String) -> CGPDFDictionaryRef? {
            var d: CGPDFDictionaryRef?
            return CGPDFDictionaryGetDictionary(dict, key, &d) ? d : nil
        }
        func hasStream(_ dict: CGPDFDictionaryRef, _ key: String) -> Bool {
            var s: CGPDFStreamRef?
            return CGPDFDictionaryGetStream(dict, key, &s)
        }
        func descriptorEmbeds(_ font: CGPDFDictionaryRef) -> Bool {
            guard let fd = sub(font, "FontDescriptor") else { return false }
            return hasStream(fd, "FontFile") || hasStream(fd, "FontFile2") || hasStream(fd, "FontFile3")
        }
        func record(_ font: CGPDFDictionaryRef) {
            let subtype = name(font, "Subtype") ?? ""
            var base = name(font, "BaseFont") ?? "(unnamed)"
            if base.count > 7, base[base.index(base.startIndex, offsetBy: 6)] == "+" { base = String(base.dropFirst(7)) }  // subset tag
            if subtype == "Type3" { seen.insert(FontInfo(name: base, embedded: true, type3: true)); return }
            var embedded = descriptorEmbeds(font)
            if subtype == "Type0" {
                var arr: CGPDFArrayRef?
                if CGPDFDictionaryGetArray(font, "DescendantFonts", &arr), let arr {
                    var d: CGPDFDictionaryRef?
                    if CGPDFArrayGetDictionary(arr, 0, &d), let d { embedded = descriptorEmbeds(d) }
                }
            }
            seen.insert(FontInfo(name: base, embedded: embedded, type3: false))
        }
        /// Fonts of a resource dictionary, and of the forms (included figures) it draws.
        func walk(_ resources: CGPDFDictionaryRef, depth: Int) {
            let ptr = unsafeBitCast(resources, to: Int.self)
            guard depth < 6, !visited.contains(ptr) else { return }
            visited.insert(ptr)
            if let fonts = sub(resources, "Font") {
                CGPDFDictionaryApplyBlock(fonts, { _, object, _ in
                    var d: CGPDFDictionaryRef?
                    if CGPDFObjectGetValue(object, .dictionary, &d), let d { record(d) }
                    return true
                }, nil)
            }
            if let xobjects = sub(resources, "XObject") {
                CGPDFDictionaryApplyBlock(xobjects, { _, object, _ in
                    var s: CGPDFStreamRef?
                    if CGPDFObjectGetValue(object, .stream, &s), let s, let d = CGPDFStreamGetDictionary(s),
                       let inner = sub(d, "Resources") { walk(inner, depth: depth + 1) }
                    return true
                }, nil)
            }
        }
        for i in 1...max(1, doc.numberOfPages) {
            guard let page = doc.page(at: i), let dict = page.dictionary, let res = sub(dict, "Resources") else { continue }
            walk(res, depth: 0)
        }
        return seen.sorted { $0.name < $1.name }
    }

    static func paperName(_ size: CGSize) -> String {
        func near(_ w: CGFloat, _ h: CGFloat) -> Bool { abs(size.width - w) < 3 && abs(size.height - h) < 3 }
        if near(612, 792) { return "US Letter" }
        if near(595, 842) { return "A4" }
        return String(format: "%.0f × %.0f pt", size.width, size.height)
    }

    private static let referencesRe = try! NSRegularExpression(
        pattern: #"(?m)^\s*(?:\d+\.?\s+)?(References|REFERENCES|Bibliography|BIBLIOGRAPHY|R\s?EFERENCES)\s*$"#)

    /// Page (1-based) on which the reference list starts, and whether it starts at the very top of that page.
    static func referencesStart(_ pages: [String]) -> (page: Int, atTop: Bool)? {
        for (i, text) in pages.enumerated().reversed() {
            let ns = text as NSString
            if let m = referencesRe.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
                let before = ns.substring(to: m.range.location).trimmingCharacters(in: .whitespacesAndNewlines)
                return (i + 1, before.count < 80)
            }
        }
        return nil
    }

    /// Pages (1-based) whose text matches a pattern, with the first matched text.
    static func pages(matching pattern: String, in pages: [String], options: NSRegularExpression.Options = [.caseInsensitive]) -> (pages: [Int], sample: String?) {
        guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return ([], nil) }
        var out: [Int] = []
        var sample: String?
        for (i, text) in pages.enumerated() {
            let ns = text as NSString
            if let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
                out.append(i + 1)
                if sample == nil { sample = ns.substring(with: m.range).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }
            }
        }
        return (out, sample)
    }

    static func list(_ pages: [Int]) -> String {
        let shown = pages.prefix(8).map(String.init).joined(separator: ", ")
        return (pages.count == 1 ? "page " : "pages ") + shown + (pages.count > 8 ? ", …" : "")
    }
}

enum SourceChecks {
    private static let authorRe = try! NSRegularExpression(pattern: #"\\author\s*(?:\[[^\]]*\])?\s*\{"#)

    /// The contents of every \author{…} in a preamble, with the line of the first.
    static func authorBlocks(in text: String) -> (blocks: [String], line: Int?) {
        let ns = text as NSString
        var out: [String] = []
        var first: Int?
        for m in authorRe.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let lineRange = ns.lineRange(for: NSRange(location: m.range.location, length: 0))
            let before = ns.substring(with: NSRange(location: lineRange.location, length: m.range.location - lineRange.location))
            if before.range(of: #"(?<!\\)%"#, options: .regularExpression) != nil { continue }
            var depth = 0
            var q = NSMaxRange(m.range) - 1
            let start = q + 1
            while q < ns.length {
                let c = ns.character(at: q)
                if c == 92 { q += 2; continue }
                if c == 123 { depth += 1 } else if c == 125 { depth -= 1; if depth == 0 { break } }
                q += 1
            }
            guard q < ns.length, q > start else { continue }
            out.append(ns.substring(with: NSRange(location: start, length: q - start)))
            if first == nil { first = ns.substring(to: m.range.location).components(separatedBy: "\n").count }
        }
        return (out, first)
    }

    private static let droppedArgRe = try! NSRegularExpression(
        pattern: #"\\(?:thanks|footnote|email|affiliation|institution|orcid|url|href|inst|textsuperscript|authornote|authornotemark|IEEEauthorblockA|affil)\s*(?:\[[^\]]*\])?\s*\{(?:[^{}]|\{[^{}]*\})*\}"#)

    /// People's names found in \author blocks: two to four capitalised words, nothing that looks like an address.
    static func names(from blocks: [String]) -> [String] {
        var out: [String] = []
        for block in blocks {
            var s = droppedArgRe.stringByReplacingMatches(in: block, range: NSRange(location: 0, length: (block as NSString).length), withTemplate: " ")
            s = s.replacingOccurrences(of: "\\and", with: "\n").replacingOccurrences(of: "\\And", with: "\n")
                .replacingOccurrences(of: "\\AND", with: "\n").replacingOccurrences(of: "\\\\", with: "\n")
            for piece in s.components(separatedBy: CharacterSet(charactersIn: "\n,;")) {
                for part in piece.components(separatedBy: " and ") {
                    let name = BibTeX.plain(part).trimmingCharacters(in: .whitespaces)
                    let words = name.split(separator: " ")
                    guard (2...4).contains(words.count), name.count <= 40, !name.contains("@"),
                          !name.contains(where: { $0.isNumber }),
                          words.allSatisfy({ $0.first?.isUppercase == true || $0.count <= 3 }),
                          name.range(of: #"(?i)anonym|universit|institut|department|college|school|laborator|author|submission|\binc\b|research"#, options: .regularExpression) == nil
                    else { continue }
                    if !out.contains(name) { out.append(name) }
                }
            }
        }
        return out
    }

    /// True when the preamble asks the class for an anonymous or review build.
    static func looksDoubleBlind(_ preamble: String) -> Bool {
        let head = String(preamble.prefix(6000))
        return head.range(of: #"\\documentclass\s*\[[^\]]*\b(anonymous|review|blind|doubleblind|submission)\b"#, options: .regularExpression) != nil
            || head.range(of: #"\\usepackage\s*\[[^\]]*\b(review|anonymous|blind|submission)\b[^\]]*\]"#, options: .regularExpression) != nil
    }
}

extension ProjectModel {
    func loadCheckSettings() {
        var s = CheckSettings()
        if let root, let d = (UserDefaults.standard.dictionary(forKey: "checkSettings") as? [String: [String: Any]])?[root.path] {
            s.pageLimit = d["pageLimit"] as? Int ?? 0
            s.limitExcludesReferences = d["excludeReferences"] as? Bool ?? true
            s.doubleBlind = d["doubleBlind"] as? Bool ?? false
        } else if let main = effectiveMain(), let text = readTextFile(main)?.text {
            s.doubleBlind = SourceChecks.looksDoubleBlind(text)
        }
        checkSettings = s
    }

    func saveCheckSettings() {
        guard let root else { return }
        var all = UserDefaults.standard.dictionary(forKey: "checkSettings") as? [String: [String: Any]] ?? [:]
        all[root.path] = ["pageLimit": checkSettings.pageLimit, "excludeReferences": checkSettings.limitExcludesReferences,
                          "doubleBlind": checkSettings.doubleBlind]
        UserDefaults.standard.set(all, forKey: "checkSettings")
    }

    func showSubmissionChecks() {
        showLog = true
        showChecks = true
        runChecks()
    }

    func jump(to check: CheckResult) {
        if let f = check.file {
            openFile(URL(fileURLWithPath: f), allowExternal: false)
            if let line = check.line, currentFile?.path == f { editor.goTo(line: line) }
        } else if let page = check.page, let doc = pdf.view.document, let p = doc.page(at: page - 1) {
            pdf.view.go(to: p)
        }
    }

    /// Runs every submission check against the sources and the PDF as they are on disk now.
    func runChecks() {
        guard root != nil, !checksRunning else { return }
        editor.saveNow()
        let settings = checkSettings
        let main = effectiveMain()
        let pdfURL = self.pdfURL
        let texFiles = allFiles(withExtensions: ["tex", "ltx"])
        let noteItems = notes
        let found = issues
        let bib = bibEntries
        let isCompiling = compiling
        let pendingChanges = changes.count
        checksRunning = true
        DispatchQueue.global(qos: .userInitiated).async {
            var out: [CheckResult] = []
            func add(_ level: CheckResult.Level, _ title: String, _ detail: String? = nil, file: String? = nil, line: Int? = nil, page: Int? = nil) {
                out.append(CheckResult(level: level, title: title, detail: detail, file: file, line: line, page: page))
            }
            let fm = FileManager.default
            func modified(_ path: String) -> Date? { (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date }
            let sources: [(path: String, text: String)] = texFiles.prefix(300).compactMap { f in readTextFile(URL(fileURLWithPath: f)).map { (f, $0.text) } }
            let mainText = main.flatMap { m in sources.first { $0.path == m.path }?.text } ?? ""

            // The build
            let errors = found.filter { $0.severity == .error }
            if isCompiling { add(.warn, "A build is still running", "Run the checks again when it finishes.") }
            if let e = errors.first {
                add(.fail, "\(errors.count) compile error\(errors.count == 1 ? "" : "s")", e.message, file: e.file?.path, line: e.line)
            }
            if pendingChanges > 0 {
                add(.warn, "\(pendingChanges) outside change\(pendingChanges == 1 ? "" : "s") not reviewed yet", "Accept or reject them in the Changes panel.")
            }
            var pageTexts: [String] = []
            var document: PDFDocument?
            if let pdfURL, fm.fileExists(atPath: pdfURL.path), let doc = PDFDocument(url: pdfURL), doc.pageCount > 0 {
                document = doc
                for i in 0..<doc.pageCount { pageTexts.append(doc.page(at: i)?.string ?? "") }
                if let built = modified(pdfURL.path),
                   let newer = sources.first(where: { (modified($0.path) ?? .distantPast).timeIntervalSince(built) > 2 }) {
                    add(.warn, "The PDF is older than the sources", "\((newer.path as NSString).lastPathComponent) was edited after the last build. Recompile, then run the checks again.")
                }
            } else {
                add(.fail, "There is no PDF to check", "Compile the document first. Only the checks on the sources were run.")
            }

            // Length
            if let doc = document {
                let total = doc.pageCount
                let refs = PDFChecks.referencesStart(pageTexts)
                var body = total
                var how = "\(total) page\(total == 1 ? "" : "s") in all"
                if let refs {
                    body = refs.atTop ? refs.page - 1 : refs.page
                    how = "\(total) pages in all; the references start on page \(refs.page)"
                }
                if settings.pageLimit > 0 {
                    let counted = settings.limitExcludesReferences ? body : total
                    let what = settings.limitExcludesReferences ? (refs == nil ? "No reference list was found, so every page is counted. " : "Counting up to the references. ") : ""
                    if counted > settings.pageLimit {
                        add(.fail, "\(counted) pages, over the limit of \(settings.pageLimit)", what + how + ".", page: min(total, settings.pageLimit + 1))
                    } else {
                        add(.pass, "\(counted) of \(settings.pageLimit) pages", what + how + ".")
                    }
                } else {
                    add(.info, how.prefix(1).uppercased() + how.dropFirst(), "Set a page limit above to have it checked.")
                }
                var sizes: [String: Int] = [:]
                for i in 0..<total { if let p = doc.page(at: i) { sizes[PDFChecks.paperName(p.bounds(for: .mediaBox).size), default: 0] += 1 } }
                if sizes.count > 1 {
                    add(.warn, "Pages have different sizes", sizes.map { "\($0.value) × \($0.key)" }.sorted().joined(separator: ", "))
                } else if let only = sizes.keys.first {
                    add(.info, "Paper size: \(only)")
                }
            }

            // Leftovers
            if let first = noteItems.first {
                add(.fail, "\(noteItems.count) review note\(noteItems.count == 1 ? "" : "s") still in the source",
                    "First: “\(first.text.prefix(90))”", file: first.path, line: first.line)
            } else {
                add(.pass, "No review notes left in the source")
            }
            let undefined = found.filter { $0.severity == .warning && $0.message.lowercased().contains("undefined") }
            if let u = undefined.first {
                add(.fail, "\(undefined.count) undefined reference\(undefined.count == 1 ? "" : "s") or citation\(undefined.count == 1 ? "" : "s")",
                    u.message, file: u.file?.path, line: u.line)
            }
            let multiply = found.filter { $0.message.lowercased().contains("multiply defined") || $0.message.lowercased().contains("multiply-defined") }
            if let m = multiply.first {
                add(.warn, "\(multiply.count) label\(multiply.count == 1 ? "" : "s") defined more than once", m.message, file: m.file?.path, line: m.line)
            }
            if document != nil {
                let unresolved = PDFChecks.pages(matching: #"\?\?|\[\?(?:,\s*\?)*\]"#, in: pageTexts)
                if !unresolved.pages.isEmpty {
                    add(.fail, "Unresolved “??” in the PDF", "On \(PDFChecks.list(unresolved.pages)).", page: unresolved.pages[0])
                } else if undefined.isEmpty {
                    add(.pass, "All references and citations resolve")
                }
                let filler = PDFChecks.pages(matching: #"lorem ipsum|\bTODO\b|\bFIXME\b|\bTBD\b|\bXXX\b"#, in: pageTexts, options: [])
                if !filler.pages.isEmpty {
                    add(.warn, "Placeholder text in the PDF", "“\(filler.sample ?? "")” on \(PDFChecks.list(filler.pages)).", page: filler.pages[0])
                }
            }
            let overfull = found.filter { $0.message.hasPrefix("Overfull \\hbox") }
            if let o = overfull.first {
                add(.info, "\(overfull.count) line\(overfull.count == 1 ? "" : "s") run past the margin", o.message, file: o.file?.path, line: o.line)
            }

            // Bibliography
            if !bib.isEmpty {
                var cited: [String: (path: String, line: Int)] = [:]
                var citesEverything = false
                for (path, text) in sources {
                    for c in BibTeX.citedKeys(in: text) {
                        if c.key == "*" { citesEverything = true } else if cited[c.key] == nil { cited[c.key] = (path, c.line) }
                    }
                }
                var byKey: [String: [(path: String, entry: BibEntry)]] = [:]
                for b in bib { byKey[b.entry.key, default: []].append(b) }
                let duplicateKeys = byKey.filter { $0.value.count > 1 }.keys.sorted()
                if let k = duplicateKeys.first, let second = byKey[k]?.last {
                    add(.fail, "\(duplicateKeys.count) citation key\(duplicateKeys.count == 1 ? "" : "s") defined twice",
                        duplicateKeys.prefix(6).joined(separator: ", "), file: second.path, line: second.entry.line)
                }
                var byTitle: [String: [(path: String, entry: BibEntry)]] = [:]
                for b in bib { if let t = BibTeX.normalizedTitle(b.entry) { byTitle[t, default: []].append(b) } }
                let sameTitle = byTitle.values.filter { Set($0.map { $0.entry.key }).count > 1 }
                    .sorted { $0[0].entry.key < $1[0].entry.key }
                if let pair = sameTitle.first {
                    add(.warn, "\(sameTitle.count) paper\(sameTitle.count == 1 ? "" : "s") in the bibliography twice",
                        sameTitle.prefix(4).map { $0.map { $0.entry.key }.joined(separator: " = ") }.joined(separator: "; "),
                        file: pair[1].path, line: pair[1].entry.line)
                }
                let used = bib.filter { citesEverything || cited[$0.entry.key] != nil }
                let incomplete = used.compactMap { b -> (path: String, entry: BibEntry, missing: [String])? in
                    let m = BibTeX.missingFields(b.entry)
                    return m.isEmpty ? nil : (b.path, b.entry, m)
                }
                if let first = incomplete.first {
                    add(.warn, "\(incomplete.count) cited entr\(incomplete.count == 1 ? "y is" : "ies are") missing fields",
                        incomplete.prefix(5).map { "\($0.entry.key): \($0.missing.joined(separator: ", "))" }.joined(separator: "; "),
                        file: first.path, line: first.entry.line)
                } else if !used.isEmpty {
                    add(.pass, "Cited entries have their required fields")
                }
                let missing = cited.keys.filter { byKey[$0] == nil }.sorted()
                // Keys may also come from \bibitem or a .bib file outside the project, so this is a warning only.
                let bibitems = Set(sources.flatMap { s -> [String] in
                    guard s.text.contains("\\bibitem") else { return [] }
                    return s.text.components(separatedBy: "\\bibitem").dropFirst().compactMap { part in
                        guard let open = part.firstIndex(of: "{"), let close = part[open...].firstIndex(of: "}") else { return nil }
                        return String(part[part.index(after: open)..<close])
                    }
                })
                let reallyMissing = missing.filter { !bibitems.contains($0) }
                if let k = reallyMissing.first, let where_ = cited[k] {
                    add(.warn, "\(reallyMissing.count) cited key\(reallyMissing.count == 1 ? " is" : "s are") not in the project's .bib files",
                        reallyMissing.prefix(8).joined(separator: ", "), file: where_.path, line: where_.line)
                }
                if !citesEverything {
                    let unused = bib.filter { cited[$0.entry.key] == nil }
                    if let first = unused.first {
                        add(.info, "\(unused.count) bibliography entr\(unused.count == 1 ? "y is" : "ies are") never cited",
                            unused.prefix(8).map { $0.entry.key }.joined(separator: ", ") + (unused.count > 8 ? ", …" : ""),
                            file: first.path, line: first.entry.line)
                    }
                }
            }

            // Fonts
            if let pdfURL, document != nil {
                let fonts = PDFChecks.fonts(in: pdfURL)
                let loose = fonts.filter { !$0.embedded }
                let type3 = fonts.filter { $0.type3 }
                if !loose.isEmpty {
                    add(.fail, "\(loose.count) font\(loose.count == 1 ? " is" : "s are") not embedded",
                        loose.prefix(8).map { $0.name }.joined(separator: ", ") + ". They usually come from an included figure.")
                } else if !fonts.isEmpty {
                    add(.pass, "All \(fonts.count) fonts are embedded")
                }
                if !type3.isEmpty {
                    add(.warn, "\(type3.count) Type 3 (bitmap) font\(type3.count == 1 ? "" : "s")", "Some venues reject them. They often come from matplotlib figures.")
                }
            }

            // Anonymity
            if settings.doubleBlind {
                let authors = SourceChecks.authorBlocks(in: mainText)
                var names = SourceChecks.names(from: authors.blocks)
                let me = NSFullUserName().trimmingCharacters(in: .whitespaces)
                if me.split(separator: " ").count >= 2, !names.contains(me) { names.append(me) }
                if let doc = document {
                    var leaked: [(String, [Int])] = []
                    for name in names {
                        let hit = PDFChecks.pages(matching: "(?<![A-Za-z])" + NSRegularExpression.escapedPattern(for: name).replacingOccurrences(of: "\\ ", with: "\\s+").replacingOccurrences(of: " ", with: "\\s+") + "(?![A-Za-z])", in: pageTexts)
                        if !hit.pages.isEmpty { leaked.append((name, hit.pages)) }
                    }
                    if let first = leaked.first {
                        add(.fail, "Author name\(leaked.count == 1 ? "" : "s") in the PDF",
                            leaked.prefix(5).map { "\($0.0) on \(PDFChecks.list($0.1))" }.joined(separator: "; ")
                                + ". A match in the reference list is fine if you cite yourself in the third person.", page: first.1[0])
                    } else if !names.isEmpty {
                        add(.pass, "No author name appears in the PDF", "Looked for: " + names.joined(separator: ", ") + ".")
                    } else {
                        add(.info, "No author names to look for", "The source has no \\author with names in it.")
                    }
                    let meta = doc.documentAttributes ?? [:]
                    let metaAuthor = (meta[PDFDocumentAttribute.authorAttribute] as? String ?? "").trimmingCharacters(in: .whitespaces)
                    if !metaAuthor.isEmpty, metaAuthor.range(of: "anonym", options: .caseInsensitive) == nil {
                        add(.fail, "The PDF's metadata names an author", "Author field: “\(metaAuthor)”. With hyperref, set pdfauthor={} for the submission.")
                    } else {
                        add(.pass, "PDF metadata carries no author")
                    }
                    let acks = PDFChecks.pages(matching: #"(?m)^\s*(?:\d+\.?\s+)?Acknowledge?ments?\b"#, in: pageTexts)
                    if !acks.pages.isEmpty {
                        add(.warn, "An acknowledgements section is in the PDF", "On \(PDFChecks.list(acks.pages)). Reviewers can often tell who you are from it.", page: acks.pages[0])
                    }
                    let funding = PDFChecks.pages(matching: #"\b(?:funded by|supported by|grant (?:no\.?|number|agreement)|under grant)\b"#, in: pageTexts)
                    if !funding.pages.isEmpty {
                        add(.warn, "Funding is mentioned", "“\(funding.sample ?? "")” on \(PDFChecks.list(funding.pages)).", page: funding.pages[0])
                    }
                    let selfRefs = PDFChecks.pages(matching: #"\b(?:our|my) (?:previous|prior|earlier|own|recent) (?:work|paper|study|studies|research|results?)\b|\bwe (?:have )?previously\b|\bin our (?:previous|prior|earlier)\b"#, in: pageTexts)
                    if !selfRefs.pages.isEmpty {
                        add(.warn, "Phrases that point to your own earlier work", "“\(selfRefs.sample ?? "")” on \(PDFChecks.list(selfRefs.pages)). Cite it in the third person.", page: selfRefs.pages[0])
                    }
                    let links = PDFChecks.pages(matching: #"\b(?:github\.com|gitlab\.com|bitbucket\.org|osf\.io|drive\.google\.com|docs\.google\.com|dropbox\.com|zenodo\.org|figshare\.com)/[^\s)]*"#, in: pageTexts)
                    if !links.pages.isEmpty {
                        add(.warn, "Links that may identify you", "“\(links.sample ?? "")” on \(PDFChecks.list(links.pages)). Use an anonymised copy for review.", page: links.pages[0])
                    }
                } else if !names.isEmpty, let line = authors.line, let main {
                    add(.warn, "The source names the authors", names.joined(separator: ", ") + ". Compile to check that the PDF hides them.", file: main.path, line: line)
                }
            } else {
                add(.info, "Anonymity checks are off", "Turn on “Double-blind” above if reviewers must not learn who wrote the paper.")
            }

            let sorted = out.enumerated().sorted { ($0.element.level.rawValue, $0.offset) < ($1.element.level.rawValue, $1.offset) }.map { $0.element }
            DispatchQueue.main.async {
                self.checks = sorted
                self.checksRunning = false
                let fails = sorted.filter { $0.level == .fail }.count, warns = sorted.filter { $0.level == .warn }.count
                debugLog("checks fail=\(fails) warn=\(warns) total=\(sorted.count)")
                for c in sorted { debugLog("check [\(c.level)] \(c.title) | \(c.detail ?? "")") }
            }
        }
    }
}

// MARK: - Panel (a tab of the log area)

struct ChecksPanel: View {
    @ObservedObject var model: ProjectModel

    private var summary: String {
        if model.checksRunning { return "Checking…" }
        if model.checks.isEmpty { return "Not run yet" }
        let fails = model.checks.filter { $0.level == .fail }.count
        let warns = model.checks.filter { $0.level == .warn }.count
        if fails == 0 && warns == 0 { return "Nothing to fix" }
        var parts: [String] = []
        if fails > 0 { parts.append("\(fails) problem\(fails == 1 ? "" : "s")") }
        if warns > 0 { parts.append("\(warns) warning\(warns == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }

    private func icon(_ level: CheckResult.Level) -> (String, Color) {
        switch level {
        case .fail: return ("xmark.circle.fill", Theme.red)
        case .warn: return ("exclamationmark.triangle.fill", Theme.orange)
        case .info: return ("info.circle", Theme.secondary)
        case .pass: return ("checkmark.circle.fill", Theme.addedBar)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    Text("Page limit").font(Theme.font(12)).foregroundStyle(Theme.secondary)
                    TextField("none", value: Binding(
                        get: { model.checkSettings.pageLimit == 0 ? nil : model.checkSettings.pageLimit },
                        set: { model.checkSettings.pageLimit = max(0, $0 ?? 0); model.saveCheckSettings() }), format: .number)
                        .textFieldStyle(.roundedBorder).font(Theme.font(12)).frame(width: 52)
                }
                Toggle("without references", isOn: Binding(
                    get: { model.checkSettings.limitExcludesReferences },
                    set: { model.checkSettings.limitExcludesReferences = $0; model.saveCheckSettings() }))
                    .toggleStyle(.checkbox).font(Theme.font(12))
                    .help("Count pages only up to where the reference list starts")
                Toggle("Double-blind", isOn: Binding(
                    get: { model.checkSettings.doubleBlind },
                    set: { model.checkSettings.doubleBlind = $0; model.saveCheckSettings() }))
                    .toggleStyle(.checkbox).font(Theme.font(12))
                    .help("Also look for anything that tells reviewers who wrote the paper")
                Spacer(minLength: 4)
                Text(summary).font(Theme.font(12)).foregroundStyle(Theme.secondary).lineLimit(1)
                Button("Run checks") { model.runChecks() }.buttonStyle(GhostButtonStyle(active: true)).disabled(model.checksRunning)
            }
            .padding(.horizontal, 16).padding(.bottom, 6)
            if model.checks.isEmpty {
                Text(model.checksRunning ? "Checking…" : "Compile the paper, then run the checks before you submit.")
                    .font(Theme.font(13)).foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(model.checks) { check in
                            let look = icon(check.level)
                            HoverRow {
                                HStack(alignment: .firstTextBaseline, spacing: 9) {
                                    Image(systemName: look.0).font(Theme.font(12)).foregroundStyle(look.1).frame(width: 14)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(check.title).font(Theme.font(12.5)).foregroundStyle(Theme.text)
                                        if let d = check.detail {
                                            Text(d).font(Theme.font(11.5)).foregroundStyle(Theme.secondary).lineLimit(4)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                    if check.file != nil || check.page != nil {
                                        Image(systemName: "arrow.right").font(Theme.font(10)).foregroundStyle(Theme.tertiary)
                                    }
                                }
                                .padding(.horizontal, 8).padding(.vertical, 6)
                            }
                            .onTapGesture { model.jump(to: check) }
                        }
                    }
                    .padding(.horizontal, 8).padding(.bottom, 10)
                }
            }
        }
    }
}
