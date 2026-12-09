import AppKit
import SwiftUI
import Combine

// MARK: - Project window

final class ProjectWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    let model = ProjectModel()
    private var subscriptions = Set<AnyCancellable>()
    var onClose: ((ProjectWindowController) -> Void)?

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 840),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "MarginCall"
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.backgroundColor = Theme.nsBackground
        window.minSize = NSSize(width: 860, height: 420)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self
        let app = NSApp.delegate as? AppDelegate
        window.contentView = NSHostingView(rootView: ContentView(
            model: model,
            openPanel: { app?.openDocument(nil) },
            newProject: { app?.newProject(nil) }))
        window.center()
        window.setFrameAutosaveName("MarginCallProjectWindow")

        model.$root.combineLatest(model.$currentFile).sink { [weak self] root, file in
            guard let window = self?.window else { return }
            if let root {
                window.title = root.lastPathComponent + (file.map { " — " + $0.lastPathComponent } ?? "")
                window.representedURL = file ?? root
            } else {
                window.title = "MarginCall"
                window.representedURL = nil
            }
        }.store(in: &subscriptions)

        // A dot in the red close button while the buffer has edits that are not on disk yet.
        model.editor.onUnsavedChanged = { [weak self] unsaved in self?.window?.isDocumentEdited = unsaved }
    }

    required init?(coder: NSCoder) { fatalError() }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        model.confirmDiscardingUnsavedEdits(toDo: "close the window")
    }

    func windowWillClose(_ notification: Notification) {
        model.shutdown()
        onClose?(self)
    }

    func windowDidResignKey(_ notification: Notification) {
        model.editor.saveNow()
    }

    // Menu actions (reached through the responder chain)

    @objc func saveDocument(_ sender: Any?) { if model.autoCompile { model.compile(asked: true) } else { model.editor.saveNow() } }
    @objc func recompile(_ sender: Any?) { model.compile(asked: true) }
    @objc func stopCompile(_ sender: Any?) { model.stop() }
    @objc func toggleAutoCompile(_ sender: Any?) { model.autoCompile.toggle() }
    @objc func cleanAux(_ sender: Any?) { model.cleanAuxiliaryFiles() }
    @objc func syncToPDF(_ sender: Any?) { model.syncToPDF() }
    @objc func syncFromPDF(_ sender: Any?) { model.syncFromPDF() }
    @objc func addComment(_ sender: Any?) { model.beginComment() }
    @objc func showNotes(_ sender: Any?) {
        model.showSidebar = true
        model.sidebarTab = model.sidebarTab == 1 ? 0 : 1
    }
    @objc func toggleSidebarPanel(_ sender: Any?) { model.showSidebar.toggle() }
    @objc func addCitation(_ sender: Any?) { model.addCitation() }
    @objc func runChecks(_ sender: Any?) { model.showSubmissionChecks() }
    @objc func importReviews(_ sender: Any?) { model.importReviews() }
    @objc func showReviews(_ sender: Any?) { model.showSidebar = true; model.sidebarTab = 3 }
    @objc func exportLetter(_ sender: Any?) { model.exportLetter() }
    @objc func toggleLog(_ sender: Any?) { model.showLog.toggle() }
    @objc func newFile(_ sender: Any?) { model.newFile() }
    @objc func openClaude(_ sender: Any?) { model.openClaudeCode() }
    @objc func continueClaude(_ sender: Any?) { model.continueClaudeCode() }
    @objc func toggleComment(_ sender: Any?) { model.editor.toggleComment() }
    @objc func makeBold(_ sender: Any?) { model.editor.wrapSelection(prefix: "\\textbf{", suffix: "}") }
    @objc func makeItalic(_ sender: Any?) { model.editor.wrapSelection(prefix: "\\textit{", suffix: "}") }
    @objc func biggerFont(_ sender: Any?) { model.editor.fontSize = min(28, model.editor.fontSize + 1) }
    @objc func smallerFont(_ sender: Any?) { model.editor.fontSize = max(9, model.editor.fontSize - 1) }
    @objc func completeWord(_ sender: Any?) { model.editor.textView.complete(sender) }
    @objc func setEngine(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let e = Engine(rawValue: raw) { model.engine = e }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let hasProject = model.root != nil
        switch item.action {
        case #selector(saveDocument(_:)):
            item.title = model.autoCompile ? "Save and Recompile" : "Save"
            return hasProject
        case #selector(toggleAutoCompile(_:)):
            item.state = model.autoCompile ? .on : .off
            return true
        case #selector(setEngine(_:)):
            item.state = (item.representedObject as? String) == model.engine.rawValue ? .on : .off
            return true
        case #selector(stopCompile(_:)):
            return model.compiling
        case #selector(exportLetter(_:)):
            return !model.points.isEmpty
        case #selector(toggleComment(_:)), #selector(makeBold(_:)), #selector(makeItalic(_:)), #selector(completeWord(_:)):
            return model.currentFile != nil && window?.firstResponder === model.editor.textView
        case #selector(biggerFont(_:)), #selector(smallerFont(_:)):
            return true
        default:
            return hasProject
        }
    }
}

