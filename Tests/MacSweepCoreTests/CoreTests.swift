import XCTest
@testable import MacSweepCore

final class CoreTests: XCTestCase {
    var dir: String!

    override func setUpWithError() throws {
        dir = NSTemporaryDirectory() + "macsweep-test-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir + "/a/b", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: dir + "/Photos.app/Contents", withIntermediateDirectories: true)
        let big = Data((0..<2_000_000).map { UInt8($0 % 251) })
        try big.write(to: URL(fileURLWithPath: dir + "/a/big1.mov"))
        try big.write(to: URL(fileURLWithPath: dir + "/a/b/big1 copy.mov"))
        var other = big; other[1_000_000] = 7
        try other.write(to: URL(fileURLWithPath: dir + "/a/b/different.mov"))
        try big.write(to: URL(fileURLWithPath: dir + "/Photos.app/Contents/inside.bin"))
        for i in 0..<50 { try Data(repeating: 1, count: 100).write(to: URL(fileURLWithPath: dir + "/a/small\(i).txt")) }
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: dir) }

    func testScanTree() {
        let root = DiskScanner.scan(root: dir, progress: ScanProgress())
        XCTAssertGreaterThan(root.size, 7_000_000)
        XCTAssertEqual(root.fileCount, 54)
        let files = root.allFiles(minSize: 1_000_000).map { ($0.path as NSString).lastPathComponent }.sorted()
        // The file inside the .app package is not exposed; the package is one item.
        XCTAssertEqual(files, ["Photos.app", "big1 copy.mov", "big1.mov", "different.mov"])
        let a = root.children.first { $0.name == "a" }!
        XCTAssertTrue(a.children.contains { $0.kind == .smallFiles && $0.fileCount == 50 })
        XCTAssertEqual(a.size, a.children.reduce(0) { $0 + $1.size } + (a.size - a.children.reduce(0) { $0 + $1.size }))
    }

    func testDuplicates() {
        let root = DiskScanner.scan(root: dir, progress: ScanProgress())
        let files = root.allFiles(minSize: 1).filter { $0.kind == .file }.map { (path: $0.path, size: $0.size, modified: $0.modified) }
        let groups = DuplicateFinder.find(files: files, minSize: 1, progress: DuplicateProgress())
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].files.count, 2)
        XCTAssertTrue(groups[0].keeper.hasSuffix("big1.mov"))
    }

    func testVersionCompare() {
        XCTAssertTrue(Updater.isNewer("1.10.0", than: "1.9.9"))
        XCTAssertTrue(Updater.isNewer("v0.2.0", than: "0.1.5"))
        XCTAssertFalse(Updater.isNewer("0.1.0", than: "0.1.0"))
        XCTAssertFalse(Updater.isNewer("0.1", than: "0.1.0"))
    }

    func testSafety() {
        let home = NSHomeDirectory()
        XCTAssertFalse(Safety.canRemove(home))
        XCTAssertFalse(Safety.canRemove(home + "/Documents"))
        XCTAssertFalse(Safety.canRemove("/System/Library/Foo"))
        XCTAssertFalse(Safety.canRemove("/Volumes/External"))
        XCTAssertFalse(Safety.canRemove(home + "/Library/Caches"))
        XCTAssertTrue(Safety.canRemove(home + "/Library/Caches/com.example"))
        XCTAssertTrue(Safety.canRemove("/System/Volumes/Data" + home + "/Downloads/x.dmg"))
        XCTAssertTrue(Safety.canRemove("/Applications/Foo.app"))
        XCTAssertFalse(Safety.canRemove("/Applications"))
    }

    func testOrganizeCategories() {
        XCTAssertEqual(Organizer.category(for: "Screenshot 2024-01-02 at 10.00.00.png"), "Screenshots")
        XCTAssertEqual(Organizer.category(for: "Invoice-1234.pdf"), "Invoices and Receipts")
        XCTAssertEqual(Organizer.category(for: "notes.PDF"), "PDFs")
        XCTAssertEqual(Organizer.category(for: "clip.MOV"), "Videos")
        XCTAssertEqual(Organizer.category(for: "Zoom.pkg"), "Installers")
        XCTAssertEqual(Organizer.category(for: "weird.xyz"), "Other")
    }

    func testOrganizeAndUndo() throws {
        let f = dir + "/messy"
        try FileManager.default.createDirectory(atPath: f + "/Existing Project", withIntermediateDirectories: true)
        for n in ["a.pdf", "b.jpg", "Screenshot 1.png", "c.mov"] {
            try Data("x".utf8).write(to: URL(fileURLWithPath: f + "/" + n))
        }
        let plan = Organizer.plan(folder: f, scheme: .byKind)
        XCTAssertEqual(plan.moves.count, 4)  // the existing folder is left alone
        let r = Organizer.apply(plan)
        XCTAssertEqual(r.moved, 4)
        XCTAssertTrue(FileManager.default.fileExists(atPath: f + "/PDFs/a.pdf"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: f + "/Screenshots/Screenshot 1.png"))
        let entry = Organizer.history().first { $0.journal.folder == f }!
        let u = Organizer.undo(entry.url, entry.journal)
        XCTAssertEqual(u.restored, 4)
        XCTAssertTrue(FileManager.default.fileExists(atPath: f + "/a.pdf"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: f + "/PDFs"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: f + "/Existing Project"))
    }

    func testCloneDetection() throws {
        let a = dir + "/a/big1.mov"
        let b = dir + "/clone.mov"
        XCTAssertEqual(clonefile(a, b, 0), 0)
        let ia = DuplicateFinder.cloneID(of: a), ib = DuplicateFinder.cloneID(of: b)
        print("clone ids", ia as Any, ib as Any, DuplicateFinder.cloneID(of: dir + "/a/b/big1 copy.mov") as Any)
        XCTAssertNotNil(ia)
        XCTAssertEqual(ia, ib)
        XCTAssertNotEqual(ia, DuplicateFinder.cloneID(of: dir + "/a/b/big1 copy.mov"))
    }
}

