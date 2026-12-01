import SwiftUI
import AppKit

/// One point raised in a referee report, with the author's answer and the place in the paper it concerns.
struct ReviewPoint: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString
    var reviewer: String
    var text: String
    var status: String = "open"         // open, done, declined
    var response: String = ""
    var file: String?                   // path relative to the project folder
    var line: Int?
    var anchor: String?                 // the paragraph as it was when the point was linked
}

/// Where a point's passage is now, and whether it has changed since the point was linked.
struct PointState: Equatable {
    var line: Int
    var changed: Bool
    var gone: Bool
    var current: String
}

extension ProjectModel {
    private var pointsURL: URL? { root?.appendingPathComponent(".margincall/reviews.json") }
    var letterURL: URL? { root?.appendingPathComponent("response-letter.md") }

    func loadReviewPoints() {
        guard let url = pointsURL, let data = try? Data(contentsOf: url) else { points = []; return }
        guard let decoded = try? JSONDecoder().decode([ReviewPoint].self, from: data) else {
            // Unreadable (damaged, or written by a newer version): set it aside, because the next save
            // would otherwise replace it with an empty list.
            let aside = url.deletingLastPathComponent().appendingPathComponent("reviews.unreadable.json")
            try? FileManager.default.removeItem(at: aside)
            if !data.isEmpty, (try? FileManager.default.copyItem(at: url, to: aside)) != nil {
                status = "The saved reviews could not be read. A copy was kept as .margincall/\(aside.lastPathComponent)."
            }
            points = []
            return
        }
        points = decoded
        refreshPointStates()
    }

