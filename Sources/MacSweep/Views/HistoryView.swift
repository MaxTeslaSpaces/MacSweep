import SwiftUI
import MacSweepCore

struct HistoryView: View {
    @EnvironmentObject var state: AppState
    @State private var trashSize: Int64 = 0
    @State private var expanded = Set<UUID>()
    @State private var confirmEmpty = false
    @State private var confirmClear = false

    var body: some View {
        let t = state.savingsTotals
        VStack(spacing: 0) {
            ScreenHeader(title: "History",
                         subtitle: "How much space each cleanup saved, and in total.",
                         help: "Every time you clean, remove, merge or uninstall something, MacSweep writes it down here. Items moved to the Trash are marked In Trash: the space comes back only when the Trash is emptied, then they are marked Freed. Merged duplicates are freed right away.")
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 14) {
                        StatTile(title: "Space freed", value: t.freed, icon: "checkmark.seal.fill", color: .green,
                                 note: t.since.map { "since \(Fmt.date($0))" } ?? "nothing yet",
                                 help: "Space really given back to your Mac: emptied Trash and merged duplicates.")
                        VStack(alignment: .leading, spacing: 8) {
                            StatTile(title: "Waiting in the Trash", value: trashSize, icon: "trash.fill", color: .orange,
                                     note: "frees when emptied",
                                     help: "Everything in your Trash right now, including things you deleted outside MacSweep.")
                        }
                        StatTile(title: "Cleaned this month", value: t.thisMonth, icon: "calendar", color: .blue,
                                 note: Date().formatted(.dateTime.month(.wide)),
                                 help: "Everything you removed or merged this month.")
                    }
                    HStack {
                        let s = state.sessionTotals
                        Text("Since you opened MacSweep: \(Fmt.bytes(s.freed)) freed, \(Fmt.bytes(s.inTrash)) moved to the Trash.")
                            .foregroundStyle(.secondary)
                        Spacer()
                        if trashSize > 0 {
                            Button { confirmEmpty = true } label: { Label("Empty Trash", systemImage: "trash.slash") }
                                .buttonStyle(.borderedProminent)
                                .help("Permanently delete what is in the Trash and get the space back.")
                        }
                    }

                    if state.savingsRuns.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "clock").font(.system(size: 44)).foregroundStyle(.tertiary)
                            Text("No cleanups yet").font(.title3)
                            Text("When you clean something, each run shows up here with how much it saved.")
                                .foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity).padding(40)
                    } else {
                        ForEach(groupedByDay(), id: \.0) { day, runs in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(day).font(.title3.weight(.semibold))
                                    Spacer()
                                    Text(Fmt.bytes(runs.filter { $0.kind != .emptiedTrash }.reduce(0) { $0 + $1.bytes }) + " cleaned")
                                        .foregroundStyle(.secondary)
                                }
                                ForEach(runs) { run in runCard(run) }
                            }
                        }
                        HStack {
                            Spacer()
                            Button("Clear History…") { confirmClear = true }.buttonStyle(.link)
                                .help("Forget this list. Nothing on your Mac changes.")
                        }
                    }
                }
                .padding(.horizontal, 28).padding(.bottom, 24)
            }
        }
        .task(id: state.savingsRuns.count) {
            trashSize = await Task.detached { Cleaner.trashSize() }.value
            // Trash emptied outside MacSweep (in Finder): count those runs as freed.
            if SavingsLog.markWaitingAsFreedIfTrashEmpty(trashSize: trashSize) { state.savingsRuns = SavingsLog.all() }
        }
        .confirmationDialog("Empty the Trash?", isPresented: $confirmEmpty) {
            Button("Empty Trash (\(Fmt.bytes(trashSize)))", role: .destructive) { state.emptyTrash() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Everything in the Trash is deleted for good and the space comes back to your Mac.") }
        .confirmationDialog("Clear the history?", isPresented: $confirmClear) {
            Button("Clear History", role: .destructive) { state.clearHistory() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Only this list is cleared. Nothing on your Mac changes.") }
    }

    func groupedByDay() -> [(String, [SavingsRun])] {
        let cal = Calendar.current
        var order: [String] = []
        var groups: [String: [SavingsRun]] = [:]
        for r in state.savingsRuns {
            let key: String
            if cal.isDateInToday(r.date) { key = "Today" }
            else if cal.isDateInYesterday(r.date) { key = "Yesterday" }
            else { key = DateFormatter.localizedString(from: r.date, dateStyle: .long, timeStyle: .none) }
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(r)
        }
        return order.map { ($0, groups[$0]!) }
    }

    func runCard(_ run: SavingsRun) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(run.date.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
                RunSummary(run: run)
                Button { toggle(run.id) } label: {
                    Image(systemName: "chevron.right").rotationEffect(.degrees(expanded.contains(run.id) ? 90 : 0))
                }.buttonStyle(.plain).foregroundStyle(.secondary).help("Show what was removed")
            }
            if expanded.contains(run.id) {
                Divider()
                ForEach(run.items.prefix(50), id: \.path) { i in
                    HStack {
                        Text(Fmt.path(i.path)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(Fmt.bytes(i.size)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.callout).padding(.leading, 72)
                }
                if run.items.count > 50 { Text("and \(run.items.count - 50) more").font(.caption).foregroundStyle(.secondary).padding(.leading, 72) }
            }
        }
        .card()
    }

    func toggle(_ id: UUID) { if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) } }
}

struct StatTile: View {
    let title: String
    let value: Int64
    let icon: String
    let color: Color
    let note: String
    let help: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon).foregroundStyle(color).font(.headline)
            Text(Fmt.bytes(value)).font(.system(size: 30, weight: .bold)).monospacedDigit()
            Text(note).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .help(help)
    }
}
