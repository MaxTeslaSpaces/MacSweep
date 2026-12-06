import SwiftUI
import MacSweepCore

struct LargeFileRow: Identifiable, Hashable {
    let id: String
    let path: String
    let name: String
    let folder: String
    let size: Int64
    let modified: Date?
    let kindLabel: String
}

struct LargeFilesView: View {
    @EnvironmentObject var state: AppState
    @State private var minSizeMB: Double = 100
    @State private var kindFilter = "All"
    @State private var selection = Set<String>()
    @State private var sortOrder = [KeyPathComparator(\LargeFileRow.size, order: .reverse)]
    @State private var confirm = false
    @State private var includeAppData = false

    static let kinds = ["All", "Videos", "Images", "Audio", "Archives", "Disk images", "Apps and packages", "Other"]

    func kind(of name: String, isPackage: Bool) -> String {
        if isPackage { return "Apps and packages" }
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "mov", "mp4", "m4v", "avi", "mkv", "mxf", "braw", "r3d", "webm", "insv", "lrv", "mts": return "Videos"
        case "jpg", "jpeg", "png", "heic", "tif", "tiff", "raw", "cr2", "cr3", "nef", "arw", "dng", "psd", "gif": return "Images"
        case "wav", "aif", "aiff", "mp3", "m4a", "flac", "caf": return "Audio"
        case "zip", "rar", "7z", "tar", "gz", "tgz", "xz", "bz2": return "Archives"
        case "dmg", "iso", "img", "sparseimage", "vdi", "vmdk", "qcow2", "pkg", "xip": return "Disk images"
        default: return "Other"
        }
    }

    var rows: [LargeFileRow] {
        guard let root = state.root else { return [] }
        let min = Int64(minSizeMB * 1_000_000)
        return root.allFiles(minSize: min).compactMap { f in
            let p = Safety.normalized(f.path)
            if !includeAppData && !Safety.isUserContent(p) { return nil }
            let k = kind(of: f.name, isPackage: f.kind == .package)
            if kindFilter != "All" && k != kindFilter { return nil }
            return LargeFileRow(id: p, path: p, name: f.name, folder: Fmt.path((p as NSString).deletingLastPathComponent),
                                size: f.size, modified: f.modified, kindLabel: k)
        }
        .sorted(using: sortOrder)
    }

    var body: some View {
        if state.root == nil {
            NeedsScanView(what: "your largest files")
        } else {
            let list = rows
            VStack(spacing: 0) {
                ScreenHeader(title: "Large Files",
                             subtitle: "Your biggest files, wherever they are. Great for finding old video exports and footage.",
                             help: "Every file bigger than the size you choose, sorted biggest first. Click a column title to sort differently. Select files and press Move to Trash, or right click a file to open it or see it in Finder. Apps and libraries count as one item.")
                HStack(spacing: 16) {
                    Picker("Show", selection: $kindFilter) {
                        ForEach(Self.kinds, id: \.self) { Text($0) }
                    }.frame(width: 220)
                    HStack {
                        Text("Bigger than")
                        Slider(value: $minSizeMB, in: 10...5000).frame(width: 180)
                            .help("Only show files bigger than this")
                        Text(Fmt.bytes(Int64(minSizeMB * 1_000_000))).monospacedDigit().frame(width: 70, alignment: .leading)
                    }
                    Toggle("Include app files", isOn: $includeAppData).toggleStyle(.checkbox).lineLimit(1).fixedSize()
                        .help("Off: only your own files (documents, videos, downloads). On: also files inside apps' data folders and hidden folders, for advanced users.")
                    Spacer()
                    Text("\(list.count) files · \(Fmt.bytes(list.reduce(0) { $0 + $1.size }))").foregroundStyle(.secondary)
                }
                .padding(.horizontal, 28).padding(.bottom, 10)
                .fixedSize(horizontal: false, vertical: true)

                Table(list, selection: $selection, sortOrder: $sortOrder) {
                    TableColumn("Name", value: \.name) { r in
                        HStack { FileIcon(path: r.path, size: 18); Text(r.name).lineLimit(1) }
                    }
                    TableColumn("Size", value: \.size) { r in Text(Fmt.bytes(r.size)).monospacedDigit() }.width(90)
                    TableColumn("Kind", value: \.kindLabel) { r in Text(r.kindLabel).foregroundStyle(.secondary) }.width(110)
                    TableColumn("What is it") { r in ExplanationLine(path: r.path, isDirectory: false, size: r.size) }.width(min: 200, ideal: 280)
                    TableColumn("Changed", value: \.modified, comparator: OptionalDateComparator()) { r in
                        Text(Fmt.relative(r.modified)).foregroundStyle(.secondary)
                    }.width(120)
                    TableColumn("Folder", value: \.folder) { r in
                        Text(r.folder).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    if let id = ids.first, let r = list.first(where: { $0.id == id }) {
                        FileContextMenu(path: r.path, size: r.size)
                    }
                } primaryAction: { ids in
                    NSWorkspace.shared.activateFileViewerSelecting(ids.map { URL(fileURLWithPath: $0) })
                }
                .frame(maxHeight: .infinity)
                .layoutPriority(1)

                let chosen = list.filter { selection.contains($0.id) }
                HStack {
                    Text(chosen.isEmpty ? "Select files to remove them. Double click to show in Finder."
                                        : "\(chosen.count) selected · \(Fmt.bytes(chosen.reduce(0) { $0 + $1.size }))")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting(chosen.map { URL(fileURLWithPath: $0.path) })
                    }.disabled(chosen.isEmpty)
                    Button("Move to Trash") { confirm = true }
                        .buttonStyle(.borderedProminent).disabled(chosen.isEmpty)
                        .help("Moves the selected files to the Trash. You can put them back from the Trash.")
                }
                .padding(.horizontal, 28).padding(.vertical, 12).background(.bar)
                .confirmationDialog("Move \(chosen.count) file(s) to the Trash?", isPresented: $confirm) {
                    Button("Move to Trash") {
                        var sizes: [String: Int64] = [:]
                        chosen.forEach { sizes[$0.path] = $0.size }
                        Task { await state.trash(chosen.map(\.path), sizes: sizes, title: "Removed large files"); selection = [] }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: { Text("This frees \(Fmt.bytes(chosen.reduce(0) { $0 + $1.size })) once the Trash is emptied.") }
            }
        }
    }
}

struct OptionalDateComparator: SortComparator {
    var order: SortOrder = .forward
    func compare(_ a: Date?, _ b: Date?) -> ComparisonResult {
        let x = a ?? .distantPast, y = b ?? .distantPast
        if x == y { return .orderedSame }
        let r: ComparisonResult = x < y ? .orderedAscending : .orderedDescending
        return order == .forward ? r : (r == .orderedAscending ? .orderedDescending : .orderedAscending)
    }
}
