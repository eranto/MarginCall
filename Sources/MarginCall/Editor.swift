import AppKit

enum DiskResult {
    case none
    case reloaded(changedLines: Int)
    case conflict
}

enum CompletionKind { case citation, reference, environment, texFile, graphic }

// MARK: - Text view

final class LaTeXTextView: NSTextView {
    /// Called with the character position of a plain click: one click, no modifier keys, nothing selected by it.
    var onPlainClick: ((Int) -> Void)?

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)        // returns once the button is up, with the cursor placed
        guard event.clickCount == 1, selectedRange().length == 0,
              event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty,
              let lm = layoutManager, let tc = textContainer else { return }
        var p = convert(event.locationInWindow, from: nil)
        p.x -= textContainerOrigin.x
        p.y -= textContainerOrigin.y
        // Only a click on a character counts, not one in the empty space after a line.
        let glyph = lm.glyphIndex(for: p, in: tc)
        guard lm.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: tc).contains(p) else { return }
        onPlainClick?(lm.characterIndexForGlyph(at: glyph))
    }

    /// Extends the completion range back over a TeX token, including a leading backslash.
    override var rangeForUserCompletion: NSRange {
        let sel = selectedRange()
        guard sel.length == 0 else { return super.rangeForUserCompletion }
        let ns = string as NSString
        var i = sel.location
        func isWord(_ c: unichar) -> Bool {
            guard let s = Unicode.Scalar(c) else { return false }
            return CharacterSet.alphanumerics.contains(s) || ":_-.@*/".unicodeScalars.contains(s)
        }
        while i > 0, isWord(ns.character(at: i - 1)) { i -= 1 }
        if i > 0, ns.character(at: i - 1) == 92 { i -= 1 } // backslash
        return NSRange(location: i, length: sel.location - i)
    }
}

// MARK: - Line-number gutter

final class GutterView: NSView {
    weak var controller: EditorController?
    var marks: [Int: Issue.Severity] = [:] { didSet { needsDisplay = true } }
    /// Lines (1-based) that an outside edit added or rewrote, and lines before which it deleted text.
    var changedLines: Set<Int> = [] { didSet { needsDisplay = true } }
    var removalLines: Set<Int> = [] { didSet { needsDisplay = true } }
    static let width: CGFloat = 50

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Theme.nsBackground.setFill()
        bounds.fill()

        guard let c = controller, let lm = c.textView.layoutManager, let tc = c.textView.textContainer else { return }
        let tv = c.textView
        let starts = c.lineStarts
        let length = (tv.string as NSString).length
        let visible = tv.visibleRect
        let glyphs = lm.glyphRange(forBoundingRect: visible, in: tc)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let origin = tv.textContainerOrigin
        let currentLine = c.lineIndex(forCharacter: tv.selectedRange().location)
        let font = NSFont.monospacedDigitSystemFont(ofSize: max(9, c.fontSize - 2.5), weight: .regular)

        var idx = c.lineIndex(forCharacter: chars.location)
        while idx < starts.count {
            let start = starts[idx]
            if start > NSMaxRange(chars) { break }
            var rect: NSRect
            if start < length {
                rect = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: start), effectiveRange: nil)
            } else {
                rect = lm.extraLineFragmentRect
                if rect.height == 0 { break }
            }
            let y = convert(NSPoint(x: 0, y: rect.minY + origin.y), from: tv).y
            let lineNo = idx + 1
            var color = idx == currentLine ? Theme.nsText : Theme.nsTertiary
            if let mark = marks[lineNo] {
                let markColor: NSColor = mark == .error ? Theme.nsRed : (mark == .warning ? Theme.nsOrange : .systemGray)
                markColor.withAlphaComponent(0.28).setFill()
                NSBezierPath(roundedRect: NSRect(x: 8, y: y, width: bounds.width - 10, height: rect.height), xRadius: 4, yRadius: 4).fill()
                color = Theme.nsText
            }
            if changedLines.contains(lineNo) {
                Theme.nsAddedBar.setFill()
                NSRect(x: 2, y: y, width: 3, height: rect.height).fill()
            }
            if removalLines.contains(lineNo) {
                Theme.nsRed.setFill()
                NSRect(x: 2, y: y - 1, width: 9, height: 2).fill()
            }
            let s = NSAttributedString(string: "\(lineNo)", attributes: [.font: font, .foregroundColor: color])
            let size = s.size()
            s.draw(at: NSPoint(x: bounds.width - 8 - size.width, y: y + (rect.height - size.height) / 2))
            idx += 1
        }
    }
}

final class EditorContainerView: NSView {
    let gutter: GutterView
    let scroll: NSScrollView
    init(gutter: GutterView, scroll: NSScrollView) {
        self.gutter = gutter
        self.scroll = scroll
        super.init(frame: .zero)
        addSubview(scroll)
        addSubview(gutter)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        gutter.frame = NSRect(x: 0, y: 0, width: GutterView.width, height: bounds.height)
        scroll.frame = NSRect(x: GutterView.width, y: 0, width: max(0, bounds.width - GutterView.width), height: bounds.height)
    }
}

