import Foundation
import AppKit

public enum AppConfig {
    public static let githubRepo = "MaxTeslaSpaces/MacSweep"
    public static let bundleID = "com.maxteslaspaces.macsweep"
    /// SHA1 of the MacSweep signing certificate. An update is installed only if it is signed with this same certificate.
    public static let signingCertSHA1 = "2fee1cccb033fe8583928d7613c0ded0e9fbe2b8"

    public static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }
}

public struct ReleaseInfo: Sendable {
    public let version: String
    public let notes: String
    public let downloadURL: URL
    public let pageURL: URL
}

public enum UpdateError: LocalizedError {
    case noAsset, badSignature(String), install(String)
    public var errorDescription: String? {
        switch self {
        case .noAsset: return "The new release has no app file attached yet. Try again in a few minutes."
        case .badSignature(let s): return "The downloaded update failed the security check, so it was not installed. \(s)"
        case .install(let s): return "Could not replace the app: \(s)"
        }
    }
}

public enum Updater {
    /// "1.10.0" > "1.9.2"
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        func parts(_ v: String) -> [Int] {
            v.trimmingCharacters(in: CharacterSet(charactersIn: "vV ")).split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        }
        let a = parts(candidate), b = parts(current)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    public static func latestRelease() async throws -> ReleaseInfo? {
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(AppConfig.githubRepo)/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let page = (json["html_url"] as? String).flatMap(URL.init(string:)) else { return nil }
        let assets = json["assets"] as? [[String: Any]] ?? []
        let zip = assets.first { ($0["name"] as? String)?.hasSuffix(".zip") == true }
        guard let urlString = zip?["browser_download_url"] as? String, let url = URL(string: urlString) else {
            throw UpdateError.noAsset
        }
        return ReleaseInfo(version: tag.trimmingCharacters(in: CharacterSet(charactersIn: "v")),
                           notes: json["body"] as? String ?? "", downloadURL: url, pageURL: page)
    }

    /// Download, verify the signature, swap the app in place, relaunch.
    public static func install(_ release: ReleaseInfo) async throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("MacSweepUpdate-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        let (tmpZip, _) = try await URLSession.shared.download(from: release.downloadURL)
        let zip = work.appendingPathComponent("update.zip")
        try fm.moveItem(at: tmpZip, to: zip)

        let unpacked = work.appendingPathComponent("unpacked")
        try run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path])
        guard let appName = try fm.contentsOfDirectory(atPath: unpacked.path).first(where: { $0.hasSuffix(".app") }) else {
            throw UpdateError.noAsset
        }
        let newApp = unpacked.appendingPathComponent(appName)

        let requirement = "=identifier \"\(AppConfig.bundleID)\" and certificate leaf = H\"\(AppConfig.signingCertSHA1)\""
        do {
            try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-R", requirement, newApp.path])
        } catch {
            throw UpdateError.badSignature(error.localizedDescription)
        }
        _ = try? run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", newApp.path])

        // A running app's bundle can be renamed safely; the old copy goes to the Trash.
        let current = Bundle.main.bundleURL
        let backup = current.deletingLastPathComponent().appendingPathComponent(".MacSweep-old-\(UUID().uuidString).app")
        do {
            try fm.moveItem(at: current, to: backup)
            do {
                try fm.moveItem(at: newApp, to: current)
            } catch {
                try? fm.moveItem(at: backup, to: current)
                throw error
            }
        } catch {
            throw UpdateError.install(error.localizedDescription)
        }
        try? fm.trashItem(at: backup, resultingItemURL: nil)
        try? fm.removeItem(at: work)
        await MainActor.run { relaunch() }
    }

    @MainActor public static func relaunch() {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    @discardableResult
    static func run(_ tool: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        try p.run()
        p.waitUntilExit()
        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        if p.terminationStatus != 0 {
            throw NSError(domain: "MacSweep", code: Int(p.terminationStatus), userInfo: [NSLocalizedDescriptionKey: text])
        }
        return text
    }
}

public enum Permissions {
    /// True when MacSweep has Full Disk Access (it can read folders macOS normally protects).
    public static var hasFullDiskAccess: Bool {
        let home = NSHomeDirectory()
        let probes = [home + "/Library/Safari", home + "/Library/Mail", home + "/Library/Messages",
                      home + "/Library/Containers/com.apple.stocks", "/Library/Application Support/com.apple.TCC"]
        var anyExists = false
        for p in probes where FileManager.default.fileExists(atPath: p) {
            anyExists = true
            if (try? FileManager.default.contentsOfDirectory(atPath: p)) != nil { return true }
        }
        return !anyExists
    }

    /// Touch a protected file once, so macOS adds MacSweep to the Full Disk Access list (switched off)
    /// and the user only needs to flip the switch.
    public static func registerForFullDiskAccess() {
        let home = NSHomeDirectory()
        for p in ["/Library/Application Support/com.apple.TCC/TCC.db", home + "/Library/Safari/Bookmarks.plist",
                  home + "/Library/Mail", home + "/Library/Messages/chat.db"] {
            if let h = FileHandle(forReadingAtPath: p) { try? h.close() }
            _ = try? FileManager.default.contentsOfDirectory(atPath: p)
        }
    }

    public static func openFullDiskAccessSettings() {
        registerForFullDiskAccess()
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
        NSWorkspace.shared.open(url)
    }
}
