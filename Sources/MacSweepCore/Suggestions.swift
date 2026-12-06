import Foundation
import AppKit

public enum Safeness: String, Sendable {
    case safe = "Safe to remove"
    case review = "Review first"
    case info = "Tip"
}

public struct CleanupItem: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let title: String
    public let detail: String?
    public let size: Int64
    public let date: Date?

    public init(path: String, title: String? = nil, detail: String? = nil, size: Int64, date: Date? = nil) {
        self.path = path
        self.title = title ?? (path as NSString).lastPathComponent
        self.detail = detail
        self.size = size
        self.date = date
    }
}

public struct Suggestion: Identifiable, Sendable {
    public enum Category: String, Sendable, CaseIterable {
        case system = "System junk"
        case creative = "Video and creative apps"
        case developer = "Developer files"
        case files = "Your files"
        case apps = "Apps"
        case tips = "Tips"
    }

    public let id: String
    public let title: String
    public let explanation: String
    public let category: Category
    public let safeness: Safeness
    public let icon: String          // SF Symbol name
    public var items: [CleanupItem]
    /// If set, the app should not be running while this is cleaned.
    public var requiresQuitBundleIDs: [String] = []

    public var total: Int64 { items.reduce(0) { $0 + $1.size } }
}

/// Builds the list of cleanup suggestions. Each rule only looks at well known places
/// where macOS and apps keep data they can rebuild, plus the results of the full scan.
public enum SuggestionEngine {
    static var home: String { NSHomeDirectory() }

    /// The latest scan, used to look up folder sizes instead of measuring them again.
    static var tree: FileNode?
    static let treeLock = NSLock()

    static func measure(_ path: String) -> Int64 {
        if let n = tree?.find(path), n.kind != .file || n.size > 0 { return n.size }
        return DiskScanner.size(of: path).bytes
    }

    /// Runs every rule in parallel. `onEach` is called (on a background thread) as soon as a rule has a result,
    /// so the screen can fill in progressively. Returns the full list in a stable order.
    public static func build(scan: FileNode?, minimumItemSize: Int64 = 1_000_000,
                             onEach: ((Suggestion) -> Void)? = nil) -> [Suggestion] {
        treeLock.lock(); defer { treeLock.unlock() }
        tree = scan
        defer { tree = nil }
        let h = home
        var rules: [() -> [Suggestion?]] = [
            { [folderContents("caches", "App caches", h + "/Library/Caches",
                              "Temporary files apps keep to load faster. Apps rebuild them automatically when needed.",
                              .system, .safe, "internaldrive", skip: ["com.apple.HomeKit", "CloudKit", "com.apple.ap.adprivacyd", "MacSweep", "com.maxteslaspaces.macsweep"])] },
            { [folderContents("logs", "Log files", h + "/Library/Logs",
                              "Diagnostic records written by apps and macOS. Only useful when troubleshooting.",
                              .system, .safe, "doc.text.magnifyingglass", skip: ["MacSweep.log"])] },
            { [trash()] },
            { [mailDownloads()] },
            { [iosBackups()] },
            { [installers()] },
            { [oldDownloads()] },
            { [contentsOfExisting("xcode-derived", "Xcode build data", [h + "/Library/Developer/Xcode/DerivedData"],
                                  "Build products Xcode recreates the next time you build a project.", .developer, .safe, "hammer")] },
            { [contentsOfExisting("xcode-support", "Old device support files",
                                  ["iOS", "watchOS", "tvOS", "visionOS", "macOS"].map { h + "/Library/Developer/Xcode/\($0) DeviceSupport" },
                                  "Debug symbols Xcode copies from every iPhone or iPad you plugged in. They download again if needed.",
                                  .developer, .safe, "iphone")] },
            { [contentsOfExisting("xcode-archives", "Xcode archives", [h + "/Library/Developer/Xcode/Archives"],
                                  "Builds of apps you exported. Keep the ones you may need to resubmit.", .developer, .review, "archivebox")] },
            { [contentsOfExisting("simulators", "Simulator caches", [h + "/Library/Developer/CoreSimulator/Caches"],
                                  "Cached data for the iPhone simulator. Rebuilt automatically.", .developer, .safe, "ipad")] },
            { [devCaches()] },
            { [adobeCaches()] },
            { [unusedApps()] },
            { [leftovers()] },
            { tips().map { Optional($0) } },
        ]
        if let scan {
            rules += [{ [nodeModules(scan)] }, { [finalCut(scan)] }, { [resolveCache(scan)] }, { [largeOld(scan)] }]
        }

        var results = [[Suggestion]](repeating: [], count: rules.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: rules.count) { i in
            let found: [Suggestion] = rules[i]().compactMap { s in
                guard var s else { return nil }
                s.items = s.items.filter { $0.size >= minimumItemSize || s.safeness == .info }.sorted { $0.size > $1.size }
                return s.items.isEmpty ? nil : s
            }
            lock.withLock { results[i] = found }
            found.forEach { onEach?($0) }
        }
        return results.flatMap { $0 }
    }

