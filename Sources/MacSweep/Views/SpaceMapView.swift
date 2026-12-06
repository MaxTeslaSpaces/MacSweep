import SwiftUI
import MacSweepCore

struct SpaceMapView: View {
    @EnvironmentObject var state: AppState
    @State private var focus: FileNode?
    @State private var hovered: FileNode?

    var body: some View {
        if let root = state.root {
            let current = focus ?? root
            VStack(spacing: 0) {
                ScreenHeader(title: "Space Map",
                             subtitle: "Every folder, sized by how much space it uses. Click a slice or a row to look inside.",
                             help: "The rings show folders inside folders: the inner ring is the folder you are looking at, the outer rings are the folders inside it. Bigger slices use more space. Gray slices are many small files grouped together. Right click any row to show it in Finder or move it to the Trash.")
                Breadcrumbs(node: current) { focus = $0 }
                    .padding(.horizontal, 28).padding(.bottom, 8)
                HSplitView {
                    VStack {
                        Sunburst(root: current, hovered: $hovered) { tapped in
                            if tapped === current { focus = current.parent ?? root }
                            else if tapped.kind == .directory && !tapped.children.isEmpty { focus = tapped }
                        }
                        .padding(20)
                        HoverCaption(node: hovered ?? current)
                            .padding(.bottom, 16)
                    }
                    .frame(minWidth: 360)

                    FolderList(node: current, hovered: $hovered) { focus = $0 }
                        .frame(minWidth: 380)
                }
            }
            .onChange(of: state.root) { _ in focus = nil }
        } else {
            NeedsScanView(what: "the space map")
        }
    }
}

struct Breadcrumbs: View {
    let node: FileNode
    let go: (FileNode) -> Void
    var body: some View {
        var chain: [FileNode] = []
        var n: FileNode? = node
        while let x = n { chain.insert(x, at: 0); n = x.parent }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(Array(chain.enumerated()), id: \.element.id) { i, c in
                    if i > 0 { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary) }
                    Button(c.name) { go(c) }
                        .buttonStyle(.plain)
                        .foregroundStyle(i == chain.count - 1 ? Color.primary : Color.accentColor)
                        .fontWeight(i == chain.count - 1 ? .semibold : .regular)
                }
            }
        }
    }
}

struct HoverCaption: View {
    let node: FileNode
    var body: some View {
        VStack(spacing: 2) {
            Text(node.name.isEmpty ? "Small files" : node.name).font(.headline).lineLimit(1)
            Text("\(Fmt.bytes(node.size)) · \(Fmt.count(node.fileCount)) files").foregroundStyle(.secondary).monospacedDigit()
        }
    }
}

struct FolderList: View {
    @EnvironmentObject var state: AppState
    let node: FileNode
    @Binding var hovered: FileNode?
    let open: (FileNode) -> Void

    var body: some View {
        let maxSize = Double(node.children.first?.size ?? 1)
        List {
            if let parent = node.parent {
                Button { open(parent) } label: {
                    Label("Back to \(parent.name)", systemImage: "arrow.uturn.backward")
                }.buttonStyle(.plain).foregroundStyle(.tint)
            }
            ForEach(Array(node.children.enumerated()), id: \.element.id) { i, c in
                HStack(spacing: 10) {
                    if c.kind == .smallFiles {
                        Image(systemName: "square.grid.3x3.fill").foregroundStyle(.secondary).frame(width: 20)
                    } else {
                        FileIcon(path: c.path)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(c.kind == .smallFiles ? c.name : c.name).lineLimit(1)
                            if c.kind == .smallFiles {
                                InfoButton(title: "Small files", text: "Files under 1 MB are grouped together here to keep things readable. Open the folder in Finder to see them one by one.")
                            }
                        }
                        SizeBar(fraction: Double(c.size) / maxSize, color: c.kind == .smallFiles ? Palette.other : Palette.color(i))
                        if c.kind != .smallFiles {
                            ExplanationLine(path: c.path, isDirectory: c.kind != .file, size: c.size)
                        }
                    }
                    Text(Fmt.bytes(c.size)).monospacedDigit().frame(width: 84, alignment: .trailing)
                    if c.kind == .directory && !c.children.isEmpty {
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    } else {
                        Color.clear.frame(width: 8)
                    }
                }
                .padding(.vertical, 3)
                .contentShape(Rectangle())
                .onTapGesture { if c.kind == .directory && !c.children.isEmpty { open(c) } }
                .onHover { inside in if inside { hovered = c } }
                .contextMenu { if c.kind != .smallFiles { FileContextMenu(path: c.path, size: c.size) } }
                .help(c.kind == .directory ? "Click to look inside. Right click for more." : "Right click to show in Finder or move to the Trash.")
            }
        }
        .listStyle(.inset)
    }
}

