import Foundation
import CryptoKit
import Darwin

public struct DuplicateFile: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let size: Int64
    public let modified: Date?
    public let cloneID: UInt64?

    public var name: String { (path as NSString).lastPathComponent }
}

public struct DuplicateGroup: Identifiable, Sendable {
    public let id = UUID()
    public let size: Int64
    public var files: [DuplicateFile]
    /// The copy we suggest keeping.
    public var keeper: String

    /// Space really freed if every copy except one is removed.
    /// APFS clones (Finder copies on the same disk) share their data, so removing them frees almost nothing.
    public var reclaimable: Int64 {
        var ids = Set<UInt64>()
        var unknown = 0
        for f in files {
            if let c = f.cloneID { ids.insert(c) } else { unknown += 1 }
        }
        let distinct = ids.count + unknown
        return Int64(max(0, distinct - 1)) * size
    }

    public var allAreClones: Bool { reclaimable == 0 && files.count > 1 }
}

public final class DuplicateProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var _done = 0
    private var _total = 0
    private var _stage = "Preparing"
    private var _cancelled = false
    public init() {}
    public var done: Int { lock.withLock { _done } }
    public var total: Int { lock.withLock { _total } }
    public var stage: String { lock.withLock { _stage } }
    public var isCancelled: Bool { lock.withLock { _cancelled } }
    public func cancel() { lock.withLock { _cancelled = true } }
    func set(stage: String, total: Int) { lock.withLock { _stage = stage; _total = total; _done = 0 } }
    func step() { lock.withLock { _done += 1 } }
}

/// Finds files with identical contents: same size, then same first and last 64 KB, then same SHA256 of everything.
public enum DuplicateFinder {
    public static func find(files: [(path: String, size: Int64, modified: Date?)],
                            minSize: Int64 = 1_000_000,
                            progress: DuplicateProgress) -> [DuplicateGroup] {
        // 1. same size
        var bySize: [Int64: [(path: String, size: Int64, modified: Date?)]] = [:]
        for f in files where f.size >= minSize { bySize[f.size, default: []].append(f) }
        let sizeGroups = bySize.values.filter { $0.count > 1 }

        // 2. quick fingerprint of the start and end of the file
        let candidates = sizeGroups.flatMap { $0 }
        progress.set(stage: "Comparing file edges", total: candidates.count)
        var quick = [String: String]()
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: candidates.count) { i in
            if progress.isCancelled { return }
            let fp = edgeHash(candidates[i].path, size: candidates[i].size)
            lock.withLock { quick[candidates[i].path] = fp }
            progress.step()
        }
        if progress.isCancelled { return [] }

        var stage2: [[(path: String, size: Int64, modified: Date?)]] = []
        for g in sizeGroups {
            var byQuick: [String: [(path: String, size: Int64, modified: Date?)]] = [:]
            for f in g { if let q = quick[f.path] { byQuick[q, default: []].append(f) } }
            stage2.append(contentsOf: byQuick.values.filter { $0.count > 1 })
        }

        // 3. full content hash
        let finalists = stage2.flatMap { $0 }
        progress.set(stage: "Checking full contents", total: finalists.count)
        var full = [String: String]()
        DispatchQueue.concurrentPerform(iterations: finalists.count) { i in
            if progress.isCancelled { return }
            let h = fullHash(finalists[i].path)
            lock.withLock { full[finalists[i].path] = h }
            progress.step()
        }
        if progress.isCancelled { return [] }

        var groups: [DuplicateGroup] = []
        for g in stage2 {
            var byHash: [String: [(path: String, size: Int64, modified: Date?)]] = [:]
            for f in g { if let h = full[f.path] { byHash[h, default: []].append(f) } }
            for same in byHash.values where same.count > 1 {
                let files = same.map {
                    DuplicateFile(path: $0.path, size: $0.size, modified: $0.modified, cloneID: cloneID(of: $0.path))
                }.sorted { $0.path < $1.path }
                groups.append(DuplicateGroup(size: same[0].size, files: files, keeper: chooseKeeper(files)))
            }
        }
        return groups.sorted { $0.reclaimable > $1.reclaimable }
    }

    /// Pick the copy that looks like the original: not in Downloads or Trash, no "copy" or "(1)" in the name, oldest.
    public static func chooseKeeper(_ files: [DuplicateFile]) -> String {
        func penalty(_ f: DuplicateFile) -> Int {
            let p = f.path.lowercased()
            let n = f.name.lowercased()
            var score = 0
            if p.contains("/.trash/") { score += 100 }
            if p.contains("/downloads/") { score += 20 }
            if p.contains("/library/caches/") { score += 30 }
            if n.contains(" copy") { score += 10 }
            if n.range(of: #"\(\d+\)"#, options: .regularExpression) != nil { score += 10 }
            if n.range(of: #" \d+\.[a-z0-9]+$"#, options: .regularExpression) != nil { score += 3 }
            return score
        }
        let best = files.min { a, b in
            let pa = penalty(a), pb = penalty(b)
            if pa != pb { return pa < pb }
            let da = a.modified ?? .distantFuture, db = b.modified ?? .distantFuture
            if da != db { return da < db }
            return a.path.count < b.path.count
        }
        return best?.path ?? files[0].path
    }

    static func edgeHash(_ path: String, size: Int64) -> String? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        let chunk = 64 * 1024
        var hasher = SHA256()
        guard let head = try? h.read(upToCount: chunk) else { return nil }
        hasher.update(data: head)
        if size > Int64(chunk * 2) {
            try? h.seek(toOffset: UInt64(size - Int64(chunk)))
            if let tail = try? h.read(upToCount: chunk) { hasher.update(data: tail) }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func fullHash(_ path: String) -> String? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        while true {
            let more: Bool = autoreleasepool {
                guard let d = try? h.read(upToCount: 4 * 1024 * 1024), !d.isEmpty else { return false }
                hasher.update(data: d)
                return true
            }
            if !more { break }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// APFS clone identifier (getattrlist ATTR_CMNEXT_CLONEID). Files sharing an ID share their data on disk.
    public static func cloneID(of path: String) -> UInt64? {
        var req = attrlist()
        req.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        req.forkattr = attrgroup_t(0x0000_0100) // ATTR_CMNEXT_CLONEID
        var buf = [UInt8](repeating: 0, count: 32)
        let options: UInt32 = 0x0000_0020 | 0x0000_0001 // FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW
        let r = buf.withUnsafeMutableBytes { raw in
            getattrlist(path, &req, raw.baseAddress, raw.count, options)
        }
        guard r == 0 else { return nil }
        let id = buf.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt64.self) }
        return id == 0 ? nil : id
    }
}
