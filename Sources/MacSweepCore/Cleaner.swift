import Foundation
import AppKit

/// Rules that decide what MacSweep is ever allowed to remove.
public enum Safety {
    static var home: String { NSHomeDirectory() }

    /// Folders that must never be removed themselves (their contents may be, when a rule says so).
    public static var protectedFolders: Set<String> {
        let h = home
        var s: Set<String> = ["/", "/Applications", "/System", "/Library", "/Users", "/Users/Shared", "/Volumes",
                              "/private", "/usr", "/bin", "/sbin", "/etc", "/var", "/opt", "/cores",
                              "/System/Volumes/Data", h]
        for sub in ["Library", "Documents", "Desktop", "Downloads", "Movies", "Music", "Pictures", "Public",
                    "Applications", ".Trash", "Library/Caches", "Library/Logs", "Library/Application Support",
                    "Library/Containers", "Library/Group Containers", "Library/Preferences",
                    "Library/Mobile Documents", "Library/CloudStorage", "Library/Mail", "Library/Messages",
                    "Library/Keychains", "Library/Developer", "Library/Developer/Xcode"] {
            s.insert(h + "/" + sub)
        }
        return s
    }

    /// Never touch anything inside these, whatever a rule says.
    static var forbiddenPrefixes: [String] {
        ["/System/", "/usr/", "/bin/", "/sbin/", "/private/var/db/", "/Library/Apple/",
         home + "/Library/Keychains/", home + "/Library/Mobile Documents/", home + "/Library/CloudStorage/"]
    }

    public static func normalized(_ path: String) -> String {
        var p = (path as NSString).standardizingPath
        let data = "/System/Volumes/Data"
        if p.hasPrefix(data + "/") { p = String(p.dropFirst(data.count)) }
        return p
    }

    /// True for the user's own files (documents, media, downloads), false for app data, hidden folders and system files.
    public static func isUserContent(_ rawPath: String) -> Bool {
        let p = normalized(rawPath)
        let h = home
        if p.hasPrefix(h + "/") {
            let rest = p.dropFirst(h.count + 1)
            if rest.hasPrefix("Library/") { return false }
            return !rest.split(separator: "/").contains { $0.hasPrefix(".") }
        }
        if p.hasPrefix("/Users/Shared/") { return true }
        if p.hasPrefix("/Volumes/") { return !p.split(separator: "/").contains { $0.hasPrefix(".") } }
        return false
    }

    public static func canRemove(_ rawPath: String) -> Bool {
        let p = normalized(rawPath)
        if p.isEmpty || protectedFolders.contains(p) { return false }
        if forbiddenPrefixes.contains(where: { p.hasPrefix($0) }) { return false }
        // Only inside the home folder, Applications, shared user folder, or external disks.
        let allowed = [home + "/", "/Applications/", "/Users/Shared/", "/Volumes/"]
        guard allowed.contains(where: { p.hasPrefix($0) }) else { return false }
        // Never a whole external disk.
        if p.hasPrefix("/Volumes/"), p.split(separator: "/").count < 3 { return false }
        return true
    }
}

public struct CleanResult: Sendable {
    public var removedBytes: Int64 = 0
    public var removedCount = 0
    public var failures: [(path: String, reason: String)] = []
    public var skipped: [String] = []
    public var removedItems: [SavingsRun.Item] = []
    public init() {}
}

/// Moves things to the Trash. Nothing is deleted for good except when emptying the Trash, which the user confirms.
public enum Cleaner {
    public static func moveToTrash(paths: [String], sizes: [String: Int64] = [:]) async -> CleanResult {
        var result = CleanResult()
        var needsFinder: [URL] = []
        for path in paths {
            guard Safety.canRemove(path) else { result.skipped.append(path); continue }
            guard FileManager.default.fileExists(atPath: path) else { continue }
            let size = sizes[path] ?? DiskScanner.size(of: path).bytes
            do {
                try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
                result.removedItems.append(.init(path: path, size: size))
                result.removedBytes += size
                result.removedCount += 1
                Log.record("Trashed \(path) (\(Fmt.bytes(size)))")
            } catch {
                let ns = error as NSError
                if ns.code == NSFileWriteNoPermissionError || ns.code == NSFileWriteVolumeReadOnlyError {
                    needsFinder.append(URL(fileURLWithPath: path))
                } else {
                    result.failures.append((path, error.localizedDescription))
                }
            }
        }
        if !needsFinder.isEmpty {
            // NSWorkspace asks for an administrator password when a file belongs to the system (for example App Store apps).
            let r: (trashed: [URL: URL], error: Error?) = await withCheckedContinuation { cont in
                DispatchQueue.main.async {
                    NSWorkspace.shared.recycle(needsFinder) { done, err in cont.resume(returning: (done, err)) }
                }
            }
            for u in needsFinder {
                if r.trashed[u] != nil {
                    let size = sizes[u.path] ?? 0
                    result.removedItems.append(.init(path: u.path, size: size))
                    result.removedBytes += size
                    result.removedCount += 1
                    Log.record("Trashed \(u.path) with permission (\(Fmt.bytes(size)))")
                } else {
                    result.failures.append((u.path, r.error?.localizedDescription ?? "Permission denied"))
                }
            }
        }
        return result
    }

    /// Move every item inside a folder to the Trash (used for caches and logs, where the folder itself must stay).
    public static func moveContentsToTrash(folder: String) async -> CleanResult {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        let paths = items.map { (folder as NSString).appendingPathComponent($0) }
        return await moveToTrash(paths: paths)
    }

    public static var trashPath: String { NSHomeDirectory() + "/.Trash" }

    public static func trashSize() -> Int64 { DiskScanner.size(of: trashPath).bytes }

    /// Permanently delete what is in the Trash of the startup disk. Only called after the user confirms.
    public static func emptyTrash() -> CleanResult {
        var result = CleanResult()
        let items = (try? FileManager.default.contentsOfDirectory(atPath: trashPath)) ?? []
        for item in items {
            let p = (trashPath as NSString).appendingPathComponent(item)
            let size = DiskScanner.size(of: p).bytes
            do {
                try FileManager.default.removeItem(atPath: p)
                result.removedItems.append(.init(path: p, size: size))
                result.removedBytes += size
                result.removedCount += 1
            } catch {
                result.failures.append((p, error.localizedDescription))
            }
        }
        Log.record("Emptied Trash (\(Fmt.bytes(result.removedBytes)))")
        return result
    }
}

/// A plain text history of everything MacSweep removed, in ~/Library/Logs/MacSweep.log
public enum Log {
    static let queue = DispatchQueue(label: "macsweep.log")
    public static var url: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/MacSweep.log")
    }
    public static func record(_ line: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let text = "\(stamp)  \(line)\n"
        queue.async {
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile()
                h.write(text.data(using: .utf8)!)
                try? h.close()
            } else {
                try? text.data(using: .utf8)!.write(to: url)
            }
        }
    }
}
