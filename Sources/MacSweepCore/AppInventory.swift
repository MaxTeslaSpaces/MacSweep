import Foundation
import AppKit

public struct InstalledApp: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let bundleID: String?
    public let version: String?
    public let size: Int64
    /// Best estimate of when the app was last used (Spotlight, plus the app's own settings and cache files).
    public let lastUsed: Date?
    /// When the app was installed or last updated.
    public let installed: Date?

    public var isApple: Bool { bundleID?.hasPrefix("com.apple.") ?? false }
}

public enum AppInventory {
    /// All apps, measured in parallel. Pass a size lookup to reuse scan results.
    /// - measure: false returns the list right away with size -1 ("still measuring").
    public static func installedApps(sizeOf: ((String) -> Int64)? = nil, measure: Bool = true) -> [InstalledApp] {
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
            let name = ((p as NSString).lastPathComponent as NSString).deletingPathExtension
            let app = InstalledApp(
                path: p,
                name: name,
                bundleID: b?.bundleIdentifier,
                version: b?.infoDictionary?["CFBundleShortVersionString"] as? String,
                size: measure ? (sizeOf?(p) ?? DiskScanner.size(of: p).bytes) : -1,
                lastUsed: lastActivity(appPath: p, bundleID: b?.bundleIdentifier, name: name),
                installed: installDate(p))
            lock.withLock { out[i] = app }
        }
        return out.compactMap { $0 }.sorted { $0.size == $1.size ? $0.name < $1.name : $0.size > $1.size }
    }

    static func lastUsed(_ path: String) -> Date? {
        guard let item = MDItemCreate(kCFAllocatorDefault, path as CFString) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    /// Spotlight often has no "last opened" date for apps that update themselves or are launched by other apps.
    /// So we also look at when the app last wrote its own settings, caches and saved state, and take the latest.
    public static func lastActivity(appPath: String, bundleID: String?, name: String) -> Date? {
        var dates: [Date] = []
        if let d = lastUsed(appPath) { dates.append(d) }
        let lib = NSHomeDirectory() + "/Library"
        var places = ["\(lib)/Application Support/\(name)", "\(lib)/Caches/\(name)", "\(lib)/Logs/\(name)"]
        if let bid = bundleID {
            places += ["\(lib)/Preferences/\(bid).plist", "\(lib)/Application Support/\(bid)", "\(lib)/Caches/\(bid)",
                       "\(lib)/Saved Application State/\(bid).savedState", "\(lib)/HTTPStorages/\(bid)",
                       "\(lib)/Containers/\(bid)/Data/Library/Preferences", "\(lib)/WebKit/\(bid)"]
        }
        let fm = FileManager.default
        for p in places {
            guard let a = try? fm.attributesOfItem(atPath: p), let d = a[.modificationDate] as? Date else { continue }
            dates.append(d)
            // Folder dates only change when files are added or removed, so peek at the newest few files inside too.
            if (a[.type] as? FileAttributeType) == .typeDirectory,
               let kids = try? fm.contentsOfDirectory(atPath: p) {
                for k in kids.prefix(60) {
                    if let kd = (try? fm.attributesOfItem(atPath: p + "/" + k))?[.modificationDate] as? Date { dates.append(kd) }
                }
            }
        }
        // Never trust a date in the future (bad clocks, odd files).
        return dates.filter { $0 <= Date().addingTimeInterval(3600) }.max()
    }

    static func installDate(_ path: String) -> Date? {
        var dates: [Date] = []
        if let item = MDItemCreate(kCFAllocatorDefault, path as CFString),
           let d = MDItemCopyAttribute(item, kMDItemDateAdded) as? Date { dates.append(d) }
        if let d = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date { dates.append(d) }
        if let d = (try? FileManager.default.attributesOfItem(atPath: path + "/Contents/Info.plist"))?[.modificationDate] as? Date { dates.append(d) }
        return dates.max()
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
