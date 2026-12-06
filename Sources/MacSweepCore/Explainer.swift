import Foundation
import AppKit

/// Plain English answer to "what is this, who uses it, can I delete it?" for any file or folder.
public struct Explanation: Sendable, Hashable {
    public enum Verdict: String, Sendable {
        case safe = "Safe to delete"
        case careful = "Delete with care"
        case keep = "Keep"
        case unknown = "Unknown"
    }

    public var verdict: Verdict
    /// One short line shown right next to the item.
    public var summary: String
    public var whatItIs: String
    public var ifDeleted: String
    public var advice: String
    public var usedBy: [AppRef] = []
    /// True when this came from Claude rather than the built in guide.
    public var fromAI = false
}

public struct AppRef: Sendable, Hashable, Identifiable {
    public var id: String { bundleID ?? name }
    public let name: String
    public let bundleID: String?
    public let path: String?
    public var installed: Bool { path != nil }
    public var running: Bool {
        guard let bundleID else { return false }
        return !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }
    public var status: String { running ? "Open now" : (installed ? "Installed" : "No longer installed") }
}

/// Knows which apps are installed, to connect folders like "com.google.Chrome" to "Google Chrome".
public enum AppCatalog {
    private static let lock = NSLock()
    private static var cache: (byID: [String: String], byName: [String: String])?

    /// bundle id -> app path, lowercased app name -> app path
    static var catalog: (byID: [String: String], byName: [String: String]) {
        lock.lock(); defer { lock.unlock() }
        if let c = cache { return c }
        var byID: [String: String] = [:], byName: [String: String] = [:]
        let folders = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
                       NSHomeDirectory() + "/Applications"]
        for f in folders {
            for n in (try? FileManager.default.contentsOfDirectory(atPath: f)) ?? [] where n.hasSuffix(".app") {
                let p = f + "/" + n
                if let id = Bundle(path: p)?.bundleIdentifier { byID[id.lowercased()] = p }
                byName[(n as NSString).deletingPathExtension.lowercased()] = p
            }
        }
        cache = (byID, byName)
        return cache!
    }

    public static func refresh() { lock.withLock { cache = nil } }

    static func displayName(_ appPath: String) -> String {
        FileManager.default.displayName(atPath: appPath).replacingOccurrences(of: ".app", with: "")
    }

    static func looksLikeBundleID(_ s: String) -> Bool {
        let parts = s.split(separator: ".")
        return parts.count >= 3 && parts.allSatisfy { !$0.isEmpty && !$0.contains(" ") } && s.first!.isLetter
    }

    /// Find the app behind a folder or file name such as "com.google.Chrome", "com.google.Chrome.helper.plist" or "Slack".
    public static func owner(of component: String) -> AppRef? {
        var name = component
        for ext in [".plist", ".savedState", ".binarycookies"] where name.hasSuffix(ext) { name = String(name.dropLast(ext.count)) }
        let c = catalog
        if looksLikeBundleID(name) {
            var parts = name.split(separator: ".").map(String.init)
            // com.google.Chrome.helper -> com.google.Chrome -> stop at two parts
            while parts.count >= 2 {
                let id = parts.joined(separator: ".")
                if let p = c.byID[id.lowercased()] ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.path {
                    return AppRef(name: displayName(p), bundleID: id, path: p)
                }
                if parts.count == 2 { break }
                parts.removeLast()
            }
            // Not installed: make a readable name from the id (com.spotify.client -> Spotify)
            let guess = name.split(separator: ".").dropFirst().first.map { String($0).capitalized } ?? name
            return AppRef(name: guess, bundleID: name, path: nil)
        }
        if let p = c.byName[name.lowercased()] {
            return AppRef(name: displayName(p), bundleID: Bundle(path: p)?.bundleIdentifier, path: p)
        }
        return nil
    }

    /// Installed apps whose bundle id mentions a company, e.g. "google" -> Chrome, Drive.
    static func apps(fromCompany word: String) -> [AppRef] {
        let w = word.lowercased()
        return catalog.byID.filter { $0.key.split(separator: ".").contains { $0 == w } }
            .map { AppRef(name: displayName($0.value), bundleID: $0.key, path: $0.value) }
            .sorted { $0.name < $1.name }
    }
}

public enum Explainer {
    static var home: String { NSHomeDirectory() }

