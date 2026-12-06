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
}
