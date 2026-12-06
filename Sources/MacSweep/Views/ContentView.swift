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
                Text("Without it macOS hides Mail, Messages, Safari and other folders, and asks you about every folder. Click Open Settings, turn on MacSweep, then click Restart.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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
                Label(r.removedCount > 0 ? "Cleaned \(Fmt.bytes(r.removedBytes))" : "Nothing was removed",
                      systemImage: r.removedCount > 0 ? "checkmark.circle.fill" : "info.circle")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(r.removedCount > 0 ? .green : .secondary)
                Text("\(r.removedCount) item(s) moved to the Trash. You can still put them back from the Trash.")
                    .foregroundStyle(.secondary)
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
        .frame(width: 480)
        .task { trashSize = await Task.detached { Cleaner.trashSize() }.value }
    }
}