final class LookupTests: XCTestCase {
    func testFindAndUserContent() throws {
        let dir = NSTemporaryDirectory() + "macsweep-find-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir + "/x/y", withIntermediateDirectories: true)
        try Data(count: 2_000_000).write(to: URL(fileURLWithPath: dir + "/x/y/f.bin"))
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let root = DiskScanner.scan(root: dir, progress: ScanProgress())
        XCTAssertEqual(root.find(dir + "/x/y")?.name, "y")
        XCTAssertEqual(root.find(dir + "/x/y/f.bin")?.name, "f.bin")
        XCTAssertNil(root.find(dir + "/nope"))
        let h = NSHomeDirectory()
        XCTAssertTrue(Safety.isUserContent(h + "/Movies/a.mov"))
        XCTAssertFalse(Safety.isUserContent(h + "/Library/Caches/a"))
        XCTAssertFalse(Safety.isUserContent(h + "/.npm/a"))
        XCTAssertTrue(Safety.isUserContent("/System/Volumes/Data" + h + "/Desktop/a.png"))
    }
}

final class AppActivityTests: XCTestCase {
    func testActivityFromPreferencesWhenSpotlightHasNothing() throws {
        let bid = "com.macsweep.test.\(UUID().uuidString)"
        let pref = NSHomeDirectory() + "/Library/Preferences/\(bid).plist"
        try FileManager.default.createDirectory(atPath: NSHomeDirectory() + "/Library/Preferences", withIntermediateDirectories: true)
        try Data("<plist/>".utf8).write(to: URL(fileURLWithPath: pref))
        defer { try? FileManager.default.removeItem(atPath: pref) }
        let d = AppInventory.lastActivity(appPath: "/nonexistent/Fake.app", bundleID: bid, name: "Fake \(UUID().uuidString)")
        XCTAssertNotNil(d)
        XCTAssertLessThan(abs(d!.timeIntervalSinceNow), 120)
        XCTAssertNil(AppInventory.lastActivity(appPath: "/nonexistent/Fake.app", bundleID: "com.none.\(UUID().uuidString)", name: "None \(UUID().uuidString)"))
    }
}