    // MARK: rules

    static func folderContents(_ id: String, _ title: String, _ folder: String, _ why: String,
                               _ cat: Suggestion.Category, _ safe: Safeness, _ icon: String, skip: Set<String> = []) -> Suggestion? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return nil }
        let items: [CleanupItem] = names.filter { !skip.contains($0) && $0 != ".DS_Store" }.map { n in
            let p = folder + "/" + n
            return CleanupItem(path: p, title: friendlyName(n), size: measure(p))
        }
        return Suggestion(id: id, title: title, explanation: why, category: cat, safeness: safe, icon: icon, items: items)
    }

    static func contentsOfExisting(_ id: String, _ title: String, _ folders: [String], _ why: String,
                                   _ cat: Suggestion.Category, _ safe: Safeness, _ icon: String) -> Suggestion? {
        var items: [CleanupItem] = []
        for f in folders {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: f) else { continue }
            for n in names where n != ".DS_Store" {
                let p = f + "/" + n
                let attrs = try? FileManager.default.attributesOfItem(atPath: p)
                items.append(CleanupItem(path: p, detail: Fmt.path(f), size: measure(p),
                                         date: attrs?[.modificationDate] as? Date))
            }
        }
        return Suggestion(id: id, title: title, explanation: why, category: cat, safeness: safe, icon: icon, items: items)
    }

    static func trash() -> Suggestion? {
        let size = Cleaner.trashSize()
        guard size > 0 else { return nil }
        return Suggestion(id: "trash", title: "Trash", explanation: "Files you already deleted. Emptying the Trash removes them for good.",
                          category: .system, safeness: .review, icon: "trash",
                          items: [CleanupItem(path: Cleaner.trashPath, title: "Everything in the Trash", size: size)])
    }

    static func mailDownloads() -> Suggestion? {
        let folders = [home + "/Library/Containers/com.apple.mail/Data/Library/Mail Downloads",
                       home + "/Library/Mail Downloads"]
        return contentsOfExisting("mail", "Mail attachment copies", folders,
                                  "Copies of attachments you opened from Mail. The originals stay in your emails.",
                                  .system, .safe, "envelope")
    }

    static func iosBackups() -> Suggestion? {
        let folder = home + "/Library/Application Support/MobileSync/Backup"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return nil }
        let items: [CleanupItem] = names.compactMap { n in
            let p = folder + "/" + n
            guard let info = NSDictionary(contentsOfFile: p + "/Info.plist") else {
                return CleanupItem(path: p, title: "Backup \(n.prefix(8))", size: measure(p))
            }
            let device = info["Device Name"] as? String ?? info["Display Name"] as? String ?? "Device"
            let product = info["Product Type"] as? String ?? ""
            let date = info["Last Backup Date"] as? Date
            return CleanupItem(path: p, title: "\(device) backup", detail: product, size: measure(p), date: date)
        }
        return Suggestion(id: "ios-backups", title: "iPhone and iPad backups",
                          explanation: "Full backups of your devices made by Finder. Remove backups of old devices, or old ones if you use iCloud Backup.",
                          category: .files, safeness: .review, icon: "iphone.gen3", items: items)
    }

    static let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "iso", "xip"]

    static func installers() -> Suggestion? {
        let folder = home + "/Downloads"
        guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: folder),
                                                     includingPropertiesForKeys: [.contentModificationDateKey],
                                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return nil }
        var items: [CleanupItem] = []
        for case let u as URL in e where installerExtensions.contains(u.pathExtension.lowercased()) {
            let d = try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            items.append(CleanupItem(path: u.path, detail: Fmt.path(u.deletingLastPathComponent().path),
                                     size: measure(u.path), date: d))
        }
        return Suggestion(id: "installers", title: "App installers",
                          explanation: "Disk images and installer packages in Downloads. Once an app is installed you no longer need its installer.",
                          category: .files, safeness: .safe, icon: "shippingbox", items: items)
    }

    static func oldDownloads() -> Suggestion? {
        let folder = home + "/Downloads"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return nil }
        let cutoff = Date().addingTimeInterval(-90 * 86400)
        var items: [CleanupItem] = []
        for n in names where !n.hasPrefix(".") {
            let p = folder + "/" + n
            if installerExtensions.contains((n as NSString).pathExtension.lowercased()) { continue }
            let used = lastUsed(p)
            guard let used, used < cutoff else { continue }
            items.append(CleanupItem(path: p, size: measure(p), date: used))
        }
        return Suggestion(id: "old-downloads", title: "Old downloads",
                          explanation: "Things in Downloads you have not opened for more than 3 months.",
                          category: .files, safeness: .review, icon: "arrow.down.circle", items: items)
    }

    static func devCaches() -> Suggestion? {
        // (folder, name, what it is in plain words)
        let candidates: [(String, String, String)] = [
            (home + "/.npm/_cacache", "npm package cache",
             "Copies of code libraries downloaded by tools built on Node.js, such as Claude Code and Codex. Removing it is harmless; they download again when needed."),
            (home + "/.yarn/cache", "Yarn cache", "Code libraries downloaded by the Yarn tool for web projects. They download again when needed."),
            (home + "/Library/pnpm/store", "pnpm store", "Code libraries downloaded by the pnpm tool for web projects. They download again when needed."),
            (home + "/.gradle/caches", "Gradle cache", "Build files for Android and Java projects. Rebuilt automatically."),
            (home + "/.m2/repository", "Maven repository", "Java code libraries. They download again when needed."),
            (home + "/.cache/pip", "pip cache", "Python packages kept after installing. Safe to remove."),
            (home + "/.cache/huggingface", "Hugging Face AI models",
             "AI models downloaded by apps or tools that run AI on this Mac. Can be very large. If removed, the tool that uses them downloads them again (slowly) next time."),
            (home + "/.cargo/registry", "Rust crate cache", "Code libraries for Rust projects. They download again when needed."),
            (home + "/go/pkg/mod", "Go module cache", "Code libraries for Go projects. They download again when needed."),
            (home + "/.cocoapods/repos", "CocoaPods specs", "Index of iPhone app libraries. Downloads again when needed."),
            (home + "/Library/Containers/com.docker.docker/Data/vms", "Docker disk image",
             "Everything inside Docker. Better cleaned from inside Docker (Troubleshoot > Clean / Purge data)."),
            (home + "/.ollama/models", "Ollama AI models", "AI models for the Ollama app. Removing them means downloading them again to use them."),
        ]
        var items: [CleanupItem] = []
        for (p, title, what) in candidates where FileManager.default.fileExists(atPath: p) {
            items.append(CleanupItem(path: p, title: title, detail: what, size: measure(p)))
        }
        return Suggestion(id: "dev-caches", title: "Developer tool caches",
                          explanation: "Downloads kept by coding and AI tools so they do not have to fetch them again. None of it is your own work. Each item below says what it is. If you do not use these tools, they are safe to remove.",
                          category: .developer, safeness: .review, icon: "terminal", items: items)
    }

    static func nodeModules(_ scan: FileNode) -> Suggestion? {
        let cutoff = Date().addingTimeInterval(-60 * 86400)
        let found = scan.directories(named: ["node_modules"]).filter { n in
            // only the outer node_modules of a project, untouched for 60 days
            !(n.parent?.path.contains("/node_modules/") ?? false) && (n.modified ?? .distantPast) < cutoff
        }
        let items = found.map { n in
            CleanupItem(path: n.path, title: (n.parent?.name ?? "") + " / node_modules",
                        detail: Fmt.path(n.parent?.path ?? ""), size: n.size, date: n.modified)
        }
        return Suggestion(id: "node-modules", title: "Old project dependencies",
                          explanation: "node_modules folders in projects you have not touched for 2 months. Run npm install to get them back.",
                          category: .developer, safeness: .review, icon: "shippingbox.circle", items: items)
    }

    static func adobeCaches() -> Suggestion? {
        let folders = [home + "/Library/Application Support/Adobe/Common/Media Cache Files",
                       home + "/Library/Application Support/Adobe/Common/Media Cache",
                       home + "/Library/Application Support/Adobe/Common/Peak Files",
                       home + "/Library/Application Support/Adobe/Common/Team Projects Cache"]
        var s = contentsOfExisting("adobe", "Premiere and After Effects media cache", folders,
                                   "Audio and video preview files Adobe apps rebuild automatically when you open a project.",
                                   .creative, .safe, "film")
        s?.requiresQuitBundleIDs = ["com.adobe.PremierePro", "com.adobe.AfterEffects", "com.adobe.Audition", "com.adobe.mediaencoder"]
        return s
    }

    static func finalCut(_ scan: FileNode) -> Suggestion? {
        var items: [CleanupItem] = []
        for lib in scan.packages(withExtension: "fcpbundle") {
            guard let events = try? FileManager.default.contentsOfDirectory(atPath: lib.path) else { continue }
            for ev in events {
                let ep = lib.path + "/" + ev
                for sub in ["Render Files", "Transcoded Media", "Analysis Files"] {
                    let p = ep + "/" + sub
                    guard FileManager.default.fileExists(atPath: p) else { continue }
                    let sz = measure(p)
                    let note = sub == "Render Files" ? "Rebuilt automatically" : "Optimized and proxy media, can be rebuilt from the originals"
                    items.append(CleanupItem(path: p, title: "\(lib.name.replacingOccurrences(of: ".fcpbundle", with: "")) / \(ev): \(sub)",
                                             detail: note, size: sz))
                }
            }
        }
        var s = Suggestion(id: "fcp", title: "Final Cut Pro render files",
                           explanation: "Render, optimized and proxy media inside your Final Cut libraries. Final Cut can regenerate all of it. Final Cut must be closed while cleaning.",
                           category: .creative, safeness: .review, icon: "video", items: items)
        s.requiresQuitBundleIDs = ["com.apple.FinalCut", "com.apple.FinalCutTrial"]
        return s
    }

    static func resolveCache(_ scan: FileNode) -> Suggestion? {
        let found = scan.directories(named: ["CacheClip", "OptimizedMedia", "ProxyMedia"])
        let items = found.filter { $0.size > 0 }.map {
            CleanupItem(path: $0.path, title: "DaVinci Resolve \($0.name)", detail: Fmt.path($0.parent?.path ?? ""), size: $0.size, date: $0.modified)
        }
        var s = Suggestion(id: "resolve", title: "DaVinci Resolve cache",
                           explanation: "Render cache and optimized media Resolve can regenerate. Resolve must be closed while cleaning.",
                           category: .creative, safeness: .review, icon: "film.stack", items: items)
        s.requiresQuitBundleIDs = ["com.blackmagic-design.DaVinciResolve", "com.blackmagic-design.DaVinciResolveLite"]
        return s
    }

    static func largeOld(_ scan: FileNode) -> Suggestion? {
        let cutoff = Date().addingTimeInterval(-180 * 86400)
        let home = Self.home
        let big = scan.allFiles(minSize: 500_000_000).filter {
            $0.path.hasPrefix(home + "/") && !$0.path.hasPrefix(home + "/Library/") && !$0.path.hasPrefix(home + "/.")
        }
        var items: [CleanupItem] = []
        for f in big {
            let used = lastUsed(f.path) ?? f.modified
            guard let used, used < cutoff else { continue }
            items.append(CleanupItem(path: f.path, detail: Fmt.path((f.path as NSString).deletingLastPathComponent), size: f.size, date: used))
        }
        return Suggestion(id: "large-old", title: "Large files you have not opened in 6 months",
                          explanation: "Big files (over 500 MB) like old video exports and raw footage. Consider moving them to an external drive.",
                          category: .files, safeness: .review, icon: "doc.richtext", items: items)
    }

    static func unusedApps() -> Suggestion? {
        let cutoff = Date().addingTimeInterval(-180 * 86400)
        // Only apps with clear evidence of no use: not open now, not installed or updated recently,
        // and a known last use more than 6 months ago. Unknown is never treated as unused.
        let apps = AppInventory.installedApps(sizeOf: measure).filter { app in
            guard !app.isApple, !AppInventory.isRunning(bundleID: app.bundleID),
                  let used = app.lastUsed, used < cutoff else { return false }
            return (app.installed ?? .distantFuture) < cutoff
        }
        let items = apps.map { CleanupItem(path: $0.path, title: $0.name, detail: "Last used \(Fmt.date($0.lastUsed))", size: $0.size, date: $0.lastUsed) }
        return Suggestion(id: "unused-apps", title: "Apps you have not used in 6 months",
                          explanation: "Removing an app here moves only the app itself. Use the Apps screen to also remove its leftover files.",
                          category: .apps, safeness: .review, icon: "app.dashed", items: items)
    }

    /// Data left behind by apps that are no longer installed, found by matching folder names to installed apps.
    static func leftovers() -> Suggestion? {
        let lib = home + "/Library"
        let places = ["Application Support", "Caches", "Containers", "Saved Application State", "HTTPStorages", "WebKit", "Logs"]
        var items: [CleanupItem] = []
        for place in places {
            let folder = lib + "/" + place
            for n in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] {
                let lower = n.lowercased()
                if lower.hasPrefix("com.apple.") || lower.hasPrefix("group.") || lower.hasPrefix("systemgroup.") { continue }
                var id = n
                for ext in [".savedState", ".binarycookies"] where id.hasSuffix(ext) { id = String(id.dropLast(ext.count)) }
                guard AppCatalog.looksLikeBundleID(id), let owner = AppCatalog.owner(of: id), !owner.installed else { continue }
                let p = folder + "/" + n
                items.append(CleanupItem(path: p, title: "\(owner.name) (\(place))", detail: n, size: measure(p)))
            }
        }
        return Suggestion(id: "leftovers", title: "Leftovers from apps you deleted",
                          explanation: "Settings, caches and data from apps that are no longer on this Mac. Keep an item only if you plan to reinstall that app and want its old settings back.",
                          category: .apps, safeness: .review, icon: "shippingbox.and.arrow.backward", items: items)
    }

    static func tips() -> [Suggestion] {
        var out: [Suggestion] = []
        let photos = home + "/Pictures/Photos Library.photoslibrary"
        if FileManager.default.fileExists(atPath: photos) {
            let size = measure(photos)
            if size > 5_000_000_000 {
                out.append(Suggestion(id: "tip-photos", title: "Photos library is \(Fmt.bytes(size))",
                                      explanation: "Turn on Photos > Settings > iCloud > Optimize Mac Storage to keep full size originals in iCloud only.",
                                      category: .tips, safeness: .info, icon: "photo.on.rectangle",
                                      items: [CleanupItem(path: photos, title: "Photos Library", size: size)]))
            }
        }
        let messages = home + "/Library/Messages/Attachments"
        if FileManager.default.fileExists(atPath: messages) {
            let size = measure(messages)
            if size > 2_000_000_000 {
                out.append(Suggestion(id: "tip-messages", title: "Messages attachments use \(Fmt.bytes(size))",
                                      explanation: "Open Messages > Settings > General and set Keep messages to 1 Year, or review large attachments in System Settings > General > Storage > Messages.",
                                      category: .tips, safeness: .info, icon: "message",
                                      items: [CleanupItem(path: messages, title: "Messages attachments", size: size)]))
            }
        }
        return out
    }

    // MARK: helpers

    /// When a file was last opened, from Spotlight. Falls back to the modification date.
    public static func lastUsed(_ path: String) -> Date? {
        if let item = MDItemCreate(kCFAllocatorDefault, path as CFString),
           let d = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date {
            return d
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        return attrs?[.modificationDate] as? Date
    }

    static func friendlyName(_ bundleLike: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleLike) {
            return FileManager.default.displayName(atPath: url.path)
        }
        return bundleLike
    }
}
