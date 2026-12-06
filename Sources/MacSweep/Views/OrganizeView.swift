import SwiftUI
import MacSweepCore

struct OrganizeView: View {
    @State private var folder: String?
    @State private var scheme: Organizer.Scheme = .byKind
    @State private var plan: Organizer.Plan?
    @State private var selected = Set<String>()
    @State private var busy = false
    @State private var message: String?
    @State private var history: [Organizer.HistoryEntry] = []
    @State private var confirm = false

    var body: some View {
        VStack(spacing: 0) {
            ScreenHeader(title: "Organize",
                         subtitle: "Tidy a messy folder by sorting its loose files into neat folders. You see the plan first, and you can undo it.",
                         help: "Pick a folder such as Desktop, Downloads or Documents. MacSweep looks at the files sitting directly in it (not inside your existing folders) and suggests where each one should go: Screenshots, Invoices and Receipts, PDFs, Images, Videos and so on. Untick anything you want left where it is. Nothing moves until you click Organize, and Undo puts everything back exactly as it was.")
            if let plan {
                planView(plan)
            } else {
                chooser
            }
        }
        .onAppear {
            history = Organizer.history()
            if CommandLine.arguments.contains("organize") && plan == nil {
                folder = NSHomeDirectory() + "/Desktop"
                makePlan()
            }
        }
        .alert("Organize", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") { message = nil }
        } message: { Text(message ?? "") }
    }

    var chooser: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("1. Choose a folder").font(.title3.weight(.semibold))
                    HStack(spacing: 10) {
                        quick("Desktop", "menubar.dock.rectangle")
                        quick("Downloads", "arrow.down.circle")
                        quick("Documents", "doc")
                        Button { pick() } label: { Label("Other Folder…", systemImage: "folder") }.controlSize(.large)
                    }
                    if let folder {
                        Label(Fmt.path(folder), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                }
                .card()

                VStack(alignment: .leading, spacing: 12) {
                    Text("2. Choose how to sort").font(.title3.weight(.semibold))
                    ForEach(Organizer.Scheme.allCases) { s in
                        Button { scheme = s } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: scheme == s ? "largecircle.fill.circle" : "circle").foregroundStyle(.tint)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(s.rawValue).font(.headline)
                                    Text(s.explanation).font(.callout).foregroundStyle(.secondary)
                                }
                                Spacer()
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
                .card()

                HStack {
                    Spacer()
                    Button { makePlan() } label: {
                        if busy { ProgressView().controlSize(.small) } else { Label("Show Me the Plan", systemImage: "list.bullet.rectangle") }
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(folder == nil || busy)
                    .help("Nothing moves yet. You will see exactly where every file would go.")
                }

                if !history.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Recent tidy ups").font(.title3.weight(.semibold))
                        ForEach(history) { h in
                            HStack {
                                Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
                                Text("\(Fmt.path(h.journal.folder)): \(h.journal.moves.count) files moved")
                                Text(Fmt.relative(h.journal.date)).foregroundStyle(.secondary)
                                Spacer()
                                Button("Undo") { undo(h) }.help("Move these files back to where they were")
                            }
                        }
                    }
                    .card()
                }
            }
            .padding(.horizontal, 28).padding(.bottom, 24)
        }
    }

    func planView(_ plan: Organizer.Plan) -> some View {
        VStack(spacing: 0) {
            if plan.moves.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.seal").font(.system(size: 48)).foregroundStyle(.green)
                    Text("Nothing to organize: there are no loose files in this folder.").font(.title3)
                    Button("Back") { self.plan = nil }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14, alignment: .top)], spacing: 14) {
                        ForEach(plan.groups) { g in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Image(systemName: "folder.fill").foregroundStyle(.tint)
                                    Text(g.name).font(.headline)
                                    Spacer()
                                    Text(g.moves.count == 1 ? "1 file" : "\(g.moves.count) files").foregroundStyle(.secondary)
                                }
                                Divider()
                                ForEach(g.moves.prefix(40)) { m in
                                    HStack(spacing: 8) {
                                        Toggle("", isOn: Binding(get: { selected.contains(m.source) },
                                                                 set: { if $0 { selected.insert(m.source) } else { selected.remove(m.source) } }))
                                            .toggleStyle(.checkbox).labelsHidden()
                                        FileIcon(path: m.source, size: 16)
                                        Text(m.name).lineLimit(1).truncationMode(.middle)
                                        Spacer()
                                    }
                                    .help("Will move to \(Fmt.path((m.destination as NSString).deletingLastPathComponent))")
                                }
                                if g.moves.count > 40 {
                                    Text("and \(g.moves.count - 40) more").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .card()
                        }
                    }
                    .padding(.horizontal, 28).padding(.bottom, 16)
                }
                HStack {
                    Button("Back") { self.plan = nil }
                    Text("\(selected.count) of \(plan.moves.count) files will be moved into \(plan.groups.count) folders inside \(Fmt.path(plan.folder))")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button { confirm = true } label: {
                        if busy { ProgressView().controlSize(.small) } else { Label("Organize", systemImage: "wand.and.stars") }
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(selected.isEmpty || busy)
                }
                .padding(.horizontal, 28).padding(.vertical, 12).background(.bar)
                .confirmationDialog("Move \(selected.count) files into folders?", isPresented: $confirm) {
                    Button("Organize") { run(plan) }
                    Button("Cancel", role: .cancel) {}
                } message: { Text("You can undo this at any time from the Organize screen.") }
            }
        }
    }

    func quick(_ name: String, _ icon: String) -> some View {
        let path = NSHomeDirectory() + "/" + name
        return Button { folder = path } label: { Label(name, systemImage: icon) }
            .controlSize(.large)
            .buttonStyle(.bordered)
            .tint(folder == path ? .accentColor : nil)
    }

    func pick() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        panel.message = "Choose a folder to tidy up"
        if panel.runModal() == .OK, let url = panel.url {
            if Organizer.canOrganize(url.path) { folder = url.path }
            else { message = "For safety, MacSweep only organizes folders inside your home folder or on external drives, and never your Library or the home folder itself." }
        }
    }

    func makePlan() {
        guard let folder else { return }
        busy = true
        let s = scheme
        Task.detached {
            let p = Organizer.plan(folder: folder, scheme: s)
            await MainActor.run {
                plan = p
                selected = Set(p.moves.map(\.source))
                busy = false
            }
        }
    }

    func run(_ plan: Organizer.Plan) {
        busy = true
        let chosen = selected
        Task.detached {
            let r = Organizer.apply(plan, only: chosen)
            await MainActor.run {
                busy = false
                self.plan = nil
                history = Organizer.history()
                message = r.failures.isEmpty
                    ? "Done. \(r.moved) files were sorted into folders. Use Undo below if you change your mind."
                    : "\(r.moved) files sorted. \(r.failures.count) could not be moved: " + r.failures.prefix(3).map { "\(($0.0 as NSString).lastPathComponent) (\($0.1))" }.joined(separator: ", ")
            }
        }
    }

    func undo(_ h: Organizer.HistoryEntry) {
        Task.detached {
            let r = Organizer.undo(h.url, h.journal)
            await MainActor.run {
                history = Organizer.history()
                message = r.failures.isEmpty ? "Undone. \(r.restored) files are back where they were."
                    : "\(r.restored) files restored, \(r.failures.count) could not be (they were moved or renamed since)."
            }
        }
    }
}
