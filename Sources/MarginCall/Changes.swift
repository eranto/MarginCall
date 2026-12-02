import SwiftUI
import AppKit

/// One change made to a project file from outside the editor (Claude Code, git, another program),
/// waiting for the author to accept or reject it.
struct ChangeHunk: Identifiable, Equatable {
    let path: String
    let hunk: LineHunk
    var id: String { "\(path)#\(hunk.oldStart)#\(hunk.newStart)#\(hunk.oldLines.count)#\(hunk.newLines.count)" }
    var line: Int { hunk.newStart + 1 }
}

extension ProjectModel {
    /// File types whose outside edits are tracked for review.
    static let trackedExtensions: Set<String> = ["tex", "ltx", "bib", "sty", "cls", "bst", "tikz", "def"]

    private static func isTracked(_ path: String) -> Bool {
        trackedExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    /// Remembers every source file as it is now. Later outside edits are compared against this.
    func snapshotBaselines() {
        guard let root else { return }
        let files = allFiles(withExtensions: Self.trackedExtensions).prefix(600)
        DispatchQueue.global(qos: .utility).async {
            var texts: [(String, String)] = []
            for f in files {
                if let t = readTextFile(URL(fileURLWithPath: f))?.text, t.utf16.count < 2_000_000 { texts.append((f, t)) }
            }
            DispatchQueue.main.async {
                guard self.root?.path == root.path else { return }
                for (path, text) in texts where self.baselines[path] == nil {
                    self.baselines[path] = text
                    self.lastSeen[path] = text
                }
                self.baselinesReady = true
                debugLog("baselines files=\(texts.count)")
            }
        }
    }

    /// The author saved a file through the editor: that is their own work, not something to review.
    func authorWrote(path: String, text: String) {
        guard Self.isTracked(path) else { return }
        let previous = lastSeen[path]
        lastSeen[path] = text
        if rejectingChange {
            recomputeChanges(for: path)
            return
        }
        if let base = baselines[path], let previous, base != previous {
            // Changes are pending in this file: carry the author's edit over to the baseline.
            let rebased = LineDiff.rebase(baseline: LineDiff.lines(base), previous: LineDiff.lines(previous), current: LineDiff.lines(text))
            baselines[path] = LineDiff.join(rebased)
            recomputeChanges(for: path)
        } else {
            baselines[path] = text
            if changes.contains(where: { $0.path == path }) { recomputeChanges(for: path) }
        }
    }

    /// The app itself rewrites a file that is not open in the editor (adding a citation, removing a note).
    func writeOwn(_ text: String, to path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        let enc = readTextFile(url)?.encoding ?? .utf8
        guard (try? writeTextFile(text, to: url, encoding: enc)) != nil else { return false }
        authorWrote(path: path, text: text)
        return true
    }

    /// A file changed on disk behind the editor's back. Returns how many changes now await review in it.
    @discardableResult
    func noteOutsideChange(_ path: String) -> Int {
        guard Self.isTracked(path) else { return 0 }
        let current = path == editor.fileURL?.path ? editor.text : readTextFile(URL(fileURLWithPath: path))?.text
        guard let current, current.utf16.count < 2_000_000 else { return 0 }
        if current == lastSeen[path] { return changes.filter { $0.path == path }.count }
        if baselines[path] == nil {
            if baselinesReady {
                baselines[path] = ""            // a file that did not exist before: everything in it is new
                createdOutside.insert(path)
            } else {
                baselines[path] = current       // still loading the project: nothing to compare against
            }
        }
        lastSeen[path] = current
        tintChanges = true              // a new outside edit is shown, even if the tint had been switched off
        recomputeChanges(for: path)
        return changes.filter { $0.path == path }.count
    }

    func recomputeChanges(for path: String) {
        var found: [ChangeHunk] = []
        if let base = baselines[path], let current = lastSeen[path], base != current {
            found = LineDiff.hunks(old: LineDiff.lines(base), new: LineDiff.lines(current)).map { ChangeHunk(path: path, hunk: $0) }
        }
        if found.isEmpty { createdOutside.remove(path) }
        let merged = (changes.filter { $0.path != path } + found).sorted {
            $0.path != $1.path ? $0.path.localizedStandardCompare($1.path) == .orderedAscending : $0.hunk.newStart < $1.hunk.newStart
        }
        if merged != changes { changes = merged }
        if changes.isEmpty, sidebarTab == 2 { sidebarTab = 0 }
        if path == editor.fileURL?.path { updateChangeMarks() }
    }

    /// Shows the pending changes of the open file in the editor: tinted lines and gutter bars.
    /// The strip above the editor while outside changes are pending and tinted. Unlike the banner that announces
    /// an edit and fades after a few seconds, it stays until the author dismisses it (which also clears the tint)
    /// or deals with the changes, so an edit made while they were in another app is not missed.
    var reviewReminder: Banner? {
        guard tintChanges, !changes.isEmpty else { return nil }
        let files = Set(changes.map { $0.path })
        let name = files.count == 1 ? (files.first! as NSString).lastPathComponent : "\(files.count) files"
        return Banner(text: "\(name) changed on disk · \(changes.count) change\(changes.count == 1 ? "" : "s") to review",
                      actionTitle: "Review", opensChanges: true)
    }

    func updateChangeMarks() {
        let mine = changes.filter { $0.path == editor.fileURL?.path }
        editor.setChangeMarks(added: mine.filter { !$0.hunk.newLines.isEmpty }.map { $0.hunk.newStart..<($0.hunk.newStart + $0.hunk.newLines.count) },
                              removedAt: mine.filter { $0.hunk.newLines.isEmpty }.map { $0.hunk.newStart },
                              tinted: tintChanges)
    }

    // MARK: Accepting and rejecting

    func accept(_ change: ChangeHunk) {
        guard let base = baselines[change.path] else { return }
        let lines = LineDiff.lines(base)
        let h = change.hunk
        if h.oldStart + h.oldLines.count <= lines.count, Array(lines[h.oldStart..<(h.oldStart + h.oldLines.count)]) == h.oldLines {
            baselines[change.path] = LineDiff.join(LineDiff.accepting(h, in: lines))
        }
        recomputeChanges(for: change.path)
        debugLog("change accepted \((change.path as NSString).lastPathComponent):\(change.line) left=\(changes.count)")
    }

    func reject(_ change: ChangeHunk) {
        let path = change.path
        let isOpen = path == editor.fileURL?.path
        if isOpen { editor.saveNow() }
        guard let current = isOpen ? editor.text : lastSeen[path] else { return }
        let lines = LineDiff.lines(current)
        let h = change.hunk
        // The file may have moved on since the change was listed.
        guard h.newStart + h.newLines.count <= lines.count, Array(lines[h.newStart..<(h.newStart + h.newLines.count)]) == h.newLines else {
            recomputeChanges(for: path)
            status = "That change no longer matches the file. The list has been refreshed."
            return
        }
        apply(LineDiff.join(LineDiff.rejecting(h, in: lines)), to: path)
        debugLog("change rejected \((path as NSString).lastPathComponent):\(change.line) left=\(changes.count)")
    }

    /// Puts `text` into a file as the result of rejecting changes: through the editor (undoable) when it is open.
    private func apply(_ text: String, to path: String) {
        rejectingChange = true
        defer { rejectingChange = false }
        if path == editor.fileURL?.path {
            editor.replaceBuffer(with: text)
            editor.saveNow()
        } else {
            let url = URL(fileURLWithPath: path)
            let enc = readTextFile(url)?.encoding ?? .utf8
            do { try writeTextFile(text, to: url, encoding: enc) } catch {
                NSSound.beep()
                status = "\(url.lastPathComponent) could not be written: \(error.localizedDescription)"
                return
            }
            lastSeen[path] = text
            recomputeChanges(for: path)
        }
        refreshNotes()
        if autoCompile { scheduleCompile(after: 1.0) }
    }

    /// Accepts every pending change, in one file or (with nil) everywhere.
    func acceptAllChanges(in path: String? = nil) {
        let paths = Set(changes.filter { path == nil || $0.path == path }.map { $0.path })
        for p in paths {
            if p == editor.fileURL?.path { editor.saveNow() }
            if let current = lastSeen[p] { baselines[p] = current }
            recomputeChanges(for: p)
        }
        status = "Changes accepted"
    }

    /// Undoes every pending change, in one file or (with nil) everywhere.
    func rejectAllChanges(in path: String? = nil) {
        let paths = Set(changes.filter { path == nil || $0.path == path }.map { $0.path })
        guard !paths.isEmpty else { return }
        let count = changes.filter { paths.contains($0.path) }.count
        let alert = NSAlert()
        alert.messageText = "Reject \(count) change\(count == 1 ? "" : "s")?"
        alert.informativeText = paths.count == 1
            ? "\((paths.first! as NSString).lastPathComponent) goes back to how it was before the outside edit."
            : "\(paths.count) files go back to how they were before the outside edits."
        alert.addButton(withTitle: "Reject")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        for p in paths {
            if createdOutside.contains(p) {
                // The file itself is the change: move it to the Trash rather than leave an empty file behind.
                if p == editor.fileURL?.path { editor.close(); currentFile = nil; outline = [] }
                try? FileManager.default.trashItem(at: URL(fileURLWithPath: p), resultingItemURL: nil)
                baselines[p] = nil
                lastSeen[p] = nil
                createdOutside.remove(p)
                changes.removeAll { $0.path == p }
                continue
            }
            if p == editor.fileURL?.path { editor.saveNow() }
            if let base = baselines[p] { apply(base, to: p) }
        }
        if changes.isEmpty, sidebarTab == 2 { sidebarTab = 0 }
        status = "Changes rejected"
    }

    func jump(to change: ChangeHunk) {
        openFile(URL(fileURLWithPath: change.path), allowExternal: false)
        if currentFile?.path == change.path { editor.goTo(line: change.line) }
    }

    func showInPDF(_ change: ChangeHunk) {
        jump(to: change)
        guard currentFile?.path == change.path else { return }
        // A removal has no line of its own: the line after it is the nearest thing to show.
        DispatchQueue.main.async { self.syncToPDF() }
    }
}

// MARK: - Sidebar panel

struct ChangesPanel: View {
    @ObservedObject var model: ProjectModel

