import Foundation

/// A record of every cleanup, so the user can see how much each run saved and how much in total.
/// Moving to the Trash frees no space until the Trash is emptied, so runs are "In Trash" until then.
public struct SavingsRun: Codable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case cleanup, trashed, merged, uninstalled, emptiedTrash }
    public struct Item: Codable, Hashable, Sendable {
        public let path: String; public let size: Int64
        public init(path: String, size: Int64) { self.path = path; self.size = size }
    }

    public var id = UUID()
    public var date = Date()
    public var kind: Kind
    public var title: String
    public var bytes: Int64
    public var count: Int
    public var items: [Item]
    public var freeBefore: Int64?
    public var freeAfter: Int64?
    public var freedDate: Date?

    public init(id: UUID = UUID(), date: Date = Date(), kind: Kind, title: String, bytes: Int64, count: Int, items: [Item],
                freeBefore: Int64? = nil, freeAfter: Int64? = nil, freedDate: Date? = nil) {
        self.id = id; self.date = date; self.kind = kind; self.title = title; self.bytes = bytes; self.count = count
        self.items = items; self.freeBefore = freeBefore; self.freeAfter = freeAfter; self.freedDate = freedDate
    }

    /// True once the space is really back on the disk.
    public var isFreed: Bool { kind == .merged || kind == .emptiedTrash || freedDate != nil }
}

public enum SavingsLog {
    static let lock = NSLock()

