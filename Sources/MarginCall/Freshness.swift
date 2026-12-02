import Foundation

/// Works out whether the PDF still reflects the source files it was built from.
enum PDFFreshness {
    static func stamp(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }

    /// The project's own source files that the last TeX run read, taken from the recorder file (.fls) that
    /// latexmk leaves next to the document. Empty when there is no such file.
    static func inputs(fls: URL, root: String) -> [String] {
        guard let text = readTextFile(fls)?.text else { return [] }
        var pwd = fls.deletingLastPathComponent().path
        var seen = Set<String>()
        var out: [String] = []
        for line in text.split(separator: "\n") {
            if line.hasPrefix("PWD ") { pwd = String(line.dropFirst(4)); continue }
            guard line.hasPrefix("INPUT ") else { continue }
            let raw = String(line.dropFirst(6))
            let path = normPath(raw.hasPrefix("/") ? raw : (pwd as NSString).appendingPathComponent(raw))
            guard path.hasPrefix(root + "/"), ProjectModel.sourceExtensions.contains((path as NSString).pathExtension.lowercased()),
                  seen.insert(path).inserted else { continue }
            out.append(path)
            if out.count >= 2000 { break }
        }
        return out
    }

    /// The first of `sources` saved after `reference`, if any.
    static func changedSince(_ reference: Date, among sources: [String]) -> String? {
        sources.first { path in stamp(path).map { $0.timeIntervalSince(reference) > 0.5 } ?? false }
    }
}

extension ProjectModel {
    /// Rechecks, shortly, whether the PDF is older than its sources. Called after anything that can change the
    /// answer: a save, an outside edit, a build, a reloaded PDF, another file or main document.
    func refreshFreshness() {
        freshnessWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.checkFreshness() }
        freshnessWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
    }

    private func checkFreshness() {
        guard let root, let main = effectiveMain() else { setOutOfDate(nil); return }
        let pdfPath = main.deletingPathExtension().appendingPathExtension("pdf").path
        let fls = main.deletingPathExtension().appendingPathExtension("fls")
        let build = lastBuild?.main == main.path ? lastBuild : nil
        // Without a recorder file the document's inputs are unknown: every TeX source of the project counts.
        let fallback = allFiles(withExtensions: ["tex", "bib", "sty", "cls", "bst", "ltx", "tikz"])
        let bibs = allFiles(withExtensions: ["bib"])
        let unsaved = editor.isDirty ? editor.fileURL?.lastPathComponent : nil
        freshnessGeneration += 1
        let generation = freshnessGeneration
        DispatchQueue.global(qos: .utility).async {
            var reason: String?
            if let pdfStamp = PDFFreshness.stamp(pdfPath) {
                // A build by this app counts from when it started, so a save made while it ran is not missed.
                // A PDF written later than that build ended came from someone else's build.
                var reference = pdfStamp
                if let build, pdfStamp.timeIntervalSince(build.ended) < 1 { reference = build.started }
                var sources = PDFFreshness.inputs(fls: fls, root: root.path)
                // BibTeX and biber read the .bib files, not TeX, so the recorder file does not list them.
                sources = sources.isEmpty ? fallback : sources + bibs
                if !sources.contains(main.path) { sources.insert(main.path, at: 0) }
                if let changed = PDFFreshness.changedSince(reference, among: sources) {
                    reason = "\((changed as NSString).lastPathComponent) changed after the PDF was built"
                } else if let unsaved {
                    reason = "\(unsaved) has edits that are not in the PDF yet"
                }
            } else {
                reason = "There is no PDF for \(main.lastPathComponent) yet"
            }
            DispatchQueue.main.async {
                guard generation == self.freshnessGeneration else { return }
                self.setOutOfDate(reason)
            }
        }
    }

    private func setOutOfDate(_ reason: String?) {
        guard reason != pdfOutOfDate else { return }
        pdfOutOfDate = reason
        debugLog("pdf out of date: \(reason ?? "no")")
    }

    /// A source file was changed by another program: rebuild, so the PDF does not silently fall behind.
    func compileAfterOutsideEdit(delay: TimeInterval = 2.0) {
        if autoCompile || compileOnOutsideEdit { scheduleCompile(after: delay) }
    }
}
