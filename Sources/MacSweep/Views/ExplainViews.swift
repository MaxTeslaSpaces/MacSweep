import SwiftUI
import MacSweepCore

extension Explanation.Verdict {
    var color: Color {
        switch self { case .safe: return .green; case .careful: return .orange; case .keep: return .blue; case .unknown: return .gray }
    }
    var icon: String {
        switch self {
        case .safe: return "checkmark.circle.fill"
        case .careful: return "exclamationmark.triangle.fill"
        case .keep: return "lock.fill"
        case .unknown: return "questionmark.circle.fill"
        }
    }
}

struct VerdictPill: View {
    let verdict: Explanation.Verdict
    var compact = false
    var body: some View {
        Label(verdict.rawValue, systemImage: verdict.icon)
            .labelStyle(.titleAndIcon)
            .font((compact ? Font.caption2 : Font.caption).weight(.semibold))
            .padding(.horizontal, compact ? 6 : 8).padding(.vertical, 2)
            .background(verdict.color.opacity(0.14), in: Capsule())
            .foregroundStyle(verdict.color)
            .fixedSize()
    }
}

/// One line under an item: colored label, plain English summary, and the (i) button for the full story.
struct ExplanationLine: View {
    let path: String
    let isDirectory: Bool
    var size: Int64 = 0
    @State private var exp: Explanation?

    var body: some View {
        HStack(spacing: 6) {
            if let exp {
                VerdictPill(verdict: exp.verdict, compact: true)
                Text(exp.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    .help(exp.summary)
            }
            ExplainButton(path: path, isDirectory: isDirectory, size: size) { exp = $0 }
        }
        .task(id: path) { exp = Explainer.explain(path: path, isDirectory: isDirectory) }
    }
}

struct ExplainButton: View {
    let path: String
    let isDirectory: Bool
    var size: Int64 = 0
    var onUpdate: ((Explanation) -> Void)? = nil
    @State private var shown = false

    var body: some View {
        Button { shown.toggle() } label: { Image(systemName: "info.circle") }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .help("What is this, who uses it, and is it safe to delete?")
            .popover(isPresented: $shown, arrowEdge: .trailing) {
                ExplanationCard(path: path, isDirectory: isDirectory, size: size, onUpdate: onUpdate)
            }
    }
}

struct ExplanationCard: View {
    let path: String
    let isDirectory: Bool
    let size: Int64
    var onUpdate: ((Explanation) -> Void)?
    @State private var exp: Explanation?
    @State private var asking = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                FileIcon(path: path, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text((path as NSString).lastPathComponent).font(.headline).lineLimit(2)
                    Text(Fmt.path(Safety.normalized(path))).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                }
                Spacer()
                if size > 0 { Text(Fmt.bytes(size)).font(.headline).monospacedDigit() }
            }
            if let exp {
                HStack {
                    VerdictPill(verdict: exp.verdict)
                    if exp.fromAI { Label("Explained by Claude", systemImage: "sparkles").font(.caption).foregroundStyle(.secondary) }
                }
                section("What it is", exp.whatItIs)
                if !exp.usedBy.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Used by").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(exp.usedBy.prefix(6)) { app in
                            HStack(spacing: 8) {
                                if let p = app.path { FileIcon(path: p, size: 18) } else { Image(systemName: "app.dashed").frame(width: 18) }
                                Text(app.name)
                                Spacer()
                                Text(app.status).font(.caption)
                                    .foregroundStyle(app.running ? .green : (app.installed ? .secondary : .orange))
                            }
                        }
                    }
                }
                section("If you delete it", exp.ifDeleted)
                section("Advice", exp.advice)
                if exp.verdict == .unknown || exp.fromAI || !AIExplainer.isAvailable {
                    Divider()
                    askClaude
                } else {
                    Divider()
                    HStack {
                        Text("Want a second opinion?").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        askButton(label: "Ask Claude")
                    }
                }
            }
            HStack {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                Spacer()
            }
        }
        .padding(18)
        .frame(width: 380)
        .task { exp = Explainer.explain(path: path, isDirectory: isDirectory) }
    }

    @ViewBuilder var askClaude: some View {
        VStack(alignment: .leading, spacing: 6) {
            if AIExplainer.isAvailable {
                HStack {
                    Text(exp?.fromAI == true ? "Ask again for a fresh answer." : "Get an explanation from Claude.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    askButton(label: exp?.fromAI == true ? "Ask Again" : "Ask Claude")
                }
                Text("Sends only the name of this item and the names inside it, never the contents of your files.")
                    .font(.caption2).foregroundStyle(.tertiary)
            } else {
                Text("Tip: install Claude Code (claude.com/claude-code) and MacSweep can ask Claude about anything it does not recognize.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }
    }

    func askButton(label: String) -> some View {
        Button {
            asking = true; error = nil
            Task {
                do {
                    let e = try await AIExplainer.ask(path: path, size: size)
                    exp = e
                    onUpdate?(e)
                } catch { self.error = error.localizedDescription }
                asking = false
            }
        } label: {
            if asking { ProgressView().controlSize(.small) } else { Label(label, systemImage: "sparkles") }
        }
        .disabled(asking)
    }

    func section(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}
