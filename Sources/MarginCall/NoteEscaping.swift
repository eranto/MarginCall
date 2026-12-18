import Foundation

/// Turns a comment typed on the PDF into text that compiles as the argument of \todo{…}, keeping whatever LaTeX
/// the author wrote. The comment is split into tokens by LaTeX's default category codes, as TeX's own lexer
/// would split it; braces and math delimiters are then paired the way TeX pairs them (math opened inside a group
/// must close in that group). Whatever cannot be paired is printed literally, and so are characters that would
/// be an error where they stand: & # % anywhere, ^ _ outside math.
///
/// Parsing settles syntax but not intent: TeX reads "costs $5 for café, $10" as math. A single $ therefore
/// opens math only when the next character is not a space or digit, and closes it only when the previous
/// character is not a space and the next is not a digit (Pandoc's rule), so prices stay text.
enum NoteEscaping {
    enum Token: Equatable {
        case command(String)        // a control word (\cite) or control symbol (\%, \{, \ ), backslash included
        case strayBackslash         // a backslash with nothing after it
        case beginGroup, endGroup   // { }
        case dollar                 // $, a math shift
        case mathOpen(String)       // \( or \[
        case mathClose(String)      // \) or \]
        case char(Character)
    }

    static func tokenize(_ s: String) -> [Token] {
        let chars = Array(s)
        var out: [Token] = []
        var i = 0
        func isLetter(_ c: Character) -> Bool { c.isASCII && c.isLetter }   // category 11 in LaTeX
        while i < chars.count {
            let c = chars[i]
            switch c {
            case "\\":
                guard i + 1 < chars.count else { out.append(.strayBackslash); i += 1; continue }
                var j = i + 1
                if isLetter(chars[j]) { while j < chars.count, isLetter(chars[j]) { j += 1 } } else { j += 1 }
                let name = String(chars[i..<j])
                switch name {
                case "\\(", "\\[": out.append(.mathOpen(name))
                case "\\)", "\\]": out.append(.mathClose(name))
                default: out.append(.command(name))
                }
                i = j
            case "{": out.append(.beginGroup); i += 1
            case "}": out.append(.endGroup); i += 1
            case "$": out.append(.dollar); i += 1
            default: out.append(.char(c)); i += 1
            }
        }
        return out
    }

    private enum Frame { case group, inline, display, delimited(String) }
    private static func isInline(_ f: Frame?) -> Bool { if case .inline? = f { return true }; return false }

    static func escape(_ raw: String) -> String {
        let tokens = tokenize(raw.split(whereSeparator: \.isNewline).joined(separator: " "))
        let n = tokens.count
        // Pandoc's rule for a single $ (see above). A command next to the $, as in $\alpha$, counts as math.
        func canOpen(_ i: Int) -> Bool {
            guard i + 1 < n else { return false }
            if case .char(let c) = tokens[i + 1] { return !c.isWhitespace && !c.isNumber }
            return true
        }
        func canClose(_ i: Int) -> Bool {
            if case .char(let c) = tokens[i - 1], c.isWhitespace { return false }
            if i + 1 < n, case .char(let c) = tokens[i + 1], c.isNumber { return false }
            return true
        }

        // Pair openers with closers. An opener left on the stack, or skipped over by a closer of another kind,
        // is unpaired; so is a closer with nothing to close. `span` holds how many tokens an opener or closer
        // covers ($$ is two), `paired` whether it matched.
        var paired = [Bool](repeating: false, count: n)
        var span = [Int](repeating: 1, count: n)
        var stack: [(frame: Frame, at: Int)] = []
        var inMath: Bool { stack.contains { if case .group = $0.frame { return false }; return true } }
        func close(_ at: Int, where matches: (Frame) -> Bool) {
            guard let k = stack.lastIndex(where: { matches($0.frame) }) else { return }
            paired[stack[k].at] = true
            paired[at] = true
            stack.removeSubrange(k...)
        }
        var i = 0
        while i < n {
            switch tokens[i] {
            case .beginGroup:
                stack.append((.group, i))
            case .endGroup:
                // TeX cannot close a group while math opened inside it is still open: that math is unpaired.
                close(i) { if case .group = $0 { return true }; return false }
            case .dollar where i + 1 < n && tokens[i + 1] == .dollar && !isInline(stack.last?.frame):
                // $$, except inside inline math, where TeX ends the math at the first $.
                span[i] = 2
                if case .display? = stack.last?.frame { close(i) { if case .display = $0 { return true }; return false } }
                else if !inMath { stack.append((.display, i)) }
                i += 1
            case .dollar:
                if isInline(stack.last?.frame) {
                    if canClose(i) { close(i) { isInline($0) } }
                } else if !inMath && canOpen(i) {
                    stack.append((.inline, i))
                }
            case .mathOpen(let name):
                if !inMath { stack.append((.delimited(name == "\\(" ? "\\)" : "\\]"), i)) }
            case .mathClose(let name):
                if case .delimited(let want)? = stack.last?.frame, want == name {
                    close(i) { if case .delimited = $0 { return true }; return false }
                }
            default:
                break
            }
            i += 1
        }

        // Print, tracking math mode from the paired delimiters only.
        var out = ""
        var math = false
        i = 0
        while i < n {
            let t = tokens[i]
            let ok = paired[i]
            switch t {
            case .command(let name): out += name
            case .strayBackslash: out += math ? "\\backslash " : "\\textbackslash{}"
            case .beginGroup: out += ok ? "{" : "\\{"
            case .endGroup: out += ok ? "}" : "\\}"
            case .dollar:
                let text = String(repeating: "$", count: span[i])
                if ok { out += text; math.toggle() } else { out += String(repeating: "\\$", count: span[i]) }
                i += span[i] - 1
            case .mathOpen(let name): if ok { out += name; math = true } else { out += String(name.dropFirst()) }
            case .mathClose(let name): if ok { out += name; math = false } else { out += String(name.dropFirst()) }
            case .char(let c):
                switch c {
                case "%", "#", "&": out += "\\" + String(c)
                case "^" where !math: out += "\\textasciicircum{}"
                case "_" where !math: out += "\\_"
                default: out.append(c)
                }
            }
            i += 1
        }
        return out
    }
}