    public static func explain(path rawPath: String, isDirectory: Bool) -> Explanation {
        let path = Safety.normalized(rawPath)
        if let saved = AIExplainer.cached(path) { return saved }
        let h = home
        let name = (path as NSString).lastPathComponent
        let lower = name.lowercased()
        let ext = (lower as NSString).pathExtension

        // MARK: Library folders, matched by place
        if let rest = after(path, h + "/Library/Caches/") {
            let first = String(rest.split(separator: "/").first ?? "")
            return cache(owner: AppCatalog.owner(of: first), folder: first)
        }
        if let rest = after(path, h + "/Library/Logs/") {
            let owner = AppCatalog.owner(of: String(rest.split(separator: "/").first ?? ""))
            return Explanation(verdict: .safe, summary: "Log files\(by(owner)): records for troubleshooting",
                               whatItIs: "Diary like records an app writes about what it is doing, used when something goes wrong.",
                               ifDeleted: "Nothing changes for you. The app starts new logs.",
                               advice: "Safe to delete.", usedBy: list(owner))
        }
        if path.hasPrefix(h + "/Library/Application Support/MobileSync") {
            return Explanation(verdict: .careful, summary: "iPhone and iPad backups made by Finder",
                               whatItIs: "Full backups of your devices, saved when you synced or backed them up to this Mac.",
                               ifDeleted: "That backup is gone. Your device itself is not affected.",
                               advice: "Delete backups of devices you no longer own, or old ones if you use iCloud Backup. Keep the latest one otherwise.")
        }
        if path.hasPrefix(h + "/Library/Application Support/Adobe/Common/Media Cache") || path.hasPrefix(h + "/Library/Application Support/Adobe/Common/Peak Files") {
            return Explanation(verdict: .safe, summary: "Premiere and After Effects preview cache",
                               whatItIs: "Audio and video preview files Adobe apps make when you import media.",
                               ifDeleted: "Adobe rebuilds them the next time you open a project; the first playback may be slower.",
                               advice: "Safe to delete while Adobe apps are closed.",
                               usedBy: AppCatalog.apps(fromCompany: "adobe"))
        }
        if let rest = after(path, h + "/Library/Application Support/") {
            let first = String(rest.split(separator: "/").first ?? "")
            return appData(owner: AppCatalog.owner(of: first) ?? companyRef(first), folder: first, kind: "app data")
        }
        if let rest = after(path, h + "/Library/Containers/") {
            let first = String(rest.split(separator: "/").first ?? "")
            return appData(owner: AppCatalog.owner(of: first), folder: first, kind: "private storage")
        }
        if let rest = after(path, h + "/Library/Group Containers/") {
            let first = String(rest.split(separator: "/").first ?? "")
            let company = first.split(separator: ".").dropFirst().first.map(String.init) ?? first
            let apps = AppCatalog.apps(fromCompany: company)
            return Explanation(verdict: .keep, summary: "Shared data for a family of apps (\(company))",
                               whatItIs: "Data that several related apps share, such as documents, accounts and settings.",
                               ifDeleted: "Those apps may lose settings, signed in accounts or local documents.",
                               advice: "Keep, unless every app from this family is uninstalled.", usedBy: apps)
        }
        if let rest = after(path, h + "/Library/Preferences/") {
            let owner = AppCatalog.owner(of: rest)
            return Explanation(verdict: owner?.installed == false ? .safe : .keep,
                               summary: "Settings file\(by(owner))",
                               whatItIs: "A tiny file holding an app's preferences.",
                               ifDeleted: "The app forgets its settings and starts fresh.",
                               advice: owner?.installed == false ? "The app is gone, so this leftover is safe to delete." : "Keep. It is tiny and deleting it only resets the app.",
                               usedBy: list(owner))
        }
        if path.hasPrefix(h + "/Library/Mobile Documents") {
            return Explanation(verdict: .keep, summary: "iCloud Drive: your files synced with iCloud",
                               whatItIs: "Your iCloud Drive folders and app documents kept in iCloud.",
                               ifDeleted: "Deleting here deletes from iCloud on all your devices.",
                               advice: "Keep. To save space without deleting, turn on Optimize Mac Storage in iCloud settings, or right click a file in Finder and choose Remove Download.")
        }
        if let rest = after(path, h + "/Library/CloudStorage/") {
            let service = rest.split(separator: "/").first.map { String($0).split(separator: "-").first.map(String.init) ?? "" } ?? "cloud"
            return Explanation(verdict: .keep, summary: "\(service) synced folder",
                               whatItIs: "Files synced with \(service).",
                               ifDeleted: "Deleting here deletes from \(service) everywhere.",
                               advice: "Keep. In Finder, right click big files and choose Remove Download to free space while keeping them online.",
                               usedBy: AppCatalog.apps(fromCompany: service.lowercased()))
        }
        if path.hasPrefix(h + "/Library/Mail") {
            return Explanation(verdict: .keep, summary: "Your email stored by the Mail app",
                               whatItIs: "Copies of your emails and attachments kept by Mail.",
                               ifDeleted: "Mail would have to download everything again, and emails stored only on this Mac would be lost.",
                               advice: "Keep. Delete big old emails inside Mail instead.")
        }
        if path.hasPrefix(h + "/Library/Messages") {
            return Explanation(verdict: .keep, summary: "Your Messages history and attachments",
                               whatItIs: "Texts, photos and videos from the Messages app.",
                               ifDeleted: "Conversations or attachments would be lost.",
                               advice: "Keep. In Messages > Settings set Keep messages to 1 Year to trim it safely.")
        }
        if path.hasPrefix(h + "/Library/Developer/Xcode/DerivedData") {
            return Explanation(verdict: .safe, summary: "Xcode build files, rebuilt automatically",
                               whatItIs: "Temporary output from building apps in Xcode.",
                               ifDeleted: "The next build takes a bit longer.",
                               advice: "Safe to delete.", usedBy: AppCatalog.apps(fromCompany: "dt"))
        }
        if path.contains("/Library/Developer/Xcode/") && lower.hasSuffix("devicesupport") || path.contains("DeviceSupport/") {
            return Explanation(verdict: .safe, summary: "Debug files for phones you connected to Xcode",
                               whatItIs: "Copied from each iPhone or iPad version you plugged in while developing.",
                               ifDeleted: "Xcode copies them again next time you connect that device.",
                               advice: "Safe to delete, especially for old iOS versions.")
        }
        if path.hasPrefix(h + "/Library/Developer/CoreSimulator") {
            return Explanation(verdict: .careful, summary: "iPhone Simulator devices and data",
                               whatItIs: "Virtual iPhones and iPads used by Xcode for testing.",
                               ifDeleted: "Simulators lose their installed test apps and data.",
                               advice: "Better removed from Xcode (Window > Devices and Simulators). Caches inside are safe to delete.")
        }

        // MARK: home folder places
        if path == h + "/.Trash" || path.hasPrefix(h + "/.Trash/") {
            return Explanation(verdict: .safe, summary: "Things you already deleted",
                               whatItIs: "The Trash. Files stay here until it is emptied.",
                               ifDeleted: "Emptying it removes them for good.",
                               advice: "Empty it once you are sure you do not need anything in it.")
        }
        if let known = devFolder(path) { return known }
        if lower == "node_modules" {
            return Explanation(verdict: .safe, summary: "Downloaded code libraries for a coding project",
                               whatItIs: "Packages a JavaScript project downloaded with npm.",
                               ifDeleted: "Running npm install in the project downloads them again.",
                               advice: "Safe to delete for projects you are not working on.")
        }
        if ext == "photoslibrary" {
            return Explanation(verdict: .keep, summary: "Your Photos library",
                               whatItIs: "All photos and videos in the Photos app.",
                               ifDeleted: "Your photos would be lost unless they are in iCloud.",
                               advice: "Keep. Turn on Photos > Settings > iCloud > Optimize Mac Storage to save space.",
                               usedBy: [AppCatalog.owner(of: "com.apple.Photos")].compactMap { $0 })
        }
        if ext == "fcpbundle" {
            return Explanation(verdict: .keep, summary: "Final Cut Pro library: your edits and media",
                               whatItIs: "A Final Cut library with your projects, imported media and render files.",
                               ifDeleted: "Projects in it would be lost.",
                               advice: "Keep. To save space, delete its render files from the Cleanup screen, or move old libraries to an external drive.",
                               usedBy: [AppCatalog.owner(of: "com.apple.FinalCut")].compactMap { $0 })
        }
        if lower == "render files" || lower == "transcoded media" || lower == "cacheclip" || lower == "optimizedmedia" || lower == "proxymedia" {
            return Explanation(verdict: .safe, summary: "Video editing render or proxy files",
                               whatItIs: "Files your video editor made to play your timeline smoothly.",
                               ifDeleted: "The editor rebuilds them when needed. Close the editor before deleting.",
                               advice: "Safe to delete for projects you are not editing right now.")
        }
        if ext == "app" {
            let owner = AppCatalog.owner(of: name.replacingOccurrences(of: ".app", with: ""))
            return Explanation(verdict: .careful, summary: "The app \(name.replacingOccurrences(of: ".app", with: ""))",
                               whatItIs: "An application.",
                               ifDeleted: "The app is removed. Use the Apps screen to also remove its leftovers.",
                               advice: "Delete only if you no longer use it.", usedBy: list(owner))
        }

        // MARK: system places
        if path.hasPrefix("/System") || path.hasPrefix("/usr") || path.hasPrefix("/bin") || path.hasPrefix("/sbin") {
            return Explanation(verdict: .keep, summary: "Part of macOS", whatItIs: "Files macOS needs to run.",
                               ifDeleted: "macOS protects these; it would not let you anyway.", advice: "Keep.")
        }
        if path.hasPrefix("/private/var/vm") {
            return Explanation(verdict: .keep, summary: "Memory swap and sleep image, managed by macOS",
                               whatItIs: "Used when your Mac runs out of memory or goes to sleep.",
                               ifDeleted: "Not possible; macOS manages it and shrinks it after a restart.", advice: "Keep. Restarting your Mac shrinks it.")
        }
        if path.hasPrefix("/private/var/folders") || path.hasPrefix("/private/tmp") {
            return Explanation(verdict: .keep, summary: "Temporary files managed by macOS",
                               whatItIs: "Short term files apps and macOS create while working.",
                               ifDeleted: "Could make running apps misbehave. macOS clears them on its own.", advice: "Keep. Restarting clears most of it.")
        }
        if path.hasPrefix("/Library/") || path == "/Library" {
            return Explanation(verdict: .keep, summary: "Shared settings and support files for all users",
                               whatItIs: "Files installed by apps and drivers for everyone on this Mac.",
                               ifDeleted: "Apps, printers or plugins could stop working.", advice: "Keep, unless you know exactly what it belongs to.")
        }
        if path == h + "/Library" {
            return Explanation(verdict: .keep, summary: "Settings and data for all your apps",
                               whatItIs: "Hidden folder where apps keep their settings, caches and data.",
                               ifDeleted: "Apps would lose everything.", advice: "Keep. Use the Cleanup screen to remove the safe parts.")
        }

        // MARK: by file type
        if !isDirectory, let byType = fileType(ext, name: lower) { return byType }

        // MARK: user folders
        for (folder, text) in [("Desktop", "Files on your Desktop"), ("Documents", "Your documents"), ("Downloads", "Things you downloaded"),
                               ("Movies", "Your videos and video projects"), ("Music", "Your music and audio projects"), ("Pictures", "Your pictures and photo library")]
        where path == h + "/" + folder {
            return Explanation(verdict: .keep, summary: text, whatItIs: text + ".", ifDeleted: "Your files would be lost.",
                               advice: "Keep the folder. Open it to look at what is inside.")
        }
        if path.hasPrefix(h + "/") && !path.hasPrefix(h + "/Library") && !name.hasPrefix(".") {
            return Explanation(verdict: .careful, summary: isDirectory ? "A folder of your own files" : "One of your files",
                               whatItIs: "Something you or an app saved in your personal folders.",
                               ifDeleted: "It goes to the Trash, so you can still restore it.",
                               advice: "Delete only if you know you do not need it.")
        }
        return Explanation(verdict: .unknown, summary: "Not in MacSweep's guide yet",
                           whatItIs: "MacSweep does not recognize this item.", ifDeleted: "Unknown.",
                           advice: "Leave it unless you know what it is. Use Ask Claude for an explanation.")
    }

