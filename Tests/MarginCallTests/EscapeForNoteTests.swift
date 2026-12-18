import Foundation
import Testing
@testable import MarginCall

/// A comment typed on the PDF becomes the argument of \todo{…}. Whatever the author types, the result must compile.
@Suite struct EscapeForNoteTests {
    /// Comments as typed, and what escapeForNote should make of them. The first four broke the build before
    /// escapeForNote handled $, ^ and a trailing backslash.
    static let cases: [(raw: String, escaped: String)] = [
        ("costs $5 per file_name", #"costs \$5 per file\_name"#),
        ("x^2 grows too fast", #"x\textasciicircum{}2 grows too fast"#),
        ("the path ends with \\", #"the path ends with \textbackslash{}"#),
        ("one $ then $x^2$", #"one \$ then $x^2$"#),
        ("see $$x^2$$", "see $$x^2$$"),
        ("costs $5 for café, $10 total", #"costs \$5 for café, \$10 total"#),
        ("$x^2$ costs $5", #"$x^2$ costs \$5"#),
        ("price $5 and $x_1$", #"price \$5 and $x_1$"#),
        ("50% & #1", ##"50\% \& \#1"##),
        ("between $a_1$ and $b^2$", "between $a_1$ and $b^2$"),
        ("already \\% escaped", #"already \% escaped"#),
        ("two\nlines", "two lines"),
        ("{unbalanced", #"\{unbalanced"#),
        ("a } b {c}", #"a \} b {c}"#),
        ("50% {off", #"50\% \{off"#),
        ("{$x}$", #"{\$x}\$"#),
        (#"\(x^2\) grows"#, #"\(x^2\) grows"#),
        (#"see \[x_1\]"#, #"see \[x_1\]"#),
        (#"\textbf{bold} and $\{a\}$"#, #"\textbf{bold} and $\{a\}$"#),
        ("$x$$y$", "$x$$y$"),
        (#"$\alpha$ is fine"#, #"$\alpha$ is fine"#),
        ("$$x^2 never closes", #"\$\$x\textasciicircum{}2 never closes"#),
        ("see \\cite{knuth84} here", #"see \cite{knuth84} here"#),
    ]

    static let pdflatex = ["/Library/TeX/texbin/pdflatex", "/usr/local/bin/pdflatex", "/opt/homebrew/bin/pdflatex"]
        .first(where: FileManager.default.isExecutableFile(atPath:))

    @Test(arguments: cases)
    func escapedText(raw: String, escaped: String) {
        #expect(ProjectModel.escapeForNote(raw) == escaped)
    }

    /// Puts the escaped comment in a margin note and an inline note and runs pdflatex on the document.
    @Test(.enabled(if: pdflatex != nil, "pdflatex is not installed"), arguments: cases.map(\.raw))
    func escapedNoteCompiles(raw: String) throws {
        let note = ProjectModel.escapeForNote(raw)
        for style in [NoteStyle.margin, NoteStyle.inlineNote] {
            let (ok, log) = try compile(body: "Some text.\(style.open)\(note)} More text.")
            #expect(ok, "\(style.open)\(note)} does not compile:\n\(log)")
        }
    }

    private func compile(body: String) throws -> (Bool, String) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("margincall-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let doc = "\\documentclass{article}\n\\usepackage{todonotes}\n\\begin{document}\n\(body)\n\\end{document}\n"
        try doc.write(to: dir.appendingPathComponent("t.tex"), atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: try #require(Self.pdflatex))
        p.arguments = ["-interaction=nonstopmode", "-halt-on-error", "t.tex"]
        p.currentDirectoryURL = dir
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let log = String(decoding: data, as: UTF8.self)
        let errors = log.split(separator: "\n").filter { $0.hasPrefix("!") }.joined(separator: "\n")
        return (p.terminationStatus == 0, errors.isEmpty ? String(log.suffix(800)) : errors)
    }
}
