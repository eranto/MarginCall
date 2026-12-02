import SwiftUI
import AppKit

struct HostedView: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

private let headerHeight: CGFloat = 46

struct ContentView: View {
    @ObservedObject var model: ProjectModel
    var openPanel: () -> Void
    var newProject: () -> Void

    var body: some View {
        Group {
            if model.root == nil {
                WelcomeView(model: model, openPanel: openPanel, newProject: newProject)
            } else {
                HSplitView {
                    if model.showSidebar {
                        SidebarView(model: model)
                            .frame(minWidth: 170, idealWidth: 230, maxWidth: 380)
                    }
                    EditorPane(model: model)
                        .frame(minWidth: 340, idealWidth: 560, maxWidth: .infinity, maxHeight: .infinity)
                        .layoutPriority(1)
                    PreviewPane(model: model)
                        .frame(minWidth: 340, idealWidth: 560, maxWidth: .infinity, maxHeight: .infinity)
                        .layoutPriority(1)
                }
            }
        }
        .background(Theme.background)
        .ignoresSafeArea()
    }
}

// MARK: - Welcome

struct WelcomeView: View {
    @ObservedObject var model: ProjectModel
    var openPanel: () -> Void
    var newProject: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
                .padding(.bottom, 18)
            Text("MarginCall").font(Theme.font(34, .bold)).foregroundStyle(Theme.text)
            Text("Write LaTeX on the left, read the PDF on the right. Edits made by Claude Code show up as they happen.")
                .font(Theme.font(14)).foregroundStyle(Theme.secondary)
                .padding(.top, 6).padding(.bottom, 22)
            HStack(spacing: 8) {
                Button(action: openPanel) {
                    Label("Open folder or file", systemImage: "folder")
                        .font(Theme.font(13, .medium)).foregroundStyle(.white)
                        .padding(.horizontal, 12).frame(height: 30)
                        .background(Theme.accent, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain).keyboardShortcut(.defaultAction)
                Button(action: newProject) {
                    Label("New project", systemImage: "plus")
                        .font(Theme.font(13, .medium)).foregroundStyle(Theme.text)
                        .padding(.horizontal, 12).frame(height: 30)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.border, lineWidth: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            let recents = Recents.all
            if !recents.isEmpty {
                Text("Recent").font(Theme.font(11, .semibold)).foregroundStyle(Theme.secondary)
                    .padding(.top, 34).padding(.bottom, 6).padding(.leading, 6)
                ForEach(recents.prefix(8), id: \.self) { path in
                    HoverRow {
                        HStack(spacing: 8) {
                            Image(systemName: "doc.text").foregroundStyle(Theme.secondary)
                            Text((path as NSString).lastPathComponent).foregroundStyle(Theme.text)
                            Text((path as NSString).deletingLastPathComponent.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                .foregroundStyle(Theme.tertiary).lineLimit(1).truncationMode(.head)
                            Spacer(minLength: 0)
                        }
                        .font(Theme.font(13)).padding(.horizontal, 6).frame(height: 30)
                    }
                    .onTapGesture { model.open(URL(fileURLWithPath: path)) }
                }
            }
        }
        .frame(maxWidth: 520, alignment: .leading)
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
    }
}

// MARK: - Sidebar

struct SidebarView: View {
    @ObservedObject var model: ProjectModel
    @State private var expanded: Set<String> = []

    private var fileList: some View {
        VStack(alignment: .leading, spacing: 1) {
            FileTree(model: model, nodes: model.tree, depth: 0, expanded: $expanded)
        }
        .padding(.horizontal, 6)
    }

    /// Height the file rows need: 27 pt rows with 1 pt gaps, counting only expanded folders.
    private var fileListHeight: CGFloat {
        func rows(_ nodes: [FileNode]) -> Int {
            nodes.reduce(0) { $0 + 1 + ($1.isDirectory && expanded.contains($1.path) ? rows($1.children ?? []) : 0) }
        }
        return CGFloat(rows(model.tree)) * 28 + 4
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 34) // room for the window buttons
            HStack(spacing: 4) {
                Text(model.root?.lastPathComponent ?? "")
                    .font(Theme.font(13.5, .semibold)).foregroundStyle(Theme.text)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Button { model.newFile() } label: { Image(systemName: "plus") }
                    .buttonStyle(GhostButtonStyle()).help("New file")
                Button { if let r = model.root { NSWorkspace.shared.open(r) } } label: { Image(systemName: "folder") }
                    .buttonStyle(GhostButtonStyle()).help("Show the project folder in Finder")
            }
            .padding(.leading, 14).padding(.trailing, 8).padding(.bottom, 6)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    Button("Files") { model.sidebarTab = 0 }.buttonStyle(GhostButtonStyle(active: model.sidebarTab == 0))
                    Button(model.notes.isEmpty ? "Notes" : "Notes  \(model.notes.count)") { model.sidebarTab = 1 }
                        .buttonStyle(GhostButtonStyle(active: model.sidebarTab == 1))
                        .help("Every todo note in the project (⇧⌘T)")
                    if !model.changes.isEmpty || model.sidebarTab == 2 {
                        Button("Changes  \(model.changes.count)") { model.sidebarTab = 2 }
                            .buttonStyle(GhostButtonStyle(active: model.sidebarTab == 2))
                            .help("Edits made outside the editor, waiting for you to accept or reject them")
                    }
                    if !model.points.isEmpty || model.sidebarTab == 3 {
                        let open = model.points.filter { $0.status == "open" }.count
                        Button(open == 0 ? "Reviews" : "Reviews  \(open)") { model.sidebarTab = 3 }
                            .buttonStyle(GhostButtonStyle(active: model.sidebarTab == 3))
                            .help("Points from the referee reports and your answers to them")
                    }
                }
                .padding(.horizontal, 8)
            }
            .padding(.bottom, 4)

