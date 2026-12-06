import Foundation

/// One folder or file in the scanned tree.
/// Small files are not kept as separate nodes: each folder keeps a summary node for them,
/// which keeps memory low even when a whole Mac (millions of files) is scanned.
public final class FileNode: Identifiable, Hashable, @unchecked Sendable {
    public enum Kind: Sendable { case directory, file, package, smallFiles }

    public let id = UUID()
    public private(set) var name: String
    public let path: String
    public let kind: Kind
    public internal(set) var size: Int64
    public internal(set) var fileCount: Int
    public internal(set) var modified: Date?
    public internal(set) var children: [FileNode] = []
    public internal(set) weak var parent: FileNode?

    init(name: String, path: String, kind: Kind, size: Int64 = 0, fileCount: Int = 0, modified: Date? = nil) {
        self.name = name
        self.path = path
        self.kind = kind
        self.size = size
        self.fileCount = fileCount
        self.modified = modified
    }

    public var isContainer: Bool { kind == .directory && !children.isEmpty }
    public var url: URL { URL(fileURLWithPath: path) }

    /// Real files and packages anywhere below this node (summary nodes excluded).
    public func allFiles(minSize: Int64 = 0) -> [FileNode] {
        var out: [FileNode] = []
        var stack: [FileNode] = [self]
        while let n = stack.popLast() {
            switch n.kind {
            case .file, .package:
                if n.size >= minSize { out.append(n) }
            case .directory:
                stack.append(contentsOf: n.children)
            case .smallFiles:
                break
            }
        }
        return out
    }

    /// Folders anywhere below this node whose name matches.
    public func directories(named names: Set<String>) -> [FileNode] {
        var out: [FileNode] = []
        var stack: [FileNode] = [self]
        while let n = stack.popLast() {
            guard n.kind == .directory || n.kind == .package else { continue }
            if names.contains(n.name) { out.append(n); continue }
            stack.append(contentsOf: n.children)
        }
        return out
    }

    public func packages(withExtension ext: String) -> [FileNode] {
        var out: [FileNode] = []
        var stack: [FileNode] = [self]
        while let n = stack.popLast() {
            if n.kind == .package, n.name.lowercased().hasSuffix("." + ext) { out.append(n) }
            if n.kind == .directory { stack.append(contentsOf: n.children) }
        }
        return out
    }

    /// Remove a node from the tree after it was cleaned, fixing sizes up the chain.
    public func detachFromParent() {
        guard let p = parent else { return }
        p.children.removeAll { $0 === self }
        var a: FileNode? = p
        while let n = a {
            n.size -= size
            n.fileCount -= fileCount
            a = n.parent
        }
        parent = nil
    }

    /// Find the node for a path inside this tree (accepts paths with or without the /System/Volumes/Data prefix).
    public func find(_ rawPath: String) -> FileNode? {
        for candidate in [rawPath, "/System/Volumes/Data" + rawPath] {
            guard candidate == path || candidate.hasPrefix(path == "/" ? "/" : path + "/") else { continue }
            let rest = candidate.dropFirst(path.count).split(separator: "/")
            var node: FileNode? = self
            for part in rest {
                node = node?.children.first { $0.kind != .smallFiles && $0.name == part }
                if node == nil { break }
            }
            if let node { return node }
        }
        return nil
    }

    public func renameForDisplay(_ n: String) { name = n }

    func sortChildren() {
        children.sort { $0.size > $1.size }
    }

    public static func == (a: FileNode, b: FileNode) -> Bool { a === b }
    public func hash(into h: inout Hasher) { h.combine(ObjectIdentifier(self)) }
}
