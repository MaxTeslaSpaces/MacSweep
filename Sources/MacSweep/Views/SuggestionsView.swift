import SwiftUI
import MacSweepCore

struct SuggestionsView: View {
    @EnvironmentObject var state: AppState
    @State private var expanded = Set<String>()
    @State private var confirm = false

    var selectedBytes: Int64 {
        state.suggestions.filter { $0.safeness != .info }
            .flatMap { $0.items }.filter { state.selectedItems.contains($0.path) }
            .reduce(0) { $0 + $1.size }
    }
    var selectedCount: Int {
        state.suggestions.filter { $0.safeness != .info }.flatMap { $0.items }.filter { state.selectedItems.contains($0.path) }.count
    }

    var body: some View {
        if state.root == nil && !state.isScanning && state.suggestions.isEmpty {
            NeedsScanView(what: "cleanup suggestions")
        } else {
            VStack(spacing: 0) {
                ScreenHeader(title: "Cleanup",
                             subtitle: "Things you can remove to get space back, with an explanation for each.",
                             help: "Green \"Safe to remove\" items are rebuilt automatically by macOS or the app, so they are ticked for you. Orange \"Review first\" items might be things you want to keep, so they start unticked. Blue tips are things to change in another app. Click any group to see exactly which files are inside.") {
                    if state.isBuildingSuggestions { ProgressView().controlSize(.small) }
                }
                if state.isScanning {
                    ScanProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    list
                    footer
                }
            }
            .confirmationDialog("Clean \(Fmt.bytes(selectedBytes))?", isPresented: $confirm) {
                Button("Move \(selectedCount) item(s) to Trash") { Task { await state.cleanSelectedSuggestions() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(state.selectedItems.contains(Cleaner.trashPath)
                     ? "Selected items go to the Trash. The Trash itself is also selected, so what is already in it will be deleted for good."
                     : "Selected items go to the Trash, so you can still put them back.")
            }
        }
    }

    var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                ForEach(Suggestion.Category.allCases, id: \.self) { cat in
                    let group = state.suggestions.filter { $0.category == cat }
                    if !group.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(cat.rawValue).font(.title3.weight(.semibold)).padding(.leading, 4)
                            ForEach(group) { s in SuggestionCard(suggestion: s, expanded: binding(s.id)) }
                        }
                    }
                }
                if state.suggestions.isEmpty && !state.isBuildingSuggestions {
                    VStack(spacing: 8) {
                        Image(systemName: "checkmark.seal").font(.largeTitle).foregroundStyle(.green)
                        Text("Your Mac is already tidy").font(.title3)
                    }.frame(maxWidth: .infinity).padding(40)
                }
            }
            .padding(.horizontal, 28).padding(.bottom, 20)
        }
    }

    var footer: some View {
        HStack {
            VStack(alignment: .leading) {
                Text("\(selectedCount) item(s) selected").font(.headline)
                Text("\(Fmt.bytes(selectedBytes)) will be moved to the Trash").foregroundStyle(.secondary)
            }
            Spacer()
            Button("Select Safe Items") {
                state.selectedItems = Set(state.suggestions.filter { $0.safeness == .safe }.flatMap { $0.items.map(\.path) })
            }.help("Tick only the green items, which are rebuilt automatically.")
            Button("Select None") { state.selectedItems = [] }
            Button {
                confirm = true
            } label: {
                if state.isCleaning { ProgressView().controlSize(.small) } else { Label("Clean", systemImage: "sparkles") }
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(selectedCount == 0 || state.isCleaning)
            .help("Moves everything ticked to the Trash. You will be asked to confirm.")
        }
        .padding(.horizontal, 28).padding(.vertical, 14)
        .background(.bar)
    }

    func binding(_ id: String) -> Binding<Bool> {
        Binding(get: { expanded.contains(id) }, set: { if $0 { expanded.insert(id) } else { expanded.remove(id) } })
    }
}

struct SuggestionCard: View {
    @EnvironmentObject var state: AppState
    let suggestion: Suggestion
    @Binding var expanded: Bool

    var allSelected: Bool { suggestion.items.allSatisfy { state.selectedItems.contains($0.path) } }
    var someSelected: Bool { suggestion.items.contains { state.selectedItems.contains($0.path) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                if suggestion.safeness != .info {
                    Toggle("", isOn: Binding(get: { allSelected }, set: { on in
                        for i in suggestion.items {
                            if on { state.selectedItems.insert(i.path) } else { state.selectedItems.remove(i.path) }
                        }
                    }))
                    .toggleStyle(.checkbox).labelsHidden()
                    .help("Tick to include everything in this group")
                }
                Image(systemName: suggestion.icon).font(.title2).foregroundStyle(.tint).frame(width: 32)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(suggestion.title).font(.headline)
                        SafenessBadge(safeness: suggestion.safeness)
                        if someSelected && !allSelected { Text("some ticked").font(.caption).foregroundStyle(.secondary) }
                    }
                    Text(suggestion.explanation).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Text(Fmt.bytes(suggestion.total)).font(.title3.weight(.semibold)).monospacedDigit()
                Button { withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() } } label: {
                    Image(systemName: "chevron.right").rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .buttonStyle(.plain).help(expanded ? "Hide the files" : "Show exactly which files are in this group")
            }
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { expanded.toggle() } }

            if expanded {
                Divider().padding(.vertical, 10)
                VStack(spacing: 6) {
                    ForEach(suggestion.items.prefix(300)) { item in ItemRow(item: item, selectable: suggestion.safeness != .info) }
                    if suggestion.items.count > 300 {
                        Text("and \(suggestion.items.count - 300) more").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .card()
    }
}

struct ItemRow: View {
    @EnvironmentObject var state: AppState
    let item: CleanupItem
    var selectable = true
    var isDir: Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: item.path, isDirectory: &d) && d.boolValue
    }
    var body: some View {
        HStack(spacing: 10) {
            if selectable {
                Toggle("", isOn: Binding(get: { state.selectedItems.contains(item.path) },
                                         set: { if $0 { state.selectedItems.insert(item.path) } else { state.selectedItems.remove(item.path) } }))
                    .toggleStyle(.checkbox).labelsHidden()
            }
            FileIcon(path: item.path, size: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).lineLimit(1).truncationMode(.middle)
                if let d = item.detail {
                    Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle).help(d)
                }
                ExplanationLine(path: item.path, isDirectory: isDir, size: item.size)
            }
            Spacer()
            if let date = item.date {
                Text(Fmt.relative(date)).font(.caption).foregroundStyle(.secondary).help("Last used or changed on \(Fmt.date(date))")
            }
            Text(Fmt.bytes(item.size)).monospacedDigit().frame(width: 80, alignment: .trailing)
            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)]) } label: {
                Image(systemName: "magnifyingglass")
            }.buttonStyle(.plain).foregroundStyle(.secondary).help("Show in Finder")
        }
        .padding(.leading, 30)
        .contextMenu { FileContextMenu(path: item.path, size: item.size) }
    }
}
