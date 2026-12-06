import SwiftUI
import MacSweepCore

enum Screen: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case spaceMap = "Space Map"
    case suggestions = "Cleanup"
    case largeFiles = "Large Files"
    case duplicates = "Duplicates"
    case apps = "Apps"
    case organize = "Organize"
    case history = "History"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.33percent"
        case .spaceMap: return "chart.pie"
        case .suggestions: return "sparkles"
        case .largeFiles: return "doc.on.doc"
        case .duplicates: return "square.on.square"
        case .apps: return "square.grid.2x2"
        case .organize: return "folder.badge.gearshape"
        case .history: return "clock.arrow.circlepath"
        }
    }
}

enum ScanTarget: Equatable {
    case home, wholeMac, folder(String)
    var path: String {
        switch self {
        case .home: return NSHomeDirectory()
        case .wholeMac: return "/System/Volumes/Data"
        case .folder(let p): return p
        }
    }
    var label: String {
        switch self {
        case .home: return "Home folder"
        case .wholeMac: return "Entire Mac"
        case .folder(let p): return (p as NSString).lastPathComponent
        }
    }
}

@MainActor
final class AppState: ObservableObject {
    @Published var screen: Screen = .overview
    @Published var hasFullDiskAccess = Permissions.hasFullDiskAccess
    @Published var volume = DiskInfo.startupVolume()

    // scanning
    @Published var root: FileNode?
    @Published var isScanning = false
    @Published var scanTarget: ScanTarget = .wholeMac
    @Published var scanFiles = 0
    @Published var scanBytes: Int64 = 0
    @Published var scanCurrent = ""
    @Published var scanSeconds: Double = 0
    @Published var lastScanDate: Date?
    private var scanProgress: ScanProgress?

    // suggestions
    @Published var suggestions: [Suggestion] = []
    @Published var isBuildingSuggestions = false
    @Published var selectedItems = Set<String>()

    // duplicates
    @Published var duplicateGroups: [DuplicateGroup] = []
    @Published var isFindingDuplicates = false
    @Published var duplicateStage = ""
    @Published var duplicateDone = 0
    @Published var duplicateTotal = 0
    @Published var duplicateSelection = Set<String>()
    @Published var duplicatesSearched = false
    private var duplicateProgress: DuplicateProgress?

    // apps
    @Published var apps: [InstalledApp] = []
    @Published var isLoadingApps = false

    // cleaning
    @Published var isCleaning = false
    @Published var lastClean: CleanResult?
    @Published var showCleanReport = false

    // updates
    @Published var availableUpdate: ReleaseInfo?
    @Published var updateMessage: String?
    @Published var isUpdating = false

    /// Used by the automated build to open a screen and take a screenshot.
    let demo: String? = {
        let a = CommandLine.arguments
        if let i = a.firstIndex(of: "--demo"), i + 1 < a.count { return a[i + 1] }
        return nil
    }()

