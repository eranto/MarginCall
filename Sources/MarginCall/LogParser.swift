import Foundation

struct Issue: Identifiable {
    enum Severity: Int { case error = 0, warning = 1, info = 2 }
    let id = UUID()
    let severity: Severity
    let message: String
    let file: URL?
    let line: Int?
}

/// Parses a TeX .log produced with -file-line-error and unwrapped lines.
enum LogParser {
    private static let errorRe = try! NSRegularExpression(pattern: #"^(.+?\.[A-Za-z]{2,5}):(\d+): (.*)$"#)
    private static let warnRe = try! NSRegularExpression(pattern: #"^(?:LaTeX|Package|Class|pdfTeX|LaTeX3)\b[^:]*?[Ww]arning[^:]*: (.*)$"#)
    private static let inputLineRe = try! NSRegularExpression(pattern: #"on input line (\d+)"#)
    private static let boxRe = try! NSRegularExpression(pattern: #"^(Overfull|Underfull) \\[hv]box .*? at lines? (\d+)"#)
    private static let lRe = try! NSRegularExpression(pattern: #"^l\.(\d+) ?(.*)$"#)

    static func parse(_ log: String, baseDir: URL) -> [Issue] {
        var issues: [Issue] = []
        var stack: [String] = []
        let lines = log.components(separatedBy: "\n")

        func resolve(_ s: String) -> URL? {
            let u = URL(fileURLWithPath: s, relativeTo: baseDir).standardizedFileURL
            return FileManager.default.fileExists(atPath: u.path) ? URL(fileURLWithPath: normPath(u.path)) : nil
        }
        func currentFile() -> URL? {
            for s in stack.reversed() where !s.isEmpty { return resolve(s) }
            return nil
        }
        func group(_ m: NSTextCheckingResult, _ i: Int, _ s: String) -> String {
            (s as NSString).substring(with: m.range(at: i))
        }
        func first(_ re: NSRegularExpression, _ s: String) -> NSTextCheckingResult? {
            re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length))
        }

        var i = 0
        while i < lines.count, issues.count < 500 {
            let line = lines[i]
            if let m = first(errorRe, line) {
                let ln = Int(group(m, 2, line))
                var msg = group(m, 3, line)
                // The offending source text follows on a line such as "l.12 \foo".
                for j in (i + 1)..<min(i + 8, lines.count) {
                    if let lm = first(lRe, lines[j]) {
                        let ctx = group(lm, 2, lines[j]).trimmingCharacters(in: .whitespaces)
                        if !ctx.isEmpty { msg += "  ⟶  " + String(ctx.suffix(60)) }
                        break
                    }
                }
                issues.append(Issue(severity: .error, message: msg, file: resolve(group(m, 1, line)), line: ln))
            } else if line.hasPrefix("! ") {
                var ln: Int?
                for j in (i + 1)..<min(i + 10, lines.count) {
                    if let lm = first(lRe, lines[j]) { ln = Int(group(lm, 1, lines[j])); break }
                }
                issues.append(Issue(severity: .error, message: String(line.dropFirst(2)), file: currentFile(), line: ln))
            } else if let m = first(warnRe, line) {
                var msg = group(m, 1, line)
                var j = i + 1
                while j < lines.count, j < i + 6, !lines[j].trimmingCharacters(in: .whitespaces).isEmpty {
                    var cont = lines[j]
                    if cont.hasPrefix("("), let close = cont.firstIndex(of: ")") { cont = String(cont[cont.index(after: close)...]) }
                    msg += " " + cont.trimmingCharacters(in: .whitespaces)
                    j += 1
                }
                let ln = first(inputLineRe, msg).flatMap { Int(group($0, 1, msg)) }
                let lower = msg.lowercased()
                let isRerun = lower.contains("rerun to get") || lower.contains("there were undefined references") || lower.contains("there were multiply-defined")
                if !isRerun {
                    issues.append(Issue(severity: .warning, message: msg, file: currentFile(), line: ln))
                }
            } else if let m = first(boxRe, line) {
                issues.append(Issue(severity: .info, message: line, file: currentFile(), line: Int(group(m, 2, line))))
            } else {
                scanParens(line, &stack)
            }
            i += 1
        }
        return issues.enumerated().sorted {
            ($0.element.severity.rawValue, $0.offset) < ($1.element.severity.rawValue, $1.offset)
        }.map { $0.element }
    }

    /// TeX logs open files as "(path" and close them with ")"; track that to attribute warnings.
    private static func scanParens(_ line: String, _ stack: inout [String]) {
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "(" {
                var j = i + 1
                var token = ""
                while j < chars.count, chars[j] != " ", chars[j] != ")", chars[j] != "(" {
                    token.append(chars[j]); j += 1
                }
                let looksLikePath = token.hasPrefix("/") || token.hasPrefix("./") || token.hasPrefix("../")
                    || (token.contains(".") && !token.contains("\\"))
                stack.append(looksLikePath ? token : "")
                i = j
                continue
            } else if c == ")" {
                if !stack.isEmpty { stack.removeLast() }
            }
            i += 1
        }
    }
}