final class ExplainerTests: XCTestCase {
    func testExplanations() {
        let h = NSHomeDirectory()
        XCTAssertEqual(Explainer.explain(path: h + "/Library/Caches/com.example.gone", isDirectory: true).verdict, .safe)
        XCTAssertTrue(Explainer.explain(path: h + "/Library/Caches/com.example.gone", isDirectory: true).summary.contains("no longer installed"))
        XCTAssertEqual(Explainer.explain(path: h + "/Library/Mobile Documents/x", isDirectory: true).verdict, .keep)
        XCTAssertEqual(Explainer.explain(path: h + "/.npm", isDirectory: true).verdict, .safe)
        XCTAssertEqual(Explainer.explain(path: h + "/.cache/huggingface/hub", isDirectory: true).verdict, .careful)
        XCTAssertEqual(Explainer.explain(path: h + "/Downloads/Zoom.pkg", isDirectory: false).verdict, .safe)
        XCTAssertEqual(Explainer.explain(path: "/System/Library", isDirectory: true).verdict, .keep)
        let safari = Explainer.explain(path: h + "/Library/Containers/com.apple.Safari", isDirectory: true)
        XCTAssertEqual(safari.usedBy.first?.installed, true, "Safari should be found as installed: \(safari)")
        XCTAssertEqual(AppCatalog.owner(of: "com.apple.Safari.SafeBrowsing")?.installed, true)
    }
}

final class SavingsTests: XCTestCase {
    func testTotals() {
        let now = Date()
        var trashed = SavingsRun(date: now.addingTimeInterval(-60), kind: .cleanup, title: "Cleanup", bytes: 100, count: 2, items: [])
        let merged = SavingsRun(date: now, kind: .merged, title: "Merged", bytes: 50, count: 1, items: [])
        var t = SavingsLog.totals([trashed, merged])
        XCTAssertEqual(t.freed, 50)
        XCTAssertEqual(t.inTrash, 100)
        XCTAssertEqual(t.thisMonth, 150)
        trashed.freedDate = now
        let emptied = SavingsRun(date: now, kind: .emptiedTrash, title: "Emptied", bytes: 100, count: 2, items: [])
        t = SavingsLog.totals([trashed, merged, emptied])
        XCTAssertEqual(t.freed, 150)
        XCTAssertEqual(t.inTrash, 0)
        XCTAssertEqual(t.thisMonth, 150)
    }
}

final class LogImportTests: XCTestCase {
    func testRunsFromOldLog() {
        let log = """
        2026-12-06T04:30:00Z  Trashed /Users/me/Downloads/a.dmg (1.2 GB)
        2026-12-06T04:30:01Z  Trashed /Users/me/Library/Caches/x with permission (300 MB)
        2026-12-06T04:31:00Z  Organized 4 files in /Users/me/Desktop
        2026-12-06T04:40:00Z  Emptied Trash (1,5 GB)
        2026-12-06T04:50:00Z  Trashed /Users/me/Movies/old.mov (2 GB)
        2026-12-06T05:00:00Z  Merged /Users/me/b.mov into a clone of /Users/me/c.mov (500 MB)
        2026-12-06T06:00:00Z  Trashed /Users/me/later.mov (9 GB)
        """
        let cutoff = ISO8601DateFormatter().date(from: "2026-12-06T05:30:00Z")!
        let runs = SavingsLog.runsFromLog(log, before: cutoff)
        XCTAssertEqual(runs.count, 4)
        XCTAssertEqual(runs[0].kind, .trashed)
        XCTAssertEqual(runs[0].count, 2)
        XCTAssertEqual(runs[0].bytes, 1_500_000_000)
        XCTAssertTrue(runs[0].isFreed)
        XCTAssertEqual(runs[1].kind, .emptiedTrash)
        XCTAssertEqual(runs[1].bytes, 1_500_000_000)
        XCTAssertFalse(runs[2].isFreed)
        XCTAssertEqual(runs[2].bytes, 2_000_000_000)
        XCTAssertEqual(runs[3].kind, .merged)
        XCTAssertEqual(SavingsLog.parseSize("Zero KB"), 0)
    }
}
