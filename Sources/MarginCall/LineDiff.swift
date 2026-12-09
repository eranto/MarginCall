import Foundation

/// One contiguous difference between two versions of a file, in whole lines.
/// `oldStart` indexes the old text's lines, `newStart` the new text's lines (both 0-based).
struct LineHunk: Equatable {
    let oldStart: Int
    let oldLines: [String]
    let newStart: Int
    let newLines: [String]
}

enum LineDiff {
    /// Lines of a text; joining them with "\n" gives the text back.
    static func lines(_ text: String) -> [String] { text.components(separatedBy: "\n") }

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
}
