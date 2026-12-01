import AppKit

struct ClaudeSession {
    let id: String
    let title: String
    let modified: Date
}

/// Finds the Claude Code sessions recorded for a project folder (~/.claude/projects/<encoded path>/<id>.jsonl).
enum ClaudeSessions {
    private static func encode(_ path: String) -> String {
        String(path.unicodeScalars.map { s -> Character in
            (s.isASCII && CharacterSet.alphanumerics.contains(s)) ? Character(s) : "-"
        })
    }

    static func list(for root: URL, limit: Int = 15) -> [ClaudeSession] {
        let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
        // Claude Code records the real working directory, which for /tmp and /var carries a /private prefix.
        var dirs = [encode(root.path)]
        if !root.path.hasPrefix("/private/") { dirs.append(encode("/private" + root.path)) }
        var found: [(URL, Date)] = []
        for d in dirs {
            let dir = base.appendingPathComponent(d)
            guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { continue }
            for f in files where f.pathExtension == "jsonl" && UUID(uuidString: f.deletingPathExtension().lastPathComponent) != nil {
                let m = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                found.append((f, m))
            }
        }
        return found.sorted { $0.1 > $1.1 }.prefix(limit).map { f, m in
            ClaudeSession(id: f.deletingPathExtension().lastPathComponent, title: title(of: f), modified: m)
        }
    }

    /// The session's generated title if it has one, otherwise its first typed prompt.
    private static func title(of file: URL) -> String {
        guard let h = try? FileHandle(forReadingFrom: file) else { return "Untitled session" }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        let tailLength: UInt64 = 600_000
        try? h.seek(toOffset: size > tailLength ? size - tailLength : 0)
        let tail = String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self)
        for line in tail.split(separator: "\n").reversed() where line.contains("\"ai-title\"") {
            if let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
               obj["type"] as? String == "ai-title", let t = obj["aiTitle"] as? String, !t.isEmpty {
                return clean(t)
            }
        }
        try? h.seek(toOffset: 0)
        let head = String(decoding: (try? h.read(upToCount: 300_000)) ?? Data(), as: UTF8.self)
        for line in head.split(separator: "\n") where line.contains("\"type\":\"user\"") {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  obj["type"] as? String == "user", obj["isSidechain"] as? Bool != true,
                  let message = obj["message"] as? [String: Any] else { continue }
            var text: String?
            if let s = message["content"] as? String { text = s }
            else if let parts = message["content"] as? [[String: Any]] {
                text = parts.first { $0["type"] as? String == "text" }?["text"] as? String
            }
            if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") { return clean(text) }
        }
        return "Untitled session"
    }

    private static func clean(_ s: String) -> String {
        let one = s.split(whereSeparator: \.isNewline).first.map(String.init) ?? s
        let t = one.trimmingCharacters(in: .whitespaces)
        return t.count > 64 ? String(t.prefix(62)) + "…" : (t.isEmpty ? "Untitled session" : t)
    }
}

/// Lets an NSMenuItem run a closure.
final class MenuAction: NSObject {
    private let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func run(_ sender: Any?) { handler() }
}