    private func savePoints() {
        guard let url = pointsURL else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(points) else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try writeFileSafely(data, to: url)
        } catch {
            status = "The reviews could not be saved: \(error.localizedDescription)"
        }
        refreshPointStates()
    }

    /// A project-relative path from reviews.json as an absolute one. The file travels with the project,
    /// so a path that climbs out of the project folder is refused.
    private func absolute(_ relative: String) -> String? {
        guard let root else { return nil }
        let path = root.appendingPathComponent(relative).standardizedFileURL.path
        return path.hasPrefix(root.path + "/") ? path : nil
    }

    private func relative(_ path: String) -> String {
        guard let root, path.hasPrefix(root.path + "/") else { return (path as NSString).lastPathComponent }
        return String(path.dropFirst(root.path.count + 1))
    }

    private func sourceText(_ path: String) -> String? {
        path == editor.fileURL?.path ? editor.text : readTextFile(URL(fileURLWithPath: path))?.text
    }

    /// "R2.3" for the third point of Reviewer 2.
    func label(for point: ReviewPoint) -> String {
        let same = points.filter { $0.reviewer == point.reviewer }
        let n = (same.firstIndex { $0.id == point.id } ?? 0) + 1
        let words = point.reviewer.split(separator: " ")
        let initial = point.reviewer.prefix(1).uppercased()
        let tag = words.count > 1 && words.last!.count <= 2 ? initial + words.last! : initial
        return "\(tag).\(n)"
    }

    // MARK: Importing

    /// Asks for the text of the reviews, splits it into points and looks for the place each one concerns.
    func importReviews() {
        guard root != nil else { return }
        let alert = NSAlert()
        alert.messageText = "Import reviews"
        alert.informativeText = "Paste the referee reports. Each numbered item, bullet or paragraph becomes a point, grouped under headers such as “Reviewer 2”. Nothing leaves this Mac."
        alert.addButton(withTitle: "Import")
        alert.addButton(withTitle: "Cancel")
        let width: CGFloat = 560
        let box = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 330))
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 30, width: width, height: 300))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: width - 4, height: 300))
        textView.isRichText = false
        textView.font = Theme.nsFont(13)
        textView.autoresizingMask = [.width]
        textView.isAutomaticQuoteSubstitutionEnabled = false
        if let clip = NSPasteboard.general.string(forType: .string), clip.count > 300,
           clip.range(of: #"(?i)\b(reviewer|referee|review)\b"#, options: .regularExpression) != nil {
            textView.string = clip          // the reports are already on the clipboard
        }
        scroll.documentView = textView
        let replace = NSButton(checkboxWithTitle: "Replace the \(points.count) point\(points.count == 1 ? "" : "s") already imported", target: nil, action: nil)
        replace.frame = NSRect(x: 0, y: 2, width: width, height: 20)
        replace.isHidden = points.isEmpty
        box.addSubview(scroll)
        box.addSubview(replace)
        alert.accessoryView = box
        alert.window.initialFirstResponder = textView
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        addReviews(from: textView.string, replacing: replace.state == .on)
    }

    func addReviews(from text: String, replacing: Bool) {
        let raw = ReviewText.split(text)
        guard !raw.isEmpty else {
            status = "No review points found in that text"
            NSSound.beep()
            return
        }
        var fresh = raw.map { ReviewPoint(reviewer: $0.reviewer, text: $0.text) }
        let texFiles = allFiles(withExtensions: ["tex", "ltx"]).prefix(300)
        let main = effectiveMain()
        let openPath = editor.fileURL?.path
        let openText = editor.text
        status = "Linking \(fresh.count) points to the paper…"
        DispatchQueue.global(qos: .userInitiated).async {
            let sources: [(path: String, text: String)] = texFiles.compactMap { f in
                (f == openPath ? openText : readTextFile(URL(fileURLWithPath: f))?.text).map { (f, $0) }
            }
            var aux = ReviewText.AuxIndex()
            if let main, let t = readTextFile(main.deletingPathExtension().appendingPathExtension("aux"))?.text {
                aux = ReviewText.parseAux(t)
                // \include'd files keep their labels in their own .aux.
                for (path, _) in sources where path != main.path {
                    if let extra = readTextFile(URL(fileURLWithPath: path).deletingPathExtension().appendingPathExtension("aux"))?.text {
                        let more = ReviewText.parseAux(extra)
                        aux.labels.merge(more.labels) { a, _ in a }
                        aux.titles.merge(more.titles) { a, _ in a }
                    }
                }
            }
            var linked = 0
            for i in fresh.indices {
                if let hit = Self.locate(fresh[i].text, sources: sources, aux: aux) {
                    let text = sources.first { $0.path == hit.path }?.text ?? ""
                    fresh[i].file = hit.path
                    fresh[i].line = hit.line
                    fresh[i].anchor = ReviewText.paragraph(containing: hit.line, in: text)?.text
                    linked += 1
                }
            }
            DispatchQueue.main.async {
                for i in fresh.indices { if let f = fresh[i].file { fresh[i].file = self.relative(f) } }
                self.points = replacing ? fresh : self.points + fresh
                self.savePoints()
                self.showSidebar = true
                self.sidebarTab = 3
                self.status = "Imported \(fresh.count) points · \(linked) linked to a place in the paper"
                debugLog("reviews imported=\(fresh.count) linked=\(linked)")
                for p in fresh { debugLog("point [\(p.reviewer)] \(p.file ?? "-"):\(p.line ?? 0) \(p.text.prefix(60))") }
            }
        }
    }

    /// The place a point is about: what it names outright ("Section 3", "Fig. 2") first, then shared wording.
    static func locate(_ point: String, sources: [(path: String, text: String)], aux: ReviewText.AuxIndex) -> (path: String, line: Int)? {
        func find(_ pattern: String) -> (String, Int)? {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
            for (path, text) in sources {
                let ns = text as NSString
                if let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
                    return (path, ns.substring(to: m.range.location).components(separatedBy: "\n").count)
                }
            }
            return nil
        }
        for ref in ReviewText.explicitRefs(in: point) {
            for anchor in ReviewText.anchors(for: ref.kind, number: ref.number) {
                if let key = aux.labels[anchor], let hit = find("\\\\label\\{" + NSRegularExpression.escapedPattern(for: key) + "\\}") { return hit }
                if let title = aux.titles[anchor], !title.isEmpty {
                    let words = title.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "[\\s~]+")
                    if let hit = find("\\\\(?:sub)*section\\*?(?:\\[[^\\]]*\\])?\\{\\s*" + words) { return hit }
                }
            }
        }
        return ReviewText.bestMatch(for: point, in: sources)
    }

    // MARK: Keeping up with the paper

    /// Works out where each linked passage is now and whether it has been edited since the point was linked.
    func refreshPointStates() {
        guard root != nil, !points.isEmpty else {
            if !pointStates.isEmpty { pointStates = [:] }
            return
        }
        let snapshot = points
        let openPath = editor.fileURL?.path
        let openText = editor.text
        let rootPath = root!.path
        pointsGeneration += 1
        let generation = pointsGeneration
        DispatchQueue.global(qos: .utility).async {
            var texts: [String: String] = [:]
            var states: [String: PointState] = [:]
            for p in snapshot {
                guard let rel = p.file, let anchor = p.anchor else { continue }
                let path = rootPath + "/" + rel
                if texts[path] == nil { texts[path] = (path == openPath ? openText : readTextFile(URL(fileURLWithPath: path))?.text) ?? "" }
                guard let text = texts[path], !text.isEmpty, let hit = ReviewText.closestParagraph(to: anchor, in: text) else {
                    states[p.id] = PointState(line: p.line ?? 1, changed: true, gone: true, current: "")
                    continue
                }
                if hit.similarity < 0.25 {
                    states[p.id] = PointState(line: p.line ?? hit.paragraph.line, changed: true, gone: true, current: "")
                } else {
                    states[p.id] = PointState(line: hit.paragraph.line, changed: hit.paragraph.text != anchor, gone: false, current: hit.paragraph.text)
                }
            }
            DispatchQueue.main.async {
                guard generation == self.pointsGeneration else { return }
                if states != self.pointStates { self.pointStates = states }
                self.writeLetterIfPresent()
            }
        }
    }

    // MARK: Actions on a point

    private func update(_ id: String, _ change: (inout ReviewPoint) -> Void) {
        guard let i = points.firstIndex(where: { $0.id == id }) else { return }
        change(&points[i])
        savePoints()
    }

    func setStatus(_ status: String, for point: ReviewPoint) { update(point.id) { $0.status = status } }

    func cycleStatus(_ point: ReviewPoint) {
        setStatus(point.status == "open" ? "done" : "open", for: point)
    }

    func removePoint(_ point: ReviewPoint) {
        points.removeAll { $0.id == point.id }
        savePoints()
        if points.isEmpty, sidebarTab == 3 { sidebarTab = 0 }
    }

    func jump(to point: ReviewPoint) {
        guard let rel = point.file, let path = absolute(rel) else { NSSound.beep(); status = "This point is not linked to a place yet"; return }
        openFile(URL(fileURLWithPath: path), allowExternal: false)
        guard currentFile?.path == normPath(path) else { return }
        var line = pointStates[point.id]?.line ?? point.line ?? 1
        if let anchor = point.anchor, let hit = ReviewText.closestParagraph(to: anchor, in: editor.text), hit.similarity >= 0.25 { line = hit.paragraph.line }
        editor.goTo(line: line)
    }

    /// Links a point to the paragraph the cursor is in.
    func linkToCursor(_ point: ReviewPoint) {
        guard let file = currentFile, file.pathExtension.lowercased() == "tex" || file.pathExtension.lowercased() == "ltx" else {
            NSSound.beep()
            status = "Put the cursor in the passage this point is about, then link it"
            return
        }
        let line = editor.currentLine
        let paragraph = ReviewText.paragraph(containing: line, in: editor.text)
        update(point.id) {
            $0.file = self.relative(file.path)
            $0.line = paragraph?.line ?? line
            $0.anchor = paragraph?.text
        }
        status = "Linked \(label(for: point)) to \(file.lastPathComponent), line \(paragraph?.line ?? line)"
    }

    func unlink(_ point: ReviewPoint) {
        update(point.id) { $0.file = nil; $0.line = nil; $0.anchor = nil }
    }

    func editResponse(_ point: ReviewPoint) {
        let alert = NSAlert()
        alert.messageText = "Response to \(label(for: point))"
        alert.informativeText = "“" + (point.text.count > 260 ? String(point.text.prefix(258)) + "…" : point.text) + "”"
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let width: CGFloat = 520
        let box = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 200))
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 30, width: width, height: 170))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: width - 4, height: 170))
        textView.isRichText = false
        textView.font = Theme.nsFont(13)
        textView.autoresizingMask = [.width]
        textView.string = point.response
        scroll.documentView = textView
        let done = NSButton(checkboxWithTitle: "Mark this point as addressed", target: nil, action: nil)
        done.frame = NSRect(x: 0, y: 2, width: width, height: 20)
        done.state = point.status == "done" || point.response.isEmpty ? .on : .off
        box.addSubview(scroll)
        box.addSubview(done)
        alert.accessoryView = box
        alert.window.initialFirstResponder = textView
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let text = textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        update(point.id) {
            $0.response = text
            if done.state == .on, !text.isEmpty { $0.status = "done" }
        }
    }

    func claudePrompt(for point: ReviewPoint) -> String {
        var s = "\(point.reviewer) raised this point about the paper: “\(point.text)” "
        if let rel = point.file {
            s += "It most likely concerns \(rel) around line \(pointStates[point.id]?.line ?? point.line ?? 1). "
        }
        s += "Revise the paper to address it, changing as little as possible and nothing unrelated. "
            + "When you are done, tell me in two or three sentences what you changed, written so that I can paste it into the response letter."
        return s
    }

    func addressWithClaude(_ point: ReviewPoint) {
        editor.saveNow()
        openClaudeCode(prompt: claudePrompt(for: point))
    }

    func copyClaudePrompt(for point: ReviewPoint) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(claudePrompt(for: point), forType: .string)
        status = "Prompt copied. Paste it into your Claude Code session."
    }

    // MARK: Response letter

    /// The response letter as Markdown: each point, the answer written for it, and what changed in the paper.
    func responseLetter() -> String {
        var out = "# Response to the reviewers\n\n"
        let open = points.filter { $0.status == "open" }.count
        out += "_Written by MarginCall from the review points of this project. Edit the answers in the Reviews panel: this file is rewritten whenever the paper or an answer changes._\n\n"
        out += "\(points.count) points · \(points.count - open) answered · \(open) open\n"
        var reviewers: [String] = []
        for p in points where !reviewers.contains(p.reviewer) { reviewers.append(p.reviewer) }
        func quoted(_ s: String) -> String { s.components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n") }
        func code(_ s: String) -> String { s.components(separatedBy: "\n").map { "    " + $0 }.joined(separator: "\n") }
        for reviewer in reviewers {
            out += "\n## \(reviewer)\n"
            for p in points where p.reviewer == reviewer {
                let mark = p.status == "done" ? "" : (p.status == "declined" ? " (not changed)" : " (open)")
                out += "\n### \(label(for: p))\(mark)\n\n" + quoted(p.text) + "\n\n"
                out += p.response.isEmpty ? "**Response.** _Not written yet._\n" : "**Response.** " + p.response + "\n"
                guard let rel = p.file else { continue }
                let state = pointStates[p.id]
                out += "\n**Where.** `\(rel)`, line \(state?.line ?? p.line ?? 1)\n"
                guard let anchor = p.anchor, let state else { continue }
                if state.gone {
                    out += "\n**Change.** The passage was removed or rewritten. It read:\n\n" + code(anchor) + "\n"
                } else if state.changed {
                    let hunks = LineDiff.hunks(old: LineDiff.lines(anchor), new: LineDiff.lines(state.current))
                    let before = hunks.flatMap { $0.oldLines }.joined(separator: "\n")
                    let after = hunks.flatMap { $0.newLines }.joined(separator: "\n")
                    out += "\n**Change.**\n"
                    if !before.isEmpty { out += "\nBefore:\n\n" + code(before) + "\n" }
                    if !after.isEmpty { out += "\nAfter:\n\n" + code(after) + "\n" }
                } else {
                    out += "\n**Change.** The text at this place has not changed yet.\n"
                }
            }
        }
        return out
    }

    /// Writes the letter and opens it. From then on it follows the paper.
    func exportLetter() {
        guard let url = letterURL else { return }
        editor.saveNow()
        let text = responseLetter()
        guard (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil else { NSSound.beep(); return }
        if let root { tree = Self.buildTree(root.path) }
        if currentFile?.path == url.path { currentFileMayHaveChanged() } else { openFile(url) }
        status = "Response letter written to \(url.lastPathComponent)"
    }

    private func writeLetterIfPresent() {
        guard let url = letterURL, FileManager.default.fileExists(atPath: url.path), !points.isEmpty else { return }
        // Never write over a letter that is open with unsaved edits.
        if url.path == editor.fileURL?.path, editor.isDirty { return }
        let text = responseLetter()
        if readTextFile(url)?.text != text { try? text.write(to: url, atomically: true, encoding: .utf8) }
    }
}

// MARK: - Sidebar panel

struct ReviewsPanel: View {
    @ObservedObject var model: ProjectModel

    private var reviewers: [String] {
        var out: [String] = []
        for p in model.points where !out.contains(p.reviewer) { out.append(p.reviewer) }
        return out
    }

    var body: some View {
        if model.points.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("No reviews yet").font(Theme.font(13, .medium)).foregroundStyle(Theme.text)
                Text("Import the referee reports: each point is listed here, linked to the passage it is about, with room for your answer.")
                    .font(Theme.font(12)).foregroundStyle(Theme.secondary)
                Button("Import reviews…") { model.importReviews() }.buttonStyle(GhostButtonStyle(active: true))
            }
            .padding(.horizontal, 8).padding(.top, 10)
        } else {
            let open = model.points.filter { $0.status == "open" }.count
            HStack(spacing: 4) {
                Text("\(open) of \(model.points.count) open").font(Theme.font(11, .semibold)).foregroundStyle(Theme.secondary)
                Spacer(minLength: 0)
                Button { model.importReviews() } label: { Image(systemName: "plus") }
                    .buttonStyle(GhostButtonStyle()).help("Import more reviews")
                Button("Letter") { model.exportLetter() }.buttonStyle(GhostButtonStyle(active: true))
                    .help("Write response-letter.md: every point, your answer, and what changed in the paper. It is kept up to date from then on.")
            }
            .padding(.leading, 8).padding(.top, 6)
            ForEach(reviewers, id: \.self) { reviewer in
                Text(reviewer).font(Theme.font(11, .semibold)).foregroundStyle(Theme.secondary)
                    .padding(.leading, 8).padding(.top, 10).padding(.bottom, 2)
                ForEach(model.points.filter { $0.reviewer == reviewer }) { point in PointRow(model: model, point: point) }
            }
        }
    }
}

