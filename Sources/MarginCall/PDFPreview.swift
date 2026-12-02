import AppKit
import PDFKit

final class SyncPDFView: PDFView {
    /// Called with a 1-based page number and a point measured from the page's top-left, in PDF points.
    var onInverseSync: ((Int, CGPoint) -> Void)?

    /// Last place the reader clicked: 1-based page and a point from the page's top-left.
    private(set) var lastClick: (page: Int, point: CGPoint)?

    private func location(at p: NSPoint) -> (page: Int, point: CGPoint)? {
        guard let page = page(for: p, nearest: true), let doc = document else { return nil }
        let pp = convert(p, to: page)
        let b = page.bounds(for: .mediaBox)
        return (doc.index(for: page) + 1, CGPoint(x: pp.x - b.minX, y: b.maxY - pp.y))
    }

    /// Places to ask SyncTeX about, best first: the last click if still on screen, then the middle of the view.
    func syncCandidates() -> [(page: Int, point: CGPoint)] {
        var out: [(page: Int, point: CGPoint)] = []
        if let c = lastClick, let doc = document, let page = doc.page(at: c.page - 1), visiblePages.contains(page) {
            out.append(c)
        }
        for (fx, fy) in [(0.5, 0.5), (0.4, 0.5), (0.5, 0.4), (0.5, 0.6), (0.3, 0.5), (0.5, 0.3), (0.5, 0.7)] {
            if let l = location(at: NSPoint(x: bounds.minX + bounds.width * fx, y: bounds.minY + bounds.height * fy)) {
                out.append(l)
            }
        }
        return out
    }

    func forgetClick() { lastClick = nil }

