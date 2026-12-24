import SwiftUI

@main
struct DesktopTests {
    static func main() async throws {
        if CommandLine.arguments.count > 1 {
            try await integration()
            return
        }
        let root = Preferences.directory
        try files(root)
        try filters()
        try updates(root)
        let legacy = root.appendingPathComponent("Movies Server")
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try Data(#"{"folder":"/Library","auto_update":false}"#.utf8).write(to: legacy.appendingPathComponent("settings.json"))
        let dir = root.appendingPathComponent("MovieStream")
        var state = Preferences.read(from: dir)
        precondition(state.folder == "/Library" && !state.auto_update && state.port == 8765)
        state.port = 38191
        try state.save(to: dir)
        precondition(Preferences.read(from: dir).port == 38191)
        print("Passed settings migration, safe file groups, series search, watch filters, download integrity and atomic replacement.")
    }

    static func rejects(line: UInt = #line, _ action: () throws -> Void) {
        do { try action(); fatalError("Expected a rejection at line \(line)") } catch {}
    }

    static func files(_ root: URL) throws {
        let dir = root.appendingPathComponent("sample")
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let files = LibraryFiles(root: dir)
        for name in ["Film.mkv", "Film.jpg", "Film.en.srt", "Film.2.mp4", "Film.2.en.srt", "Other.jpg"] {
            try Data(name.utf8).write(to: dir.appendingPathComponent(name))
        }
        try fm.createSymbolicLink(at: dir.appendingPathComponent("Escape"), withDestinationURL: root)
        rejects { _ = try files.video("../sample/Film.mkv") }
        rejects { _ = try files.video("Escape/sample/Film.mkv") }
        rejects { try files.rename("Film.mkv", to: "Other") }
        rejects { try files.rename("Film.mkv", to: "sub/film") }
        rejects { try files.trash("Film.mkv", confirmed: []) }
        try files.rename("Film.mkv", to: "Film (2026)")
        try files.rename("Film (2026).mkv", to: "FILM (2026)")
        let names = Set(try fm.contentsOfDirectory(atPath: dir.path))
        precondition(names == ["FILM (2026).mkv", "FILM (2026).jpg", "FILM (2026).en.srt",
                               "Film.2.mp4", "Film.2.en.srt", "Other.jpg", "Escape"])
    }

    static func filters() throws {
        let data = Data(#"""
        [{"id":"a","file":"a.mkv","title":"Pilot","status":"ready","duration":120,"size":1,"added":3,
          "progress":1,"streamURL":"/stream/a","thumbURL":"/thumb/a","position":45,"genres":["Drama"],
          "episode":{"seriesID":"s","series":"River","season":1,"label":"S01E01","first":true,"count":2,"latestAdded":5}},
         {"id":"b","file":"river.02.mp4","title":"Finale","status":"ready","duration":99,"size":3,"added":5,
          "progress":1,"streamURL":"/stream/b","thumbURL":"/thumb/b","watched":true,
          "episode":{"seriesID":"s","series":"River","season":1,"label":"S01E02","first":false,"count":2,"latestAdded":5}}]
        """#.utf8)
        let movies = try JSONDecoder().decode([Movie].self, from: data)
        precondition(LibraryTitle.select(movies).map(\.name) == ["River"])
        precondition(LibraryTitle.select(movies, query: "02.mp4").map(\.id) == ["b"])
        precondition(LibraryTitle.select(movies, query: "drama").map(\.id) == ["a"])
        precondition(LibraryTitle.select(movies, filter: .continuing).map(\.id) == ["a"])
        precondition(LibraryTitle.select(movies, filter: .unwatched).isEmpty)
        precondition(LibraryTitle.select(movies, filter: .watched).map(\.id) == ["b"])
    }

    static func updates(_ root: URL) throws {
        precondition(Release.newer("0.10.0", than: "0.9.9"))
        precondition(!Release.newer("1.0.0", than: "1.0.0"))
        precondition(!Release.newer("invalid", than: "1.0.0"))
        let dmg = root.appendingPathComponent("test.dmg")
        try Data("abc".utf8).write(to: dmg)
        let asset = Release.Asset(name: "test.dmg", browser_download_url: dmg, size: 3,
            digest: "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        try Release.verifyDownload(dmg, asset: asset)
        rejects { _ = try PendingUpdate.stage(dmg, asset: asset, version: "1.0.0", team: "AAAAAAAAAA") }
        try Data("abd".utf8).write(to: dmg)
        rejects { try Release.verifyDownload(dmg, asset: asset) }
        let current = root.appendingPathComponent("current.app")
        let next = root.appendingPathComponent("next.app")
        for app in [current, next] {
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: false)
            try Data(app.lastPathComponent.utf8).write(to: app.appendingPathComponent("marker"))
        }
        rejects { try PendingUpdate.replace(current, with: next) { _ in throw DesktopError("Invalid app") } }
        let original = try String(contentsOf: current.appendingPathComponent("marker"), encoding: .utf8)
        precondition(original == "current.app")
        try PendingUpdate.replace(current, with: next) { _ in }
        let replaced = try String(contentsOf: current.appendingPathComponent("marker"), encoding: .utf8)
        precondition(replaced == "next.app")
    }

    @MainActor static func integration() async throws {
        _ = NSApplication.shared
        let host = LibraryHost()
        host.launch()
        for _ in 0..<120 {
            if host.model.movies.count == 3 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let local = host.local, let api = host.model.api,
              let movie = host.model.movies.first(where: { $0.title == "Horizon" }), let files = host.files else {
            throw DesktopError("Server did not start. \(host.log)")
        }
        let paused = try await local.storage("on-demand")
        let cleared = try await local.storage("clear")
        let enabled = try await local.storage("automatic")
        precondition(!paused.automatic && !cleared.automatic && enabled.automatic)
        let saved = try await api.saveProgress(movie.id, position: 22, duration: 90)
        try files.rename(movie.file!, to: "Renamed (2026)")
        let rescanned = try await local.rescan()
        let renamed = rescanned.first { $0.id == saved.id }
        precondition(renamed?.position == 22 && renamed?.file == "Renamed (2026).mp4")
        let restored = try await local.match(renamed!, 0)
        precondition(restored.manualMatch != true)
        host.player.play(restored, api: api)
        try await Task.sleep(for: .seconds(4))
        host.player.closeAll()
        await host.player.flush()
        let played = try await api.movie(movie.id)
        precondition((played.position ?? 0) > 22, "Playback failed to advance")
        await host.stop()
        precondition(!host.running && host.model.server == nil)
        host.start()
        for _ in 0..<100 {
            if host.model.movies.count == 3 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        precondition(host.model.movie(movie.id)?.position == played.position)
        await host.quit()
        print("Passed local host startup, storage, rename, rescan, match reset, playback, progress flush, stop and restart.")
    }
}