struct PointRow: View {
    @ObservedObject var model: ProjectModel
    let point: ReviewPoint
    @State private var hovering = false
    @State private var expanded = false

    private var statusIcon: (String, Color) {
        switch point.status {
        case "done": return ("checkmark.circle.fill", Theme.addedBar)
        case "declined": return ("minus.circle", Theme.secondary)
        default: return ("circle", Theme.tertiary)
        }
    }

    var body: some View {
        let state = model.pointStates[point.id]
        HStack(alignment: .top, spacing: 6) {
            Button { model.cycleStatus(point) } label: {
                Image(systemName: statusIcon.0).font(Theme.font(13)).foregroundStyle(statusIcon.1)
            }
            .buttonStyle(.plain).padding(.top, 1)
            .help(point.status == "open" ? "Mark as addressed" : "Mark as open again")
            VStack(alignment: .leading, spacing: 3) {
                Text(point.text).font(Theme.font(12.5))
                    .foregroundStyle(point.status == "open" ? Theme.text : Theme.secondary)
                    .lineLimit(expanded ? nil : 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !point.response.isEmpty {
                    Text("↳ " + point.response).font(Theme.font(11.5)).foregroundStyle(Theme.secondary)
                        .lineLimit(expanded ? nil : 2).frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(spacing: 4) {
                    Text(model.label(for: point)).font(Theme.font(11, .medium)).foregroundStyle(Theme.tertiary)
                    if let file = point.file {
                        Text("\((file as NSString).lastPathComponent):\(state?.line ?? point.line ?? 1)")
                            .font(Theme.font(11)).foregroundStyle(Theme.tertiary).lineLimit(1)
                        if let state, state.changed {
                            Text(state.gone ? "rewritten" : "edited").font(Theme.font(10, .medium)).foregroundStyle(Theme.accent)
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 3))
                                .help("The passage has changed since this point was linked. The response letter shows the difference.")
                        }
                    } else {
                        Text("not linked").font(Theme.font(11)).foregroundStyle(Theme.tertiary)
                    }
                    Spacer(minLength: 0)
                    if hovering {
                        Button { model.addressWithClaude(point) } label: { Image(systemName: "sparkles") }
                            .buttonStyle(GhostButtonStyle()).help("Open Claude Code with a request to address this point")
                        Button { model.editResponse(point) } label: { Image(systemName: "square.and.pencil") }
                            .buttonStyle(GhostButtonStyle()).help("Write your response to this point")
                    }
                }
                .frame(height: 22)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(hovering ? Theme.hover : Color.clear, in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture {
            if point.file != nil { model.jump(to: point) } else { expanded.toggle() }
        }
        .contextMenu {
            Button("Write Response…") { model.editResponse(point) }
            Button(expanded ? "Show Less" : "Show Whole Point") { expanded.toggle() }
            Divider()
            Button("Mark as Addressed") { model.setStatus("done", for: point) }
            Button("Mark as Not Changing") { model.setStatus("declined", for: point) }
            Button("Mark as Open") { model.setStatus("open", for: point) }
            Divider()
            Button("Link to the Paragraph at the Cursor") { model.linkToCursor(point) }
            if point.file != nil { Button("Remove Link") { model.unlink(point) } }
            Divider()
            Button("Address with Claude Code (New Session)") { model.addressWithClaude(point) }
            Button("Copy Prompt for Claude Code") { model.copyClaudePrompt(for: point) }
            Divider()
            Button("Delete Point") { model.removePoint(point) }
        }
    }
}
