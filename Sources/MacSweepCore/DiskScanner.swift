import Foundation
import Darwin

/// Live progress shared between the scanning threads and the screen.
public final class ScanProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var _files = 0
    private var _bytes: Int64 = 0
    private var _current = ""
    private var _errors = 0
    private var _cancelled = false

    public init() {}

    public var files: Int { lock.withLock { _files } }
    public var bytes: Int64 { lock.withLock { _bytes } }
    public var current: String { lock.withLock { _current } }
    public var errors: Int { lock.withLock { _errors } }
    public var isCancelled: Bool { lock.withLock { _cancelled } }
    public func cancel() { lock.withLock { _cancelled = true } }

    func add(files: Int, bytes: Int64, errors: Int, current: String?) {
        lock.withLock {
            _files += files
            _bytes += bytes
            _errors += errors
            if let current { _current = current }
        }
    }
}

public struct ScanOptions: Sendable {
    /// Files at least this big are kept as their own node (used for large file and duplicate search).
    public var keepFilesLargerThan: Int64 = 1_000_000
    public var excludedPaths: Set<String> = []
    public init() {}
}

/// Walks a folder tree with the BSD fts API (much faster than FileManager on big disks)
/// and measures real space on disk (allocated blocks, hard links counted once).
public enum DiskScanner {
    /// Folders that look like files in Finder. We measure them but do not keep their insides,
    /// so nothing inside an app, a Photos library or a Final Cut library is ever offered for deletion by accident.
    public static let packageExtensions: Set<String> = [
        "app", "photoslibrary", "fcpbundle", "fcpxbundle", "imovielibrary", "musiclibrary", "tvlibrary",
        "logicx", "band", "framework", "bundle", "plugin", "kext", "xcarchive", "photolibrary",
        "aplibrary", "lrdata", "lrlibrary", "pages", "numbers", "key", "rtfd", "playground",
        "xcodeproj", "xcworkspace", "dSYM", "sparsebundle", "pvm", "vmwarevm", "utm", "appex",
        "lproj", "mlmodelc", "component", "vst", "vst3", "aaxplugin", "prproj", "drp"
    ]

    public static func isPackageName(_ name: String) -> Bool {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        let ext = String(name[name.index(after: dot)...])
        return packageExtensions.contains(ext) || packageExtensions.contains(ext.lowercased())
    }

    /// Scan a folder. Top level folders are scanned in parallel.
    public static func scan(root: String, options: ScanOptions = ScanOptions(), progress: ScanProgress) -> FileNode {
        let rootName = root == "/" ? "Macintosh HD" : (root as NSString).lastPathComponent
        let rootNode = FileNode(name: rootName, path: root, kind: .directory)

        let entries = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
        let childPaths = entries
            .map { root == "/" ? "/" + $0 : (root as NSString).appendingPathComponent($0) }
            .filter { !options.excludedPaths.contains($0) }

        var results = [FileNode?](repeating: nil, count: childPaths.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: childPaths.count) { i in
            if progress.isCancelled { return }
            let node = scanSubtree(path: childPaths[i], options: options, progress: progress)
            lock.withLock { results[i] = node }
        }

        var small = FileNode(name: "", path: root, kind: .smallFiles)
        for case let node? in results {
            if node.kind == .smallFiles {
                small.size += node.size
                small.fileCount += node.fileCount
            } else {
                node.parent = rootNode
                rootNode.children.append(node)
            }
            rootNode.size += node.size
            rootNode.fileCount += node.fileCount
        }
        if small.fileCount > 0 {
            small = FileNode(name: smallName(small.fileCount), path: root, kind: .smallFiles, size: small.size, fileCount: small.fileCount)
            small.parent = rootNode
            rootNode.children.append(small)
        }
        rootNode.sortChildren()
        return rootNode
    }

    static func smallName(_ n: Int) -> String {
        n == 1 ? "1 small file" : "\(Fmt.count(n)) small files"
    }

    /// Measure the total size of one path quickly, without keeping a tree.
    public static func size(of path: String) -> (bytes: Int64, files: Int) {
        var total: Int64 = 0
        var files = 0
        walk(path) { _, ent, info in
            if info == FTS_F || info == FTS_SL || info == FTS_DEFAULT {
                total += Int64(ent.pointee.fts_statp.pointee.st_blocks) * 512
                files += 1
            } else if info == FTS_DP {
                total += Int64(ent.pointee.fts_statp.pointee.st_blocks) * 512
            }
            return true
        }
        return (total, files)
    }

