import AppKit
import Combine
import CryptoKit

struct FileNode: Identifiable, Hashable {
    let path: String
    let isDirectory: Bool
    var children: [FileNode]?
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
    var ext: String { (path as NSString).pathExtension.lowercased() }
}

struct OutlineItem: Identifiable, Hashable {
    let id: Int
    let level: Int
    let title: String
    let line: Int
}

struct Banner: Equatable {
    var text: String
    var actionTitle: String?
    var actionPath: String?
    var isConflict = false
}

enum Engine: String, CaseIterable, Identifiable {
    case auto, pdflatex, xelatex, lualatex
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "Automatic"
        case .pdflatex: return "pdfLaTeX"
        case .xelatex: return "XeLaTeX"
        case .lualatex: return "LuaLaTeX"
        }
    }
    var flag: String {
        switch self {
        case .auto, .pdflatex: return "-pdf"
        case .xelatex: return "-xelatex"
        case .lualatex: return "-lualatex"
        }
    }
}

final class ProjectModel: ObservableObject {
    static let auxExtensions: Set<String> = [
        "aux", "log", "fls", "fdb_latexmk", "out", "toc", "lof", "lot", "bbl", "blg", "bcf", "nav", "snm", "vrb",
        "xdv", "dvi", "idx", "ind", "ilg", "glo", "gls", "glg", "acn", "acr", "alg", "run.xml", "xml", "synctex",
        "gz", "lol", "thm", "brf", "spl", "loa", "tdo", "ds_store", "bak", "cut",
    ]
    static let sourceExtensions: Set<String> = [
        "tex", "bib", "sty", "cls", "bst", "tikz", "ltx", "def", "png", "jpg", "jpeg", "eps", "svg", "csv",
    ]
    static let textExtensions: Set<String> = [
        "tex", "bib", "sty", "cls", "bst", "tikz", "ltx", "def", "txt", "md", "csv", "latexmkrc", "bbx", "cbx",
        "json", "yaml", "yml", "py", "r", "sh", "gitignore", "",
    ]

    @Published var root: URL?
    @Published var tree: [FileNode] = []
    @Published var currentFile: URL?
    @Published var mainFile: URL?
    @Published var outline: [OutlineItem] = []
    @Published var compiling = false
    @Published var issues: [Issue] = []
    @Published var rawLog = ""
    @Published var hasPDF = false
    @Published var status = ""
    @Published var showLog = false
    @Published var showRawLog = false
    @Published var showSidebar = true
    @Published var banner: Banner?
    @Published var notes: [NoteItem] = []
    @Published var sidebarTab = 0   // 0 files, 1 notes, 3 referee reports (2 was the review of outside edits)
    var notesGeneration = 0

    // Telling the app's own writes from outside edits
    /// path → fingerprint of each source file as the app last read or wrote it. A file event that leaves the
    /// fingerprint as it was (the app's own write, a touch, a sync client rewriting attributes) is not an outside edit.
    var seenFiles: [String: Int] = [:]

    // Bibliography (Citations.swift)
    var bibEntries: [(path: String, entry: BibEntry)] = []
    var bibSummaries: [String: String] = [:]
    var bibGeneration = 0

    // Expanded reference drawer (References.swift)
    @Published var reference: ReferenceDetail?

    // Whether the PDF reflects the sources (Freshness.swift)
    /// Why the PDF is out of date, or nil when it is in step with the sources.
    @Published var pdfOutOfDate: String?
    var lastBuild: (main: String, started: Date, ended: Date)?
    var freshnessWork: DispatchWorkItem?
    var freshnessGeneration = 0

    // Submission checks (Checks.swift)
    @Published var checks: [CheckResult] = []
    @Published var checksRunning = false
    @Published var showChecks = false
    @Published var checkSettings = CheckSettings()

    // Referee reports (Referee.swift)
    @Published var points: [ReviewPoint] = []
    @Published var pointStates: [String: PointState] = [:]
    var pointsGeneration = 0
    @Published var autoCompile: Bool = UserDefaults.standard.object(forKey: "autoCompile") as? Bool ?? false {
        didSet { UserDefaults.standard.set(autoCompile, forKey: "autoCompile") }
    }
    /// Rebuild when another program (Claude Code, git) changes a source file, even with "Compile Automatically" off.
    @Published var compileOnOutsideEdit: Bool = UserDefaults.standard.object(forKey: "compileOnOutsideEdit") as? Bool ?? true {
        didSet { UserDefaults.standard.set(compileOnOutsideEdit, forKey: "compileOnOutsideEdit") }
    }
    @Published var engine: Engine = Engine(rawValue: UserDefaults.standard.string(forKey: "engine") ?? "") ?? .auto {
        didSet { UserDefaults.standard.set(engine.rawValue, forKey: "engine") }
    }

    let editor = EditorController()
    let pdf = PDFController()

    private var watcher: FileWatcher?
    private var process: Process?
    private var pendingCompile = false
    private var declinedRC: String?     // folder + fingerprint of a latexmkrc the author declined to trust
    private var stoppedByUser = false
    private var compileWork: DispatchWorkItem?
    private var treeWork: DispatchWorkItem?
    private var pdfWork: DispatchWorkItem?
    private var bannerGeneration = 0
    private var pollTimer: Timer?
    private var activationObserver: NSObjectProtocol?

    var errorCount: Int { issues.filter { $0.severity == .error }.count }
    var warningCount: Int { issues.filter { $0.severity == .warning }.count }

