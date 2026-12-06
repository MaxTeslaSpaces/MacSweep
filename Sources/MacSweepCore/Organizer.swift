import Foundation

/// Tidies a messy folder (Desktop, Downloads, Documents) by sorting the loose files in it into sensible folders.
/// Only files sitting directly in the chosen folder are moved; existing subfolders are never touched.
/// Every run is written to a journal so it can be undone exactly.
public enum Organizer {
    public enum Scheme: String, CaseIterable, Identifiable, Sendable {
        case byKind = "By kind"
        case byKindAndYear = "By kind, then year"
        case byDate = "By year and month"
        public var id: String { rawValue }
        public var explanation: String {
            switch self {
            case .byKind: return "PDFs together, images together, videos together, and so on."
            case .byKindAndYear: return "Like By kind, with a folder per year inside each one. Good for folders with years of files."
            case .byDate: return "One folder per year, with a folder per month inside. Good for photos and recordings."
            }
        }
    }

    public struct Move: Identifiable, Hashable, Sendable {
        public var id: String { source }
        public let source: String
        public let destination: String
        public let group: String
        public let size: Int64
        public var name: String { (source as NSString).lastPathComponent }
    }

    public struct Plan: Sendable {
        public let folder: String
        public let scheme: Scheme
        public var moves: [Move]
        public var groups: [Group] {
            Dictionary(grouping: moves, by: \.group)
                .map { Group(name: $0.key, moves: $0.value.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) }
                .sorted { $0.moves.count > $1.moves.count }
        }
    }

    public struct Group: Identifiable, Sendable {
        public var id: String { name }
        public let name: String
        public let moves: [Move]
    }

    public struct HistoryEntry: Identifiable, Sendable {
        public var id: URL { url }
        public let url: URL
        public let journal: Journal
    }

    public struct Journal: Codable, Sendable {
        public let date: Date
        public let folder: String
        public var moves: [[String]]          // [from, to]
        public var createdFolders: [String]
    }

    // MARK: categories

    struct Rule { let folder: String; let test: (String, String) -> Bool }   // (lowercased name, ext)

    static let extGroups: [(String, Set<String>)] = [
        ("PDFs", ["pdf"]),
        ("Documents", ["doc", "docx", "pages", "rtf", "rtfd", "txt", "md", "odt", "tex"]),
        ("Spreadsheets", ["xls", "xlsx", "numbers", "csv", "tsv", "ods"]),
        ("Presentations", ["ppt", "pptx", "key", "odp"]),
        ("Images", ["jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "tif", "tiff", "bmp", "svg", "raw", "cr2", "cr3", "nef", "arw", "dng", "avif"]),
        ("Videos", ["mov", "mp4", "m4v", "avi", "mkv", "webm", "mxf", "braw", "r3d", "srt", "vtt"]),
        ("Audio", ["mp3", "wav", "aif", "aiff", "m4a", "flac", "aac", "ogg", "caf"]),
        ("Design and Project Files", ["psd", "ai", "sketch", "fig", "xd", "afdesign", "afphoto", "prproj", "aep", "fcpxml", "drp", "blend", "indd", "procreate"]),
        ("Archives", ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz"]),
        ("Installers", ["dmg", "pkg", "mpkg", "iso", "xip"]),
        ("Apps", ["app"]),
        ("Code", ["swift", "py", "js", "ts", "tsx", "jsx", "html", "css", "json", "yaml", "yml", "sh", "ipynb", "java", "kt", "c", "cpp", "h", "rb", "go", "rs", "sql", "xml"]),
        ("Fonts", ["ttf", "otf", "woff", "woff2"]),
        ("Books", ["epub", "mobi", "azw3", "ibooks"]),
        ("Email and Calendar", ["eml", "emlx", "ics", "vcf", "msg"]),
    ]

    static let nameRules: [Rule] = [
        Rule(folder: "Screenshots") { n, _ in
            n.hasPrefix("screenshot") || n.hasPrefix("screen shot") || n.hasPrefix("cleanshot") || n.hasPrefix("screen recording") || n.hasPrefix("simulator screen")
        },
        Rule(folder: "Invoices and Receipts") { n, e in
            ["pdf", "png", "jpg", "jpeg", "heic", "html"].contains(e) &&
            ["invoice", "receipt", "bill ", "billing", "order confirmation", "payment"].contains { n.contains($0) }
        },
        Rule(folder: "Statements") { n, e in
            e == "pdf" && ["statement", "estatement", "bank"].contains { n.contains($0) }
        },
        Rule(folder: "Tax Documents") { n, _ in
            ["w-2", "w2 ", "1099", "1040", "tax return", "taxes"].contains { n.contains($0) }
        },
        Rule(folder: "Resumes") { n, _ in n.contains("resume") || n.contains("résumé") || n.contains(" cv") || n.hasPrefix("cv") },
    ]

    public static func category(for name: String) -> String {
        let lower = name.lowercased()
        let ext = (lower as NSString).pathExtension
        if let r = nameRules.first(where: { $0.test(lower, ext) }) { return r.folder }
        return extGroups.first { $0.1.contains(ext) }?.0 ?? "Other"
    }

    static let allGroupNames: Set<String> = Set(extGroups.map(\.0) + nameRules.map(\.folder) + ["Other"])

    // MARK: planning

    public static func canOrganize(_ folder: String) -> Bool {
        let p = Safety.normalized(folder)
        let home = NSHomeDirectory()
        if p == home || p.hasPrefix(home + "/Library") || p.hasPrefix(home + "/.") { return false }
        return p.hasPrefix(home + "/") || (p.hasPrefix("/Volumes/") && p.split(separator: "/").count >= 2)
    }

    public static func plan(folder: String, scheme: Scheme) -> Plan {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: folder)) ?? []
        let cal = Calendar.current
        let monthFmt = DateFormatter()
        monthFmt.dateFormat = "MM MMMM"
        var moves: [Move] = []
        var taken = Set<String>()

        for name in names where !name.hasPrefix(".") && name != "Icon\r" {
            let src = folder + "/" + name
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: src, isDirectory: &isDir) else { continue }
            let isPackage = isDir.boolValue && DiskScanner.isPackageName(name)
            if isDir.boolValue && !isPackage { continue }   // leave existing folders alone

            let attrs = try? fm.attributesOfItem(atPath: src)
            let date = (attrs?[.creationDate] as? Date) ?? (attrs?[.modificationDate] as? Date) ?? Date()
            let year = String(cal.component(.year, from: date))
            let kind = category(for: name)

            let group: String
            let sub: String
            switch scheme {
            case .byKind: group = kind; sub = kind
            case .byKindAndYear: group = kind; sub = kind + "/" + year
            case .byDate: group = year; sub = year + "/" + monthFmt.string(from: date)
            }
            var dest = folder + "/" + sub + "/" + name
            dest = uniquePath(dest, taken: &taken)
            let size = isPackage ? DiskScanner.size(of: src).bytes : Int64((attrs?[.size] as? NSNumber)?.int64Value ?? 0)
            moves.append(Move(source: src, destination: dest, group: group, size: size))
        }
        return Plan(folder: folder, scheme: scheme, moves: moves)
    }