    // MARK: helpers

    static func after(_ path: String, _ prefix: String) -> String? {
        path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : nil
    }

    static func by(_ owner: AppRef?) -> String { owner.map { " for \($0.name)" } ?? "" }
    static func list(_ owner: AppRef?) -> [AppRef] { owner.map { [$0] } ?? [] }

    static func companyRef(_ folder: String) -> AppRef? {
        let apps = AppCatalog.apps(fromCompany: folder)
        return apps.count == 1 ? apps[0] : nil
    }

    static func cache(owner: AppRef?, folder: String) -> Explanation {
        if let o = owner, !o.installed {
            return Explanation(verdict: .safe, summary: "Leftover cache from \(o.name), which is no longer installed",
                               whatItIs: "Temporary files from an app you removed.",
                               ifDeleted: "Nothing. The app is gone.", advice: "Safe to delete.", usedBy: [o])
        }
        let who = owner?.name ?? (folder.isEmpty ? "apps" : folder)
        return Explanation(verdict: .safe, summary: "Cache for \(who): temporary files it rebuilds",
                           whatItIs: "Copies \(who) keeps so it can load faster, like downloaded images or previews.",
                           ifDeleted: "\(who) rebuilds what it needs. It may feel a little slower the first time.",
                           advice: owner?.running == true ? "Safe to delete. Quitting \(who) first is best." : "Safe to delete.",
                           usedBy: list(owner))
    }

