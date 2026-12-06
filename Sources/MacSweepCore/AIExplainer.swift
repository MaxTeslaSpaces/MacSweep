import Foundation

/// Asks Claude (through the Claude Code command line tool and the user's own subscription) to explain
/// an item MacSweep does not recognize. Only names are sent, never file contents. Answers are saved.
public enum AIExplainer {
    static let lock = NSLock()
    static var memo: [String: Explanation]?

    static var storeURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacSweep", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("ai-explanations.json")
    }

    struct Stored: Codable { let verdict: String; let summary: String; let what: String; let ifDeleted: String; let advice: String; let usedBy: String }

    static func load() -> [String: Explanation] {
        if let m = memo { return m }
        var out: [String: Explanation] = [:]
        if let d = try? Data(contentsOf: storeURL), let raw = try? JSONDecoder().decode([String: Stored].self, from: d) {
            for (k, s) in raw { out[k] = make(s) }
        }
        memo = out
        return out
    }

    static func make(_ s: Stored) -> Explanation {
        let v = Explanation.Verdict(rawValue: s.verdict) ?? .unknown
        let used = s.usedBy.isEmpty || s.usedBy.lowercased() == "unknown" ? [] : [AppCatalog.owner(of: s.usedBy) ?? AppRef(name: s.usedBy, bundleID: nil, path: nil)]
        return Explanation(verdict: v, summary: s.summary, whatItIs: s.what, ifDeleted: s.ifDeleted, advice: s.advice, usedBy: used, fromAI: true)
    }

    public static func cached(_ path: String) -> Explanation? {
        lock.withLock { load()[path] }
    }

    /// Where Claude Code is installed, if it is.
    public static var cliPath: String? {
        let h = NSHomeDirectory()
        let candidates = [h + "/.local/bin/claude", h + "/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude",
                          h + "/.npm-global/bin/claude", h + "/bin/claude"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public static var isAvailable: Bool { cliPath != nil }

    public static func ask(path rawPath: String, size: Int64) async throws -> Explanation {
        guard let cli = cliPath else {
            throw NSError(domain: "MacSweep", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "Claude Code is not installed on this Mac, so MacSweep cannot ask Claude. Install it from claude.com/claude-code and sign in once."])
        }
        let path = Safety.normalized(rawPath)
        let kids = ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).prefix(40).joined(separator: ", ")
        let prompt = """
        You are helping a non technical Mac user clean up disk space. Explain this item on their Mac.
        Path: \(Fmt.path(path))
        Size: \(Fmt.bytes(size))
        Names inside (if a folder): \(kids.isEmpty ? "none" : kids)

        Reply with exactly these six lines and nothing else, in plain simple English, no dashes:
        VERDICT: one of Safe to delete | Delete with care | Keep
        SUMMARY: under 10 words
        WHAT: one or two sentences on what it is
        USEDBY: the app or tool that uses it, or Unknown
        IFDELETED: one sentence on what happens if deleted
        ADVICE: one sentence of advice
        """
        let text = try await run(cli, ["-p", prompt], timeout: 120)
        var f: [String: String] = [:]
        for line in text.split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).uppercased()
            f[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard let summary = f["SUMMARY"], let verdict = f["VERDICT"] else {
            throw NSError(domain: "MacSweep", code: 2, userInfo: [NSLocalizedDescriptionKey: "Claude's answer could not be read. Try again."])
        }
        let v = [Explanation.Verdict.safe, .careful, .keep].first { verdict.lowercased().hasPrefix($0.rawValue.lowercased()) }?.rawValue ?? "Unknown"
        let s = Stored(verdict: v, summary: summary, what: f["WHAT"] ?? "", ifDeleted: f["IFDELETED"] ?? "", advice: f["ADVICE"] ?? "", usedBy: f["USEDBY"] ?? "")
        lock.withLock {
            var all = load()
            all[path] = make(s)
            memo = all
            var raw: [String: Stored] = [:]
            if let d = try? Data(contentsOf: storeURL), let old = try? JSONDecoder().decode([String: Stored].self, from: d) { raw = old }
            raw[path] = s
            try? JSONEncoder().encode(raw).write(to: storeURL)
        }
        return make(s)
    }

    static func run(_ tool: String, _ args: [String], timeout: TimeInterval) async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global().async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: tool)
                p.arguments = args
                var env = ProcessInfo.processInfo.environment
                let h = NSHomeDirectory()
                env["PATH"] = "\(h)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
                p.environment = env
                p.currentDirectoryURL = FileManager.default.temporaryDirectory
                let out = Pipe()
                p.standardOutput = out
                p.standardError = Pipe()
                p.standardInput = FileHandle.nullDevice
                do { try p.run() } catch { cont.resume(throwing: error); return }
                let timer = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                timer.cancel()
                let text = String(data: data, encoding: .utf8) ?? ""
                if p.terminationStatus != 0 || text.isEmpty {
                    cont.resume(throwing: NSError(domain: "MacSweep", code: 3, userInfo: [NSLocalizedDescriptionKey:
                        "Claude did not answer. Make sure Claude Code is signed in (open Terminal, type claude, and sign in once)."]))
                } else {
                    cont.resume(returning: text)
                }
            }
        }
    }
}