    private var groups: [(path: String, items: [ChangeHunk])] {
        var order: [String] = []
        var d: [String: [ChangeHunk]] = [:]
        for c in model.changes {
            if d[c.path] == nil { order.append(c.path) }
            d[c.path, default: []].append(c)
        }
        return order.map { ($0, d[$0]!) }
    }

    var body: some View {
        if model.changes.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Nothing to review").font(Theme.font(13, .medium)).foregroundStyle(Theme.text)
                Text("When Claude Code or another program edits a file of this project, each change is listed here for you to accept or reject.")
                    .font(Theme.font(12)).foregroundStyle(Theme.secondary)
            }
            .padding(.horizontal, 8).padding(.top, 10)
        } else {
            HStack(spacing: 4) {
                Button("Accept all") { model.acceptAllChanges() }.buttonStyle(GhostButtonStyle(active: true))
                    .help("Keep every outside change")
                Button("Reject all") { model.rejectAllChanges() }.buttonStyle(GhostButtonStyle())
                    .help("Put every file back to how it was before the outside edits")
                Spacer(minLength: 0)
                Button { model.tintChanges.toggle() } label: { Image(systemName: "highlighter") }
                    .buttonStyle(GhostButtonStyle(active: model.tintChanges))
                    .help(model.tintChanges ? "Stop tinting changed lines in the editor (they stay listed here)" : "Tint changed lines in the editor")
            }
            .padding(.leading, 2).padding(.top, 6)
            ForEach(groups, id: \.path) { group in
                HStack(spacing: 4) {
                    Text("\((group.path as NSString).lastPathComponent) · \(group.items.count)")
                        .font(Theme.font(11, .semibold)).foregroundStyle(Theme.secondary)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 8).padding(.top, 10).padding(.bottom, 2)
                .contextMenu {
                    Button("Accept All in This File") { model.acceptAllChanges(in: group.path) }
                    Button("Reject All in This File") { model.rejectAllChanges(in: group.path) }
                }
                ForEach(group.items) { change in ChangeRow(model: model, change: change) }
            }
        }
    }
}

