import AppKit
import CryptoKit

struct Release: Decodable {
    struct Asset: Decodable {
        let name: String
        let browser_download_url: URL
        let size: Int64
        let digest: String?
    }
    let tag_name: String
    let assets: [Asset]
    var version: String { tag_name.hasPrefix("v") ? String(tag_name.dropFirst()) : tag_name }

    static func newer(_ candidate: String, than installed: String) -> Bool {
        func parse(_ version: String) -> [UInt]? {
            let parts = version.split(separator: ".", omittingEmptySubsequences: false)
            let numbers = parts.compactMap { UInt($0) }
            return parts.count == 3 && numbers.count == 3 ? numbers : nil
        }
        guard let a = parse(candidate), let b = parse(installed) else { return false }
        return b.lexicographicallyPrecedes(a)
    }

    static func verifyDownload(_ file: URL, asset: Asset) throws {
        let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
        guard bytes.count == asset.size, let digest = asset.digest?.lowercased(),
              "sha256:" + SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == digest else {
            throw DesktopError("The download size or SHA-256 checksum does not match the release.")
        }
    }
}

private final class DownloadProgress: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let report: @Sendable (Int) -> Void
    init(_ report: @escaping @Sendable (Int) -> Void) { self.report = report }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {}
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 { report(Int(totalBytesWritten * 100 / totalBytesExpectedToWrite)) }
    }
}

struct PendingUpdate {
    let app: URL
    let team: String
    let version: String
    private static let identifier = "dev.moviestream.desktop"

    @discardableResult
    private static func run(_ tool: String, _ arguments: [String]) throws -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw DesktopError(String(text.prefix(400))) }
        return text
    }

    static func signingTeam(_ bundle: URL) -> String? {
        guard let output = try? run("/usr/bin/codesign", ["-dv", "--verbose=2", bundle.path]),
              output.contains("Authority=Developer ID Application:"),
              let line = output.split(separator: "\n").first(where: { $0.hasPrefix("TeamIdentifier=") }) else { return nil }
        let team = String(line.dropFirst("TeamIdentifier=".count))
        return team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) == nil ? nil : team
    }

    private static func verify(_ url: URL, team: String, version: String? = nil) throws {
        var rule = "=anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
        if version != nil { rule += " and identifier \"\(identifier)\"" }
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-R", rule, url.path])
        if let version {
            let plist = try Data(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
            let info = try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any]
            guard info?["CFBundleShortVersionString"] as? String == version,
                  info?["CFBundleIdentifier"] as? String == identifier else {
                throw DesktopError("The downloaded app does not match this release.")
            }
        }
    }

    static func stage(_ dmg: URL, asset: Release.Asset, version: String, team: String) throws -> Self {
        try Release.verifyDownload(dmg, asset: asset)
        try verify(dmg, team: team)
        let dir = dmg.deletingLastPathComponent()
        let mount = dir.appendingPathComponent("mount")
        let app = dir.appendingPathComponent("MovieStream.app")
        try run("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, dmg.path])
        defer { _ = try? run("/usr/bin/hdiutil", ["detach", "-force", mount.path]) }
        try run("/usr/bin/ditto", [mount.appendingPathComponent("MovieStream.app").path, app.path])
        try verify(app, team: team, version: version)
        return Self(app: app, team: team, version: version)
    }

    // Only the final atomic exchange touches the installed copy. Both URLs are on the same volume.
    static func replace(_ installed: URL, with candidate: URL, verify: (URL) throws -> Void) throws {
        let sibling = installed.deletingLastPathComponent().appendingPathComponent(".MovieStream-\(UUID()).app")
        defer { try? FileManager.default.removeItem(at: sibling) }
        try run("/usr/bin/ditto", [candidate.path, sibling.path])
        try verify(sibling)
        guard renamex_np(sibling.path, installed.path, UInt32(RENAME_SWAP)) == 0 else {
            throw DesktopError("Could not replace MovieStream. Check permissions in Applications.")
        }
    }

    func install(at destination: URL) throws {
        try Self.replace(destination, with: app) { try Self.verify($0, team: team, version: version) }
        try? FileManager.default.removeItem(at: app.deletingLastPathComponent())
    }
}

@MainActor
final class Updater: ObservableObject {
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    @Published private(set) var message = "Check GitHub for new versions."
    @Published private(set) var checking = false
    @Published private(set) var ready: PendingUpdate?
    private var scheduleTask: Task<Void, Never>?
    private let team: String?
    private var relaunch = false
    var available: Bool { team != nil }
    var canCheck: Bool { available && !checking && ready == nil }

    init() {
        let installed = Bundle.main.bundleURL
        #if DEBUG
        team = nil
        #else
        team = installed.path.contains("/AppTranslocation/") ? nil : PendingUpdate.signingTeam(installed)
        #endif
        if team == nil { message = "Updates require a Developer ID–signed release installed in Applications." }
    }

    func schedule(enabled: Bool) {
        scheduleTask?.cancel()
        guard enabled, available else { return }
        scheduleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            while !Task.isCancelled {
                self?.check()
                try? await Task.sleep(for: .seconds(6 * 3600))
            }
        }
    }

    func check() {
        guard canCheck, let team else { return }
        checking = true
        message = "Checking for updates…"
        Task { [self] in
            defer { checking = false }
            var directory: URL?
            do {
                let feed = ProcessInfo.processInfo.environment["MOVIESTREAM_UPDATE_FEED"]
                    ?? "https://api.github.com/repos/darasus/moviestream/releases/latest"
                guard let url = URL(string: feed) else { throw URLError(.badURL) }
                var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
                request.setValue("MovieStream/\(Self.version)", forHTTPHeaderField: "User-Agent")
                let (data, response) = try await URLSession.shared.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                let release = try JSONDecoder().decode(Release.self, from: data)
                let version = release.version
                guard Release.newer(version, than: Self.version) else {
                    message = "This is the latest version."
                    return
                }
                guard let asset = release.assets.first(where: { $0.name == "MovieStream.dmg" }),
                      asset.size > 0, asset.digest != nil else { throw DesktopError("No verifiable MovieStream.dmg was found.") }
                message = "Downloading \(version)…"
                let progress = DownloadProgress { [weak self] percent in
                    Task { @MainActor in
                        if self?.message.hasPrefix("Downloading") == true { self?.message = "Downloading \(version) · \(percent)%" }
                    }
                }
                let (download, reply) = try await URLSession.shared.download(from: asset.browser_download_url, delegate: progress)
                guard (reply as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("MovieStream-\(UUID())")
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
                directory = dir
                let dmg = dir.appendingPathComponent("MovieStream.dmg")
                try FileManager.default.moveItem(at: download, to: dmg)
                message = "Verifying \(version)…"
                ready = try await Task.detached {
                    try PendingUpdate.stage(dmg, asset: asset, version: version, team: team)
                }.value
                message = "Version \(version) will install when you quit."
            } catch {
                if let directory { try? FileManager.default.removeItem(at: directory) }
                message = "Update failed. \(error.localizedDescription)"
            }
        }
    }

    func restart() {
        guard ready != nil else { return }
        relaunch = true
        NSApp.terminate(nil)
    }

    func installIfReady() async {
        guard let ready else { return }
        let bundle = Bundle.main.bundleURL
        do {
            try await Task.detached { try ready.install(at: bundle) }.value
            if relaunch {
                let wait = #"while kill -0 "$0" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open "$1""#
                try Process.run(URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", wait, String(getpid()), bundle.path])
            }
        } catch { NSAlert(error: error).runModal() }
    }
}