            if model.sidebarTab == 1 {
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) { NotesPanel(model: model) }
                        .padding(.horizontal, 6).padding(.bottom, 12)
                }
            } else if model.sidebarTab == 2 {
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) { ChangesPanel(model: model) }
                        .padding(.horizontal, 6).padding(.bottom, 12)
                }
            } else if model.sidebarTab == 3 {
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) { ReviewsPanel(model: model) }
                        .padding(.horizontal, 6).padding(.bottom, 12)
                }
            } else if model.outline.isEmpty {
                SectionLabel("Files").padding(.horizontal, 6)
                ScrollView { fileList.padding(.bottom, 12) }
            } else {
                // The file list is capped so a long project cannot push the outline off screen:
                // each section scrolls on its own and the outline keeps the rest of the height.
                GeometryReader { geo in
                    VStack(alignment: .leading, spacing: 0) {
                        SectionLabel("Files").padding(.horizontal, 6)
                        ScrollView { fileList.padding(.bottom, 4) }
                            .frame(height: min(fileListHeight, max(140, geo.size.height * 0.42)))
                        Rectangle().fill(Theme.border).frame(height: 1).padding(.top, 6)
                        SectionLabel("Outline").padding(.horizontal, 6).padding(.top, 2)
                        ScrollView {
                            VStack(alignment: .leading, spacing: 1) {
                                ForEach(model.outline) { item in
                                    HoverRow {
                                        Text(item.title)
                                            .font(Theme.font(13))
                                            .foregroundStyle(item.level == 0 ? Theme.text : Theme.secondary)
                                            .lineLimit(1)
                                            .padding(.leading, 8 + CGFloat(item.level) * 14).padding(.trailing, 6)
                                            .frame(height: 27)
                                    }
                                    .onTapGesture { model.editor.goTo(line: item.line) }
                                }
                            }
                            .padding(.horizontal, 6).padding(.bottom, 12)
                        }
                    }
                }
            }
        }
        .background(Theme.sidebar)
    }
}

struct SectionLabel: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        Text(title).font(Theme.font(11, .semibold)).foregroundStyle(Theme.secondary)
            .padding(.leading, 8).padding(.top, 8).padding(.bottom, 3)
    }
}

struct FileTree: View {
    @ObservedObject var model: ProjectModel
    let nodes: [FileNode]
    let depth: Int
    @Binding var expanded: Set<String>

    private func icon(_ n: FileNode) -> String {
        if n.isDirectory { return "folder" }
        switch n.ext {
        case "tex", "ltx": return "doc.text"
        case "bib": return "books.vertical"
        case "png", "jpg", "jpeg", "eps", "svg": return "photo"
        case "pdf": return "doc.richtext"
        case "sty", "cls", "bst": return "gearshape"
        default: return "doc"
        }
    }