/// Ring chart: each ring is one level deeper in the folder tree.
struct Sunburst: View {
    let root: FileNode
    @Binding var hovered: FileNode?
    let onTap: (FileNode) -> Void
    let levels = 4

    struct Segment {
        let node: FileNode
        let depth: Int
        let start: Double   // radians
        let end: Double
        let color: Color
    }

    func segments() -> [Segment] {
        var out: [Segment] = []
        func walk(_ n: FileNode, depth: Int, start: Double, end: Double, color: Color) {
            guard depth <= levels, n.size > 0 else { return }
            var a = start
            let span = end - start
            for (i, c) in n.children.enumerated() {
                let sweep = span * Double(c.size) / Double(max(n.size, 1))
                if sweep < 0.004 { break }   // children are sorted biggest first
                let col: Color = c.kind == .smallFiles ? Palette.other : (depth == 1 ? Palette.color(i) : color)
                out.append(Segment(node: c, depth: depth, start: a, end: a + sweep, color: col))
                if c.kind == .directory { walk(c, depth: depth + 1, start: a, end: a + sweep, color: col) }
                a += sweep
            }
        }
        walk(root, depth: 1, start: -Double.pi / 2, end: Double.pi * 1.5, color: .accentColor)
        return out
    }

    var body: some View {
        let segs = segments()
        GeometryReader { g in
            let size = min(g.size.width, g.size.height)
            let center = CGPoint(x: g.size.width / 2, y: g.size.height / 2)
            let inner = size * 0.16
            let ring = (size / 2 - inner) / Double(levels)

            ZStack {
                Canvas { ctx, _ in
                    for s in segs {
                        let r0 = inner + ring * Double(s.depth - 1) + 1
                        let r1 = r0 + ring - 2
                        var p = Path()
                        p.addArc(center: center, radius: r1, startAngle: .radians(s.start), endAngle: .radians(s.end), clockwise: false)
                        p.addArc(center: center, radius: r0, startAngle: .radians(s.end), endAngle: .radians(s.start), clockwise: true)
                        p.closeSubpath()
                        let fade = 1.0 - Double(s.depth - 1) * 0.17
                        let isHover = hovered === s.node
                        ctx.fill(p, with: .color(s.color.opacity(isHover ? 1 : fade)))
                        ctx.stroke(p, with: .color(Color(nsColor: .windowBackgroundColor)), lineWidth: 1)
                    }
                }
                VStack(spacing: 2) {
                    Text(Fmt.bytes(root.size)).font(.title2.weight(.bold)).monospacedDigit()
                    Text(root.parent == nil ? "total" : "click to go back").font(.caption).foregroundStyle(.secondary)
                }
                .frame(width: inner * 2)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let pt) = phase { hovered = hit(pt, center, inner, ring, segs) }
            }
            .gesture(SpatialTapGesture().onEnded { v in
                let dx = v.location.x - center.x, dy = v.location.y - center.y
                if sqrt(dx * dx + dy * dy) < inner { onTap(root); return }
                if let n = hit(v.location, center, inner, ring, segs) { onTap(n) }
            })
        }
        .aspectRatio(1, contentMode: .fit)
    }

    func hit(_ pt: CGPoint, _ c: CGPoint, _ inner: Double, _ ring: Double, _ segs: [Segment]) -> FileNode? {
        let dx = pt.x - c.x, dy = pt.y - c.y
        let r = sqrt(dx * dx + dy * dy)
        guard r >= inner else { return nil }
        let depth = Int((r - inner) / ring) + 1
        var ang = atan2(dy, dx)
        if ang < -Double.pi / 2 { ang += 2 * Double.pi }
        return segs.first { $0.depth == depth && ang >= $0.start && ang < $0.end }?.node
    }
}