    static func uniquePath(_ path: String, taken: inout Set<String>) -> String {
        let fm = FileManager.default
        var candidate = path
        let dir = (path as NSString).deletingLastPathComponent
        let base = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let ext = (path as NSString).pathExtension
        var n = 2
        while fm.fileExists(atPath: candidate) || taken.contains(candidate) {
            candidate = dir + "/" + base + " \(n)" + (ext.isEmpty ? "" : "." + ext)
            n += 1
        }
        taken.insert(candidate)
        return candidate
    }

    // MARK: doing and undoing

    public static var journalFolder: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacSweep/Organize", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    @discardableResult
    public static func apply(_ plan: Plan, only selected: Set<String>? = nil) -> (moved: Int, failures: [(String, String)], journal: Journal) {
        let fm = FileManager.default
        var journal = Journal(date: Date(), folder: plan.folder, moves: [], createdFolders: [])
        var failures: [(String, String)] = []
        for m in plan.moves where selected?.contains(m.source) ?? true {
            let dir = (m.destination as NSString).deletingLastPathComponent
            if !fm.fileExists(atPath: dir) {
                do {
                    // remember each folder level we create, so undo can remove them again
                    var chain: [String] = []
                    var d = dir
                    while !fm.fileExists(atPath: d) && d.count > plan.folder.count { chain.insert(d, at: 0); d = (d as NSString).deletingLastPathComponent }
                    try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
                    journal.createdFolders.append(contentsOf: chain)
                } catch { failures.append((m.source, error.localizedDescription)); continue }
            }
            do {
                try fm.moveItem(atPath: m.source, toPath: m.destination)
                journal.moves.append([m.source, m.destination])
            } catch {
                failures.append((m.source, error.localizedDescription))
            }
        }
        save(journal)
        Log.record("Organized \(journal.moves.count) files in \(plan.folder)")
        return (journal.moves.count, failures, journal)
    }

    static func save(_ j: Journal) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = .prettyPrinted
        let name = "organize-\(Int(j.date.timeIntervalSince1970)).json"
        try? enc.encode(j).write(to: journalFolder.appendingPathComponent(name))
    }

    /// Past organize runs, newest first, that can still be undone.
    public static func history() -> [HistoryEntry] {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(at: journalFolder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { u in (try? Data(contentsOf: u)).flatMap { try? dec.decode(Journal.self, from: $0) }.map { HistoryEntry(url: u, journal: $0) } }
            .sorted { $0.journal.date > $1.journal.date }
    }

    /// Put every file back where it was and remove the folders the run created (if they are empty).
    public static func undo(_ url: URL, _ j: Journal) -> (restored: Int, failures: [(String, String)]) {
        let fm = FileManager.default
        var restored = 0
        var failures: [(String, String)] = []
        for pair in j.moves.reversed() where pair.count == 2 {
            let (from, to) = (pair[0], pair[1])
            guard fm.fileExists(atPath: to) else { failures.append((to, "No longer there")); continue }
            guard !fm.fileExists(atPath: from) else { failures.append((from, "Something else now has this name")); continue }
            do { try fm.moveItem(atPath: to, toPath: from); restored += 1 }
            catch { failures.append((to, error.localizedDescription)) }
        }
        for d in j.createdFolders.sorted(by: { $0.count > $1.count }) {
            let items = ((try? fm.contentsOfDirectory(atPath: d)) ?? []).filter { $0 != ".DS_Store" }
            if items.isEmpty { try? fm.removeItem(atPath: d) }
        }
        try? fm.removeItem(at: url)
        Log.record("Undid organize of \(j.folder): \(restored) files restored")
        return (restored, failures)
    }
}
