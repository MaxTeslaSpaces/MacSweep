import SwiftUI
import MacSweepCore

struct OverviewView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ScreenHeader(title: "Overview",
                             subtitle: "See what fills your Mac and how much space you can get back.",
                             help: "Start here. Scan your Mac, then MacSweep shows what is using space and suggests what can be safely removed. Nothing is ever removed until you click a Clean or Move to Trash button, and everything goes to the Trash first so you can undo.")
                VStack(alignment: .leading, spacing: 18) {
                    DiskCard()
                    if !state.savingsRuns.isEmpty { SavingsCard() }
                    if state.isScanning {
                        ScanProgressView().frame(maxWidth: .infinity).card()
                    } else if state.root == nil {
                        HowItWorksCard()
                    } else {
                        ResultsCards()
                    }
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 28)
            }
        }
    }
}

struct DiskCard: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        if let v = state.volume {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Image(systemName: "internaldrive.fill").font(.title).foregroundStyle(.tint)
                    VStack(alignment: .leading) {
                        Text(v.name).font(.title2.weight(.semibold))
                        Text("\(Fmt.bytes(v.total)) disk").foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing) {
                        Text(Fmt.bytes(v.available)).font(.title.weight(.bold)).monospacedDigit()
                        Text("available").foregroundStyle(.secondary)
                    }
                }
                GeometryReader { g in
                    let total = Double(max(v.total, 1))
                    HStack(spacing: 2) {
                        RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.gradient)
                            .frame(width: g.size.width * Double(v.used) / total)
                            .help("Used: \(Fmt.bytes(v.used))")
                        if v.purgeable > 0 {
                            RoundedRectangle(cornerRadius: 6).fill(Color.teal.opacity(0.6))
                                .frame(width: max(2, g.size.width * Double(v.purgeable) / total))
                                .help("Purgeable: \(Fmt.bytes(v.purgeable)). macOS frees this by itself when needed.")
                        }
                        RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.15))
                    }
                }
                .frame(height: 22)
                HStack(spacing: 18) {
                    legend(.accentColor, "Used", v.used)
                    if v.purgeable > 0 {
                        legend(.teal, "Purgeable", v.purgeable)
                        InfoButton(title: "Purgeable space",
                                   text: "Space macOS counts as free because it can clear it on its own when needed, such as iCloud files that are also online and old Time Machine snapshots. You do not need to do anything about it.")
                    }
                    legend(.secondary.opacity(0.4), "Free", v.reallyFree)
                }
                .font(.callout)
            }
            .card()
        }
    }

    func legend(_ c: Color, _ t: String, _ n: Int64) -> some View {
        HStack(spacing: 6) {
            Circle().fill(c).frame(width: 9, height: 9)
            Text(t).foregroundStyle(.secondary)
            Text(Fmt.bytes(n)).fontWeight(.medium).monospacedDigit()
        }
    }
}

