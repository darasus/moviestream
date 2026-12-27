import Foundation

// Exercise the real staging and atomic swap on a disposable copy. The input
// directory and the actual installed application must never be swapped or deleted.
@main
struct UpdateInstall {
    static func main() throws {
        let args = CommandLine.arguments
        guard args.count == 4 else {
            throw DesktopError("Expected a signed app, release JSON and downloaded DMG.")
        }
        let installed = URL(fileURLWithPath: args[1])
        let release = try JSONDecoder().decode(Release.self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
        guard let team = PendingUpdate.signingTeam(installed),
              let asset = release.assets.first(where: { $0.name == "MovieStream.dmg" }) else {
            throw DesktopError("Missing signing team or DMG.")
        }
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let download = root.appendingPathComponent("download")
        try files.createDirectory(at: download, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let copy = root.appendingPathComponent("MovieStream.app")
        let dmg = download.appendingPathComponent(asset.name)
        try files.copyItem(at: installed, to: copy)
        try files.copyItem(at: URL(fileURLWithPath: args[3]), to: dmg)
        let pending = try PendingUpdate.stage(dmg, asset: asset, version: release.version, team: team)
        try pending.install(at: copy)
        let info = try Data(contentsOf: copy.appendingPathComponent("Contents/Info.plist"))
        let plist = try PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any]
        guard plist?["CFBundleShortVersionString"] as? String == release.version,
              PendingUpdate.signingTeam(copy) == team,
              ["moviestream-server", "ffmpeg", "ffprobe"].allSatisfy({
                  files.isExecutableFile(atPath: copy.appendingPathComponent("Contents/MacOS/\($0)").path)
              }) else {
            throw DesktopError("Unexpected update contents after installation.")
        }
        print("Verified MovieStream \(release.version) signature, checksum and installation on an isolated copy.")
    }
}