    init() {
        if demo == nil {
            Task.detached(priority: .utility) {
                if SavingsLog.importOldLogIfNeeded() > 0 {
                    await MainActor.run { self.savingsRuns = SavingsLog.all() }
                }
            }
        }
        guard let demo else { return }
        let map: [String: Screen] = ["overview": .overview, "spacemap": .spaceMap, "cleanup": .suggestions,
                                     "largefiles": .largeFiles, "duplicates": .duplicates, "apps": .apps, "organize": .organize, "history": .history]
        screen = map[demo] ?? .overview
        if demo == "history" {
            // Sample entries so the screen can be checked in automated screenshots (kept in memory only).
            let d = Date()
            savingsRuns = [
                SavingsRun(date: d, kind: .emptiedTrash, title: "Emptied the Trash", bytes: 3_400_000_000, count: 41, items: [],
                           freeBefore: 40_000_000_000, freeAfter: 43_400_000_000),
                SavingsRun(date: d.addingTimeInterval(-600), kind: .cleanup, title: "Cleanup", bytes: 2_900_000_000, count: 38,
                           items: [.init(path: NSHomeDirectory() + "/Library/Caches/com.google.Chrome", size: 1_200_000_000)], freedDate: d),
                SavingsRun(date: d.addingTimeInterval(-86400), kind: .merged, title: "Merged duplicate copies", bytes: 900_000_000, count: 3, items: []),
                SavingsRun(date: d.addingTimeInterval(-86400), kind: .uninstalled, title: "Uninstalled Zoom", bytes: 450_000_000, count: 6, items: []),
            ]
        }
        if demo != "organize" && demo != "apps" && demo != "history" {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 500_000_000)
                self.startScan(.home)
            }
        }
    }

    var reclaimableTotal: Int64 {
        suggestions.filter { $0.safeness != .info }.reduce(0) { $0 + $1.total }
    }

    func refreshDisk() {
        volume = DiskInfo.startupVolume()
        hasFullDiskAccess = Permissions.hasFullDiskAccess
    }

    // MARK: scan

    func startScan(_ target: ScanTarget? = nil) {
        if let target { scanTarget = target }
        guard !isScanning else { return }
        isScanning = true
        root = nil
        suggestions = []
        duplicateGroups = []
        duplicatesSearched = false
        selectedItems = []
        let progress = ScanProgress()
        scanProgress = progress
        let path = scanTarget.path
        let started = Date()

        let timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.scanFiles = progress.files
                self.scanBytes = progress.bytes
                self.scanCurrent = Fmt.path(Safety.normalized(progress.current))
                self.scanSeconds = Date().timeIntervalSince(started)
            }
        }

        Task.detached(priority: .userInitiated) {
            var options = ScanOptions()
            // Avoid counting other mounted volumes and virtual system folders twice.
            options.excludedPaths = ["/System/Volumes/Data/Volumes", "/System/Volumes/Data/System",
                                     "/System/Volumes/Data/.Spotlight-V100", "/System/Volumes/Data/.fseventsd",
                                     "/System/Volumes/Data/private/var/vm"]
            let tree = DiskScanner.scan(root: path, options: options, progress: progress)
            await MainActor.run {
                timer.invalidate()
                self.scanFiles = progress.files
                self.scanBytes = progress.bytes
                self.scanSeconds = Date().timeIntervalSince(started)
                self.isScanning = false
                if progress.isCancelled { return }
                if path == "/System/Volumes/Data" {
                    tree.renameForDisplay("Macintosh HD")
                }
                self.root = tree
                self.lastScanDate = Date()
                self.refreshDisk()
                self.buildSuggestions()
                if self.demo == "duplicates" { self.findDuplicates() }
            }
        }
    }

    func cancelScan() { scanProgress?.cancel() }

    func buildSuggestions() {
        isBuildingSuggestions = true
        let tree = root
        suggestions = []
        selectedItems = []
        Task.detached(priority: .userInitiated) {
            let list = SuggestionEngine.build(scan: tree) { s in
                // Show each suggestion as soon as it is ready; safe ones are ticked for the user.
                Task { @MainActor in
                    guard !self.suggestions.contains(where: { $0.id == s.id }) else { return }
                    self.suggestions.append(s)
                    if s.safeness == .safe { self.selectedItems.formUnion(s.items.map(\.path)) }
                }
            }
            await MainActor.run {
                self.suggestions = list
                self.isBuildingSuggestions = false
            }
        }
    }

    // MARK: duplicates

    @Published var duplicatesIncludeAppData = false

    func findDuplicates() {
        guard let root, !isFindingDuplicates else { return }
        isFindingDuplicates = true
        duplicateGroups = []
        duplicateSelection = []
        let progress = DuplicateProgress()
        duplicateProgress = progress
        let includeAll = duplicatesIncludeAppData
        let files = root.allFiles(minSize: 1_000_000).filter { $0.kind == .file && (includeAll || Safety.isUserContent($0.path)) }
            .map { (path: Safety.normalized($0.path), size: $0.size, modified: $0.modified) }
        let timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.duplicateStage = progress.stage
                self?.duplicateDone = progress.done
                self?.duplicateTotal = progress.total
            }
        }
        Task.detached(priority: .userInitiated) {
            let groups = DuplicateFinder.find(files: files, progress: progress)
            await MainActor.run {
                timer.invalidate()
                self.duplicateGroups = groups
                self.duplicateSelection = Set(groups.flatMap { g in g.files.map(\.path).filter { $0 != g.keeper } })
                self.isFindingDuplicates = false
                self.duplicatesSearched = !progress.isCancelled
            }
        }
    }

    func cancelDuplicates() { duplicateProgress?.cancel() }

    var duplicateSelectionBytes: Int64 {
        duplicateGroups.reduce(0) { sum, g in
            sum + g.files.filter { duplicateSelection.contains($0.path) && !$0.isCloneOfKeeper(in: g) }.reduce(0) { $0 + $1.size }
        }
    }

    /// Replace the ticked extra copies with space sharing clones of the kept copy.
    func mergeSelectedDuplicates() async {
        isCleaning = true
        let freeBefore = DiskInfo.startupVolume()?.reallyFree
        lastRuns = []
        let work = duplicateGroups.map { g in (g, g.files.map(\.path).filter { duplicateSelection.contains($0) && $0 != g.keeper }) }
        let outcome: (Int, Int64, [(path: String, reason: String)]) = await Task.detached {
            var merged = 0; var freed: Int64 = 0; var fails: [(path: String, reason: String)] = []
            for (g, copies) in work where !copies.isEmpty {
                let r = DuplicateMerger.merge(keeper: g.keeper, copies: copies, size: g.allAreClones ? 0 : g.size)
                merged += r.merged; freed += r.freed; fails += r.failures
            }
            return (merged, freed, fails)
        }.value
        isCleaning = false
        var result = CleanResult()
        result.removedCount = outcome.0
        result.removedBytes = outcome.1
        result.failures = outcome.2
        let mergedItems = work.flatMap { pair in pair.1.map { SavingsRun.Item(path: $0, size: pair.0.size) } }
            .filter { i in !outcome.2.contains { $0.path == i.path } }
        result.removedItems = mergedItems
        lastMergeReport = result
        recordRun(.merged, "Merged duplicate copies", result, freeBefore: freeBefore)
        // Merged groups now share storage: drop them from the list.
        let mergedPaths = Set(work.flatMap { $0.1 }).subtracting(outcome.2.map(\.path))
        duplicateSelection.subtract(mergedPaths)
        duplicateGroups.removeAll { g in g.files.filter { !mergedPaths.contains($0.path) }.count <= 1 }
        refreshDisk()
    }

    @Published var lastMergeReport: CleanResult?

    // MARK: apps

    func loadApps() {
        guard !isLoadingApps else { return }
        isLoadingApps = true
        let lookup: ((String) -> Int64)? = root.map { t in
            { (p: String) -> Int64 in t.find(p)?.size ?? DiskScanner.size(of: p).bytes }
        }
        Task.detached(priority: .userInitiated) {
            let quick = AppInventory.installedApps(measure: false)
            await MainActor.run { self.apps = quick }
            let list = AppInventory.installedApps(sizeOf: lookup)
            await MainActor.run {
                self.apps = list
                self.isLoadingApps = false
            }
        }
    }

    // MARK: cleaning

    /// Moves paths to the Trash, then updates the tree and lists.
    func trash(_ paths: [String], sizes: [String: Int64] = [:], title: String = "Moved to Trash",
               kind: SavingsRun.Kind = .trashed) async {
        guard !paths.isEmpty else { return }
        isCleaning = true
        lastRuns = []
        let before = DiskInfo.startupVolume()?.reallyFree
        let result = await Cleaner.moveToTrash(paths: paths, sizes: sizes)
        isCleaning = false
        recordRun(kind, title, result, freeBefore: before)
        afterClean(result, removed: Set(paths))
    }

    // MARK: savings history

    @Published var savingsRuns: [SavingsRun] = SavingsLog.all()
    /// The runs made by the last action, shown in the result window.
    @Published var lastRuns: [SavingsRun] = []
    let sessionStart = Date()

    var savingsTotals: SavingsLog.Totals { SavingsLog.totals(savingsRuns) }
    var sessionTotals: SavingsLog.Totals { SavingsLog.totals(savingsRuns, since: sessionStart) }

    private func recordRun(_ kind: SavingsRun.Kind, _ title: String, _ r: CleanResult, freeBefore: Int64?) {
        guard r.removedCount > 0 else { return }
        let run = SavingsRun(kind: kind, title: title, bytes: r.removedBytes, count: r.removedCount, items: r.removedItems,
                             freeBefore: freeBefore, freeAfter: DiskInfo.startupVolume()?.reallyFree)
        SavingsLog.record(run)
        lastRuns.append(run)
        savingsRuns = SavingsLog.all()
    }

    func clearHistory() {
        SavingsLog.clear()
        savingsRuns = []
    }

    func cleanSelectedSuggestions() async {
        isCleaning = true
        lastRuns = []
        let before = DiskInfo.startupVolume()?.reallyFree
        var total = CleanResult()
        var emptied: CleanResult?
        var removed = Set<String>()
        for s in suggestions where s.safeness != .info {
            let chosen = s.items.filter { selectedItems.contains($0.path) }
            guard !chosen.isEmpty else { continue }
            if s.requiresQuitBundleIDs.contains(where: { AppInventory.isRunning(bundleID: $0) }) {
                total.failures.append((s.title, "Skipped because the app is open. Quit it and clean again."))
                continue
            }
            if s.id == "trash" {
                emptied = Cleaner.emptyTrash()
                continue
            }
            var sizes: [String: Int64] = [:]
            for i in chosen { sizes[i.path] = i.size }
            let r = await Cleaner.moveToTrash(paths: chosen.map(\.path), sizes: sizes)
            merge(&total, r)
            removed.formUnion(chosen.map(\.path))
        }
        recordRun(.cleanup, "Cleanup", total, freeBefore: before)
        if let emptied {
            recordRun(.emptiedTrash, "Emptied the Trash", emptied, freeBefore: before)
            merge(&total, emptied)
        }
        isCleaning = false
        afterClean(total, removed: removed)
    }

    func emptyTrash() {
        lastRuns = []
        let before = DiskInfo.startupVolume()?.reallyFree
        let r = Cleaner.emptyTrash()
        recordRun(.emptiedTrash, "Emptied the Trash", r, freeBefore: before)
        afterClean(r, removed: [])
    }

    private func merge(_ a: inout CleanResult, _ b: CleanResult) {
        a.removedBytes += b.removedBytes
        a.removedCount += b.removedCount
        a.failures += b.failures
        a.skipped += b.skipped
        a.removedItems += b.removedItems
    }

    private func afterClean(_ result: CleanResult, removed: Set<String>) {
        lastClean = result
        showCleanReport = true
        selectedItems.subtract(removed)
        duplicateSelection.subtract(removed)
        // Remove cleaned nodes from the tree so the map updates right away.
        if let root {
            let normalizedRemoved = Set(removed.map { Safety.normalized($0) })
            var stack = [root]
            var toDetach: [FileNode] = []
            while let n = stack.popLast() {
                if normalizedRemoved.contains(Safety.normalized(n.path)) && n.kind != .smallFiles { toDetach.append(n); continue }
                stack.append(contentsOf: n.children)
            }
            toDetach.forEach { $0.detachFromParent() }
            objectWillChange.send()
        }
        duplicateGroups = duplicateGroups.compactMap { g in
            var g = g
            g.files.removeAll { removed.contains($0.path) && !FileManager.default.fileExists(atPath: $0.path) }
            return g.files.count > 1 ? g : nil
        }
        apps.removeAll { removed.contains($0.path) && !FileManager.default.fileExists(atPath: $0.path) }
        refreshDisk()
        buildSuggestionsQuietly()
    }

    private func buildSuggestionsQuietly() {
        let tree = root
        let keep = selectedItems
        Task.detached(priority: .utility) {
            let list = SuggestionEngine.build(scan: tree)
            await MainActor.run {
                self.suggestions = list
                let valid = Set(list.flatMap { $0.items.map(\.path) })
                self.selectedItems = keep.intersection(valid)
            }
        }
    }

    // MARK: updates

    func checkForUpdates(userInitiated: Bool) {
        if demo != nil { return }
        Task {
            do {
                if let r = try await Updater.latestRelease(), Updater.isNewer(r.version, than: AppConfig.currentVersion) {
                    availableUpdate = r
                } else if userInitiated {
                    updateMessage = "You have the latest version (\(AppConfig.currentVersion))."
                }
            } catch {
                if userInitiated { updateMessage = "Could not check for updates: \(error.localizedDescription)" }
            }
        }
    }

    func installUpdate() {
        guard let r = availableUpdate else { return }
        isUpdating = true
        Task {
            do {
                try await Updater.install(r)
            } catch {
                isUpdating = false
                availableUpdate = nil
                updateMessage = error.localizedDescription
            }
        }
    }
}

extension DuplicateFile {
    /// True when this copy shares its data with the copy being kept, so removing it frees nothing.
    func isCloneOfKeeper(in g: DuplicateGroup) -> Bool {
        guard let mine = cloneID, path != g.keeper,
              let keeperID = g.files.first(where: { $0.path == g.keeper })?.cloneID else { return false }
        return mine == keeperID
    }
}