// MARK: - Controller

final class EditorController: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
    let textView: LaTeXTextView
    let scrollView = NSScrollView()
    let gutter = GutterView()
    let container: EditorContainerView

    private(set) var fileURL: URL?
    private var diskText = ""
    private var encoding: String.Encoding = .utf8
    private var lastMtime: Date?
    private var saveTimer: Timer?
    private var busy = false            // programmatic edit in progress
    private var flashGeneration = 0
    private(set) var conflictPending = false

    var onSaved: (() -> Void)?
    /// Called after every write of the buffer to disk, with the path and the text written.
    var onDidWrite: ((String, String) -> Void)?
    /// One-line reference for a citation key, shown as a tooltip over \cite keys.
    var citationInfo: ((String) -> String?)?
    /// Called with a citation key when the author asks to expand the reference that was right-clicked.
    var onExpandCitation: ((String) -> Void)?
    /// Called when the buffer starts or stops differing from the file on disk.
    var onUnsavedChanged: ((Bool) -> Void)?
    private var reportedUnsaved = false
    private func setUnsaved(_ unsaved: Bool) {
        guard unsaved != reportedUnsaved else { return }
        reportedUnsaved = unsaved
        onUnsavedChanged?(unsaved)
    }
    var onSelectionOrTextChanged: (() -> Void)?
    var completionSource: ((CompletionKind) -> [String])?

    var fontSize: CGFloat = {
        let v = UserDefaults.standard.double(forKey: "editorFontSize")
        return v >= 9 ? CGFloat(v) : 13
    }() {
        didSet {
            UserDefaults.standard.set(Double(fontSize), forKey: "editorFontSize")
            applyFont()
        }
    }

    private var font: NSFont { NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular) }
    private var paragraphStyle: NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 5
        return p
    }
    private var baseAttributes: [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: Theme.nsText, .paragraphStyle: paragraphStyle]
    }

    private var lineStartsCache: [Int]?
    var lineStarts: [Int] {
        if let c = lineStartsCache { return c }
        var a = [0]
        var i = 0
        for u in textView.string.utf16 {
            i += 1
            if u == 10 { a.append(i) }
        }
        lineStartsCache = a
        return a
    }

    override init() {
        let storage = NSTextStorage()
        let lm = NSLayoutManager()
        storage.addLayoutManager(lm)
        let tc = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        tc.widthTracksTextView = true
        lm.addTextContainer(tc)
        textView = LaTeXTextView(frame: .zero, textContainer: tc)
        container = EditorContainerView(gutter: gutter, scroll: scrollView)
        super.init()

        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.isRichText = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.backgroundColor = Theme.nsBackground
        textView.insertionPointColor = Theme.nsText
        textView.font = font
        textView.typingAttributes = baseAttributes
        textView.delegate = self
        // A click on a citation key opens its reference; the cursor is placed as usual.
        textView.onPlainClick = { [weak self] index in
            if let key = self?.citationKey(at: index, keysOnly: true) { self?.onExpandCitation?(key) }
        }
        storage.delegate = self

        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = Theme.nsBackground
        scrollView.scrollerStyle = .overlay
        scrollView.autohidesScrollers = true
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(viewGeometryChanged),
                                               name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        textView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(viewGeometryChanged),
                                               name: NSView.frameDidChangeNotification, object: textView)
        gutter.controller = self
    }

    @objc private func viewGeometryChanged() { gutter.needsDisplay = true }

    var text: String { textView.string }
    var isDirty: Bool { fileURL != nil && textView.string != diskText }

    // MARK: Loading and saving

    @discardableResult
    func load(_ url: URL, discardingUnsaved: Bool = false) -> Bool {
        saveNow()
        // Edits that could not be written (a pending conflict, a failed save) must not be thrown away
        // by switching files, unless the author has agreed to that.
        guard !isDirty || discardingUnsaved else { return false }
        saveFailing = false
        guard let (text, enc) = readTextFile(url) else { return false }
        conflictPending = false
        busy = true
        fileURL = url
        encoding = enc
        diskText = text
        lastMtime = mtime(url)
        textView.string = text
        textView.undoManager?.removeAllActions()
        textView.typingAttributes = baseAttributes
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.scroll(.zero)
        busy = false
        setUnsaved(false)
        gutter.marks = [:]
        gutter.needsDisplay = true
        return true
    }

    func close() {
        saveNow()
        saveTimer?.invalidate()
        fileURL = nil
        diskText = ""
        busy = true
        textView.string = ""
        busy = false
        setUnsaved(false)
    }

    private func mtime(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    private var unsavedSince: Date?

    /// Saves after a 1.5 s pause in typing, and at least every 20 s during unbroken typing.
    /// One write per pause keeps Google Drive from re-uploading on every keystroke.
    private func scheduleSave() {
        saveTimer?.invalidate()
        let now = Date()
        if unsavedSince == nil { unsavedSince = now }
        let untilForced = 20 - now.timeIntervalSince(unsavedSince ?? now)
        saveTimer = Timer.scheduledTimer(withTimeInterval: max(0.05, min(1.5, untilForced)), repeats: false) { [weak self] _ in
            self?.saveNow()
        }
    }

    /// Removes ranges (given last-first) as a single undo step.
    func delete(_ ranges: [NSRange]) {
        let total = (textView.string as NSString).length
        textView.undoManager?.beginUndoGrouping()
        for r in ranges.sorted(by: { $0.location > $1.location }) where NSMaxRange(r) <= total {
            textView.insertText("", replacementRange: r)
        }
        textView.undoManager?.endUndoGrouping()
    }

    /// Writes the buffer if it differs from disk. Returns true when a write happened.
    @discardableResult
    func saveNow(notify: Bool = true) -> Bool {
        saveTimer?.invalidate()
        unsavedSince = nil
        guard let url = fileURL, !conflictPending else { return false }
        let text = textView.string
        guard text != diskText else { setUnsaved(false); return false }
        // Someone else wrote the file while we had unsaved edits: do not clobber it.
        // The file is only read back when its modification time shows it was touched.
        if mtime(url) != lastMtime, let (current, _) = readTextFile(url), current != diskText, current != text {
            conflictPending = true
            return false
        }
        do {
            try writeTextFile(text, to: url, encoding: encoding)
            diskText = text
            lastMtime = mtime(url)
            setUnsaved(false)
            saveFailing = false
            onDidWrite?(url.path, text)
            if notify { onSaved?() }
            return true
        } catch {
            reportSaveFailure(error)
            return false
        }
    }

    /// Called when the buffer could not be written, with a message for the author.
    var onSaveFailed: ((String) -> Void)?
    private var saveFailing = false

    /// Tells the author once per run of failures; the autosave keeps retrying on later edits.
    private func reportSaveFailure(_ error: Error) {
        guard !saveFailing else { return }
        saveFailing = true
        NSSound.beep()
        onSaveFailed?("\(fileURL?.lastPathComponent ?? "The file") could not be saved: \(error.localizedDescription)")
    }

    // MARK: External changes

    /// Cheap check used by the fallback poll.
    func diskMayHaveChanged() -> Bool {
        guard let url = fileURL else { return false }
        return mtime(url) != lastMtime
    }

    func checkDisk() -> DiskResult {
        guard let url = fileURL else { return .none }
        if conflictPending { return .conflict }
        guard let (text, _) = readTextFile(url) else { return .none }
        lastMtime = mtime(url)
        if text == diskText { return .none }
        let buffer = textView.string
        if buffer == text { diskText = text; setUnsaved(false); return .none }
        if buffer != diskText {
            conflictPending = true
            saveTimer?.invalidate()
            return .conflict
        }
        return .reloaded(changedLines: applyExternal(text))
    }

    func resolveConflict(useDisk: Bool) {
        guard let url = fileURL, conflictPending else { return }
        conflictPending = false
        if useDisk {
            if let (text, _) = readTextFile(url) { _ = applyExternal(text) }
        } else {
            let text = textView.string
            do {
                try writeTextFile(text, to: url, encoding: encoding)
                diskText = text
                lastMtime = mtime(url)
                setUnsaved(false)
                saveFailing = false
                onDidWrite?(url.path, text)
                onSaved?()
            } catch {
                // The buffer still differs from disk, so the next save attempt raises the conflict again.
                saveFailing = false
                reportSaveFailure(error)
            }
        }
    }

    /// Replaces only the part of the buffer that differs, so scroll position, selection and undo survive.
    private func applyExternal(_ newText: String) -> Int {
        let old = Array(textView.string.utf16)
        let new = Array(newText.utf16)
        let minLen = min(old.count, new.count)
        var p = 0
        while p < minLen, old[p] == new[p] { p += 1 }
        if p > 0, UTF16.isLeadSurrogate(old[p - 1]) { p -= 1 }
        var s = 0
        while s < minLen - p, old[old.count - 1 - s] == new[new.count - 1 - s] { s += 1 }
        if s > 0, UTF16.isTrailSurrogate(new[new.count - s]) { s -= 1 }

        let oldRange = NSRange(location: p, length: old.count - p - s)
        let newRange = NSRange(location: p, length: new.count - p - s)
        let replacement = (newText as NSString).substring(with: newRange)

        busy = true
        if textView.shouldChangeText(in: oldRange, replacementString: replacement) {
            textView.textStorage?.replaceCharacters(in: oldRange, with: replacement)
            textView.didChangeText()
        } else {
            textView.string = newText
        }
        busy = false
        diskText = newText
        setUnsaved(false)
        saveTimer?.invalidate()

        // Work out which lines are new, then flash them.
        let newNS = newText as NSString
        let oldNS = String(utf16CodeUnits: old, count: old.count) as NSString
        let newLinesRange = newNS.lineRange(for: newRange)
        let oldLinesRange = oldNS.lineRange(for: oldRange)
        var newLines: [(String, NSRange)] = []
        newNS.enumerateSubstrings(in: newLinesRange, options: [.byLines, .substringNotRequired]) { _, _, enclosing, _ in
            newLines.append((newNS.substring(with: enclosing), enclosing))
        }
        var oldLines: [String] = []
        oldNS.enumerateSubstrings(in: oldLinesRange, options: [.byLines, .substringNotRequired]) { _, _, enclosing, _ in
            oldLines.append(oldNS.substring(with: enclosing))
        }
        var ranges: [NSRange] = []
        if newLines.count <= 3000, oldLines.count <= 3000 {
            let diff = newLines.map { $0.0 }.difference(from: oldLines)
            for change in diff {
                if case let .insert(offset, _, _) = change { ranges.append(newLines[offset].1) }
            }
        } else {
            ranges = [newLinesRange]
        }
        let changed = max(ranges.count, 1)
        if ranges.isEmpty {
            // Pure deletion: point at the line where text was removed.
            ranges = [newNS.lineRange(for: NSRange(location: min(p, newNS.length), length: 0))]
        }
        flash(ranges)
        return changed
    }

    // MARK: Changes awaiting review

    private var changeRanges: [Range<Int>] = []     // 0-based line indexes
    var tintedLineCount: Int { changeRanges.reduce(0) { $0 + $1.count } }

    /// Marks the lines an outside edit added (tinted, with a bar in the gutter) and where it removed text.
    /// With `tinted` false only the gutter bars are drawn.
    func setChangeMarks(added: [Range<Int>], removedAt: [Int], tinted: Bool = true) {
        changeRanges = tinted ? added : []
        var lines = Set<Int>()
        for r in added { for l in r { lines.insert(l + 1) } }
        gutter.changedLines = lines
        gutter.removalLines = Set(removedAt.map { $0 + 1 })
        applyChangeMarks()
    }

    private func applyChangeMarks() {
        guard let lm = textView.layoutManager else { return }
        let total = (textView.string as NSString).length
        lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: total))
        let starts = lineStarts
        for r in changeRanges where r.lowerBound < starts.count && !r.isEmpty {
            let from = starts[r.lowerBound]
            let to = r.upperBound < starts.count ? starts[r.upperBound] : total
            if to > from { lm.addTemporaryAttribute(.backgroundColor, value: Theme.nsAdded, forCharacterRange: NSRange(location: from, length: to - from)) }
        }
    }

    /// Replaces the whole buffer as one undoable edit, touching only the part that differs.
    func replaceBuffer(with newText: String) {
        let old = Array(textView.string.utf16)
        let new = Array(newText.utf16)
        if old == new { return }
        let minLen = min(old.count, new.count)
        var p = 0
        while p < minLen, old[p] == new[p] { p += 1 }
        if p > 0, UTF16.isLeadSurrogate(old[p - 1]) { p -= 1 }
        var s = 0
        while s < minLen - p, old[old.count - 1 - s] == new[new.count - 1 - s] { s += 1 }
        if s > 0, UTF16.isTrailSurrogate(new[new.count - s]) { s -= 1 }
        let oldRange = NSRange(location: p, length: old.count - p - s)
        let replacement = (newText as NSString).substring(with: NSRange(location: p, length: new.count - p - s))
        busy = true
        textView.insertText(replacement, replacementRange: oldRange)
        busy = false
        setUnsaved(true)
        gutter.needsDisplay = true
    }

    /// Puts a citation at the cursor: the bare key inside an open \cite{…}, otherwise a whole \cite{key}.
    func insertCitation(_ key: String) {
        let sel = textView.selectedRange()
        let ns = textView.string as NSString
        let lineRange = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        let before = ns.substring(with: NSRange(location: lineRange.location, length: sel.location - lineRange.location))
        var text = "\\cite{\(key)}"
        if let m = Self.contextRe.firstMatch(in: before, range: NSRange(location: 0, length: (before as NSString).length)),
           (before as NSString).substring(with: m.range(at: 1)).lowercased().contains("cite") {
            let last = before.trimmingCharacters(in: .whitespaces).last
            text = (last == "{" || last == ",") ? key : ", " + key
        }
        textView.insertText(text, replacementRange: sel)
        textView.window?.makeFirstResponder(textView)
    }

    // MARK: Note macros

    private var noteMacroColors: [String: NSColor] = [:]
    private var noteMacroRe: NSRegularExpression?

    /// The document's own \todo wrappers (\claude, \mnote, …) and the colour each one's notes are drawn in.
    func setNoteMacros(_ colors: [String: NSColor]) {
        guard colors != noteMacroColors else { return }
        noteMacroColors = colors
        let names = colors.keys.sorted().map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        noteMacroRe = colors.isEmpty ? nil : try? NSRegularExpression(pattern: "\\\\(" + names + ")(?![A-Za-z@])\\*?(?:\\[[^\\]\\n]*\\])?")
        debugLog("note macros " + colors.keys.sorted().map { name -> String in
            guard let c = colors[name], c !== Theme.nsTodo, let s = c.usingColorSpace(.sRGB) else { return name + "=default" }
            return String(format: "%@=#%02X%02X%02X", name, Int(round(s.redComponent * 255)), Int(round(s.greenComponent * 255)), Int(round(s.blueComponent * 255)))
        }.joined(separator: " "))
        rehighlight()
    }

    /// Text colour that stays readable on a note's own background, whatever the appearance.
    private static func ink(on background: NSColor) -> NSColor {
        if background === Theme.nsTodo { return Theme.nsText }
        guard let c = background.usingColorSpace(.sRGB) else { return Theme.nsText }
        let luminance = 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
        return luminance > 0.55 ? NSColor(srgbRed: 0.13, green: 0.16, blue: 0.19, alpha: 1) : .white
    }

    /// Repaints the whole buffer, for when something the highlighter consults has changed.
    func rehighlight() {
        guard let storage = textView.textStorage, storage.length > 0 else { return }
        storage.beginEditing()
        highlight(NSRange(location: 0, length: storage.length))
        storage.endEditing()
    }

    private func flash(_ ranges: [NSRange]) {
        guard let lm = textView.layoutManager else { return }
        let total = (textView.string as NSString).length
        flashGeneration += 1
        let generation = flashGeneration
        let color = Theme.nsFlash
        for r in ranges where NSMaxRange(r) <= total && r.length > 0 {
            lm.addTemporaryAttribute(.backgroundColor, value: color, forCharacterRange: r)
        }
        if let first = ranges.min(by: { $0.location < $1.location }), NSMaxRange(first) <= total {
            textView.scrollRangeToVisible(first)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.flashGeneration == generation else { return }
            self.applyChangeMarks()
        }
    }

    // MARK: Navigation

    func lineIndex(forCharacter location: Int) -> Int {
        let starts = lineStarts
        var lo = 0, hi = starts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= location { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    var currentLine: Int { lineIndex(forCharacter: textView.selectedRange().location) + 1 }

    var currentColumn: Int {
        let loc = textView.selectedRange().location
        return loc - lineStarts[lineIndex(forCharacter: loc)]
    }

    func goTo(line: Int) {
        let starts = lineStarts
        guard !starts.isEmpty else { return }
        let idx = max(0, min(line - 1, starts.count - 1))
        let ns = textView.string as NSString
        let lineRange = ns.lineRange(for: NSRange(location: starts[idx], length: 0))
        textView.setSelectedRange(NSRange(location: lineRange.location, length: 0))
        textView.scrollRangeToVisible(lineRange)
        textView.window?.makeFirstResponder(textView)
        if lineRange.length > 0 { textView.showFindIndicator(for: lineRange) }
    }

    func focus() { textView.window?.makeFirstResponder(textView) }

    /// Inserts text as one undoable edit, then shows where it went.
    func insert(_ s: String, at offset: Int) {
        let location = max(0, min(offset, (textView.string as NSString).length))
        textView.insertText(s, replacementRange: NSRange(location: location, length: 0))
        let inserted = NSRange(location: location, length: (s as NSString).length)
        textView.setSelectedRange(NSRange(location: NSMaxRange(inserted), length: 0))
        textView.scrollRangeToVisible(inserted)
        textView.layoutManager?.addTemporaryAttribute(.backgroundColor, value: Theme.nsFlash, forCharacterRange: inserted)
        flashGeneration += 1
        let generation = flashGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.flashGeneration == generation else { return }
            self.applyChangeMarks()
        }
    }

    // MARK: Editing commands

    func wrapSelection(prefix: String, suffix: String) {
        let sel = textView.selectedRange()
        let inner = (textView.string as NSString).substring(with: sel)
        textView.insertText(prefix + inner + suffix, replacementRange: sel)
        if sel.length == 0 {
            textView.setSelectedRange(NSRange(location: sel.location + (prefix as NSString).length, length: 0))
        }
    }

    func toggleComment() {
        let ns = textView.string as NSString
        let range = ns.lineRange(for: textView.selectedRange())
        let block = ns.substring(with: range)
        var lines = block.components(separatedBy: "\n")
        let trailingNewline = block.hasSuffix("\n")
        if trailingNewline { lines.removeLast() }
        let content = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let allCommented = !content.isEmpty && content.allSatisfy { $0.trimmingCharacters(in: .whitespaces).hasPrefix("%") }
        let out = lines.map { line -> String in
            if line.trimmingCharacters(in: .whitespaces).isEmpty { return line }
            if allCommented {
                guard let i = line.firstIndex(of: "%") else { return line }
                var rest = line[line.index(after: i)...]
                if rest.hasPrefix(" ") { rest = rest.dropFirst() }
                return String(line[..<i]) + rest
            }
            return "% " + line
        }
        let result = out.joined(separator: "\n") + (trailingNewline ? "\n" : "")
        textView.insertText(result, replacementRange: range)
        textView.setSelectedRange(NSRange(location: range.location, length: (result as NSString).length))
    }

    private func applyFont() {
        guard let storage = textView.textStorage else { return }
        textView.font = font
        textView.typingAttributes = baseAttributes
        storage.beginEditing()
        highlight(NSRange(location: 0, length: storage.length))
        storage.endEditing()
        gutter.needsDisplay = true
    }

    // MARK: NSTextViewDelegate

    /// The citation key at a character position: the key under it, or (unless `keysOnly`) the first key when the
    /// position is on the \cite command itself.
    func citationKey(at index: Int, keysOnly: Bool = false) -> String? {
        let ns = textView.string as NSString
        guard index >= 0, index <= ns.length else { return nil }
        let line = ns.lineRange(for: NSRange(location: min(index, ns.length), length: 0))
        var found: String?
        Self.citeKeysRe.enumerateMatches(in: textView.string, range: line) { m, _, stop in
            guard let m, index >= m.range.location, index <= NSMaxRange(m.range) else { return }
            let keys = m.range(at: 1)
            if keysOnly, index < keys.location || index >= NSMaxRange(keys) { return }
            var start = keys.location
            for part in ns.substring(with: keys).components(separatedBy: ",") {
                let length = (part as NSString).length
                let key = part.trimmingCharacters(in: .whitespaces)
                if !key.isEmpty, found == nil || (index >= start && index <= start + length) { found = key }
                if index >= start, index <= start + length { break }
                start += length + 1
            }
            stop.pointee = true
        }
        return found
    }

    func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
        guard let key = citationKey(at: charIndex) else { return menu }
        let item = NSMenuItem(title: "Expand Reference “\(key)”", action: #selector(expandCitationFromMenu(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = key
        menu.insertItem(item, at: 0)
        menu.insertItem(.separator(), at: 1)
        return menu
    }

    @objc private func expandCitationFromMenu(_ sender: NSMenuItem) {
        if let key = sender.representedObject as? String { onExpandCitation?(key) }
    }

    func textDidChange(_ notification: Notification) {
        gutter.needsDisplay = true
        if busy { return }
        if !gutter.marks.isEmpty { gutter.marks = [:] }
        setUnsaved(true)
        scheduleSave()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        gutter.needsDisplay = true
        onSelectionOrTextChanged?()
    }

    private static let pairs: [String: String] = ["{": "}", "[": "]"]

    func textView(_ tv: NSTextView, shouldChangeTextIn range: NSRange, replacementString s: String?) -> Bool {
        guard !busy, let s, s.count == 1, range.length == 0, !tv.hasMarkedText() else { return true }
        let ns = tv.string as NSString
        let next: String? = range.location < ns.length ? ns.substring(with: NSRange(location: range.location, length: 1)) : nil
        let prev: String? = range.location > 0 ? ns.substring(with: NSRange(location: range.location - 1, length: 1)) : nil
        if let closer = Self.pairs[s], prev != "\\" {
            let nextOK = next == nil || next == "\n" || next == " " || next == "}" || next == "]" || next == ")"
            if nextOK {
                busy = true
                tv.insertText(s + closer, replacementRange: range)
                tv.setSelectedRange(NSRange(location: range.location + 1, length: 0))
                busy = false
                scheduleSave()
                return false
            }
        } else if (s == "}" || s == "]"), next == s {
            tv.setSelectedRange(NSRange(location: range.location + 1, length: 0))
            return false
        }
        return true
    }

    private static let beginRe = try! NSRegularExpression(pattern: #"\\begin\{([^}]+)\}(?:\[[^\]]*\]|\{[^}]*\})*\s*$"#)

    func textView(_ tv: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertTab(_:)) {
            tv.insertText("    ", replacementRange: tv.selectedRange())
            return true
        }
        guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        let sel = tv.selectedRange()
        let ns = tv.string as NSString
        let lineRange = ns.lineRange(for: NSRange(location: sel.location, length: 0))
        let before = ns.substring(with: NSRange(location: lineRange.location, length: sel.location - lineRange.location))
        let indent = String(before.prefix { $0 == " " || $0 == "\t" })
        var insertion = "\n" + indent
        var caret = (insertion as NSString).length
        if sel.length == 0,
           let m = Self.beginRe.firstMatch(in: before, range: NSRange(location: 0, length: (before as NSString).length)) {
            let env = (before as NSString).substring(with: m.range(at: 1))
            let full = tv.string
            let begins = full.components(separatedBy: "\\begin{\(env)}").count
            let ends = full.components(separatedBy: "\\end{\(env)}").count
            if begins > ends {
                let body = "\n" + indent + "    "
                insertion = body + "\n" + indent + "\\end{\(env)}"
                caret = (body as NSString).length
            }
        }
        tv.insertText(insertion, replacementRange: sel)
        tv.setSelectedRange(NSRange(location: sel.location + caret, length: 0))
        return true
    }

    // MARK: Completion (Esc or ⌃Space)

    static let commonCommands: [String] = [
        "\\begin", "\\end", "\\section", "\\subsection", "\\subsubsection", "\\paragraph", "\\chapter", "\\label",
        "\\ref", "\\eqref", "\\autoref", "\\cref", "\\Cref", "\\pageref", "\\cite", "\\citep", "\\citet", "\\citeauthor",
        "\\citeyear", "\\textbf", "\\textit", "\\emph", "\\texttt", "\\textsc", "\\underline", "\\footnote", "\\item",
        "\\includegraphics", "\\caption", "\\centering", "\\input", "\\include", "\\usepackage", "\\documentclass",
        "\\newcommand", "\\renewcommand", "\\title", "\\author", "\\date", "\\maketitle", "\\tableofcontents",
        "\\bibliography", "\\bibliographystyle", "\\printbibliography", "\\addbibresource", "\\frac", "\\sqrt",
        "\\sum", "\\prod", "\\int", "\\alpha", "\\beta", "\\gamma", "\\delta", "\\epsilon", "\\varepsilon", "\\theta",
        "\\lambda", "\\mu", "\\pi", "\\sigma", "\\phi", "\\omega", "\\times", "\\cdot", "\\leq", "\\geq", "\\neq",
        "\\approx", "\\infty", "\\partial", "\\mathbb", "\\mathbf", "\\mathcal", "\\mathrm", "\\left", "\\right",
        "\\hline", "\\toprule", "\\midrule", "\\bottomrule", "\\multicolumn", "\\multirow", "\\vspace", "\\hspace",
        "\\newpage", "\\clearpage", "\\noindent", "\\textwidth", "\\linewidth", "\\columnwidth", "\\url", "\\href",
        "\\todo", "\\appendix", "\\abstract", "\\keywords", "\\thanks", "\\verb", "\\quad", "\\qquad", "\\ldots",
    ]
    static let commonEnvironments = [
        "document", "abstract", "itemize", "enumerate", "description", "figure", "figure*", "table", "table*",
        "tabular", "tabularx", "equation", "equation*", "align", "align*", "gather", "multline", "cases", "matrix",
        "center", "quote", "verbatim", "lstlisting", "minipage", "theorem", "lemma", "proof", "definition",
        "tikzpicture", "frame", "columns", "thebibliography", "subfigure", "algorithm", "algorithmic",
    ]
    private static let contextRe = try! NSRegularExpression(
        pattern: #"\\([A-Za-z]+)\*?(?:\[[^\]]*\])*\{[^}]*$"#)
    private static let commandRe = try! NSRegularExpression(pattern: #"\\[A-Za-z@]{3,}"#)

    func textView(_ tv: NSTextView, completions words: [String], forPartialWordRange charRange: NSRange,
                  indexOfSelectedItem index: UnsafeMutablePointer<Int>?) -> [String] {
        let ns = tv.string as NSString
        let partial = ns.substring(with: charRange)
        index?.pointee = -1
        if partial.hasPrefix("\\") {
            var set = Set(Self.commonCommands)
            Self.commandRe.enumerateMatches(in: tv.string, range: NSRange(location: 0, length: ns.length)) { m, _, _ in
                if let m, m.range != charRange { set.insert(ns.substring(with: m.range)) }
            }
            return set.filter { $0.hasPrefix(partial) && $0 != partial }.sorted()
        }
        let lineRange = ns.lineRange(for: NSRange(location: charRange.location, length: 0))
        let before = ns.substring(with: NSRange(location: lineRange.location, length: charRange.location - lineRange.location))
        guard let m = Self.contextRe.firstMatch(in: before, range: NSRange(location: 0, length: (before as NSString).length)) else {
            return words
        }
        let cmd = (before as NSString).substring(with: m.range(at: 1)).lowercased()
        var candidates: [String]
        if cmd.contains("cite") { candidates = completionSource?(.citation) ?? [] }
        else if cmd.hasSuffix("ref") { candidates = completionSource?(.reference) ?? [] }
        else if cmd == "begin" || cmd == "end" { candidates = Self.commonEnvironments + (completionSource?(.environment) ?? []) }
        else if cmd == "input" || cmd == "include" || cmd == "subfile" { candidates = completionSource?(.texFile) ?? [] }
        else if cmd == "includegraphics" { candidates = completionSource?(.graphic) ?? [] }
        else { return words }
        let lowered = partial.lowercased()
        candidates = Array(Set(candidates)).sorted()
        return lowered.isEmpty ? candidates : candidates.filter { $0.lowercased().contains(lowered) }
    }

    // MARK: Syntax highlighting

    func textStorage(_ storage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        lineStartsCache = nil
        let ns = storage.string as NSString
        highlight(ns.lineRange(for: editedRange))
    }

    private static let mathRe = try! NSRegularExpression(pattern: #"(?<!\\)\$(?:\\.|[^$\\\n])+?\$"#)
    private static let cmdRe = try! NSRegularExpression(pattern: #"\\(?:[a-zA-Z@]+\*?|.)"#)
    private static let argRe = try! NSRegularExpression(
        pattern: #"\\(?:[cC]ite[a-zA-Z]*|[a-zA-Z]*ref|label|input|include|includegraphics|usepackage|documentclass|bibliography|addbibresource|bibliographystyle)\*?(?:\[[^\]\n]*\])*\{([^}\n]*)\}"#)
    private static let envRe = try! NSRegularExpression(pattern: #"\\(?:begin|end)\{([^}\n]*)\}"#)
    private static let sectionRe = try! NSRegularExpression(
        pattern: #"\\(?:part|chapter|(?:sub){0,2}section|paragraph|title)\*?(?:\[[^\]\n]*\])?\{([^}\n]*)\}"#)
    private static let todoRe = try! NSRegularExpression(
        pattern: #"\\(?i:todo|fixme|missingfigure)\b\*?(?:\[[^\]\n]*\])?(?:\{[^}\n]*\})?|\b(?:TODO|FIXME|XXX)\b:?"#)
    private static let commentRe = try! NSRegularExpression(pattern: #"(?<!\\)%.*"#)
    private static let citeKeysRe = try! NSRegularExpression(
        pattern: #"\\[a-zA-Z]*[cC]ite[a-zA-Z]*\*?(?:\[[^\]\n]*\])*\{([^}\n]*)\}"#)

    private func highlight(_ range: NSRange) {
        guard let storage = textView.textStorage, range.length > 0 else { return }
        let s = storage.string
        storage.setAttributes(baseAttributes, range: range)
        func paint(_ re: NSRegularExpression, group: Int, _ attrs: [NSAttributedString.Key: Any]) {
            re.enumerateMatches(in: s, range: range) { m, _, _ in
                guard let m else { return }
                let r = m.range(at: group)
                if r.location != NSNotFound, r.length > 0 { storage.addAttributes(attrs, range: r) }
            }
        }
        paint(Self.mathRe, group: 0, [.foregroundColor: Theme.nsMath])
        paint(Self.cmdRe, group: 0, [.foregroundColor: Theme.nsCommand])
        paint(Self.argRe, group: 1, [.foregroundColor: Theme.nsArgument])
        paint(Self.envRe, group: 1, [.foregroundColor: Theme.nsEnvironment])
        paint(Self.sectionRe, group: 1, [.font: NSFont.monospacedSystemFont(ofSize: fontSize, weight: .bold),
                                         .foregroundColor: Theme.nsText])
        paint(Self.commentRe, group: 0, [.foregroundColor: Theme.nsComment])
        // Citation keys carry their reference as a tooltip.
        if let info = citationInfo {
            let ns = s as NSString
            Self.citeKeysRe.enumerateMatches(in: s, range: range) { m, _, _ in
                guard let m else { return }
                let keys = m.range(at: 1)
                var start = keys.location
                for part in ns.substring(with: keys).components(separatedBy: ",") {
                    let length = (part as NSString).length
                    let key = part.trimmingCharacters(in: .whitespaces)
                    if !key.isEmpty, let tip = info(key) {
                        storage.addAttribute(.toolTip, value: tip, range: NSRange(location: start, length: length))
                    }
                    start += length + 1
                }
            }
        }
        // TODO markers: \todo{...} and friends, plus bare TODO / FIXME / XXX, also inside comments.
        paint(Self.todoRe, group: 0, [.backgroundColor: Theme.nsTodo, .foregroundColor: Theme.nsText])
        // The document's own note macros, each in the colour its definition gives \todo.
        if let re = noteMacroRe {
            let ns = s as NSString
            re.enumerateMatches(in: s, range: range) { m, _, _ in
                guard let m, let color = noteMacroColors[ns.substring(with: m.range(at: 1))] else { return }
                // Take the argument too, braces balanced, as far as the end of the line.
                var end = NSMaxRange(m.range)
                if end < ns.length, ns.character(at: end) == 123 {
                    var depth = 0
                    while end < ns.length {
                        let c = ns.character(at: end)
                        if c == 10 { break }
                        if c == 92, end + 1 < ns.length, ns.character(at: end + 1) != 10 { end += 2; continue }
                        end += 1
                        if c == 123 { depth += 1 } else if c == 125 { depth -= 1; if depth == 0 { break } }
                    }
                }
                storage.addAttributes([.backgroundColor: color, .foregroundColor: Self.ink(on: color)],
                                      range: NSRange(location: m.range.location, length: end - m.range.location))
            }
        }
        // The monospaced font has no Hebrew, Arabic, CJK and so on. Text storage substitutes a font that does
        // before this runs, and the attributes set above undo that, leaving such text invisible: redo it.
        storage.fixFontAttribute(in: range)
    }
}