    private static func walk(_ path: String, _ body: (UnsafeMutablePointer<FTS>, UnsafeMutablePointer<FTSENT>, Int32) -> Bool) {
        guard let cPath = strdup(path) else { return }
        defer { free(cPath) }
        var paths: [UnsafeMutablePointer<CChar>?] = [cPath, nil]
        guard let fts = fts_open(&paths, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else { return }
        defer { fts_close(fts) }
        while let ent = fts_read(fts) {
            if !body(fts, ent, Int32(ent.pointee.fts_info)) { break }
        }
    }

    private struct Pending {
        let node: FileNode
        let level: Int
        var smallSize: Int64 = 0
        var smallCount = 0
        var newest: Date?
    }

    private static func scanSubtree(path: String, options: ScanOptions, progress: ScanProgress) -> FileNode? {
        var stack: [Pending] = []
        var root: FileNode?
        var seenLinks = Set<HardLinkKey>()
        var batchFiles = 0
        var batchBytes: Int64 = 0
        var batchErrors = 0
        var packageDepth = 0            // > 0 while inside a package
        var packageTotal: Int64 = 0
        var packageFiles = 0

        func flush(_ current: String?) {
            progress.add(files: batchFiles, bytes: batchBytes, errors: batchErrors, current: current)
            batchFiles = 0; batchBytes = 0; batchErrors = 0
        }

        func finishDirectory() {
            guard let p = stack.popLast() else { return }
            if p.smallCount > 0 {
                let s = FileNode(name: smallName(p.smallCount), path: p.node.path, kind: .smallFiles,
                                 size: p.smallSize, fileCount: p.smallCount)
                s.parent = p.node
                p.node.children.append(s)
                p.node.size += p.smallSize
                p.node.fileCount += p.smallCount
            }
            p.node.modified = p.newest
            p.node.sortChildren()
            if var parent = stack.popLast() {
                p.node.parent = parent.node
                parent.node.children.append(p.node)
                parent.node.size += p.node.size
                parent.node.fileCount += p.node.fileCount
                if let d = p.newest, parent.newest == nil || d > parent.newest! { parent.newest = d }
                stack.append(parent)
            } else {
                root = p.node
            }
        }

        func addLeaf(_ node: FileNode, keep: Bool) {
            if stack.isEmpty { root = node; return }
            var top = stack.removeLast()
            if keep {
                node.parent = top.node
                top.node.children.append(node)
                top.node.size += node.size
                top.node.fileCount += node.fileCount
            } else {
                top.smallSize += node.size
                top.smallCount += node.fileCount
            }
            if let d = node.modified, top.newest == nil || d > top.newest! { top.newest = d }
            stack.append(top)
        }

        walk(path) { fts, ent, info in
            if progress.isCancelled { return false }
            let st = ent.pointee.fts_statp
            let level = Int(ent.pointee.fts_level)
            let entPath = String(cString: ent.pointee.fts_path)

            if info == FTS_D, level > 0, options.excludedPaths.contains(entPath) {
                fts_set(fts, ent, FTS_SKIP)   // skipped folders produce no FTS_DP
                return true
            }

            switch info {
            case FTS_D:
                let name = (entPath as NSString).lastPathComponent
                if packageDepth > 0 {
                    packageDepth += 1
                    return true
                }
                if isPackageName(name) {
                    packageDepth = 1
                    packageTotal = Int64(st!.pointee.st_blocks) * 512
                    packageFiles = 0
                    return true
                }
                stack.append(Pending(node: FileNode(name: name, path: entPath, kind: .directory,
                                                   size: Int64(st!.pointee.st_blocks) * 512), level: level))
                if batchFiles > 2000 { flush(entPath) }

            case FTS_DP, FTS_DNR:
                if info == FTS_DNR { batchErrors += 1 }
                if packageDepth > 0 {
                    packageDepth -= 1
                    if packageDepth == 0 {
                        let name = (entPath as NSString).lastPathComponent
                        let mtime = Date(timeIntervalSince1970: TimeInterval(st!.pointee.st_mtimespec.tv_sec))
                        let node = FileNode(name: name, path: entPath, kind: .package,
                                            size: packageTotal, fileCount: max(1, packageFiles), modified: mtime)
                        addLeaf(node, keep: true)
                    }
                    return true
                }
                if let top = stack.last, top.level == level { finishDirectory() }

            case FTS_F, FTS_SL, FTS_SLNONE, FTS_DEFAULT:
                var bytes = Int64(st!.pointee.st_blocks) * 512
                if st!.pointee.st_nlink > 1 {
                    let key = HardLinkKey(dev: st!.pointee.st_dev, ino: st!.pointee.st_ino)
                    if !seenLinks.insert(key).inserted { bytes = 0 }
                }
                batchFiles += 1
                batchBytes += bytes
                if packageDepth > 0 {
                    packageTotal += bytes
                    packageFiles += 1
                    return true
                }
                let mtime = Date(timeIntervalSince1970: TimeInterval(st!.pointee.st_mtimespec.tv_sec))
                let keep = bytes >= options.keepFilesLargerThan && info == FTS_F
                let name = keep ? (entPath as NSString).lastPathComponent : ""
                addLeaf(FileNode(name: name, path: entPath, kind: .file, size: bytes, fileCount: 1, modified: mtime), keep: keep)

            case FTS_NS, FTS_ERR:
                batchErrors += 1

            default:
                break
            }
            return true
        }

        // Close anything left open (for example after cancel).
        while !stack.isEmpty { finishDirectory() }
        flush(nil)

        if let r = root, r.kind == .file, r.size < options.keepFilesLargerThan {
            // A small file sitting directly in the scanned folder.
            return FileNode(name: "", path: r.path, kind: .smallFiles, size: r.size, fileCount: 1)
        }
        return root
    }
}

private struct HardLinkKey: Hashable {
    let dev: dev_t
    let ino: ino_t
}
