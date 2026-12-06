import SwiftUI
import MacSweepCore

struct AppsView: View {
    @EnvironmentObject var state: AppState
    @State private var uninstalling: InstalledApp?
    @State private var search = ""
    @State private var hideApple = true

    var shown: [InstalledApp] {
        state.apps.filter { (!hideApple || !$0.isApple) && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)) }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScreenHeader(title: "Apps",
                         subtitle: "Every app on your Mac with its size and when you last opened it. Uninstall removes the app and the files it leaves behind.",
                         help: "Dragging an app to the Trash leaves its settings, caches and support files behind in your Library folder. Uninstall here finds those leftovers too and shows you the list before anything is removed. Apps that come with macOS cannot be removed.") {
                TextField("Search apps", text: $search).textFieldStyle(.roundedBorder).frame(width: 200)
            }
            HStack {
                Toggle("Hide apps that come with macOS", isOn: $hideApple).toggleStyle(.checkbox)
                Spacer()
                Text("\(shown.count) apps · \(Fmt.bytes(shown.reduce(0) { $0 + max($1.size, 0) }))").foregroundStyle(.secondary)
                Button { state.loadApps() } label: { Image(systemName: "arrow.clockwise") }.help("Reload the list of apps")
            }
            .padding(.horizontal, 28).padding(.bottom, 8)

            if state.isLoadingApps && state.apps.isEmpty {
                ProgressView("Measuring your apps…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let maxSize = Double(max(shown.map(\.size).max() ?? 1, 1))
                List(shown) { app in
                    HStack(spacing: 12) {
                        FileIcon(path: app.path, size: 34)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(app.name).font(.headline)
                                if let v = app.version { Text(v).font(.caption).foregroundStyle(.secondary) }
                            }
                            SizeBar(fraction: Double(max(app.size, 0)) / maxSize).frame(maxWidth: 260)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(app.size < 0 ? "Measuring…" : Fmt.bytes(app.size)).monospacedDigit()
                                .foregroundStyle(app.size < 0 ? .secondary : .primary)
                            Text(app.lastUsed == nil ? "No record of use" : "Opened \(Fmt.relative(app.lastUsed))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(width: 160, alignment: .trailing)
                        Button("Uninstall…") { uninstalling = app }
                            .disabled(app.isApple || !Safety.canRemove(app.path))
                            .help(app.isApple ? "Apps that come with macOS are protected and cannot be removed." : "See what would be removed before anything happens")
                    }
                    .padding(.vertical, 4)
                    .contextMenu {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: app.path)]) }
                        Button("Open") { NSWorkspace.shared.open(URL(fileURLWithPath: app.path)) }
                    }
                }
                .listStyle(.inset)
            }
        }
        .onAppear { if state.apps.isEmpty { state.loadApps() } }
        .sheet(item: $uninstalling) { app in UninstallSheet(app: app) }
    }
}

struct UninstallSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) var dismiss
    let app: InstalledApp
    @State private var leftovers: [CleanupItem] = []
    @State private var chosen = Set<String>()
    @State private var loading = true

    var total: Int64 {
        (chosen.contains(app.path) ? app.size : 0) + leftovers.filter { chosen.contains($0.path) }.reduce(0) { $0 + $1.size }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                FileIcon(path: app.path, size: 48)
                VStack(alignment: .leading) {
                    Text("Uninstall \(app.name)").font(.title2.weight(.semibold))
                    Text("Everything ticked goes to the Trash.").foregroundStyle(.secondary)
                }
            }
            if AppInventory.isRunning(bundleID: app.bundleID) {
                Label("\(app.name) is open. Quit it first so it can be removed cleanly.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            if loading {
                ProgressView("Looking for leftover files…")
            } else {
                List {
                    row(path: app.path, title: "\(app.name).app (the app itself)", size: app.size)
                    if !leftovers.isEmpty {
                        Section("Settings, caches and support files") {
                            ForEach(leftovers) { row(path: $0.path, title: $0.title, size: $0.size) }
                        }
                    }
                }
                .frame(minHeight: 220)
            }
            HStack {
                Text("Frees \(Fmt.bytes(total))").font(.headline)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Move to Trash") {
                    var sizes = [app.path: app.size]
                    leftovers.forEach { sizes[$0.path] = $0.size }
                    let paths = Array(chosen)
                    dismiss()
                    Task { await state.trash(paths, sizes: sizes, title: "Uninstalled \(app.name)", kind: .uninstalled) }
                }
                .buttonStyle(.borderedProminent).disabled(chosen.isEmpty || loading)
            }
        }
        .padding(24)
        .frame(width: 560, height: 480)
        .task {
            let found = await Task.detached { AppInventory.leftovers(for: app) }.value
            leftovers = found
            chosen = Set([app.path] + found.map(\.path))
            loading = false
        }
    }

    func row(path: String, title: String, size: Int64) -> some View {
        HStack {
            Toggle("", isOn: Binding(get: { chosen.contains(path) }, set: { if $0 { chosen.insert(path) } else { chosen.remove(path) } }))
                .toggleStyle(.checkbox).labelsHidden()
            FileIcon(path: path, size: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1).truncationMode(.middle)
                ExplanationLine(path: path, isDirectory: true, size: size)
            }
            Spacer()
            Text(Fmt.bytes(size)).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}