    init() {
        editor.onSaved = { [weak self] in
            guard let self else { return }
            self.refreshOutline()
            self.refreshNotes()
            if self.currentFile?.pathExtension.lowercased() == "bib" { self.refreshBibliography() }
            if self.autoCompile { self.compileWhenQuiet() }
        }
        editor.completionSource = { [weak self] kind in self?.completions(kind) ?? [] }
        editor.onDidWrite = { [weak self] path, text in self?.authorWrote(path: path, text: text); self?.refreshFreshness() }
        editor.onSaveFailed = { [weak self] message in
            self?.status = message
            self?.showBanner(Banner(text: message + " Your edits are still in the editor."))
        }
        editor.citationInfo = { [weak self] key in self?.bibSummaries[key] }
        editor.onExpandCitation = { [weak self] key in self?.expandCitation(key: key) }
        pdf.view.onExpandReference = { [weak self] text in self?.expandPDFReference(text) }
        pdf.view.onComment = { [weak self] in self?.beginComment() }
        pdf.view.noteDeletion = { [weak self] probe in self?.noteDeletion(for: probe) }
        pdf.view.onInverseSync = { [weak self] page, point in self?.syncToSource([(page: page, point: point)]) }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self, self.root != nil else { return }
            if self.editor.diskMayHaveChanged() || self.editor.conflictPending { self.currentFileMayHaveChanged() }
        }
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.currentFileMayHaveChanged()
        }
    }

    func shutdown() {
        editor.saveNow(notify: false)
        watcher?.stop()
        watcher = nil
        pollTimer?.invalidate()
        if let o = activationObserver { NotificationCenter.default.removeObserver(o) }
        compileWork?.cancel()
        if let p = process, p.isRunning {
            // latexmk's children (pdflatex, biber) would otherwise keep running after the window is gone.
            runTool("/usr/bin/pkill", ["-P", "\(p.processIdentifier)"], timeout: 3)
            p.terminate()
        }
    }

    /// Edits that could not be written (the file changed on disk, or the save failed) would be lost by
    /// closing or switching away. Returns true when there are none, or the author agrees to drop them.
    func confirmDiscardingUnsavedEdits(toDo action: String) -> Bool {
        editor.saveNow(notify: false)
        guard editor.isDirty else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\(currentFile?.lastPathComponent ?? "This file") has edits that are not saved"
        alert.informativeText = editor.conflictPending
            ? "The file changed on disk while you were editing it. If you \(action) now, your edits are lost."
            : "The file could not be written. If you \(action) now, your edits are lost."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Discard Edits")
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// File types the file list hands to their default app with a single click. Anything else (a
    /// .command script, an installer, an app shortcut that arrived with a downloaded project) is only
    /// shown in the Finder, so that clicking a file can never run it.
    static let externalViewExtensions: Set<String> = [
        "pdf", "png", "jpg", "jpeg", "gif", "tif", "tiff", "bmp", "heic", "webp", "eps", "ps",
    ]
    /// Larger text files are not loaded into the editor, which would stall on them.
    static let maxEditableBytes = 20_000_000

    // MARK: Opening

    func open(_ url: URL) {
        let u = normURL(url)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir) else { return }
        let folder = isDir.boolValue ? u : u.deletingLastPathComponent()
        if root?.path != folder.path {
            guard confirmDiscardingUnsavedEdits(toDo: "open another project") else { return }
            editor.close()
            watcher?.stop()
            pdf.clear()
            hasPDF = false
            issues = []
            rawLog = ""
            status = ""
            banner = nil
            currentFile = nil
            resetProjectState()
            root = folder
            tree = Self.buildTree(folder.path)
            mainFile = savedMain() ?? detectMain(preferring: isDir.boolValue ? nil : u)
            watcher = FileWatcher(url: folder) { [weak self] paths in self?.handleEvents(paths) }
            Recents.add(folder)
            snapshotSeenFiles()
            refreshBibliography()
            loadCheckSettings()
            loadReviewPoints()
            debugLog("opened \(folder.path) main=\(mainFile?.lastPathComponent ?? "-")")
        }
        let target: URL? = isDir.boolValue ? (mainFile ?? firstTexFile()) : u
        if let target { openFile(target) }
        refreshPDF()
        refreshNotes()
        if autoCompile, effectiveMain() != nil { compile() }
    }

    func openFile(_ url: URL, allowExternal: Bool = true) {
        let u = normURL(url)
        if u.path == currentFile?.path { return }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), !isDir.boolValue else { return }
        let ext = u.pathExtension.lowercased()
        let size = ((try? FileManager.default.attributesOfItem(atPath: u.path))?[.size] as? NSNumber)?.intValue ?? 0
        guard Self.textExtensions.contains(ext), size <= Self.maxEditableBytes else {
            guard allowExternal else { return }
            if Self.externalViewExtensions.contains(ext) {
                NSWorkspace.shared.open(u)
            } else {
                NSWorkspace.shared.activateFileViewerSelecting([u])
                status = "\(u.lastPathComponent) is not opened in the editor. It is selected in the Finder instead."
            }
            return
        }
        if !editor.load(u) {
            guard editor.isDirty, confirmDiscardingUnsavedEdits(toDo: "open another file"),
                  editor.load(u, discardingUnsaved: true) else { NSSound.beep(); return }
            if banner?.isConflict == true { banner = nil }
        }
        currentFile = u
        refreshOutline()
        refreshFreshness()
        updateGutterMarks()
        DispatchQueue.main.async { self.editor.focus() }
    }

    private func firstTexFile() -> URL? {
        func find(_ nodes: [FileNode]) -> String? {
            for n in nodes where !n.isDirectory && n.ext == "tex" { return n.path }
            for n in nodes { if let c = n.children, let r = find(c) { return r } }
            return nil
        }
        return find(tree).map { URL(fileURLWithPath: $0) }
    }

    // MARK: Main document

    private func savedMain() -> URL? {
        guard let root, let rel = (UserDefaults.standard.dictionary(forKey: "mainFiles") as? [String: String])?[root.path]
        else { return nil }
        let u = root.appendingPathComponent(rel)
        return FileManager.default.fileExists(atPath: u.path) ? normURL(u) : nil
    }

    func setMain(_ url: URL) {
        guard let root else { return }
        mainFile = url
        var d = UserDefaults.standard.dictionary(forKey: "mainFiles") as? [String: String] ?? [:]
        d[root.path] = String(url.path.dropFirst(root.path.count + 1))
        UserDefaults.standard.set(d, forKey: "mainFiles")
        pdf.clear()
        hasPDF = false
        refreshPDF()
        refreshFreshness()
        if autoCompile { compile() }
    }

    private static func hasDocumentClass(_ text: String) -> Bool {
        for line in text.split(separator: "\n", omittingEmptySubsequences: true).prefix(400) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("%") { continue }
            if t.contains("\\documentclass") { return true }
        }
        return false
    }

    private func detectMain(preferring file: URL?) -> URL? {
        if let file, file.pathExtension.lowercased() == "tex", let t = readTextFile(file)?.text {
            if let r = Self.magicRoot(t, relativeTo: file) { return r }
            if Self.hasDocumentClass(t) { return file }
        }
        var candidates: [String] = []
        func collect(_ nodes: [FileNode], depth: Int) {
            for n in nodes {
                if n.isDirectory { if depth < 2, let c = n.children { collect(c, depth: depth + 1) } }
                else if n.ext == "tex", let t = readTextFile(URL(fileURLWithPath: n.path))?.text, Self.hasDocumentClass(t) {
                    candidates.append(n.path)
                }
            }
        }
        collect(tree, depth: 0)
        let preferred = ["main.tex", "paper.tex", "thesis.tex", "manuscript.tex", "article.tex"]
        let depthOf: (String) -> Int = { $0.components(separatedBy: "/").count }
        let best = candidates.min { a, b in
            let ra = (depthOf(a), preferred.firstIndex(of: (a as NSString).lastPathComponent.lowercased()) ?? 99, a)
            let rb = (depthOf(b), preferred.firstIndex(of: (b as NSString).lastPathComponent.lowercased()) ?? 99, b)
            return ra < rb
        }
        return best.map { URL(fileURLWithPath: $0) }
    }

    private static let rootRe = try! NSRegularExpression(pattern: #"(?m)^%\s*!\s*TEX\s+root\s*=\s*(.+?)\s*$"#, options: [.caseInsensitive])
    private static let programRe = try! NSRegularExpression(pattern: #"(?m)^%\s*!\s*TEX\s+(?:TS-)?program\s*=\s*(\w+)"#, options: [.caseInsensitive])

    private static func magicRoot(_ text: String, relativeTo file: URL) -> URL? {
        let head = String(text.prefix(2000))
        guard let m = rootRe.firstMatch(in: head, range: NSRange(location: 0, length: (head as NSString).length)) else { return nil }
        let rel = (head as NSString).substring(with: m.range(at: 1))
        let u = URL(fileURLWithPath: rel, relativeTo: file.deletingLastPathComponent()).standardizedFileURL
        return FileManager.default.fileExists(atPath: u.path) ? normURL(u) : nil
    }

    func effectiveMain() -> URL? {
        if let cur = editor.fileURL, cur.pathExtension.lowercased() == "tex",
           let r = Self.magicRoot(editor.text, relativeTo: cur) { return r }
        if let m = mainFile, FileManager.default.fileExists(atPath: m.path) { return m }
        if let cur = editor.fileURL, cur.pathExtension.lowercased() == "tex", Self.hasDocumentClass(editor.text) { return cur }
        return nil
    }

    var pdfURL: URL? { effectiveMain()?.deletingPathExtension().appendingPathExtension("pdf") }

    // MARK: File tree

    static func buildTree(_ dir: String, depth: Int = 0) -> [FileNode] {
        let fm = FileManager.default
        guard depth < 6, let names = try? fm.contentsOfDirectory(atPath: dir), names.count < 3000 else { return [] }
        var nodes: [FileNode] = []
        for name in names {
            if name.hasPrefix(".") || name.hasPrefix("~$") || name.hasSuffix(".synctex.gz") || name.hasSuffix("(busy)") { continue }
            let path = dir + "/" + name
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir) else { continue }
            let ext = (name as NSString).pathExtension.lowercased()
            if isDir.boolValue {
                if ext == "app" || name == "node_modules" { continue }
                nodes.append(FileNode(path: path, isDirectory: true, children: buildTree(path, depth: depth + 1)))
            } else {
                if auxExtensions.contains(ext) { continue }
                nodes.append(FileNode(path: path, isDirectory: false, children: nil))
            }
        }
        return nodes.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private func scheduleTreeReload() {
        treeWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, let root = self.root else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let t = Self.buildTree(root.path)
                DispatchQueue.main.async {
                    if self.root?.path == root.path, t != self.tree { self.tree = t }
                }
            }
        }
        treeWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
    }

    // MARK: Watching the folder

    private func handleEvents(_ paths: [String]) {
        guard root != nil else { return }
        var externalSources: [URL] = []
        var treeDirty = false
        var currentTouched = false
        for raw in paths {
            let path = normPath(raw)
            let name = (path as NSString).lastPathComponent
            let ext = (name as NSString).pathExtension.lowercased()
            if name.hasPrefix(".") || path.contains("/.git/") || name.hasSuffix(".synctex.gz") { continue }
            if Self.auxExtensions.contains(ext) { continue }
            treeDirty = true
            if ext == "pdf" {
                if path == pdfURL?.path, !compiling { schedulePDFReload() }
                continue
            }
            if path == editor.fileURL?.path { currentTouched = true }
            else if Self.sourceExtensions.contains(ext) {
                // The app's own writes (adding a citation, removing a note) are not outside edits, and neither
                // is an event that leaves the file as it was.
                let now = Self.fingerprint(of: path)
                if now == seenFiles[path] { continue }
                seenFiles[path] = now
                externalSources.append(URL(fileURLWithPath: path))
            }
        }
        if treeDirty { scheduleTreeReload(); refreshFreshness() }
        if !externalSources.isEmpty {
            refreshNotes()
            if externalSources.contains(where: { $0.pathExtension.lowercased() == "bib" }) { refreshBibliography() }
        }
        if currentTouched { currentFileMayHaveChanged() }
        if let other = externalSources.last {
            debugLog("external change \(other.lastPathComponent)")
            let canShow = Self.textExtensions.contains(other.pathExtension.lowercased())
                && FileManager.default.fileExists(atPath: other.path)
            showBanner(Banner(text: "\(other.lastPathComponent) changed on disk",
                              actionTitle: canShow ? "Show" : nil, actionPath: canShow ? other.path : nil))
            compileAfterOutsideEdit()
        }
    }

    private func resetProjectState() {
        seenFiles = [:]
        bibEntries = []
        bibSummaries = [:]
        reference = nil
        pdfOutOfDate = nil
        lastBuild = nil
        checks = []
        points = []
        pointStates = [:]
        sidebarTab = 0
        declinedRC = nil
    }

    /// What a source file holds, cheaply: a hash of the text for text sources, size and date for figures.
    /// Nil when the file is not there.
    static func fingerprint(of path: String) -> Int? {
        let ext = (path as NSString).pathExtension.lowercased()
        if textExtensions.contains(ext) {
            return readTextFile(URL(fileURLWithPath: path))?.text.hashValue
        }
        guard let a = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        var h = Hasher()
        h.combine((a[.size] as? NSNumber)?.int64Value)
        h.combine((a[.modificationDate] as? Date)?.timeIntervalSince1970)
        return h.finalize()
    }

    /// Remembers every source file as it is when the project opens. Later file events are compared against this.
    private func snapshotSeenFiles() {
        guard let root else { return }
        let files = allFiles(withExtensions: Self.sourceExtensions).prefix(2000)
        DispatchQueue.global(qos: .utility).async {
            let prints = files.map { ($0, Self.fingerprint(of: $0)) }
            DispatchQueue.main.async {
                guard self.root?.path == root.path else { return }
                for (path, print) in prints where self.seenFiles[path] == nil { self.seenFiles[path] = print }
                debugLog("snapshot files=\(prints.count)")
            }
        }
    }

    /// The author saved a file through the editor, or the app rewrote one itself: not an outside edit.
    func authorWrote(path: String, text: String) { seenFiles[path] = text.hashValue }

    /// The app itself rewrites a file that is not open in the editor (adding a citation, removing a note).
    func writeOwn(_ text: String, to path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        let enc = readTextFile(url)?.encoding ?? .utf8
        guard (try? writeTextFile(text, to: url, encoding: enc)) != nil else { return false }
        authorWrote(path: path, text: text)
        return true
    }

    /// Pulls in an outside edit of the open file (Claude Code, git, another editor).
    func currentFileMayHaveChanged() {
        switch editor.checkDisk() {
        case .none:
            break
        case .reloaded(let n):
            debugLog("reloaded \(currentFile?.lastPathComponent ?? "?") changedLines=\(n)")
            let name = currentFile?.lastPathComponent ?? "File"
            refreshNotes()
            if currentFile?.pathExtension.lowercased() == "bib" { refreshBibliography() }
            // Outside edits are taken as they come. The merge is one step on the editor's undo stack.
            showBanner(Banner(text: "\(name) was updated on disk · \(n) line\(n == 1 ? "" : "s") changed · ⌘Z to undo"))
            refreshOutline()
            refreshFreshness()
            compileAfterOutsideEdit()
        case .conflict:
            if banner?.isConflict != true {
                debugLog("conflict")
                banner = Banner(text: "\(currentFile?.lastPathComponent ?? "This file") changed on disk while you had unsaved edits.",
                                isConflict: true)
            }
        }
    }

    func resolveConflict(useDisk: Bool) {
        editor.resolveConflict(useDisk: useDisk)
        banner = nil
        refreshOutline()
        refreshFreshness()
        if useDisk { compileAfterOutsideEdit(delay: 0.5) } else if autoCompile { scheduleCompile(after: 0.5) }
    }

    func showBanner(_ b: Banner) {
        if banner?.isConflict == true { return }
        banner = b
        bannerGeneration += 1
        let g = bannerGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.bannerGeneration == g, self.banner?.isConflict != true else { return }
            self.banner = nil
        }
    }

    // MARK: Compiling

    func scheduleCompile(after delay: TimeInterval) {
        compileWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.compileWhenQuiet() }
        compileWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }

    /// Compiles unless another latexmk is already building this folder, in which case it waits its turn.
    func compileWhenQuiet() {
        guard !compiling, let main = effectiveMain() else { compile(); return }
        let dir = main.deletingLastPathComponent()
        DispatchQueue.global(qos: .userInitiated).async {
            let busy = TeX.foreignBuildRunning(in: dir)
            DispatchQueue.main.async {
                if busy {
                    self.status = "Waiting for another build to finish…"
                    self.scheduleCompile(after: 1.0)
                } else {
                    self.compile()
                }
            }
        }
    }

    private func engineArguments(for main: URL) -> [String] {
        let dir = main.deletingLastPathComponent()
        for rc in ["latexmkrc", ".latexmkrc"] {
            if let t = try? String(contentsOf: dir.appendingPathComponent(rc), encoding: .utf8), t.contains("pdf_mode"), engine == .auto {
                return []
            }
        }
        if engine != .auto { return [engine.flag] }
        let text = (main.path == editor.fileURL?.path) ? editor.text : (readTextFile(main)?.text ?? "")
        let head = String(text.prefix(20000))
        if let m = Self.programRe.firstMatch(in: head, range: NSRange(location: 0, length: (head as NSString).length)) {
            let prog = (head as NSString).substring(with: m.range(at: 1)).lowercased()
            if prog.contains("xe") { return [Engine.xelatex.flag] }
            if prog.contains("lua") { return [Engine.lualatex.flag] }
            return [Engine.pdflatex.flag]
        }
        for marker in ["{fontspec}", "{polyglossia}", "{unicode-math}", "{xeCJK}", "{bidi}"] where head.contains(marker) {
            return [Engine.xelatex.flag]
        }
        return [Engine.pdflatex.flag]
    }

    private func syncDataIsStale(for main: URL) -> Bool {
        let base = main.deletingPathExtension()
        func stamp(_ ext: String) -> Date? {
            (try? FileManager.default.attributesOfItem(atPath: base.appendingPathExtension(ext).path))?[.modificationDate] as? Date
        }
        guard let pdf = stamp("pdf") else { return false }
        guard let sync = stamp("synctex.gz") else { return true }
        return pdf.timeIntervalSince(sync) > 3
    }

    /// The project's own latexmkrc files, which latexmk runs as Perl code on every build.
    private static func projectRCFiles(in dir: URL) -> [URL] {
        ["latexmkrc", ".latexmkrc"].map { dir.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// A fingerprint of those files, so that trust given once lapses when one of them changes.
    private static func rcFingerprint(_ files: [URL]) -> String {
        var hasher = SHA256()
        for f in files {
            hasher.update(data: Data(f.lastPathComponent.utf8))
            hasher.update(data: (try? Data(contentsOf: f)) ?? Data())
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Compiling a project that carries a latexmkrc runs that script with the author's own rights. The
    /// author is asked once per project, and again if the script changes. `asked` is true when they
    /// pressed Recompile themselves; automatic compiles do not repeat a question already declined.
    private func latexmkrcIsTrusted(for main: URL, asked: Bool) -> Bool {
        let dir = main.deletingLastPathComponent()
        let files = Self.projectRCFiles(in: dir)
        guard !files.isEmpty else { return true }
        let fingerprint = Self.rcFingerprint(files)
        var trusted = UserDefaults.standard.dictionary(forKey: "trustedLatexmkrc") as? [String: String] ?? [:]
        if trusted[dir.path] == fingerprint { return true }
        if !asked, declinedRC == dir.path + fingerprint {
            status = "Not compiled: this project's latexmkrc is not trusted. Press Recompile to decide again."
            return false
        }
        let name = files[0].lastPathComponent
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = trusted[dir.path] == nil
            ? "This project has its own \(name)" : "This project's \(name) has changed"
        alert.informativeText = "\(name) is a script that latexmk runs on your Mac every time the project is compiled, "
            + "with access to all your files. Compile only if you trust where this project came from."
        alert.addButton(withTitle: "Don’t Compile")
        alert.addButton(withTitle: "Trust and Compile")
        alert.addButton(withTitle: "Show \(name)")
        switch alert.runModal() {
        case .alertSecondButtonReturn:
            trusted[dir.path] = fingerprint
            UserDefaults.standard.set(trusted, forKey: "trustedLatexmkrc")
            declinedRC = nil
            return true
        case .alertThirdButtonReturn:
            openFile(files[0], allowExternal: false)
            fallthrough
        default:
            declinedRC = dir.path + fingerprint
            status = "Not compiled: this project's \(name) is not trusted."
            debugLog("compile blocked: \(name) not trusted")
            return false
        }
    }

    func compile(asked: Bool = false) {
        compileWork?.cancel()
        editor.saveNow(notify: false)
        guard root != nil else { return }
        guard let main = effectiveMain() else {
            status = "No main document: add a .tex file with \\documentclass"
            return
        }
        if compiling { pendingCompile = true; return }
        guard latexmkrcIsTrusted(for: main, asked: asked) else { return }
        guard let latexmk = TeX.find("latexmk") else {
            status = "latexmk not found. Install MacTeX to compile."
            return
        }
        let outFile = FileManager.default.temporaryDirectory.appendingPathComponent("margincall-\(UUID().uuidString).out")
        FileManager.default.createFile(atPath: outFile.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: outFile) else { return }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: latexmk)
        // A PDF built elsewhere without SyncTeX leaves the sync data missing or stale: force a full run then.
        let force = syncDataIsStale(for: main) ? ["-g"] : []
        p.arguments = ["-synctex=1", "-interaction=nonstopmode", "-file-line-error"] + force + engineArguments(for: main) + [main.lastPathComponent]
        p.currentDirectoryURL = main.deletingLastPathComponent()
        p.environment = TeX.environment
        p.standardOutput = handle
        p.standardError = handle
        p.standardInput = FileHandle.nullDevice
        let start = Date()
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                try? handle.close()
                let out = (try? Data(contentsOf: outFile)).map { String(decoding: $0, as: UTF8.self) } ?? ""
                try? FileManager.default.removeItem(at: outFile)
                self?.compileFinished(main: main, status: proc.terminationStatus, output: out, started: start)
            }
        }
        do {
            try p.run()
            process = p
            compiling = true
            stoppedByUser = false
            status = "Compiling \(main.lastPathComponent)…"
            debugLog("compile start \(p.arguments!.joined(separator: " "))")
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: outFile)
            status = "Could not start latexmk: \(error.localizedDescription)"
        }
    }

    func stop() {
        guard let p = process, p.isRunning else { return }
        stoppedByUser = true
        pendingCompile = false
        runTool("/usr/bin/pkill", ["-P", "\(p.processIdentifier)"], timeout: 3)
        p.terminate()
    }

    private func compileFinished(main: URL, status code: Int32, output: String, started: Date) {
        compiling = false
        process = nil
        let dir = main.deletingLastPathComponent()
        let logURL = main.deletingPathExtension().appendingPathExtension("log")
        let logText = (try? Data(contentsOf: logURL)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        var found = LogParser.parse(logText, baseDir: dir)
        if code != 0, !stoppedByUser, !found.contains(where: { $0.severity == .error }) {
            let tail = output.split(separator: "\n").suffix(6).joined(separator: " ")
            found.insert(Issue(severity: .error, message: "latexmk exited with status \(code). \(tail)", file: nil, line: nil), at: 0)
        }
        issues = found
        let combined = "──── latexmk ────\n" + output + "\n──── \(logURL.lastPathComponent) ────\n" + logText
        rawLog = combined.count > 300_000 ? "[…truncated…]\n" + String(combined.suffix(300_000)) : combined
        updateGutterMarks()

        let pdfUpdated = refreshPDF()
        // The PDF now reflects the sources as they were when this build started, also when nothing needed rebuilding.
        if code == 0 || pdfUpdated { lastBuild = (main.path, started, Date()) }
        refreshFreshness()
        let elapsed = String(format: "%.1fs", Date().timeIntervalSince(started))
        let errors = errorCount
        if stoppedByUser {
            status = "Stopped"
        } else if errors > 0 {
            status = "\(errors) error\(errors == 1 ? "" : "s") · \(elapsed)"
            if !pdfUpdated || !hasPDF { showLog = true; showRawLog = false }
        } else {
            let f = DateFormatter()
            f.dateFormat = "HH:mm:ss"
            status = "Compiled \(f.string(from: Date())) · \(elapsed) · \(pdf.pageCount) page\(pdf.pageCount == 1 ? "" : "s")"
        }
        debugLog("compile done code=\(code) errors=\(errors) warnings=\(warningCount) pages=\(pdf.pageCount) status=\(status)")
        if pendingCompile {
            pendingCompile = false
            compile()
        }
    }

    private var loadedPDFStamp: Date?

    /// Reloads the preview if the PDF on disk is newer than the one shown. Returns true when it was reloaded.
    @discardableResult
    func refreshPDF() -> Bool {
        guard let url = pdfURL, FileManager.default.fileExists(atPath: url.path) else {
            if hasPDF { pdf.clear(); hasPDF = false }
            loadedPDFStamp = nil
            return false
        }
        let stamp = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        if hasPDF, stamp == loadedPDFStamp { return false }
        if pdf.load(url) {
            hasPDF = true
            loadedPDFStamp = stamp
            return true
        }
        return false
    }

    private func schedulePDFReload() {
        pdfWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, !self.compiling else { return }
            if self.refreshPDF() { debugLog("pdf reloaded from foreign build pages=\(self.pdf.pageCount)") }
            self.refreshFreshness()
        }
        pdfWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: w)
    }

    func cleanAuxiliaryFiles() {
        guard !compiling, let main = effectiveMain(), let latexmk = TeX.find("latexmk") else { return }
        // latexmk -c reads the project's latexmkrc too.
        guard latexmkrcIsTrusted(for: main, asked: true) else { return }
        DispatchQueue.global().async {
            runTool(latexmk, ["-c", main.lastPathComponent], cwd: main.deletingLastPathComponent(), env: TeX.environment)
            DispatchQueue.main.async { self.status = "Auxiliary files removed" }
        }
    }

    // MARK: Issues, outline

    func updateGutterMarks() {
        var marks: [Int: Issue.Severity] = [:]
        for issue in issues {
            guard let line = issue.line, let f = issue.file, f.path == currentFile?.path else { continue }
            if let existing = marks[line], existing.rawValue <= issue.severity.rawValue { continue }
            marks[line] = issue.severity
        }
        editor.gutter.marks = marks
    }

    func jump(to issue: Issue) {
        guard let f = issue.file else { return }
        // The path comes from the TeX log, which the document being compiled controls.
        openFile(f, allowExternal: false)
        if let line = issue.line, currentFile?.path == f.path { editor.goTo(line: line) }
    }

    private static let outlineRe = try! NSRegularExpression(
        pattern: #"^\s*\\(part|chapter|section|subsection|subsubsection)\*?\s*(?:\[[^\]]*\])?\{([^}]*)\}?"#)

    func refreshOutline() {
        guard currentFile?.pathExtension.lowercased() == "tex" else { outline = []; return }
        let levels = ["part": 0, "chapter": 0, "section": 0, "subsection": 1, "subsubsection": 2]
        var items: [OutlineItem] = []
        var n = 0
        for line in editor.text.components(separatedBy: "\n") {
            n += 1
            guard line.contains("\\"), let m = Self.outlineRe.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) else { continue }
            let kind = (line as NSString).substring(with: m.range(at: 1))
            let title = (line as NSString).substring(with: m.range(at: 2))
            items.append(OutlineItem(id: n, level: levels[kind] ?? 0, title: title.isEmpty ? kind : title, line: n))
        }
        if items != outline { outline = items }
    }

    // MARK: Completion data

    func allFiles(withExtensions exts: Set<String>) -> [String] {
        var out: [String] = []
        func walk(_ nodes: [FileNode]) {
            for n in nodes {
                if let c = n.children { walk(c) } else if exts.contains(n.ext) { out.append(n.path) }
            }
        }
        walk(tree)
        return out
    }

    private func matches(_ pattern: String, in files: [String]) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        var out: [String] = []
        for f in files.prefix(200) {
            let text = f == editor.fileURL?.path ? editor.text : (readTextFile(URL(fileURLWithPath: f))?.text ?? "")
            let ns = text as NSString
            re.enumerateMatches(in: text, range: NSRange(location: 0, length: ns.length)) { m, _, _ in
                if let m { out.append(ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)) }
            }
        }
        return out
    }

    private func completions(_ kind: CompletionKind) -> [String] {
        guard let root, let main = effectiveMain() ?? currentFile else { return [] }
        let base = main.deletingLastPathComponent().path
        func relative(_ p: String) -> String {
            p.hasPrefix(base + "/") ? String(p.dropFirst(base.count + 1)) : String(p.dropFirst(root.path.count + 1))
        }
        switch kind {
        case .citation:
            return matches(#"@\w+\s*\{\s*([^,\s}]+)\s*,"#, in: allFiles(withExtensions: ["bib"]))
                + matches(#"\\bibitem(?:\[[^\]]*\])?\{([^}]+)\}"#, in: allFiles(withExtensions: ["tex"]))
        case .reference:
            return matches(#"\\label\{([^}]+)\}"#, in: allFiles(withExtensions: ["tex"]))
        case .environment:
            return matches(#"\\newenvironment\{([^}]+)\}"#, in: allFiles(withExtensions: ["tex", "sty", "cls"]))
        case .texFile:
            return allFiles(withExtensions: ["tex"]).map { (relative($0) as NSString).deletingPathExtension }
        case .graphic:
            return allFiles(withExtensions: ["png", "jpg", "jpeg", "pdf", "eps"]).map(relative)
                .filter { $0 != relative(pdfURL?.path ?? "") }
        }
    }

    // MARK: SyncTeX

    func syncToPDF() {
        guard hasPDF, let file = editor.fileURL, let main = effectiveMain(), let pdfURL,
              let synctex = TeX.find("synctex") else { NSSound.beep(); return }
        let line = editor.currentLine
        let column = editor.currentColumn
        let dir = main.deletingLastPathComponent()
        var names = [file.path]
        if file.path.hasPrefix(dir.path + "/") {
            let rel = String(file.path.dropFirst(dir.path.count + 1))
            names += [dir.path + "/./" + rel, "./" + rel, rel]
        }
        DispatchQueue.global(qos: .userInitiated).async {
            for name in names {
                let r = runTool(synctex, ["view", "-i", "\(line):\(column):\(name)", "-o", pdfURL.path], cwd: dir, env: TeX.environment)
                var values: [String: Double] = [:]
                for l in r.output.split(separator: "\n") {
                    let parts = l.split(separator: ":", maxSplits: 1)
                    if parts.count == 2, let v = Double(parts[1]), values[String(parts[0])] == nil { values[String(parts[0])] = v }
                }
                if let page = values["Page"], let h = values["h"], let v = values["v"] {
                    DispatchQueue.main.async {
                        debugLog("sync to pdf line \(line) -> page \(Int(page))")
                        self.pdf.show(page: Int(page), h: CGFloat(h), v: CGFloat(v),
                                      width: CGFloat(values["W"] ?? 0), height: CGFloat(values["H"] ?? 0))
                    }
                    return
                }
            }
            DispatchQueue.main.async {
                if self.syncDataIsStale(for: main) {
                    if self.autoCompile { self.compile() }
                    else { self.status = "PDF positions are out of date. Recompile to refresh them." }
                } else { self.status = "No PDF location for this line" }
            }
        }
    }

    /// PDF to source, from a button: uses the last click in the PDF, or else whatever is in the middle of the view.
    func syncFromPDF() {
        guard hasPDF else { NSSound.beep(); return }
        syncToSource(pdf.view.syncCandidates())
    }

    private func syncToSource(_ candidates: [(page: Int, point: CGPoint)]) {
        guard let main = effectiveMain(), let pdfURL, let synctex = TeX.find("synctex") else { return }
        let dir = main.deletingLastPathComponent()
        // Text around each spot, read now because PDFKit wants the main thread.
        let snippets = candidates.map { pdf.view.textAround(page: $0.page, point: $0.point) }
        DispatchQueue.global(qos: .userInitiated).async {
            for (i, c) in candidates.enumerated() {
                let r = runTool(synctex, ["edit", "-o", "\(c.page):\(c.point.x):\(c.point.y):\(pdfURL.path)"], cwd: dir, env: TeX.environment)
                var input: String?
                var line: Int?
                for l in r.output.split(separator: "\n") {
                    if l.hasPrefix("Input:"), input == nil { input = String(l.dropFirst(6)) }
                    if l.hasPrefix("Line:"), line == nil { line = Int(l.dropFirst(5)) }
                }
                guard let input, let line, line > 0 else { continue }
                var url = URL(fileURLWithPath: input, relativeTo: dir).standardizedFileURL
                var target = line
                let ext = url.pathExtension.lowercased()
                let editable = FileManager.default.fileExists(atPath: url.path)
                    && Self.textExtensions.contains(ext) && !Self.auxExtensions.contains(ext)
                if !editable {
                    // SyncTeX points at a temporary file (the comment package's comment.cut, for one).
                    // Find the same words in the real source instead; never hand the file to another app.
                    guard let hit = Self.locate(snippets[i], in: main) else { continue }
                    url = main
                    target = hit
                }
                DispatchQueue.main.async {
                    debugLog("sync to source \(url.lastPathComponent):\(target)")
                    self.openFile(url, allowExternal: false)
                    if self.currentFile?.path == normPath(url.path) { self.editor.goTo(line: target) }
                }
                return
            }
            DispatchQueue.main.async {
                if self.syncDataIsStale(for: main) {
                    if self.autoCompile { self.compile() }
                    else { self.status = "PDF positions are out of date. Recompile to refresh them." }
                } else { self.status = "No source location found for this part of the PDF" }
            }
        }
    }

    /// Line of `file` (1-based) holding a run of words from `snippet`, a stretch of PDF text centred on a click.
    /// Tries the runs nearest the centre first and prefers one that occurs exactly once.
    static func locate(_ snippet: (words: [String], centre: Int)?, in file: URL) -> Int? {
        guard let snippet, let text = readTextFile(file)?.text else { return nil }
        let ns = text as NSString
        let words = snippet.words
        var fallback: Int?
        for size in [5, 4, 3] where words.count >= size {
            let starts = (0...(words.count - size)).sorted {
                abs($0 + size / 2 - snippet.centre) < abs($1 + size / 2 - snippet.centre)
            }
            for s in starts {
                let run = words[s..<(s + size)]
                if run.contains(where: { $0.isEmpty }) { continue }
                let pattern = run.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "[^A-Za-z0-9\\n]+")
                guard let re = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9])" + pattern + "(?![A-Za-z0-9])",
                                                        options: [.caseInsensitive]) else { continue }
                let found = re.matches(in: text, range: NSRange(location: 0, length: ns.length))
                guard let first = found.first else { continue }
                let lineNo = ns.substring(to: first.range.location).components(separatedBy: "\n").count
                if found.count == 1 { return lineNo }
                if fallback == nil { fallback = lineNo }
            }
        }
        return fallback
    }

    // MARK: File operations

    func newFile() {
        guard let root else { return }
        guard let name = promptForName(title: "New File", message: "Name, relative to the project folder (for example sections/intro.tex).",
                                       defaultValue: "untitled.tex") else { return }
        let url = root.appendingPathComponent(name)
        guard url.standardizedFileURL.path.hasPrefix(root.path + "/") else { NSSound.beep(); return }
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard FileManager.default.createFile(atPath: url.path, contents: Data()) else { NSSound.beep(); return }
        }
        tree = Self.buildTree(root.path)
        openFile(url)
    }

    func rename(_ path: String) {
        let old = URL(fileURLWithPath: path)
        guard let name = promptForName(title: "Rename", message: "New name for \(old.lastPathComponent)", defaultValue: old.lastPathComponent),
              !name.contains("/") else { return }
        let new = old.deletingLastPathComponent().appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: new.path) else { NSSound.beep(); return }
        let wasCurrent = currentFile?.path == old.path
        let wasMain = mainFile?.path == old.path
        if wasCurrent {
            guard confirmDiscardingUnsavedEdits(toDo: "rename the file") else { return }
            editor.close(); currentFile = nil
        }
        do { try FileManager.default.moveItem(at: old, to: new) } catch { NSSound.beep(); return }
        seenFiles[normPath(new.path)] = seenFiles[path]
        seenFiles[path] = nil
        if let root { tree = Self.buildTree(root.path) }
        if wasMain { setMain(normURL(new)) }
        if wasCurrent { openFile(new) }
    }

    func trash(_ path: String) {
        let url = URL(fileURLWithPath: path)
        let alert = NSAlert()
        alert.messageText = "Move “\(url.lastPathComponent)” to the Trash?"
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if currentFile?.path == path { editor.close(); currentFile = nil; outline = [] }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            seenFiles[path] = nil
        } catch {
            NSSound.beep()
            status = "\(url.lastPathComponent) could not be moved to the Trash: \(error.localizedDescription)"
        }
        if let root { tree = Self.buildTree(root.path) }
    }

    private var menuActions: [MenuAction] = []

    /// Pops up the Claude Code menu: new session, continue the latest, or resume any earlier session of this folder.
    func showClaudeMenu() {
        guard let root else { return }
        let sessions = ClaudeSessions.list(for: root)
        let menu = NSMenu()
        menu.autoenablesItems = false
        menuActions = []
        func add(_ title: String, _ handler: @escaping () -> Void) {
            let action = MenuAction(handler)
            menuActions.append(action)
            let item = NSMenuItem(title: title, action: #selector(MenuAction.run(_:)), keyEquivalent: "")
            item.target = action
            menu.addItem(item)
        }
        func label(_ title: String) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        add("New Session") { [weak self] in self?.openClaudeCode() }
        if !sessions.isEmpty {
            add("Continue Most Recent Session") { [weak self] in self?.openClaudeCode(arguments: "--continue") }
        }
        menu.addItem(.separator())
        if sessions.isEmpty {
            label("No earlier sessions for this folder")
        } else {
            label("Resume a session")
            let relative = RelativeDateTimeFormatter()
            relative.unitsStyle = .abbreviated
            for s in sessions {
                let when = relative.localizedString(for: s.modified, relativeTo: Date())
                add("\(s.title)  ·  \(when)") { [weak self] in self?.openClaudeCode(arguments: "--resume " + s.id) }
            }
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    func continueClaudeCode() {
        guard let root else { return }
        openClaudeCode(arguments: ClaudeSessions.list(for: root, limit: 1).isEmpty ? "" : "--continue")
    }

    /// What a session started from the app is told about the editor: which file is open, and that "the paper"
    /// means the files of this folder. Added to the session's system prompt, so it holds for resumed sessions too.
    func claudeContext() -> String? {
        guard let root else { return nil }
        // A file name is the project's own data and ends up in the session's instructions: it stays on one line.
        func relative(_ url: URL) -> String {
            let path = url.path.hasPrefix(root.path + "/") ? String(url.path.dropFirst(root.path.count + 1)) : url.path
            return String(String.UnicodeScalarView(path.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) }).prefix(300))
        }
        var lines = ["This session was started from MarginCall, a LaTeX editor the author has open on this folder, next to the terminal."]
        if let file = currentFile {
            lines.append("The file open in the editor when the session started: \(relative(file))")
        }
        if let main = mainFile, main.path != currentFile?.path {
            lines.append("The main document that MarginCall compiles: \(relative(main))")
        }
        lines.append("When the author refers to the paper, the manuscript, the text or \"this file\" without naming one, they mean the open file and the files it includes in this folder. Make the edit there, so that it appears in their editor: MarginCall reloads files that change on disk and lists each change for the author to accept or reject. Do not make the edit in a copy elsewhere instead, such as a sibling folder or an upstream source, even when a README says this folder was generated from it. If you think another file should change as well or instead, say so and ask before editing it.")
        return lines.joined(separator: "\n")
    }

    /// Opens Terminal in the project folder and starts Claude Code there, optionally resuming a session.
    func openClaudeCode(arguments: String = "", prompt: String? = nil) {
        guard let root else { return }
        // Only flags this app builds itself reach the shell: "--continue" or "--resume <uuid>".
        let parts = arguments.split(separator: " ").map(String.init)
        let safe = parts.isEmpty || parts == ["--continue"]
            || (parts.count == 2 && parts[0] == "--resume" && UUID(uuidString: parts[1]) != nil)
        guard safe else { NSSound.beep(); return }
        let command = (["claude"] + parts).joined(separator: " ")
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("margincall-claude-\(UUID().uuidString.prefix(8)).command")
        let quoted = "'" + root.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        // The session is told which file is open, and the prompt (if any) is passed along. Both travel in a file
        // and an environment variable, so none of their characters meet the shell.
        var body = "#!/bin/zsh\ncd \(quoted) || exit 1\nrm -f \"$0\"\n"
        var invocation = command
        for (variable, text, flag) in [("MARGINCALL_CONTEXT", claudeContext(), "--append-system-prompt "), ("MARGINCALL_PROMPT", prompt, "")] {
            guard let text else { continue }
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("margincall-\(variable.lowercased())-\(UUID().uuidString.prefix(8)).txt")
            guard (try? text.write(to: file, atomically: true, encoding: .utf8)) != nil else { NSSound.beep(); return }
            body += "export \(variable)=\"$(cat '\(file.path)')\"\nrm -f '\(file.path)'\n"
            invocation += " \(flag)\"$\(variable)\""
        }
        body += "exec /bin/zsh -i -c '\(invocation)'\n"
        do {
            try body.write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            NSWorkspace.shared.open(script)
        } catch { NSSound.beep() }
    }
}