    static var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacSweep", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("savings.json")
    }

    public static func all() -> [SavingsRun] {
        lock.withLock { load() }
    }

    static func load() -> [SavingsRun] {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        guard let d = try? Data(contentsOf: url), let runs = try? dec.decode([SavingsRun].self, from: d) else { return [] }
        return runs.sorted { $0.date > $1.date }
    }

    static func save(_ runs: [SavingsRun]) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        try? enc.encode(runs).write(to: url, options: .atomic)
    }

    @discardableResult
    public static func record(_ run: SavingsRun) -> SavingsRun {
        guard run.count > 0 || run.bytes > 0 else { return run }
        lock.withLock {
            var runs = load()
            if run.kind == .emptiedTrash {
                // Everything that was waiting in the Trash is now really freed.
                for i in runs.indices where !runs[i].isFreed { runs[i].freedDate = run.date }
            }
            var r = run
            r.items = Array(r.items.sorted { $0.size > $1.size }.prefix(200))
            runs.insert(r, at: 0)
            save(runs)
        }
        return run
    }

    /// If the Trash is empty (for example emptied in Finder), everything waiting in it has been freed.
    @discardableResult
    public static func markWaitingAsFreedIfTrashEmpty(trashSize: Int64) -> Bool {
        guard trashSize == 0 else { return false }
        return lock.withLock {
            var runs = load()
            var changed = false
            for i in runs.indices where !runs[i].isFreed { runs[i].freedDate = Date(); changed = true }
            if changed { save(runs) }
            return changed
        }
    }

    public static func clear() { lock.withLock { save([]) } }

    public struct Totals: Sendable {
        /// Space really given back to the disk (emptied Trash and merged duplicates).
        public var freed: Int64 = 0
        /// Moved to the Trash and not yet emptied.
        public var inTrash: Int64 = 0
        /// Everything cleaned this calendar month (moved to Trash or merged).
        public var thisMonth: Int64 = 0
        public var since: Date?
    }

    public static func totals(_ runs: [SavingsRun], since: Date? = nil) -> Totals {
        var t = Totals()
        let cal = Calendar.current
        for r in runs where since == nil || r.date >= since! {
            switch r.kind {
            case .emptiedTrash, .merged: t.freed += r.bytes
            default: if !r.isFreed { t.inTrash += r.bytes }
            }
            if r.kind != .emptiedTrash, cal.isDate(r.date, equalTo: Date(), toGranularity: .month) { t.thisMonth += r.bytes }
        }
        t.since = runs.last?.date
        return t
    }

    // MARK: importing cleanups made before History existed

    /// Turns "1.2 GB", "1,2 GB", "512 KB", "Zero KB" back into bytes (the app writes sizes in decimal units).
    static func parseSize(_ text: String) -> Int64 {
        let t = text.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        let parts = t.split(separator: " ")
        guard parts.count == 2, let n = Double(parts[0]) else { return 0 }
        let mult: Double
        switch parts[1].uppercased() {
        case "BYTES", "BYTE": mult = 1
        case "KB": mult = 1e3
        case "MB": mult = 1e6
        case "GB": mult = 1e9
        case "TB": mult = 1e12
        default: return 0
        }
        return Int64(n * mult)
    }

    /// Rebuilds runs from the plain text cleanup log. Lines a few seconds apart become one run.
    public static func runsFromLog(_ text: String, before cutoff: Date) -> [SavingsRun] {
        let iso = ISO8601DateFormatter()
        struct Entry { let date: Date; let kind: SavingsRun.Kind; let path: String; let size: Int64 }
        var entries: [Entry] = []
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2, let date = iso.date(from: String(parts[0])), date < cutoff else { continue }
            let msg = parts[1].trimmingCharacters(in: .whitespaces)
            guard msg.hasSuffix(")"), let open = msg.range(of: " (", options: .backwards) else { continue }
            let size = parseSize(String(msg[open.upperBound..<msg.index(before: msg.endIndex)]))
            let head = String(msg[..<open.lowerBound])
            if head.hasPrefix("Trashed ") {
                var path = String(head.dropFirst("Trashed ".count))
                if path.hasSuffix(" with permission") { path = String(path.dropLast(" with permission".count)) }
                entries.append(Entry(date: date, kind: .trashed, path: path, size: size))
            } else if head == "Emptied Trash" {
                entries.append(Entry(date: date, kind: .emptiedTrash, path: "", size: size))
            } else if head.hasPrefix("Merged "), let r = head.range(of: " into a clone of ") {
                entries.append(Entry(date: date, kind: .merged, path: String(head[head.index(head.startIndex, offsetBy: 7)..<r.lowerBound]), size: size))
            }
        }
        var runs: [SavingsRun] = []
        for e in entries.sorted(by: { $0.date < $1.date }) {
            if e.kind != .emptiedTrash, let last = runs.last, last.kind == e.kind,
               e.date.timeIntervalSince(last.date) < 120, last.freedDate == nil {
                runs[runs.count - 1].bytes += e.size
                runs[runs.count - 1].count += 1
                runs[runs.count - 1].items.append(.init(path: e.path, size: e.size))
                continue
            }
            if e.kind == .emptiedTrash {
                for i in runs.indices where !runs[i].isFreed { runs[i].freedDate = e.date }
                if e.size > 0 {
                    runs.append(SavingsRun(date: e.date, kind: .emptiedTrash, title: "Emptied the Trash", bytes: e.size, count: 1, items: []))
                }
                continue
            }
            let title = e.kind == .merged ? "Merged duplicate copies" : "Moved to Trash"
            runs.append(SavingsRun(date: e.date, kind: e.kind, title: title, bytes: e.size, count: 1,
                                   items: e.path.isEmpty ? [] : [.init(path: e.path, size: e.size)]))
        }
        return runs
    }

    /// One time: add cleanups from versions before 0.3.0 (read from ~/Library/Logs/MacSweep.log) to History.
    @discardableResult
    public static func importOldLogIfNeeded() -> Int {
        let key = "MacSweepImportedOldLog"
        guard !UserDefaults.standard.bool(forKey: key) else { return 0 }
        defer { UserDefaults.standard.set(true, forKey: key) }
        guard let text = try? String(contentsOf: Log.url, encoding: .utf8) else { return 0 }
        return lock.withLock {
            var runs = load()
            // Anything already in History was recorded directly; only older log lines are imported.
            let cutoff = runs.map(\.date).min().map { $0.addingTimeInterval(-1) } ?? Date()
            let old = runsFromLog(text, before: cutoff)
            guard !old.isEmpty else { return 0 }
            if old.contains(where: { $0.kind == .emptiedTrash }) == false {
                // Nothing emptied yet: leave them In Trash.
            }
            runs += old
            save(runs.sorted { $0.date > $1.date })
            return old.count
        }
    }
}
