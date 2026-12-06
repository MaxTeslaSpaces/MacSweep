import SwiftUI
import MacSweepCore

/// Small (i) button that opens a plain English explanation.
struct InfoButton: View {
    let title: String
    let text: String
    @State private var shown = false
    var body: some View {
        Button { shown.toggle() } label: {
            Image(systemName: "info.circle").foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help("What is this?")
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                Text(text).fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(width: 320)
        }
    }
}

/// Big title at the top of each screen, with a one line explanation of what the screen is for.
struct ScreenHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    var help: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(title).font(.largeTitle.weight(.bold))
                    if let help { InfoButton(title: title, text: help) }
                }
                Text(subtitle).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            trailing()
        }
        .padding(.horizontal, 28)
        .padding(.top, 22)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension ScreenHeader where Trailing == EmptyView {
    init(title: String, subtitle: String, help: String? = nil) {
        self.init(title: title, subtitle: subtitle, help: help) { EmptyView() }
    }
}

struct SafenessBadge: View {
    let safeness: Safeness
    var body: some View {
        Text(safeness.rawValue)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
            .help(explanation)
    }
    var color: Color {
        switch safeness { case .safe: return .green; case .review: return .orange; case .info: return .blue }
    }
    var explanation: String {
        switch safeness {
        case .safe: return "Your Mac or the app recreates these automatically. Removing them does not lose any of your work."
        case .review: return "These may be things you want to keep. Look through the list and tick only what you no longer need."
        case .info: return "A suggestion you carry out yourself in another app. MacSweep does not remove anything here."
        }
    }
}

/// Horizontal bar showing how big something is compared to the biggest item in the list.
struct SizeBar: View {
    let fraction: Double
    var color: Color = .accentColor
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.12))
                Capsule().fill(color.gradient).frame(width: max(3, g.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: 6)
    }
}

/// Shown on screens that need a scan first.
struct NeedsScanView: View {
    @EnvironmentObject var state: AppState
    let what: String
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "magnifyingglass.circle").font(.system(size: 56)).foregroundStyle(.tint)
            Text("Scan your Mac first").font(.title2.weight(.semibold))
            Text("MacSweep needs to look through your files before it can show \(what). This only reads your files, it never changes anything.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 420)
            if state.isScanning {
                ScanProgressView()
            } else {
                ScanButtons()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }
}

struct ScanButtons: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        HStack(spacing: 10) {
            Button { state.startScan(.wholeMac) } label: {
                Label("Scan Entire Mac", systemImage: "internaldrive").frame(minWidth: 150)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .help("Looks at everything on your Mac's main disk. Takes a minute or two on a full Mac.")

            Button { state.startScan(.home) } label: {
                Label("Scan My Files Only", systemImage: "house").frame(minWidth: 150)
            }
            .controlSize(.large)
            .help("Looks only at your own home folder (Documents, Desktop, Movies, Downloads and so on). Faster.")

            Button { chooseFolder() } label: { Label("Choose Folder…", systemImage: "folder") }
                .controlSize(.large)
                .help("Scan one folder or an external drive.")
        }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Scan"
        panel.message = "Choose a folder or drive for MacSweep to measure"
        if panel.runModal() == .OK, let url = panel.url { state.startScan(.folder(url.path)) }
    }
}

struct ScanProgressView: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.large)
            Text("Scanning \(state.scanTarget.label)…").font(.headline)
            Text("\(Fmt.count(state.scanFiles)) files, \(Fmt.bytes(state.scanBytes)) so far · \(Int(state.scanSeconds)) s")
                .monospacedDigit().foregroundStyle(.secondary)
            Text(state.scanCurrent).font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: 460)
            Button("Stop") { state.cancelScan() }.help("Stop scanning. Nothing has been changed on your Mac.")
        }
    }
}

/// Common right click menu for any file or folder.
struct FileContextMenu: View {
    @EnvironmentObject var state: AppState
    let path: String
    var size: Int64 = 0
    var body: some View {
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
        Button("Open") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
        Button("Quick Look") { QuickLook.show(path) }
        Divider()
        Button("Copy Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(Safety.normalized(path), forType: .string)
        }
        Divider()
        Button("Move to Trash", role: .destructive) {
            Task { await state.trash([Safety.normalized(path)], sizes: [Safety.normalized(path): size]) }
        }
        .disabled(!Safety.canRemove(path))
    }
}

enum QuickLook {
    static func show(_ path: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/qlmanage")
        p.arguments = ["-p", path]
        p.standardOutput = Pipe(); p.standardError = Pipe()
        try? p.run()
    }
}

/// The icon Finder shows for a file.
struct FileIcon: View {
    let path: String
    var size: CGFloat = 20
    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: path))
            .resizable().frame(width: size, height: size)
    }
}

struct CardStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(18)
            .background(.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.secondary.opacity(0.15)))
            .shadow(color: .black.opacity(0.04), radius: 6, y: 2)
    }
}

extension View {
    func card() -> some View { modifier(CardStyle()) }
}

/// A fixed palette so each top folder keeps its color across the app.
enum Palette {
    static let colors: [Color] = [
        Color(red: 0.25, green: 0.47, blue: 0.96), Color(red: 0.96, green: 0.55, blue: 0.20),
        Color(red: 0.20, green: 0.72, blue: 0.53), Color(red: 0.85, green: 0.30, blue: 0.48),
        Color(red: 0.55, green: 0.40, blue: 0.92), Color(red: 0.13, green: 0.70, blue: 0.84),
        Color(red: 0.92, green: 0.75, blue: 0.20), Color(red: 0.55, green: 0.62, blue: 0.70),
    ]
    static func color(_ i: Int) -> Color { colors[i % colors.count] }
    static let other = Color.gray.opacity(0.5)
}
