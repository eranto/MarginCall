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
    @objc func showChanges(_ sender: Any?) { model.showSidebar = true; model.sidebarTab = 2 }
    @objc func acceptAllChanges(_ sender: Any?) { model.acceptAllChanges() }
    @objc func rejectAllChanges(_ sender: Any?) { model.rejectAllChanges() }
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
        case #selector(acceptAllChanges(_:)), #selector(rejectAllChanges(_:)):
            return !model.changes.isEmpty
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
        NSApp.activate(ignoringOtherApps: true)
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
        // Self-test hook: MARGINCALL_SELFTEST_REVIEW=<file with referee reports> exercises change review, review import,
        // the submission checks and (with MARGINCALL_SELFTEST_DOI) a citation lookup, logging what happens.
        if let reportFile = ProcessInfo.processInfo.environment["MARGINCALL_SELFTEST_REVIEW"] {
            let doi = ProcessInfo.processInfo.environment["MARGINCALL_SELFTEST_DOI"]
            // A window nobody is looking at gets napped, and its timers with it: keep the test awake.
            selfTestActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "self-test")
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let m = self?.controllers.first?.model, let file = m.currentFile, let text = readTextFile(file)?.text else { return }
                // An outside edit: one line rewritten, one paragraph added, one line removed.
                var lines = text.components(separatedBy: "\n")
                if let i = lines.firstIndex(where: { $0.contains("OUTSIDE-EDIT") }) { lines[i] = lines[i].replacingOccurrences(of: "OUTSIDE-EDIT", with: "rewritten outside") }
                if let i = lines.firstIndex(where: { $0.contains("OUTSIDE-REMOVE") }) { lines.remove(at: i) }
                if let i = lines.firstIndex(where: { $0.contains("\\end{document}") }) { lines.insert(contentsOf: ["Added outside.", ""], at: i) }
                try? lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                    for c in m.changes { debugLog("change \(c.line) -\(c.hunk.oldLines) +\(c.hunk.newLines)") }
                    if let first = m.changes.first { m.accept(first) }
                    if let last = m.changes.last { m.reject(last) }
                    debugLog("after accept+reject left=\(m.changes.count) containsAdded=\(m.editor.text.contains("Added outside.")) disk=\(readTextFile(file)?.text == m.editor.text)")
                    // The author's own edit must not show up as a change to review.
                    m.editor.insert("% own edit\n", at: 0)
                    m.editor.saveNow()
                    debugLog("after own edit left=\(m.changes.count)")
                    m.acceptAllChanges()
                    debugLog("after accept all left=\(m.changes.count)")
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
                            debugLog("citation appended=\(m.appendBibEntry(tidy, to: target.url)) target=\(target.url.lastPathComponent) changesAfter=\(m.changes.count)")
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
                    debugLog("claude sessions=\(found.count) first=\(found.first.map { $0.id.prefix(8) + " | " + $0.title } ?? "-")")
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
            item("Show Outside Changes", #selector(ProjectWindowController.showChanges(_:)), "r", [.command, .shift]),
            item("Accept All Changes", #selector(ProjectWindowController.acceptAllChanges(_:))),
            item("Reject All Changes…", #selector(ProjectWindowController.rejectAllChanges(_:))),
            sep(),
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