    static func appData(owner: AppRef?, folder: String, kind: String) -> Explanation {
        if let o = owner, !o.installed {
            return Explanation(verdict: .safe, summary: "Leftover \(kind) from \(o.name), which is no longer installed",
                               whatItIs: "Data from an app that was removed from this Mac.",
                               ifDeleted: "Nothing, unless you plan to reinstall \(o.name) and want its old settings back.",
                               advice: "Safe to delete if you will not reinstall it.", usedBy: [o])
        }
        let who = owner?.name ?? folder
        return Explanation(verdict: .careful, summary: "\(who) \(kind): its settings, accounts and saved data",
                           whatItIs: "Where \(who) keeps the things it needs: settings, signed in accounts, downloaded content, sometimes your documents.",
                           ifDeleted: "\(who) may forget settings, sign you out or lose content stored only here.",
                           advice: "Keep while you use \(who). Look inside for big caches or downloads instead.",
                           usedBy: list(owner))
    }

    static func devFolder(_ path: String) -> Explanation? {
        let h = home
        let table: [(String, String, String, String, Explanation.Verdict, String)] = [
            // (path, summary, what, if deleted, verdict, company/app word for "used by")
            ("/.npm", "npm downloads cache for coding tools", "Copies of code libraries downloaded by tools built on Node.js, such as Claude Code and Codex.", "They download again when needed. Your tools keep working.", .safe, "npm"),
            ("/.cache/huggingface", "AI models downloaded by AI tools", "AI models that apps or scripts downloaded to run AI on this Mac.", "The tool that uses them downloads them again (slowly) next time.", .careful, "huggingface"),
            ("/.cache/pip", "Python package downloads", "Python packages kept after installing.", "Nothing breaks; they download again if needed.", .safe, "python"),
            ("/.cache", "Caches from command line tools", "Temporary downloads from various developer tools.", "Usually nothing; tools download again.", .careful, ""),
            ("/.ollama", "Ollama AI models", "Large AI models for the Ollama app.", "You would need to download a model again to use it.", .careful, "ollama"),
            ("/.docker", "Docker settings", "Settings and plugins for Docker.", "Docker loses its settings.", .keep, "docker"),
            ("/.vscode", "VS Code extensions and settings", "Add ons you installed in Visual Studio Code.", "VS Code loses its extensions.", .keep, "microsoft"),
            ("/.cursor", "Cursor editor extensions and settings", "Add ons and settings for the Cursor editor.", "Cursor loses its extensions.", .keep, "cursor"),
            ("/.antigravity", "Antigravity editor extensions and settings", "Add ons and settings for the Antigravity editor.", "Antigravity loses its extensions.", .keep, "antigravity"),
            ("/.gemini", "Gemini tools settings", "Settings and data for Google's Gemini tools, used by Antigravity.", "Those tools lose their settings.", .keep, "google"),
            ("/.claude", "Claude Code settings and history", "Your Claude Code settings, memory and conversation history.", "Claude Code loses its history and settings.", .keep, "claude"),
            ("/.codex", "Codex settings and history", "Settings and session history for OpenAI Codex.", "Codex loses its history and settings.", .keep, "openai"),
            ("/.dotnet", ".NET developer tools", "Microsoft's .NET programming tools and packages.", "Apps or projects built with .NET may stop working until reinstalled.", .careful, "microsoft"),
            ("/.nuget", ".NET package cache", "Code libraries downloaded for .NET projects.", "They download again when needed.", .safe, "microsoft"),
            ("/.bun", "Bun JavaScript tools", "The Bun runtime and its downloaded packages.", "Projects using Bun need it reinstalled.", .careful, ""),
            ("/.deno", "Deno JavaScript tools", "The Deno runtime and its cache.", "Deno downloads its cache again.", .careful, ""),
            ("/.pyenv", "Python versions", "Different versions of Python installed for coding.", "Projects using them stop working until reinstalled.", .careful, ""),
            ("/.lmstudio", "LM Studio AI models", "Large AI models for the LM Studio app.", "You would need to download a model again to use it.", .careful, "lmstudio"),
            ("/.nvm", "Node.js versions", "Different versions of Node.js installed for coding.", "Coding tools that need Node.js may stop working.", .careful, ""),
            ("/.rustup", "Rust programming tools", "The Rust compiler and its tools.", "Rust projects stop building until reinstalled.", .careful, ""),
            ("/.cargo", "Rust packages", "Downloaded Rust libraries and tools.", "They download again when needed.", .careful, ""),
            ("/.gradle", "Gradle build cache (Android/Java)", "Build files and libraries for Android and Java.", "Rebuilt automatically.", .safe, ""),
            ("/.m2", "Maven libraries (Java)", "Java libraries.", "They download again when needed.", .safe, ""),
            ("/.android", "Android development data", "Emulator and SDK settings for Android development.", "Android emulators may need setting up again.", .careful, "google"),
            ("/.local", "Command line tools and their data", "Programs and data installed by command line tools (Claude Code lives here on some Macs).", "Those tools may stop working.", .keep, ""),
            ("/.conda", "Python environments (Conda)", "Python setups for data and AI projects.", "Projects using them stop working until recreated.", .careful, ""),
            ("/anaconda3", "Anaconda Python", "A Python distribution for data and AI work.", "Python projects using it stop working.", .careful, ""),
            ("/miniconda3", "Miniconda Python", "A Python distribution for data and AI work.", "Python projects using it stop working.", .careful, ""),
            ("/Library/pnpm", "pnpm downloads cache", "Code libraries for web projects.", "They download again when needed.", .safe, ""),
            ("/.yarn", "Yarn downloads cache", "Code libraries for web projects.", "They download again when needed.", .safe, ""),
        ]
        for (rel, summary, what, deleted, verdict, word) in table {
            let base = h + rel
            guard path == base || path.hasPrefix(base + "/") else { continue }
            let used = word.isEmpty ? [] : AppCatalog.apps(fromCompany: word)
            let advice: String
            switch verdict {
            case .safe: advice = "Safe to delete. It only costs a re-download later."
            case .careful: advice = "Delete only if you no longer use the tools that need it."
            default: advice = "Keep."
            }
            return Explanation(verdict: verdict, summary: summary, whatItIs: what, ifDeleted: deleted, advice: advice, usedBy: used)
        }
        return nil
    }