    /// Words of the page text around a spot (page 1-based, point from the top-left), and the index of the word under it.
    func textAround(page pageNumber: Int, point: CGPoint) -> (words: [String], centre: Int)? {
        guard let doc = document, let page = doc.page(at: pageNumber - 1), let text = page.string else { return nil }
        let b = page.bounds(for: .mediaBox)
        let index = page.characterIndex(at: CGPoint(x: b.minX + point.x, y: b.maxY - point.y))
        let ns = text as NSString
        guard index >= 0, index < ns.length else { return nil }
        func words(_ s: String) -> [String] {
            // A token that is not plain letters and digits (a number with a unit, a hyphenated line end) becomes
            // an empty slot, so no run of words is matched across it.
            s.split(whereSeparator: { $0.isWhitespace }).map { token -> String in
                if token.hasSuffix("-") { return "" }
                let t = token.trimmingCharacters(in: .punctuationCharacters.union(.symbols))
                return t.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) && $0.isASCII }) ? t : ""
            }
        }
        let from = max(0, index - 110), to = min(ns.length, index + 110)
        let before = words(ns.substring(with: NSRange(location: from, length: index - from)))
        let after = words(ns.substring(with: NSRange(location: index, length: to - index)))
        // Drop the first and last tokens: the window usually cuts them in half.
        let all = Array((before + after).dropFirst().dropLast())
        return all.isEmpty ? nil : (all, max(0, before.count - 1))
    }

    var onComment: (() -> Void)?
    /// Called with a reference list entry's text when the reader asks to expand the reference under the pointer.
    var onExpandReference: ((String) -> Void)?

    /// Asked which notes the pointed-at text shows. Answers with a menu title and what choosing it does.
    var noteDeletion: ((NoteProbe) -> (title: String, run: () -> Void)?)?
    private var offeredNoteDeletion: (() -> Void)?

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        offeredNoteDeletion = nil
        if let offer = noteProbes(at: convert(event.locationInWindow, from: nil)).lazy.compactMap({ self.noteDeletion?($0) }).first {
            offeredNoteDeletion = offer.run
            let delete = NSMenuItem(title: offer.title, action: #selector(deleteNotesFromMenu(_:)), keyEquivalent: "")
            delete.target = self
            menu.insertItem(delete, at: 0)
        }
        if let hit = reference(at: convert(event.locationInWindow, from: nil)) {
            let expand = NSMenuItem(title: "Expand Reference", action: #selector(expandReferenceFromMenu(_:)), keyEquivalent: "")
            expand.target = self
            expand.representedObject = hit.text
            menu.insertItem(expand, at: 0)
            // What a click on the citation used to do: follow its link.
            if let destination = hit.destination {
                let follow = NSMenuItem(title: "Go to Reference List", action: #selector(followReferenceFromMenu(_:)), keyEquivalent: "")
                follow.target = self
                follow.representedObject = destination
                menu.insertItem(follow, at: 1)
            }
        }
        // With nothing selected, the comment attaches to the spot that was right-clicked.
        if (currentSelection?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lastClick = location(at: convert(event.locationInWindow, from: nil))
        }
        let item = NSMenuItem(title: "Add Comment…", action: #selector(addCommentFromMenu(_:)), keyEquivalent: "")
        item.target = self
        menu.insertItem(item, at: 0)
        menu.insertItem(.separator(), at: 1)
        return menu
    }

    @objc private func addCommentFromMenu(_ sender: Any?) { onComment?() }

    @objc private func deleteNotesFromMenu(_ sender: Any?) {
        offeredNoteDeletion?()
        offeredNoteDeletion = nil
    }

    @objc private func expandReferenceFromMenu(_ sender: NSMenuItem) {
        if let citation = sender.representedObject as? String { onExpandReference?(citation) }
    }

    @objc private func followReferenceFromMenu(_ sender: NSMenuItem) {
        if let destination = sender.representedObject as? PDFDestination { go(to: destination) }
    }

    /// Where the document's reference list starts, worked out once per loaded document.
    var referenceListCache: (document: PDFDocument, start: (page: Int, bounds: CGRect)?)?

    override func mouseDown(with event: NSEvent) {
        lastClick = location(at: convert(event.locationInWindow, from: nil))
        if event.clickCount == 2 || event.modifierFlags.contains(.command) {
            let p = convert(event.locationInWindow, from: nil)
            if let page = page(for: p, nearest: true), let doc = document {
                let pp = convert(p, to: page)
                let b = page.bounds(for: .mediaBox)
                onInverseSync?(doc.index(for: page) + 1, CGPoint(x: pp.x - b.minX, y: b.maxY - pp.y))
                return
            }
        }
        // A plain click on a citation in the running text opens its reference instead of following the link.
        if event.clickCount == 1, event.modifierFlags.intersection([.shift, .option, .control]).isEmpty,
           let hit = reference(at: convert(event.locationInWindow, from: nil)), hit.isCitation {
            onExpandReference?(hit.text)
            return
        }
        super.mouseDown(with: event)
    }
}

final class PDFController {
    let view = SyncPDFView()
    private(set) var pageCount = 0

    init() {
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        view.backgroundColor = Theme.nsCanvas
        view.pageShadowsEnabled = true
    }

    /// Loads a fresh copy of the PDF, keeping the reader's place and zoom.
    @discardableResult
    func load(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url), let doc = PDFDocument(data: data), doc.pageCount > 0 else {
            return false
        }
        var pageIndex = 0
        var point: CGPoint?
        if let old = view.document, let dest = view.currentDestination, let page = dest.page {
            pageIndex = old.index(for: page)
            point = dest.point
        }
        let hadDocument = view.document != nil
        let scale = view.scaleFactor
        let auto = view.autoScales
        view.forgetClick()
        view.document = doc
        pageCount = doc.pageCount
        if hadDocument {
            if !auto { view.scaleFactor = scale }
            if let point, let page = doc.page(at: min(pageIndex, doc.pageCount - 1)) {
                let dest = PDFDestination(page: page, at: point)
                view.go(to: dest)
                DispatchQueue.main.async { [weak self] in self?.view.go(to: dest) }
            }
        } else {
            view.autoScales = true
        }
        return true
    }

    func clear() {
        view.document = nil
        pageCount = 0
    }

    func zoomIn() { view.zoomIn(nil) }
    func zoomOut() { view.zoomOut(nil) }
    func zoomToFit() { view.autoScales = true }

    /// Scrolls to and briefly highlights a SyncTeX box (h, v from top-left; v is the baseline).
    func show(page pageNumber: Int, h: CGFloat, v: CGFloat, width: CGFloat, height: CGFloat) {
        guard let doc = view.document, let page = doc.page(at: pageNumber - 1) else { return }
        let b = page.bounds(for: .mediaBox)
        let hgt = max(height, 10)
        var rect = CGRect(x: b.minX + h, y: b.maxY - v - 2, width: max(width, 40), height: hgt + 4)
        rect = rect.intersection(b)
        if rect.isNull || rect.isEmpty { rect = CGRect(x: b.minX, y: b.maxY - v - 2, width: b.width, height: 14) }
        view.go(to: rect.insetBy(dx: 0, dy: -120), on: page)
        let mark = PDFAnnotation(bounds: rect, forType: .square, withProperties: nil)
        mark.color = Theme.nsAccent.withAlphaComponent(0.9)
        mark.interiorColor = Theme.nsAccent.withAlphaComponent(0.16)
        page.addAnnotation(mark)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { page.removeAnnotation(mark) }
    }
}