struct HowItWorksCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("How it works").font(.title2.weight(.semibold))
            HStack(alignment: .top, spacing: 16) {
                step(1, "magnifyingglass", "Scan", "MacSweep measures every folder and file. It only looks, it does not change anything.")
                step(2, "list.bullet.clipboard", "Review", "See what takes space, plus suggestions marked Safe or Review first, with an explanation for each.")
                step(3, "sparkles", "Clean", "Tick what you want gone and click Clean. Items go to the Trash, so you can always put them back.")
            }
            Divider()
            ScanButtons()
        }
        .card()
    }

    func step(_ n: Int, _ icon: String, _ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                Circle().fill(Color.accentColor.opacity(0.12)).frame(width: 44, height: 44)
                Image(systemName: icon).font(.title3).foregroundStyle(.tint)
            }
            Text("\(n). \(title)").font(.headline)
            Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ResultsCards: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Headline: what can be freed
            HStack(spacing: 18) {
                Image(systemName: "sparkles").font(.system(size: 40)).foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 4) {
                    if state.isBuildingSuggestions {
                        Text("Looking for things you can remove…").font(.title2.weight(.semibold))
                    } else {
                        Text("You can free up to \(Fmt.bytes(state.reclaimableTotal))").font(.title2.weight(.semibold))
                        Text("Safe items are already ticked. Items marked Review first need a quick look from you.")
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("Review Cleanup") { state.screen = .suggestions }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(state.isBuildingSuggestions)
            }
            .card()

            // Categories
            let cats = Suggestion.Category.allCases.filter { $0 != .tips }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 14)], spacing: 14) {
                ForEach(cats, id: \.self) { cat in
                    let total = state.suggestions.filter { $0.category == cat }.reduce(Int64(0)) { $0 + $1.total }
                    CategoryTile(title: cat.rawValue, icon: icon(cat), value: total, explanation: explain(cat),
                                 emptyText: state.isBuildingSuggestions ? "Checking…" : "Nothing to clean") {
                        state.screen = .suggestions
                    }
                }
                CategoryTile(title: "Duplicate files", icon: "square.on.square",
                             value: state.duplicateGroups.reduce(Int64(0)) { $0 + $1.reclaimable },
                             explanation: "Exact copies of the same file in more than one place.",
                             emptyText: state.duplicatesSearched ? "None found" : "Not checked yet") {
                    state.screen = .duplicates
                }
            }

            // Biggest folders
            if let root = state.root {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Biggest folders in \(root.name)").font(.title3.weight(.semibold))
                        Spacer()
                        Button("Open Space Map") { state.screen = .spaceMap }
                    }
                    let top = Array(root.children.prefix(8))
                    let maxSize = Double(top.first?.size ?? 1)
                    ForEach(Array(top.enumerated()), id: \.element.id) { i, n in
                        HStack(spacing: 10) {
                            Circle().fill(Palette.color(i)).frame(width: 10, height: 10)
                            Text(n.name.isEmpty ? Fmt.path(n.path) : n.name).frame(width: 220, alignment: .leading).lineLimit(1)
                            SizeBar(fraction: Double(n.size) / maxSize, color: Palette.color(i))
                            Text(Fmt.bytes(n.size)).monospacedDigit().frame(width: 90, alignment: .trailing)
                        }
                        .contextMenu { FileContextMenu(path: n.path, size: n.size) }
                    }
                    HStack {
                        Text("Scanned \(Fmt.count(state.scanFiles)) files in \(Int(state.scanSeconds)) seconds")
                        Spacer()
                        Button("Scan Again") { state.startScan() }.help("Measure everything again, for example after cleaning in another app.")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                .card()
            }
        }
    }

    func icon(_ c: Suggestion.Category) -> String {
        switch c {
        case .system: return "gearshape.2"
        case .creative: return "film"
        case .developer: return "hammer"
        case .files: return "doc"
        case .apps: return "square.grid.2x2"
        case .tips: return "lightbulb"
        }
    }

    func explain(_ c: Suggestion.Category) -> String {
        switch c {
        case .system: return "Caches, logs, the Trash and other leftovers macOS and apps rebuild by themselves."
        case .creative: return "Render and preview files from Final Cut, Premiere and Resolve."
        case .developer: return "Build files and downloaded packages from coding tools."
        case .files: return "Your own big or old files, installers and device backups."
        case .apps: return "Apps you have not opened in a long time."
        case .tips: return ""
        }
    }
}

struct CategoryTile: View {
    let title: String
    let icon: String
    let value: Int64
    let explanation: String
    var emptyText = "Nothing to clean"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: icon).font(.title2).foregroundStyle(.tint)
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                }
                Text(title).font(.headline)
                Text(value > 0 ? Fmt.bytes(value) : emptyText)
                    .font(value > 0 ? .title2.weight(.bold) : .callout)
                    .foregroundStyle(value > 0 ? .primary : .secondary)
                    .monospacedDigit()
                Text(explanation).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .contentShape(Rectangle())
            .card()
        }
        .buttonStyle(.plain)
        .help(explanation)
    }
}


struct SavingsCard: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        let all = state.savingsTotals
        let session = state.sessionTotals
        HStack(spacing: 18) {
            Image(systemName: "checkmark.seal.fill").font(.system(size: 34)).foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 4) {
                Text("You have freed \(Fmt.bytes(all.freed)) with MacSweep").font(.title3.weight(.semibold))
                Text("This session: \(Fmt.bytes(session.freed)) freed, \(Fmt.bytes(session.inTrash)) waiting in the Trash.")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("See History") { state.screen = .history }
        }
        .card()
    }
}
