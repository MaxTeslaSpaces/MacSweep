import SwiftUI
import MacSweepCore

struct DuplicatesView: View {
    @EnvironmentObject var state: AppState
    @State private var confirm = false
    @State private var confirmMerge = false

    var body: some View {
        if state.root == nil {
            NeedsScanView(what: "duplicate files")
        } else {
            VStack(spacing: 0) {
                ScreenHeader(title: "Duplicates",
                             subtitle: "Files that are exact copies of each other, byte for byte, even if their names differ.",
                             help: "MacSweep compares the real contents of files over 1 MB, not just names, so only true copies are shown. In each group one copy is marked Keep (the one that looks like the original). The others are ticked for removal. Copies made with Finder on the same disk may share storage already; those are labeled and removing them frees almost nothing.") {
                    if !state.isFindingDuplicates {
                        Toggle("Include app data", isOn: $state.duplicatesIncludeAppData).toggleStyle(.checkbox)
                            .help("Off (recommended): only your own files. On: also copies inside apps' data and hidden folders. Removing those can break apps, so only for advanced users.")
                        Button(state.duplicatesSearched ? "Search Again" : "Find Duplicates") { state.findDuplicates() }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                            .help("Compare the contents of every file over 1 MB. Takes a little while on big disks.")
                    }
                }
                content
            }
        }
    }

