import Foundation
import Darwin

/// "Merge" duplicates: replace each extra copy with an APFS clone of the kept file.
/// Every path keeps working, each copy can still be edited separately, and the data is stored only once.
public enum DuplicateMerger {
    public struct Result: Sendable {
        public var merged = 0
        public var freed: Int64 = 0
        public var failures: [(path: String, reason: String)] = []
    }

    public static func merge(keeper: String, copies: [String], size: Int64) -> Result {
        var r = Result()
        for copy in copies where copy != keeper {
            guard Safety.canRemove(copy) else { r.failures.append((copy, "Protected location")); continue }
            // Make sure the contents are still identical right now.
            guard DuplicateFinder.fullHash(keeper) == DuplicateFinder.fullHash(copy) else {
                r.failures.append((copy, "File changed since the search, skipped")); continue
            }
            let dir = (copy as NSString).deletingLastPathComponent
            let tmp = dir + "/.macsweep-merge-\(UUID().uuidString)"
            if clonefile(keeper, tmp, 0) != 0 {
                let reason = errno == EXDEV || errno == ENOTSUP
                    ? "On a different disk or not APFS, so it cannot be merged. Use Move to Trash instead."
                    : String(cString: strerror(errno))
                r.failures.append((copy, reason)); continue
            }
            // Keep the copy's own dates, so it still looks the same in Finder.
            if let attrs = try? FileManager.default.attributesOfItem(atPath: copy) {
                var keep: [FileAttributeKey: Any] = [:]
                for k in [FileAttributeKey.modificationDate, .creationDate, .posixPermissions] { keep[k] = attrs[k] }
                try? FileManager.default.setAttributes(keep, ofItemAtPath: tmp)
            }
            if rename(tmp, copy) != 0 {
                unlink(tmp)
                r.failures.append((copy, String(cString: strerror(errno)))); continue
            }
            r.merged += 1
            r.freed += size
            Log.record("Merged \(copy) into a clone of \(keeper) (\(Fmt.bytes(size)))")
        }
        return r
    }
}