    var body: some View {
        ForEach(nodes) { node in
            HoverRow(selected: node.path == model.currentFile?.path) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(Theme.font(9, .semibold))
                        .rotationEffect(.degrees(expanded.contains(node.path) ? 90 : 0))
                        .opacity(node.isDirectory ? 1 : 0)
                        .frame(width: 10)
                    Image(systemName: icon(node)).font(Theme.font(12)).frame(width: 16)
                    Text(node.name).font(Theme.font(13)).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(node.path == model.currentFile?.path ? Theme.text : Theme.text.opacity(0.82))
                    if node.path == model.mainFile?.path {
                        Text("main").font(Theme.font(10, .medium)).foregroundStyle(Theme.accent)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 3))
                    }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Theme.secondary)
                .padding(.leading, 6 + CGFloat(depth) * 14).padding(.trailing, 6)
                .frame(height: 27)
            }
            .onTapGesture {
                if node.isDirectory {
                    if expanded.contains(node.path) { expanded.remove(node.path) } else { expanded.insert(node.path) }
                } else {
                    model.openFile(URL(fileURLWithPath: node.path))
                }
            }
            .contextMenu {
                if node.ext == "tex" {
                    Button("Set as Main Document") { model.setMain(URL(fileURLWithPath: node.path)) }
                }
                Button("Open in Default App") { NSWorkspace.shared.open(URL(fileURLWithPath: node.path)) }
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: node.path)])
                }
                Divider()
                Button("Rename…") { model.rename(node.path) }
                Button("Move to Trash…") { model.trash(node.path) }
            }
            if node.isDirectory, expanded.contains(node.path), let children = node.children {
                FileTree(model: model, nodes: children, depth: depth + 1, expanded: $expanded)
            }
        }
    }
}

// MARK: - Editor pane

struct EditorPane: View {
    @ObservedObject var model: ProjectModel

    private var crumbs: [String] {
        guard let f = model.currentFile, let r = model.root else { return [] }
        let rel = f.path.hasPrefix(r.path + "/") ? String(f.path.dropFirst(r.path.count + 1)) : f.lastPathComponent
        return rel.components(separatedBy: "/")
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Button { model.showSidebar.toggle() } label: { Image(systemName: "sidebar.left") }
                    .buttonStyle(GhostButtonStyle()).help("Show or hide the file list (⌃⌘S)")
                    .padding(.leading, model.showSidebar ? 0 : 70)
                HStack(spacing: 5) {
                    let parts = crumbs
                    if parts.isEmpty { Text("No file open").foregroundStyle(Theme.secondary) }
                    ForEach(Array(parts.enumerated()), id: \.offset) { i, part in
                        if i > 0 { Text("/").foregroundStyle(Theme.tertiary) }
                        Text(part).foregroundStyle(i == parts.count - 1 ? Theme.text : Theme.secondary)
                    }
                }
                .font(Theme.font(13)).lineLimit(1)
                Spacer(minLength: 8)
                Button { model.addCitation() } label: {
                    HStack(spacing: 4) { Image(systemName: "quote.opening"); Text("Cite") }
                }
                .buttonStyle(GhostButtonStyle())
                .help("Look a paper up by DOI, arXiv identifier or title and add it to the bibliography (⇧⌘B)")
                Button { model.showClaudeMenu() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "terminal"); Text("Claude Code")
                        Image(systemName: "chevron.down").font(Theme.font(8, .bold))
                    }
                }
                .buttonStyle(GhostButtonStyle())
                .help("Start Claude Code in Terminal for this folder, or resume one of its earlier sessions")
                Button { model.syncToPDF() } label: {
                    HStack(spacing: 4) { Text("Show in PDF"); Image(systemName: "arrow.right") }
                }
                .buttonStyle(GhostButtonStyle()).disabled(!model.hasPDF || model.currentFile == nil)
                .help("Scroll the PDF to the line the cursor is on (⌥⌘→)")
            }
            .padding(.horizontal, 10).frame(height: headerHeight)

            if let banner = model.banner ?? model.reviewReminder {
                BannerView(model: model, banner: banner)
                    .padding(.horizontal, 12).padding(.bottom, 8)
            }
            if model.currentFile == nil {
                Text("Pick a file on the left").font(Theme.font(13)).foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HostedView(view: model.editor.container)
            }
            if let detail = model.reference, detail.origin == .source {
                ReferenceDrawer(model: model, detail: detail).transition(.move(edge: .bottom))
            }
        }
        .clipped()
        .background(Theme.background)
    }
}