// MARK: - App delegate

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controllers: [ProjectWindowController] = []
    private var selfTestActivity: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        for arg in CommandLine.arguments.dropFirst() where !arg.hasPrefix("-") {
            if FileManager.default.fileExists(atPath: arg) { openProject(URL(fileURLWithPath: arg)) }
        }
        if controllers.isEmpty { newWindow(nil) }
        // A test run stays in the background, so that it does not take the keyboard from whoever is typing elsewhere.
        let environment = ProcessInfo.processInfo.environment
        let testRun = environment["MARGINCALL_BACKGROUND"] != nil || environment.keys.contains { $0.hasPrefix("MARGINCALL_SELFTEST") }
        if !testRun { NSApp.activate(ignoringOtherApps: true) }
        // Self-test hook: MARGINCALL_SELFTEST_COMMENT="quote|note|inline or margin" comments on a PDF phrase without the dialog.
        if let v = ProcessInfo.processInfo.environment["MARGINCALL_SELFTEST_COMMENT"] {
            let parts = v.components(separatedBy: "|")
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                guard parts.count == 3, let m = self?.controllers.first?.model, let doc = m.pdf.view.document,
                      let sel = doc.findString(parts[0], withOptions: [.caseInsensitive]).first else { debugLog("comment selftest: phrase not found"); return }
                m.pdf.view.setCurrentSelection(sel, animate: false)
                guard let anchor = m.pdf.view.commentAnchor() else { debugLog("comment selftest: no anchor"); return }
                let style = parts[2] == "inline" ? NoteStyle.inlineNote : NoteStyle.margin
                m.placeComment(parts[1], tag: "Eran", style: style, anchor: anchor)
            }
        }
        // Self-test hook: MARGINCALL_SELFTEST_REFERENCE="key|phrase in the PDF" expands the key's BibTeX entry, then the
        // reference behind each place the phrase appears in the PDF (a citation such as "[2]", or words of an entry).
        if let v = ProcessInfo.processInfo.environment["MARGINCALL_SELFTEST_REFERENCE"] {
            let parts = v.components(separatedBy: "|")
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                guard parts.count == 2, let m = self?.controllers.first?.model else { return }
                // The key the editor's right-click menu would offer, at each place the key is cited in the open file.
                let source = m.editor.text as NSString
                var from = 0
                while from < source.length {
                    let r = source.range(of: parts[0], range: NSRange(location: from, length: source.length - from))
                    if r.location == NSNotFound { break }
                    debugLog("reference menu key at \(r.location): \(m.editor.citationKey(at: r.location + 1) ?? "none") click=\(m.editor.citationKey(at: r.location + 1, keysOnly: true) ?? "none")")
                    from = NSMaxRange(r)
                }
                m.expandCitation(key: parts[0])
                debugLog("reference drawer origin=\(String(describing: m.reference?.origin)) scholar=\(m.reference?.scholarQuery ?? "-") doi=\(m.reference?.doi ?? "-")")
                guard let doc = m.pdf.view.document else { debugLog("reference selftest: no PDF"); return }
                let hits = doc.findString(parts[1], withOptions: [.caseInsensitive])
                if hits.isEmpty { debugLog("reference selftest: phrase not found") }
                for sel in hits {
                    guard let page = sel.pages.first else { continue }
                    let b = sel.bounds(for: page)
                    let hit = m.pdf.view.reference(on: page, at: CGPoint(x: b.midX, y: b.midY))
                    let text = hit?.text
                    debugLog("reference at page \(doc.index(for: page) + 1) opensOnClick=\(hit?.isCitation ?? false) link=\(hit?.destination != nil): \(text ?? "none")")
                    if let text { m.expandPDFReference(text) }
                }
            }
        }
        // Self-test hook: MARGINCALL_SELFTEST_PDFNOTE="phrase in the PDF" logs what a right-click offers at each place the
        // phrase appears, with the phrase selected, and with its whole page selected; then deletes the first place's note.
        if let phrase = ProcessInfo.processInfo.environment["MARGINCALL_SELFTEST_PDFNOTE"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                guard let m = self?.controllers.first?.model, let doc = m.pdf.view.document else { debugLog("pdf note selftest: no PDF"); return }
                let hits = doc.findString(phrase, withOptions: [.caseInsensitive])
                debugLog("pdf note selftest: notes=\(m.notes.count) places=\(hits.count)")
                var first: (() -> Void)?
                for sel in hits {
                    guard let page = sel.pages.first else { continue }
                    let b = sel.bounds(for: page)
                    func shown(_ p: CGPoint) -> [NoteItem] {
                        m.pdf.view.noteProbes(on: page, at: p).lazy.map { m.notes(shownIn: $0) }.first { !$0.isEmpty } ?? []
                    }
                    func place(_ items: [NoteItem]) -> String {
                        items.isEmpty ? "none" : items.map { "\(($0.path as NSString).lastPathComponent):\($0.line)" }.joined(separator: " ")
                    }
                    let offer = m.pdf.view.noteProbes(on: page, at: CGPoint(x: b.midX, y: b.midY)).lazy.compactMap { m.noteDeletion(for: $0) }.first
                    debugLog("pdf note at page \(doc.index(for: page) + 1): \(offer?.title ?? "nothing offered") \(place(shown(CGPoint(x: b.midX, y: b.midY))))")
                    if first == nil { first = offer?.run }
                    // Less tidy places a right-click lands on: the ends of the phrase, and the gaps above and below its line.
                    let spots = [("left end", CGPoint(x: b.minX + 1, y: b.midY)), ("right end", CGPoint(x: b.maxX - 1, y: b.midY)),
                                 ("below", CGPoint(x: b.midX, y: b.minY - 2)), ("above", CGPoint(x: b.midX, y: b.maxY + 2))]
                    debugLog("pdf note around it: \(spots.map { $0.0 + "=" + place(shown($0.1)) }.joined(separator: " "))")
                }
                if let sel = hits.first, let page = sel.pages.first {
                    m.pdf.view.setCurrentSelection(sel, animate: false)
                    debugLog("pdf note, phrase selected: \(m.pdf.view.noteProbes(at: .zero).first.flatMap { m.noteDeletion(for: $0) }?.title ?? "nothing offered")")
                    m.pdf.view.setCurrentSelection(page.selection(for: page.bounds(for: .mediaBox)), animate: false)
                    debugLog("pdf note, page selected: \(m.pdf.view.noteProbes(at: .zero).first.flatMap { m.noteDeletion(for: $0) }?.title ?? "nothing offered")")
                    m.pdf.view.clearSelection()
                }
                first?()
            }
        }
        // Self-test hook: MARGINCALL_SELFTEST_NOTES=<group> lists the notes, then removes that group's first note.
        if let g = ProcessInfo.processInfo.environment["MARGINCALL_SELFTEST_NOTES"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let m = self?.controllers.first?.model else { return }
                m.sidebarTab = 1
                for n in m.notes { debugLog("note [\(n.group)] \((n.path as NSString).lastPathComponent):\(n.line) \(n.text)") }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    if let first = m.notes.first(where: { $0.group == g }) { m.removeNotes([first]) }
                }
            }
        }
        // Self-test hook: MARGINCALL_SELFTEST_REVIEW=<file with referee reports> exercises an outside edit and its undo, review import,
        // the submission checks and (with MARGINCALL_SELFTEST_DOI) a citation lookup, logging what happens.
        if let reportFile = ProcessInfo.processInfo.environment["MARGINCALL_SELFTEST_REVIEW"] {
            let doi = ProcessInfo.processInfo.environment["MARGINCALL_SELFTEST_DOI"]
            // A window nobody is looking at gets napped, and its timers with it: keep the test awake.
            selfTestActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "self-test")
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let m = self?.controllers.first?.model, let file = m.currentFile, readTextFile(file) != nil else { return }
                let undo = m.editor.textView.undoManager
                func disk() -> String? { readTextFile(file)?.text }
                // The author types and saves, and leaves the cursor in the last line.
                m.editor.insert("% typed by the author\n", at: 0)
                m.editor.saveNow()
                let typed = m.editor.text
                let anchor = (typed as NSString).range(of: "\\end{document}")
                if anchor.location != NSNotFound { m.editor.textView.setSelectedRange(NSRange(location: anchor.location + 5, length: 0)) }
                // An outside edit: one line rewritten, one paragraph added, one line removed.
                var lines = typed.components(separatedBy: "\n")
                if let i = lines.firstIndex(where: { $0.contains("OUTSIDE-EDIT") }) { lines[i] = lines[i].replacingOccurrences(of: "OUTSIDE-EDIT", with: "rewritten outside") }
                if let i = lines.firstIndex(where: { $0.contains("OUTSIDE-REMOVE") }) { lines.remove(at: i) }
                if let i = lines.firstIndex(where: { $0.contains("\\end{document}") }) { lines.insert(contentsOf: ["Added outside.", ""], at: i) }
                try? lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
                // Another source file is touched without being changed: that is not an edit, and must not be announced.
                let other = m.allFiles(withExtensions: ["tex"]).first { $0 != file.path }
                if let other { try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: other) }
                func later(_ seconds: Double, _ step: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: step) }
                var merged = ""
                var second = ""
                later(4) {
                    // Outside edits are taken without asking, and the cursor stays in its text.
                    merged = m.editor.text
                    let caret = m.editor.textView.selectedRange().location
                    let caretKept = caret >= 5 && ((merged as NSString).substring(from: caret - 5)).hasPrefix("\\end{document}")
                    debugLog("after outside edit: banner=\(m.banner?.text ?? "none") merged=\(merged.contains("Added outside.") && merged.contains("rewritten outside")) disk=\(disk() == merged) caret kept=\(caretKept)")
                    debugLog("undo offers: \(undo?.undoMenuItemTitle ?? "-") open groups=\(undo?.groupingLevel ?? -1)")
                    m.editor.insert("% typed after the merge\n", at: 0)
                }
                later(4.3) {
                    // Typing before the merge, the merge, and typing after it are three undo steps.
                    undo?.undo()
                    debugLog("undo of later typing leaves the merge=\(m.editor.text == merged)")
                    undo?.undo()
                    debugLog("after undo: back to the author's text=\(m.editor.text == typed)")
                }
                later(6.8) {
                    // The autosave writes the author's version, and that write is not taken for another outside edit.
                    debugLog("after autosave: disk is the author's text=\(disk() == typed) banner=\(m.banner?.text ?? "none")")
                    undo?.redo()
                    m.editor.saveNow()
                    debugLog("after redo: merged=\(m.editor.text == merged) disk=\(disk() == merged)")
                }
                later(7.1) {
                    // Unsaved keystrokes when the file changes: the one case that asks.
                    m.editor.insert("% unsaved keystroke\n", at: 0)
                    second = merged + "% second outside edit\n"
                    try? second.write(to: file, atomically: true, encoding: .utf8)
                    m.currentFileMayHaveChanged()
                    debugLog("conflict asked=\(m.banner?.isConflict == true) buffer kept=\(m.editor.text.hasPrefix("% unsaved keystroke")) disk untouched=\(disk() == second)")
                }
                later(7.4) {
                    m.resolveConflict(useDisk: true)
                    debugLog("use disk version: buffer is disk=\(m.editor.text == second) banner=\(m.banner?.text ?? "none")")
                }
                later(7.7) {
                    // Taking the disk version is undoable: the keystrokes come back.
                    undo?.undo()
                    debugLog("undo after use disk: keystrokes back=\(m.editor.text == "% unsaved keystroke\n" + merged)")
                    undo?.redo()
                    m.editor.saveNow()
                    debugLog("settled: buffer is disk=\(disk() == m.editor.text) unsaved=\(m.editor.isDirty)")
                    // A real edit to the other file is announced.
                    if let other, let t = readTextFile(URL(fileURLWithPath: other))?.text {
                        try? (t + "% edited outside\n").write(toFile: other, atomically: true, encoding: .utf8)
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 9) {
                    debugLog("after editing another file: banner=\(m.banner?.text ?? "none")")
                    m.addReviews(from: (try? String(contentsOfFile: reportFile, encoding: .utf8)) ?? "", replacing: true)
                    m.compile()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 14) {
                        m.checkSettings.pageLimit = 1
                        m.checkSettings.doubleBlind = true
                        m.runChecks()
                        if let p = m.points.first { m.setStatus("done", for: p) }
                        m.exportLetter()
                        debugLog("letter chars=\(readTextFile(m.letterURL!)?.text.count ?? -1)")
                        guard let doi else { return }
                        CitationLookup.bibtex(doi: doi) { raw, error in
                            guard let raw, let tidy = CitationLookup.tidy(raw, taken: Set(m.bibEntries.map { $0.entry.key })),
                                  let target = m.targetBibFile() else { debugLog("citation failed \(error ?? "?")"); return }
                            debugLog("citation tidy \(tidy.replacingOccurrences(of: "\n", with: " ⏎ "))")
                            debugLog("citation appended=\(m.appendBibEntry(tidy, to: target.url)) target=\(target.url.lastPathComponent)")
                        }
                    }
                }
            }
        }
        // Self-test hook: MARGINCALL_SELFTEST=<line> exercises both sync directions without any clicking.
        if let v = ProcessInfo.processInfo.environment["MARGINCALL_SELFTEST"], let line = Int(v) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                guard let m = self?.controllers.first?.model else { return }
                if let root = m.root {
                    let found = ClaudeSessions.list(for: root)
                    debugLog("claude context: \(m.claudeContext()?.replacingOccurrences(of: "\n", with: " ⏎ ") ?? "-")")
                    debugLog("claude sessions=\(found.count) first=\(found.first.map { $0.id.prefix(8) + " | " + $0.title } ?? "-")")
                }
                // Text the editor's font cannot draw (Hebrew, Arabic, CJK) must have been given a font that can.
                if let lm = m.editor.textView.layoutManager, let tc = m.editor.textView.textContainer {
                    lm.ensureLayout(for: tc)
                    let nonASCII = m.editor.text.unicodeScalars.filter { !$0.isASCII }.count
                    let missing = (0..<lm.numberOfGlyphs).filter { lm.cgGlyph(at: $0) == 0 }.count
                    debugLog("editor non-ASCII characters=\(nonASCII) without a glyph=\(missing)")
                }
                m.editor.goTo(line: line)
                m.syncToPDF()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    m.editor.goTo(line: 1)
                    m.syncFromPDF()
                }
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { openProject(url) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        for c in controllers where !c.model.confirmDiscardingUnsavedEdits(toDo: "quit") {
            c.window?.makeKeyAndOrderFront(nil)
            return .terminateCancel
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        controllers.forEach { $0.model.shutdown() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { newWindow(nil) }
        return true
    }

    @discardableResult
    private func makeController() -> ProjectWindowController {
        let c = ProjectWindowController()
        c.onClose = { [weak self] closed in self?.controllers.removeAll { $0 === closed } }
        if let last = controllers.last?.window {
            let o = last.frame.origin
            c.window?.setFrameOrigin(NSPoint(x: o.x + 24, y: o.y - 24))
        }
        controllers.append(c)
        c.showWindow(nil)
        return c
    }

    func openProject(_ url: URL) {
        let u = normURL(url)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir) else { return }
        let folder = isDir.boolValue ? u.path : u.deletingLastPathComponent().path
        let target = controllers.first { $0.model.root?.path == folder }
            ?? controllers.first { $0.model.root == nil }
            ?? makeController()
        target.model.open(u)
        target.window?.makeKeyAndOrderFront(nil)
    }

    @objc func newWindow(_ sender: Any?) { makeController() }

    @objc func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose a LaTeX project folder, or a single .tex file"
        panel.prompt = "Open"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openProject(url)
    }

    @objc func newProject(_ sender: Any?) {
        let panel = NSSavePanel()
        panel.title = "New LaTeX Project"
        panel.message = "A folder with this name is created, with a starter main.tex inside."
        panel.nameFieldStringValue = "Untitled Paper"
        panel.prompt = "Create"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let main = url.appendingPathComponent("main.tex")
            if !FileManager.default.fileExists(atPath: main.path) {
                try templateDocument.write(to: main, atomically: true, encoding: .utf8)
            }
            openProject(url)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    // MARK: Menus

    private func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = [.command],
                      tag: Int = 0, represented: Any? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = mods
        i.tag = tag
        i.representedObject = represented
        return i
    }

    private func buildMenu() {
        let main = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu(title: title)
            items.forEach { menu.addItem($0) }
            let holder = NSMenuItem()
            holder.submenu = menu
            main.addItem(holder)
            return menu
        }
        let sep = { NSMenuItem.separator() }

        _ = add("MarginCall", [
            item("About MarginCall", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            sep(),
            item("Hide MarginCall", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            sep(),
            item("Quit MarginCall", #selector(NSApplication.terminate(_:)), "q"),
        ])
        _ = add("File", [
            item("New Window", #selector(newWindow(_:)), "n"),
            item("New Project…", #selector(newProject(_:)), "n", [.command, .shift]),
            item("New File…", #selector(ProjectWindowController.newFile(_:)), "n", [.command, .option]),
            item("Open…", #selector(openDocument(_:)), "o"),
            sep(),
            item("Save and Recompile", #selector(ProjectWindowController.saveDocument(_:)), "s"),
            item("New Claude Code Session", #selector(ProjectWindowController.openClaude(_:)), "k", [.command, .shift]),
            item("Continue Last Claude Code Session", #selector(ProjectWindowController.continueClaude(_:)), "k", [.command, .shift, .option]),
            sep(),
            item("Close Window", #selector(NSWindow.performClose(_:)), "w"),
        ])
        let find = NSMenu(title: "Find")
        find.addItem(item("Find…", #selector(NSTextView.performTextFinderAction(_:)), "f", tag: NSTextFinder.Action.showFindInterface.rawValue))
        find.addItem(item("Find and Replace…", #selector(NSTextView.performTextFinderAction(_:)), "f", [.command, .option], tag: NSTextFinder.Action.showReplaceInterface.rawValue))
        find.addItem(item("Find Next", #selector(NSTextView.performTextFinderAction(_:)), "g", tag: NSTextFinder.Action.nextMatch.rawValue))
        find.addItem(item("Find Previous", #selector(NSTextView.performTextFinderAction(_:)), "g", [.command, .shift], tag: NSTextFinder.Action.previousMatch.rawValue))
        find.addItem(item("Use Selection for Find", #selector(NSTextView.performTextFinderAction(_:)), "e", tag: NSTextFinder.Action.setSearchString.rawValue))
        let findItem = NSMenuItem(title: "Find", action: nil, keyEquivalent: "")
        findItem.submenu = find
        _ = add("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            sep(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            sep(),
            findItem,
            sep(),
            item("Complete", #selector(ProjectWindowController.completeWord(_:)), " ", [.control]),
            item("Toggle Comment", #selector(ProjectWindowController.toggleComment(_:)), "/"),
            item("Bold", #selector(ProjectWindowController.makeBold(_:)), "b"),
            item("Italic", #selector(ProjectWindowController.makeItalic(_:)), "i"),
            sep(),
            item("Add Citation…", #selector(ProjectWindowController.addCitation(_:)), "b", [.command, .shift]),
        ])
        _ = add("View", [
            item("Show or Hide File List", #selector(ProjectWindowController.toggleSidebarPanel(_:)), "s", [.command, .control]),
            item("Show or Hide Log", #selector(ProjectWindowController.toggleLog(_:)), "l", [.command, .shift]),
            item("Show Notes or Files", #selector(ProjectWindowController.showNotes(_:)), "t", [.command, .shift]),
            sep(),
            item("Bigger Editor Text", #selector(ProjectWindowController.biggerFont(_:)), "+"),
            item("Smaller Editor Text", #selector(ProjectWindowController.smallerFont(_:)), "-"),
            sep(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
        let engines = NSMenu(title: "Engine")
        for e in Engine.allCases {
            engines.addItem(item(e.label, #selector(ProjectWindowController.setEngine(_:)), represented: e.rawValue))
        }
        let engineItem = NSMenuItem(title: "Engine", action: nil, keyEquivalent: "")
        engineItem.submenu = engines
        _ = add("Typeset", [
            item("Recompile", #selector(ProjectWindowController.recompile(_:)), "t"),
            { let alt = self.item("Recompile", #selector(ProjectWindowController.recompile(_:)), "\r"); alt.isHidden = true; alt.allowsKeyEquivalentWhenHidden = true; return alt }(),
            item("Stop", #selector(ProjectWindowController.stopCompile(_:)), "."),
            sep(),
            item("Compile Automatically", #selector(ProjectWindowController.toggleAutoCompile(_:))),
            engineItem,
            sep(),
            item("Show Cursor Line in PDF", #selector(ProjectWindowController.syncToPDF(_:)), String(UnicodeScalar(NSRightArrowFunctionKey)!), [.command, .option]),
            item("Show PDF Location in Source", #selector(ProjectWindowController.syncFromPDF(_:)), String(UnicodeScalar(NSLeftArrowFunctionKey)!), [.command, .option]),
            item("Add Comment at PDF Selection…", #selector(ProjectWindowController.addComment(_:)), "m", [.command, .shift]),
            sep(),
            item("Remove Auxiliary Files", #selector(ProjectWindowController.cleanAux(_:))),
        ])
        _ = add("Review", [
            item("Run Submission Checks", #selector(ProjectWindowController.runChecks(_:)), "u", [.command, .shift]),
            sep(),
            item("Import Reviews…", #selector(ProjectWindowController.importReviews(_:))),
            item("Show Reviews", #selector(ProjectWindowController.showReviews(_:))),
            item("Write Response Letter", #selector(ProjectWindowController.exportLetter(_:))),
        ])
        let windowMenu = add("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
        ])
        NSApp.mainMenu = main
        NSApp.windowsMenu = windowMenu
    }
}

// MARK: - Entry point

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
