import Foundation

/// One contiguous difference between two versions of a file, in whole lines.
/// `oldStart` indexes the baseline's lines, `newStart` the current text's lines (both 0-based).
struct LineHunk: Equatable {
    let oldStart: Int
    let oldLines: [String]
    let newStart: Int
    let newLines: [String]
}

enum LineDiff {
    /// Lines of a text such that `join(lines(t)) == t` for every input.
    static func lines(_ text: String) -> [String] { text.components(separatedBy: "\n") }
    static func join(_ lines: [String]) -> String { lines.joined(separator: "\n") }

    /// Differences between two line arrays, in order. Very large inputs fall back to one hunk
    /// covering everything between the common head and tail.
    static func hunks(old: [String], new: [String]) -> [LineHunk] {
        if old == new { return [] }
        // Trim what the two share at both ends first: it keeps the real diff small.
        var p = 0
        let minCount = min(old.count, new.count)
        while p < minCount, old[p] == new[p] { p += 1 }
        var s = 0
        while s < minCount - p, old[old.count - 1 - s] == new[new.count - 1 - s] { s += 1 }
        let o = Array(old[p..<(old.count - s)])
        let n = Array(new[p..<(new.count - s)])
        if o.count > 4000 || n.count > 4000 {
            return [LineHunk(oldStart: p, oldLines: o, newStart: p, newLines: n)]
        }
        let diff = n.difference(from: o)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in diff {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var out: [LineHunk] = []
        var i = 0, j = 0
        var curOld: [String] = [], curNew: [String] = []
        var startI = 0, startJ = 0
        func flush() {
            if !curOld.isEmpty || !curNew.isEmpty {
                out.append(LineHunk(oldStart: p + startI, oldLines: curOld, newStart: p + startJ, newLines: curNew))
                curOld = []
                curNew = []
            }
        }
        while i < o.count || j < n.count {
            let isRemoved = i < o.count && removed.contains(i)
            let isInserted = j < n.count && inserted.contains(j)
            if isRemoved || isInserted {
                if curOld.isEmpty && curNew.isEmpty { startI = i; startJ = j }
                if isRemoved { curOld.append(o[i]); i += 1 } else { curNew.append(n[j]); j += 1 }
            } else {
                flush()
                i += 1
                j += 1
            }
        }
        flush()
        return out
    }

    /// The baseline with one hunk accepted: its old lines give way to the new ones.
    static func accepting(_ h: LineHunk, in baseline: [String]) -> [String] {
        var b = baseline
        guard h.oldStart >= 0, h.oldStart + h.oldLines.count <= b.count else { return b }
        b.replaceSubrange(h.oldStart..<(h.oldStart + h.oldLines.count), with: h.newLines)
        return b
    }

    /// The current text with one hunk rejected: its new lines give way to the old ones.
    static func rejecting(_ h: LineHunk, in current: [String]) -> [String] {
        var c = current
        guard h.newStart >= 0, h.newStart + h.newLines.count <= c.count else { return c }
        c.replaceSubrange(h.newStart..<(h.newStart + h.newLines.count), with: h.oldLines)
        return c
    }

    /// Carries the author's own edit (`previous` to `current`) over to the baseline, so that it is not
    /// reported as a change awaiting review. The edit is taken as one replaced run of lines; when that run
    /// touches a pending hunk the baseline is left alone, and the hunk simply shows the edited text.
    static func rebase(baseline: [String], previous: [String], current: [String]) -> [String] {
        if previous == current { return baseline }
        if baseline == previous { return current }
        var p = 0
        let minCount = min(previous.count, current.count)
        while p < minCount, previous[p] == current[p] { p += 1 }
        var s = 0
        while s < minCount - p, previous[previous.count - 1 - s] == current[current.count - 1 - s] { s += 1 }
        let editLower = p, editUpper = previous.count - s
        let replacement = Array(current[p..<(current.count - s)])
        var offset = 0
        for h in hunks(old: baseline, new: previous) {
            let lower = h.newStart, upper = h.newStart + h.newLines.count
            let overlaps = editLower < upper && editUpper > lower
            // An empty run (a pure insertion or deletion) collides when it sits inside or at the edge of the other.
            let editInside = editLower == editUpper && lower <= editLower && editLower <= upper
            let hunkInside = lower == upper && editLower <= lower && lower <= editUpper
            if overlaps || editInside || hunkInside { return baseline }
            if upper <= editLower { offset += h.oldLines.count - h.newLines.count }
        }
        var b = baseline
        let lo = editLower + offset, hi = editUpper + offset
        guard lo >= 0, hi <= b.count, lo <= hi else { return baseline }
        b.replaceSubrange(lo..<hi, with: replacement)
        return b
    }
}