struct BannerView: View {
    @ObservedObject var model: ProjectModel
    let banner: Banner

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: banner.isConflict ? "exclamationmark.triangle" : "arrow.triangle.2.circlepath")
                .foregroundStyle(banner.isConflict ? Theme.orange : Theme.secondary)
            Text(banner.text).font(Theme.font(12.5)).foregroundStyle(Theme.text).lineLimit(2)
            Spacer(minLength: 4)
            if banner.isConflict {
                Button("Use disk version") { model.resolveConflict(useDisk: true) }.buttonStyle(GhostButtonStyle(active: true))
                Button("Keep mine") { model.resolveConflict(useDisk: false) }.buttonStyle(GhostButtonStyle(active: true))
            } else {
                if let title = banner.actionTitle, banner.opensChanges {
                    Button(title) { model.showSidebar = true; model.sidebarTab = 2; model.banner = nil }
                        .buttonStyle(GhostButtonStyle(active: true))
                } else if let title = banner.actionTitle, let path = banner.actionPath {
                    Button(title) { model.openFile(URL(fileURLWithPath: path)); model.banner = nil }
                        .buttonStyle(GhostButtonStyle(active: true))
                }
                // Dismissing a review banner also clears the tint from the editor; the changes stay in the Changes tab.
                Button { if banner.opensChanges { model.tintChanges = false }; model.banner = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(GhostButtonStyle())
                    .help(banner.opensChanges ? "Dismiss, and stop tinting the changed lines" : "Dismiss")
            }
        }
        .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 5)
        .background(Theme.callout, in: RoundedRectangle(cornerRadius: 6))
    }
}

// MARK: - Preview pane

struct PreviewPane: View {
    @ObservedObject var model: ProjectModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Button { model.syncFromPDF() } label: {
                    HStack(spacing: 4) { Image(systemName: "arrow.left"); Text("Show in source") }
                }
                .buttonStyle(GhostButtonStyle()).disabled(!model.hasPDF)
                .help("Jump the editor to the source of what the PDF is showing, or of the last spot you clicked (⌥⌘←)")
                Button { model.beginComment() } label: {
                    HStack(spacing: 4) { Image(systemName: "text.bubble"); Text("Comment") }
                }
                .buttonStyle(GhostButtonStyle()).disabled(!model.hasPDF)
                .help("Select text in the PDF (or click a spot), then add a comment: it is written into the source as a todo note (⇧⌘M)")

                Spacer(minLength: 6)
                Text(model.status).font(Theme.font(12)).foregroundStyle(Theme.secondary)
                    .lineLimit(1).truncationMode(.tail).padding(.trailing, 4)

                Button { model.showLog.toggle() } label: {
                    HStack(spacing: 7) {
                        if model.errorCount == 0 && model.warningCount == 0 {
                            Image(systemName: "checkmark.circle"); Text("Log")
                        }
                        if model.errorCount > 0 {
                            HStack(spacing: 3) { Circle().fill(Theme.red).frame(width: 7, height: 7); Text("\(model.errorCount)") }
                        }
                        if model.warningCount > 0 {
                            HStack(spacing: 3) { Circle().fill(Theme.orange).frame(width: 7, height: 7); Text("\(model.warningCount)") }
                        }
                    }
                }
                .buttonStyle(GhostButtonStyle(active: model.showLog)).help("Errors, warnings and the raw log (⇧⌘L)")

                Button { model.pdf.zoomOut() } label: { Image(systemName: "minus") }.buttonStyle(GhostButtonStyle()).help("Zoom out")
                Button { model.pdf.zoomIn() } label: { Image(systemName: "plus") }.buttonStyle(GhostButtonStyle()).help("Zoom in")
                Button { model.pdf.zoomToFit() } label: { Image(systemName: "arrow.left.and.right") }
                    .buttonStyle(GhostButtonStyle()).help("Fit width")

                RecompileButton(model: model).padding(.leading, 4)
            }
            .padding(.horizontal, 10).frame(height: headerHeight)
            .background(Theme.background)

            ZStack {
                HostedView(view: model.pdf.view)
                if !model.hasPDF {
                    VStack(spacing: 6) {
                        Image(systemName: "doc.richtext").font(Theme.font(30)).foregroundStyle(Theme.tertiary)
                        Text(model.compiling ? "Compiling…" : "No PDF yet").font(Theme.font(13)).foregroundStyle(Theme.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.canvas)
                }
            }
            if model.showLog {
                Rectangle().fill(Theme.border).frame(height: 1)
                LogPanel(model: model).frame(height: 240)
            }
            if let detail = model.reference, detail.origin == .pdf {
                ReferenceDrawer(model: model, detail: detail).transition(.move(edge: .bottom))
            }
        }
        .clipped()
        .background(Theme.canvas)
    }
}

