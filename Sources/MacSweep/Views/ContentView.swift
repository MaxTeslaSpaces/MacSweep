import SwiftUI
import MacSweepCore

struct ContentView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { state.screen }, set: { if let s = $0 { state.screen = s } })) {
                ForEach(Screen.allCases) { s in
                    Label(s.rawValue, systemImage: s.icon)
                        .badge(badge(for: s))
                        .tag(s)
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
            .safeAreaInset(edge: .bottom) { SidebarDisk().padding(12) }
        } detail: {
            VStack(spacing: 0) {
                if let update = state.availableUpdate { UpdateBanner(release: update) }
                if !state.hasFullDiskAccess { AccessBanner() }
                Group {
                    switch state.screen {
                    case .overview: OverviewView()
                    case .spaceMap: SpaceMapView()
                    case .suggestions: SuggestionsView()
                    case .largeFiles: LargeFilesView()
                    case .duplicates: DuplicatesView()
                    case .apps: AppsView()
                    case .organize: OrganizeView()
                    case .history: HistoryView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            state.refreshDisk()
        }
        .sheet(isPresented: $state.showCleanReport) { CleanReportSheet() }
        .alert("Updates", isPresented: Binding(get: { state.updateMessage != nil }, set: { if !$0 { state.updateMessage = nil } })) {
            Button("OK") { state.updateMessage = nil }
        } message: { Text(state.updateMessage ?? "") }
    }

    func badge(for s: Screen) -> Text? {
        switch s {
        case .suggestions where state.reclaimableTotal > 0: return Text(Fmt.bytes(state.reclaimableTotal))
        case .duplicates where !state.duplicateGroups.isEmpty: return Text("\(state.duplicateGroups.count)")
        case .history where state.savingsTotals.freed > 0: return Text(Fmt.bytes(state.savingsTotals.freed))
        default: return nil
        }
    }
}

struct SidebarDisk: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        if let v = state.volume {
            VStack(alignment: .leading, spacing: 6) {
                Text(v.name).font(.caption.weight(.semibold))
                ProgressView(value: Double(v.used), total: Double(max(v.total, 1)))
                    .tint(Double(v.used) / Double(max(v.total, 1)) > 0.9 ? .red : .accentColor)
                Text("\(Fmt.bytes(v.available)) free of \(Fmt.bytes(v.total))")
                    .font(.caption2).foregroundStyle(.secondary)
                Text("Version \(AppConfig.currentVersion)").font(.caption2).foregroundStyle(.tertiary)
            }
        }
    }
}

struct AccessBanner: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.shield").font(.title2).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Give MacSweep Full Disk Access").font(.headline)
                Text("Click Open Settings and switch on MacSweep. If it is not in the list, click the + button and pick MacSweep from Applications. Then click Restart MacSweep.")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(3)
            }
            Spacer()
            Button("Open Settings") { Permissions.openFullDiskAccessSettings() }
            Button("Restart MacSweep") { Updater.relaunch() }
        }
        .padding(12)
        .background(Color.orange.opacity(0.12))
    }
}

struct UpdateBanner: View {
    @EnvironmentObject var state: AppState
    let release: ReleaseInfo
    @State private var showNotes = false
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.down.app.fill").font(.title2).foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text("MacSweep \(release.version) is available").font(.headline)
                Text("You have \(AppConfig.currentVersion).").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if !release.notes.isEmpty { Button("What's New") { showNotes = true } }
            if state.isUpdating {
                ProgressView().controlSize(.small)
                Text("Installing…").foregroundStyle(.secondary)
            } else {
                Button("Update Now") { state.installUpdate() }.buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .background(Color.blue.opacity(0.1))
        .popover(isPresented: $showNotes) {
            ScrollView { Text(release.notes).textSelection(.enabled).padding() }.frame(width: 420, height: 300)
        }
    }
}

struct CleanReportSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) var dismiss
    @State private var trashSize: Int64 = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let r = state.lastClean {
                Text("This run").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Label(r.removedCount > 0 ? "Saved \(Fmt.bytes(r.removedBytes))" : "Nothing was removed",
                      systemImage: r.removedCount > 0 ? "checkmark.circle.fill" : "info.circle")
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(r.removedCount > 0 ? .green : .secondary)
                ForEach(state.lastRuns) { run in RunSummary(run: run) }
                if state.lastRuns.contains(where: { !$0.isFreed }) {
                    Text("Items moved to the Trash can still be put back. The space comes back to your Mac when the Trash is emptied.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if !r.removedItems.isEmpty {
                    DisclosureGroup("Show the \(r.removedItems.count) item(s)") {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(Array(r.removedItems.sorted { $0.size > $1.size }.prefix(100).enumerated()), id: \.offset) { _, i in
                                    HStack {
                                        Text(Fmt.path(i.path)).lineLimit(1).truncationMode(.middle)
                                        Spacer()
                                        Text(Fmt.bytes(i.size)).monospacedDigit().foregroundStyle(.secondary)
                                    }.font(.caption)
                                }
                            }
                        }.frame(maxHeight: 160)
                    }
                }
                HStack {
                    Text("All time: \(Fmt.bytes(state.savingsTotals.freed)) freed")
                    Spacer()
                    Button("See History") { dismiss(); state.screen = .history }.buttonStyle(.link)
                }.font(.callout)
                if !r.failures.isEmpty || !r.skipped.isEmpty {
                    GroupBox("Not removed") {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(Array(r.failures.enumerated()), id: \.offset) { _, f in
                                    Text("\(Fmt.path(f.path)): \(f.reason)").font(.caption)
                                }
                                ForEach(r.skipped, id: \.self) { p in
                                    Text("\(Fmt.path(p)): protected by MacSweep safety rules").font(.caption)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxHeight: 140)
                    }
                }
                if trashSize > 0 {
                    Divider()
                    Text("The Trash now holds \(Fmt.bytes(trashSize)). Space is only given back to your Mac when the Trash is emptied.")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                if trashSize > 0 {
                    Button("Empty Trash Now", role: .destructive) {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { state.emptyTrash() }
                    }
                }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
        .task { trashSize = await Task.detached { Cleaner.trashSize() }.value }
    }
}


/// One line per run: what was done, how much, and whether the space is freed yet.
struct RunSummary: View {
    let run: SavingsRun
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: icon(run.kind)).foregroundStyle(.tint).frame(width: 20)
                Text(run.title).font(.headline)
                Text("\(run.count) item(s)").foregroundStyle(.secondary)
                Spacer()
                Text(Fmt.bytes(run.bytes)).font(.headline).monospacedDigit()
                StatusPill(freed: run.isFreed)
            }
            if run.kind == .emptiedTrash, let a = run.freeBefore, let b = run.freeAfter, b > a {
                Text("Free space on your Mac went from \(Fmt.bytes(a)) to \(Fmt.bytes(b)).")
                    .font(.caption).foregroundStyle(.secondary).padding(.leading, 28)
            }
        }
    }
    func icon(_ k: SavingsRun.Kind) -> String {
        switch k {
        case .cleanup: return "sparkles"
        case .trashed: return "trash"
        case .merged: return "arrow.triangle.merge"
        case .uninstalled: return "app.badge.checkmark"
        case .emptiedTrash: return "trash.slash"
        }
    }
}

struct StatusPill: View {
    let freed: Bool
    var body: some View {
        Text(freed ? "Freed" : "In Trash")
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background((freed ? Color.green : Color.orange).opacity(0.15), in: Capsule())
            .foregroundStyle(freed ? .green : .orange)
            .help(freed ? "This space is back on your Mac." : "Still in the Trash. Empty the Trash to get this space back.")
    }
}