    static func fileType(_ ext: String, name: String) -> Explanation? {
        func e(_ v: Explanation.Verdict, _ s: String, _ w: String, _ d: String, _ a: String) -> Explanation {
            Explanation(verdict: v, summary: s, whatItIs: w, ifDeleted: d, advice: a)
        }
        switch ext {
        case "dmg", "pkg", "mpkg", "xip":
            return e(.safe, "App installer", "A file used to install an app.", "Nothing, if the app is already installed. You can download it again.", "Safe to delete once the app is installed.")
        case "ipsw":
            return e(.safe, "iPhone or iPad software update", "A system update Finder downloaded for a device.", "Finder downloads it again if needed.", "Safe to delete.")
        case "iso", "img":
            return e(.careful, "Disk image", "A copy of a disk, often an installer or operating system.", "You would need to download it again.", "Safe to delete if you no longer need it.")
        case "zip", "rar", "7z", "tar", "gz", "tgz":
            return e(.careful, "Compressed archive", "A packed file, often a download.", "Lost unless you already unpacked it.", "Safe to delete if you already opened it and kept what was inside.")
        case "mov", "mp4", "m4v", "mkv", "avi", "mxf", "braw", "r3d", "webm":
            return e(.careful, "Video file", "A video: footage, an export or a recording.", "The video is gone (after emptying the Trash).", "Delete only if you have another copy or no longer need it. Old exports are often safe to remove.")
        case "wav", "aif", "aiff", "mp3", "m4a", "flac":
            return e(.careful, "Audio file", "Music, a voiceover or a recording.", "The audio is gone.", "Delete only if you have another copy.")
        case "vmdk", "vdi", "qcow2", "utm", "pvm", "vmwarevm", "sparsebundle", "sparseimage":
            return e(.careful, "Virtual machine or disk", "A computer inside your computer, or a disk image.", "Everything inside it is lost.", "Delete only if you no longer use it.")
        case "psd", "ai", "prproj", "aep", "drp", "fcpxml", "blend", "sketch":
            return e(.careful, "Creative project file", "A project from a design or video app.", "The project is lost.", "Keep unless the project is finished and backed up.")
        default:
            return nil
        }
    }
}