struct RecompileButton: View {
    @ObservedObject var model: ProjectModel

    var body: some View {
        HStack(spacing: 0) {
            Button {
                if model.compiling { model.stop() } else { model.compile(asked: true) }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: model.compiling ? "stop.fill" : "arrow.clockwise").font(Theme.font(10.5, .semibold))
                    Text(model.compiling ? "Compiling" : "Recompile").font(Theme.font(12.5, .medium))
                }
                .padding(.leading, 10).padding(.trailing, 8).frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(model.compiling ? "Stop (⌘.)" : (model.pdfOutOfDate.map { "\($0). Recompile (⌘T)" } ?? "The PDF is up to date. Recompile (⌘T)"))
            Rectangle().fill(Color.white.opacity(0.28)).frame(width: 1, height: 28)
            Menu {
                Toggle("Compile Automatically", isOn: $model.autoCompile)
                Toggle("Compile After Outside Edits", isOn: $model.compileOnOutsideEdit)
                Picker("Engine", selection: $model.engine) {
                    ForEach(Engine.allCases) { Text($0.label).tag($0) }
                }
                Divider()
                Button("Open PDF in Default Viewer") { if let u = model.pdfURL { NSWorkspace.shared.open(u) } }
                Button("Remove Auxiliary Files") { model.cleanAuxiliaryFiles() }
            } label: {
                Image(systemName: "chevron.down").font(Theme.font(9, .bold))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            .frame(width: 24, height: 28)
        }
        .foregroundStyle(.white)
        .background(model.compiling ? Theme.secondary : Theme.accent, in: RoundedRectangle(cornerRadius: 6))
        // A dot on the button's corner while the PDF is older than the source.
        .overlay(alignment: .topLeading) {
            if model.pdfOutOfDate != nil, !model.compiling {
                Circle().fill(Theme.orange).frame(width: 9, height: 9)
                    .overlay(Circle().stroke(Theme.background, lineWidth: 1.5))
                    .offset(x: -3, y: -3)
                    .help(model.pdfOutOfDate ?? "")
            }
        }
    }
}

struct LogPanel: View {
    @ObservedObject var model: ProjectModel

    private func tab(_ title: String, raw: Bool) -> some View {
        Button(title) { model.showRawLog = raw; model.showChecks = false }
            .buttonStyle(GhostButtonStyle(active: model.showRawLog == raw && !model.showChecks))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                tab("Issues", raw: false)
                tab("Raw log", raw: true)
                Button("Submission checks") { model.showChecks = true; if model.checks.isEmpty { model.runChecks() } }
                    .buttonStyle(GhostButtonStyle(active: model.showChecks))
                    .help("Page limit, anonymity, leftover notes, references, bibliography and fonts (⇧⌘U)")
                Spacer()
                Button { model.showLog = false } label: { Image(systemName: "xmark") }.buttonStyle(GhostButtonStyle())
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            if model.showChecks {
                ChecksPanel(model: model)
            } else if model.showRawLog {
                ScrollView {
                    Text(model.rawLog.isEmpty ? "No log yet." : model.rawLog)
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.text)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16).padding(.bottom, 12)
                }
            } else if model.issues.isEmpty {
                Text("No errors or warnings").font(Theme.font(13)).foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(model.issues) { issue in
                            HoverRow {
                                HStack(alignment: .firstTextBaseline, spacing: 9) {
                                    Circle()
                                        .fill(issue.severity == .error ? Theme.red : (issue.severity == .warning ? Theme.orange : Theme.tertiary))
                                        .frame(width: 7, height: 7).offset(y: -1)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(issue.message).font(Theme.font(12.5)).foregroundStyle(Theme.text).lineLimit(4)
                                        if let f = issue.file {
                                            Text(f.lastPathComponent + (issue.line.map { ", line \($0)" } ?? ""))
                                                .font(Theme.font(11)).foregroundStyle(Theme.secondary)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 8).padding(.vertical, 6)
                            }
                            .onTapGesture { model.jump(to: issue) }
                        }
                    }
                    .padding(.horizontal, 8).padding(.bottom, 10)
                }
            }
        }
        .background(Theme.background)
    }
}
