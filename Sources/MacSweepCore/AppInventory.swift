import Foundation
import AppKit

public struct InstalledApp: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let bundleID: String?
    public let version: String?
    public let size: Int64
    public let lastUsed: Date?

    public var isApple: Bool { bundleID?.hasPrefix("com.apple.") ?? false }
}

public enum AppInventory {
    /// All apps, measured in parallel. Pass a size lookup to reuse scan results.
    public static func installedApps(sizeOf: ((String) -> Int64)? = nil) -> [InstalledApp] {
        let folders = ["/Applications", "/Applications/Utilities", NSHomeDirectory() + "/Applications"]
        var paths: [String] = []
        var seen = Set<String>()
        for folder in folders {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { continue }
            for n in names where n.hasSuffix(".app") {
                let p = folder + "/" + n
                if seen.insert(p).inserted { paths.append(p) }
            }
        }
        var out = [InstalledApp?](repeating: nil, count: paths.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: paths.count) { i in
            let p = paths[i]
            let b = Bundle(path: p)
            let app = InstalledApp(
                path: p,
                name: ((p as NSString).lastPathComponent as NSString).deletingPathExtension,
                bundleID: b?.bundleIdentifier,
                version: b?.infoDictionary?["CFBundleShortVersionString"] as? String,
                size: sizeOf?(p) ?? DiskScanner.size(of: p).bytes,
                lastUsed: lastUsed(p))
            lock.withLock { out[i] = app }
        }
        return out.compactMap { $0 }.sorted { $0.size > $1.size }
    }

    static func lastUsed(_ path: String) -> Date? {
        guard let item = MDItemCreate(kCFAllocatorDefault, path as CFString) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    /// Files an app leaves behind in the Library folder, found by its bundle identifier and name.
    public static func leftovers(for app: InstalledApp) -> [CleanupItem] {
        guard let bid = app.bundleID, !bid.isEmpty else { return [] }
        let lib = NSHomeDirectory() + "/Library"
        var paths: [String] = [
            "\(lib)/Application Support/\(bid)",
            "\(lib)/Application Support/\(app.name)",
            "\(lib)/Caches/\(bid)",
            "\(lib)/Caches/\(app.name)",
            "\(lib)/Containers/\(bid)",
            "\(lib)/Preferences/\(bid).plist",
            "\(lib)/Saved Application State/\(bid).savedState",
            "\(lib)/HTTPStorages/\(bid)",
            "\(lib)/HTTPStorages/\(bid).binarycookies",
            "\(lib)/WebKit/\(bid)",
            "\(lib)/Logs/\(app.name)",
            "\(lib)/Logs/\(bid)",
            "\(lib)/Cookies/\(bid).binarycookies",
            "\(lib)/Application Scripts/\(bid)",
        ]
        // Group containers and launch agents that carry the bundle id in their name.
        for (folder, match) in [("\(lib)/Group Containers", bid), ("\(lib)/LaunchAgents", bid), ("\(lib)/Preferences", bid + ".")] {
            if let names = try? FileManager.default.contentsOfDirectory(atPath: folder) {
                for n in names where n.hasPrefix(match) || n.hasSuffix("." + bid) {
                    paths.append(folder + "/" + n)
                }
            }
        }
        // A generic name like "Utilities" would match too much: only accept name based folders for distinctive names.
        let genericNames: Set<String> = ["Utilities", "Google", "Microsoft", "Adobe", "Apple", "Common", "Steam"]
        var seen = Set<String>()
        return paths.compactMap { p in
            guard seen.insert(p).inserted, FileManager.default.fileExists(atPath: p) else { return nil }
            if genericNames.contains((p as NSString).lastPathComponent) { return nil }
            return CleanupItem(path: p, title: Fmt.path(p), size: DiskScanner.size(of: p).bytes)
        }
    }

    public static func isRunning(bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }
}

public enum DiskInfo {
    public struct Volume: Sendable {
        public let name: String
        public let total: Int64
        public let available: Int64       // includes space macOS can free on its own (purgeable)
        public let reallyFree: Int64
        public var used: Int64 { total - available }
        public var purgeable: Int64 { max(0, available - reallyFree) }
    }

    public static func startupVolume() -> Volume? { volume(at: "/") }

    public static func volume(at path: String) -> Volume? {
        let url = URL(fileURLWithPath: path)
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                         .volumeAvailableCapacityForImportantUsageKey, .volumeLocalizedNameKey]
        guard let v = try? url.resourceValues(forKeys: keys), let total = v.volumeTotalCapacity else { return nil }
        let free = Int64(v.volumeAvailableCapacity ?? 0)
        let important = v.volumeAvailableCapacityForImportantUsage ?? free
        return Volume(name: v.volumeLocalizedName ?? "Macintosh HD", total: Int64(total),
                      available: max(important, free), reallyFree: free)
    }

    /// Time Machine snapshots stored on this Mac (macOS deletes these automatically when space is needed).
    public static func localSnapshots() -> [String] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tmutil")
        p.arguments = ["listlocalsnapshots", "/"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        do { try p.run() } catch { return [] }
        p.waitUntilExit()
        let text = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return text.split(separator: "\n").map(String.init).filter { $0.contains("com.apple") }
    }
}