struct ChangeRow: View {
    @ObservedObject var model: ProjectModel
    let change: ChangeHunk
    @State private var hovering = false

    private static let shown = 6

    private func block(_ lines: [String], removed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.prefix(Self.shown).enumerated()), id: \.offset) { _, line in
                Text(line.isEmpty ? " " : line)
                    .font(.system(size: 11, design: .monospaced))
                    .strikethrough(removed, color: Theme.secondary)
                    .foregroundStyle(removed ? Theme.secondary : Theme.text)
                    .lineLimit(3).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if lines.count > Self.shown {
                Text("… \(lines.count - Self.shown) more line\(lines.count - Self.shown == 1 ? "" : "s")")
                    .font(Theme.font(11)).foregroundStyle(Theme.secondary)
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(removed ? Theme.removed : Theme.added, in: RoundedRectangle(cornerRadius: 4))
    }

    private var title: String {
        let h = change.hunk
        if h.oldLines.isEmpty { return "Added \(h.newLines.count) line\(h.newLines.count == 1 ? "" : "s") at \(change.line)" }
        if h.newLines.isEmpty { return "Removed \(h.oldLines.count) line\(h.oldLines.count == 1 ? "" : "s") at \(change.line)" }
        return "Changed line\(h.newLines.count == 1 ? "" : "s") \(change.line)" + (h.newLines.count > 1 ? "–\(change.line + h.newLines.count - 1)" : "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 2) {
                Text(title).font(Theme.font(11)).foregroundStyle(Theme.secondary).lineLimit(1)
                Spacer(minLength: 0)
                Button { model.showInPDF(change) } label: { Image(systemName: "arrow.right") }
                    .buttonStyle(GhostButtonStyle()).help("Show this place in the PDF")
                    .opacity(hovering ? 1 : 0)
                Button { model.reject(change) } label: { Image(systemName: "xmark") }
                    .buttonStyle(GhostButtonStyle()).help("Reject: put the old text back")
                Button { model.accept(change) } label: { Image(systemName: "checkmark") }
                    .buttonStyle(GhostButtonStyle(active: true)).help("Accept this change")
            }
            .frame(height: 24)
            if !change.hunk.oldLines.isEmpty { block(change.hunk.oldLines, removed: true) }
            if !change.hunk.newLines.isEmpty { block(change.hunk.newLines, removed: false) }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(hovering ? Theme.hover : Color.clear, in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { model.jump(to: change) }
        .contextMenu {
            Button("Accept") { model.accept(change) }
            Button("Reject") { model.reject(change) }
            Divider()
            Button("Show in PDF") { model.showInPDF(change) }
        }
    }
}
