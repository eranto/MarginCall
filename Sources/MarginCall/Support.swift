import AppKit

/// Canonical form for every path the app compares: symlinks resolved, `/private` stripped.
func normPath(_ p: String) -> String {
    URL(fileURLWithPath: p).resolvingSymlinksInPath().standardizedFileURL.path
}

func normURL(_ u: URL) -> URL { URL(fileURLWithPath: normPath(u.path)) }

/// Optional trace, enabled with MARGINCALL_DEBUG_LOG=/path/to/file.
func debugLog(_ s: String) {
    guard let p = ProcessInfo.processInfo.environment["MARGINCALL_DEBUG_LOG"] else { return }
    let line = "\(Date().timeIntervalSince1970) \(s)\n"
    if let h = FileHandle(forWritingAtPath: p) {
        h.seekToEndOfFile()
        h.write(Data(line.utf8))
        try? h.close()
    } else {
        try? line.write(toFile: p, atomically: false, encoding: .utf8)
    }
}

/// Runs a helper tool and returns its exit status and combined output. A tool that has not finished
/// after `timeout` seconds is killed, so a hung helper (lsof on a dead network mount, say) cannot
/// stall the caller for good; its status is then non-zero.
@discardableResult
func runTool(_ path: String, _ args: [String], cwd: URL? = nil, env: [String: String]? = nil,
             timeout: TimeInterval = 30) -> (status: Int32, output: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    if let cwd { p.currentDirectoryURL = cwd }
    if let env { p.environment = env }
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    p.standardInput = FileHandle.nullDevice
    do { try p.run() } catch { return (-1, "\(error.localizedDescription)") }
    let watchdog = DispatchWorkItem {
        guard p.isRunning else { return }
        p.terminate()
        // SIGTERM can be ignored; SIGKILL cannot.
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if p.isRunning { kill(p.processIdentifier, SIGKILL) }
        }
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    watchdog.cancel()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}

/// Writes a file so that a crash, a full disk or a power cut cannot leave it half written: the bytes
/// go to a hidden sibling first, which then takes the file's place in one step. Permissions, Finder
/// tags and other attributes of the existing file are kept, and a symlink is written through, not replaced.
func writeFileSafely(_ data: Data, to url: URL) throws {
    let fm = FileManager.default
    let dest = url.resolvingSymlinksInPath()
    let dir = dest.deletingLastPathComponent()
    guard fm.isWritableFile(atPath: dir.path) else {
        // No room for a sibling (a read-only folder holding a writable file): write in place.
        try data.write(to: dest)
        return
    }
    // The leading dot keeps the file list and the folder watcher from noticing the temporary file.
    let temp = dir.appendingPathComponent(".\(dest.lastPathComponent).margincall-\(UUID().uuidString.prefix(8)).tmp")
    do {
        try data.write(to: temp)
        if fm.fileExists(atPath: dest.path) {
            _ = try fm.replaceItemAt(dest, withItemAt: temp)
        } else {
            try fm.moveItem(at: temp, to: dest)
        }
    } catch {
        try? fm.removeItem(at: temp)
        throw error
    }
}

/// Writes text in the given encoding, falling back to UTF-8 for characters the encoding cannot hold.
func writeTextFile(_ text: String, to url: URL, encoding: String.Encoding) throws {
    try writeFileSafely(text.data(using: encoding) ?? Data(text.utf8), to: url)
}

enum TeX {
    static let searchDirs = ["/Library/TeX/texbin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/texbin", "/opt/local/bin"]

    static func find(_ tool: String) -> String? {
        for d in searchDirs {
            let p = d + "/" + tool
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    static var environment: [String: String] {
        var e = ProcessInfo.processInfo.environment
        e["PATH"] = (searchDirs + [e["PATH"] ?? "", "/usr/bin", "/bin"]).joined(separator: ":")
        // Keep log lines unwrapped so they can be parsed.
        e["max_print_line"] = "1000"
        e["error_line"] = "254"
        e["half_error_line"] = "238"
        return e
    }

    /// True when some other latexmk (for example one started by Claude Code) is running in `dir`.
    static func foreignBuildRunning(in dir: URL) -> Bool {
        let r = runTool("/usr/bin/pgrep", ["-f", "latexmk"], timeout: 5)
        let pids = r.output.split(separator: "\n").map(String.init).filter { Int($0) != nil }
        guard r.status == 0, !pids.isEmpty else { return false }
        let l = runTool("/usr/sbin/lsof", ["-a", "-d", "cwd", "-Fn", "-p", pids.joined(separator: ",")], timeout: 5)
        let target = normPath(dir.path)
        for line in l.output.split(separator: "\n") where line.hasPrefix("n") {
            if normPath(String(line.dropFirst())) == target { return true }
        }
        return false
    }
}

enum Recents {
    private static let key = "recentProjects"
    static var all: [String] {
        (UserDefaults.standard.stringArray(forKey: key) ?? []).filter { FileManager.default.fileExists(atPath: $0) }
    }
    static func add(_ url: URL) {
        var list = UserDefaults.standard.stringArray(forKey: key) ?? []
        list.removeAll { $0 == url.path }
        list.insert(url.path, at: 0)
        UserDefaults.standard.set(Array(list.prefix(12)), forKey: key)
    }
}

func promptForName(title: String, message: String, defaultValue: String) -> String? {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = message
    alert.addButton(withTitle: "OK")
    alert.addButton(withTitle: "Cancel")
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
    field.stringValue = defaultValue
    alert.accessoryView = field
    alert.window.initialFirstResponder = field
    guard alert.runModal() == .alertFirstButtonReturn else { return nil }
    let v = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    return v.isEmpty ? nil : v
}

/// Reads a text file as UTF-8, falling back to Latin-1 for legacy sources.
func readTextFile(_ url: URL) -> (text: String, encoding: String.Encoding)? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    if let s = String(data: data, encoding: .utf8) { return (s, .utf8) }
    if let s = String(data: data, encoding: .isoLatin1) { return (s, .isoLatin1) }
    return nil
}

let templateDocument = """
\\documentclass[11pt]{article}
\\usepackage[margin=1in]{geometry}
\\usepackage{amsmath}
\\usepackage{graphicx}
\\usepackage{hyperref}

\\title{Untitled}
\\author{}
\\date{\\today}

\\begin{document}
\\maketitle

\\section{Introduction}

Start writing here.

\\end{document}

"""