    @ViewBuilder var content: some View {
        if state.isFindingDuplicates {
            VStack(spacing: 12) {
                ProgressView(value: Double(state.duplicateDone), total: Double(max(state.duplicateTotal, 1))).frame(width: 360)
                Text("\(state.duplicateStage): \(state.duplicateDone) of \(state.duplicateTotal)").monospacedDigit().foregroundStyle(.secondary)
                Button("Stop") { state.cancelDuplicates() }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !state.duplicatesSearched {
            VStack(spacing: 14) {
                Image(systemName: "square.on.square.dashed").font(.system(size: 54)).foregroundStyle(.tint)
                Text("Find copies of the same file").font(.title2.weight(.semibold))
                Text("Photos you imported twice, videos exported again, downloads saved more than once. Click Find Duplicates to check.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 420)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if state.duplicateGroups.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "checkmark.seal").font(.system(size: 48)).foregroundStyle(.green)
                Text("No duplicates found").font(.title2)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(state.duplicateGroups) { g in DuplicateGroupCard(group: g) }
                }
                .padding(.horizontal, 28).padding(.bottom, 16)
            }
            footer
        }
    }

    var footer: some View {
        let count = state.duplicateSelection.count
        return HStack {
            VStack(alignment: .leading) {
                Text("\(state.duplicateGroups.count) groups of copies").font(.headline)
                Text("\(count) extra copies ticked · frees \(Fmt.bytes(state.duplicateSelectionBytes))").foregroundStyle(.secondary)
            }
            Spacer()
            Button("Tick All Extra Copies") {
                state.duplicateSelection = Set(state.duplicateGroups.flatMap { g in g.files.map(\.path).filter { $0 != g.keeper } })
            }.help("Keep one copy of each file and tick all the others")
            Button("Tick None") { state.duplicateSelection = [] }
            Button { confirmMerge = true } label: { Label("Merge", systemImage: "arrow.triangle.merge") }
                .controlSize(.large).disabled(count == 0 || state.isCleaning)
                .help("Keeps every file where it is, but makes the copies share one set of data on disk. Frees the same space as deleting, and nothing goes missing.")
            Button("Move to Trash") { confirm = true }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(count == 0 || state.isCleaning)
                .help("Moves the ticked copies to the Trash. The copy marked Keep stays.")
        }
        .padding(.horizontal, 28).padding(.vertical, 12).background(.bar)
        .confirmationDialog("Move \(count) copies to the Trash?", isPresented: $confirm) {
            Button("Move to Trash") {
                let all = state.duplicateGroups.flatMap(\.files)
                var sizes: [String: Int64] = [:]
                all.forEach { sizes[$0.path] = $0.size }
                // Safety net: never remove every copy of a file.
                var paths: [String] = []
                for g in state.duplicateGroups {
                    let chosen = g.files.map(\.path).filter { state.duplicateSelection.contains($0) }
                    paths += chosen.count == g.files.count ? chosen.filter { $0 != g.keeper } : chosen
                }
                Task { await state.trash(paths, sizes: sizes, title: "Removed duplicate copies") }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("At least one copy of every file is always kept.") }
        .confirmationDialog("Merge \(count) copies?", isPresented: $confirmMerge) {
            Button("Merge") { Task { await state.mergeSelectedDuplicates() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every ticked copy stays in its place with the same name, but now shares its data with the copy marked Keep, so it stops using extra space. Each file can still be edited on its own. Works for copies on the same disk.")
        }
        .alert("Merge finished", isPresented: Binding(get: { state.lastMergeReport != nil }, set: { if !$0 { state.lastMergeReport = nil } })) {
            Button("OK") { state.lastMergeReport = nil }
        } message: {
            let r = state.lastMergeReport
            Text("\(r?.removedCount ?? 0) copies merged, freeing \(Fmt.bytes(r?.removedBytes ?? 0)) with nothing deleted." +
                 ((r?.failures.isEmpty ?? true) ? "" : " \(r!.failures.count) could not be merged: \(r!.failures.first!.reason)"))
        }
    }
}

struct DuplicateGroupCard: View {
    @EnvironmentObject var state: AppState
    let group: DuplicateGroup
    @State private var showAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                FileIcon(path: group.files[0].path, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(group.files[0].name).font(.headline).lineLimit(1)
                    Text("\(group.files.count) copies · \(Fmt.bytes(group.size)) each").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if group.allAreClones {
                    Label("Already sharing space", systemImage: "link")
                        .font(.caption).foregroundStyle(.secondary)
                        .help("These copies were made with Finder on the same disk, so macOS stores the data only once. Removing them frees almost nothing.")
                } else {
                    Text("Frees \(Fmt.bytes(group.reclaimable))").font(.headline).foregroundStyle(.green)
                }
                Button { QuickLook.show(group.files[0].path) } label: { Image(systemName: "eye") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Preview the file")
            }
            ForEach(showAll ? group.files : Array(group.files.prefix(5))) { f in
                HStack(spacing: 10) {
                    Toggle("", isOn: Binding(get: { state.duplicateSelection.contains(f.path) },
                                             set: { if $0 { state.duplicateSelection.insert(f.path) } else { state.duplicateSelection.remove(f.path) } }))
                        .toggleStyle(.checkbox).labelsHidden()
                    if f.path == group.keeper {
                        Text("Keep").font(.caption.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.green.opacity(0.15), in: Capsule()).foregroundStyle(.green)
                            .help("This copy looks like the original, so MacSweep suggests keeping it. You can choose a different one.")
                    }
                    Text(Fmt.path(f.path)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(Fmt.relative(f.modified)).font(.caption).foregroundStyle(.secondary)
                    Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f.path)]) } label: {
                        Image(systemName: "magnifyingglass")
                    }.buttonStyle(.plain).foregroundStyle(.secondary).help("Show in Finder")
                }
                .padding(.leading, 38)
                .contextMenu {
                    Button("Keep This Copy Instead") {
                        for o in group.files { state.duplicateSelection.insert(o.path) }
                        state.duplicateSelection.remove(f.path)
                    }
                    Divider()
                    FileContextMenu(path: f.path, size: f.size)
                }
            }
            if group.files.count > 5 {
                Button(showAll ? "Show fewer" : "Show all \(group.files.count) copies") { showAll.toggle() }
                    .buttonStyle(.link).padding(.leading, 38)
            }
        }
        .card()
    }
}
