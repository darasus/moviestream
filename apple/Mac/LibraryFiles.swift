import Foundation

struct DesktopError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

struct Preferences: Codable {
    var folder: String?
    var port: UInt16 = 8765
    var auto_update = true

    static var directory: URL {
        if let root = ProcessInfo.processInfo.environment["MOVIESTREAM_PROFILE"] {
            return URL(fileURLWithPath: root, isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MovieStream")
    }

    static func read(from directory: URL = directory) -> Self {
        var settings = Self()
        let current = directory.appendingPathComponent("settings.json")
        let old = directory.deletingLastPathComponent().appendingPathComponent("Movies Server/settings.json")
        let fallback = directory.lastPathComponent == "MovieStream" ? old : current
        guard let data = (try? Data(contentsOf: current)) ?? (try? Data(contentsOf: fallback)),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return settings }
        settings.folder = json["folder"] as? String
        settings.auto_update = json["auto_update"] as? Bool ?? true
        if let port = json["port"] as? Int, let n = UInt16(exactly: port), n != 0 { settings.port = n }
        return settings
    }

    func save(to directory: URL = directory) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: directory.appendingPathComponent("settings.json"), options: .atomic)
    }
}

/// File mutations are only available for the folder owned by our local server.
struct LibraryFiles {
    let root: URL
    private let fm = FileManager.default
    private let companions: Set<String> = ["srt","vtt","ass","ssa","sub","idx","jpg","jpeg","png","webp","nfo"]
    private let videos: Set<String> = ["mp4","m4v","mov","mkv","avi","webm","ts","m2ts","mts","wmv","flv","mpg","mpeg"]

    func video(_ relative: String) throws -> URL {
        let folder = root.standardizedFileURL.resolvingSymlinksInPath()
        let url = folder.appendingPathComponent(relative).standardizedFileURL
        guard !relative.hasPrefix("/"), !relative.split(separator: "/").contains(".."),
              url.pathComponents.starts(with: folder.pathComponents),
              url.resolvingSymlinksInPath().path == url.path,
              videos.contains(url.pathExtension.lowercased()), try isFile(url) else {
            throw DesktopError("This movie is no longer a regular file in the shared folder.")
        }
        return url
    }

    private func isFile(_ url: URL) throws -> Bool {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        return values.isRegularFile == true && values.isSymbolicLink != true
    }

    func group(_ relative: String) throws -> [URL] {
        let file = try video(relative)
        let prefix = file.deletingPathExtension().lastPathComponent + "."
        let entries = try fm.contentsOfDirectory(at: file.deletingLastPathComponent(),
                                                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        let excluded = entries.filter {
            videos.contains($0.pathExtension.lowercased()) && $0.deletingPathExtension().lastPathComponent.hasPrefix(prefix)
        }.map { $0.deletingPathExtension().lastPathComponent + "." }
        return [file] + (try entries.filter { url in
            let name = url.lastPathComponent
            guard name.hasPrefix(prefix), companions.contains(url.pathExtension.lowercased()),
                  !excluded.contains(where: name.hasPrefix) else { return false }
            return try isFile(url)
        }).sorted { $0.path < $1.path }
    }

    func rename(_ relative: String, to input: String) throws {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains(":"),
              !name.contains("\0") else { throw DesktopError("Choose a name without slashes, colons or a leading dot.") }
        let files = try group(relative)
        let stem = files[0].deletingPathExtension().lastPathComponent
        guard name != stem else { return }
        let dir = files[0].deletingLastPathComponent()
        let moves = try files.map { file -> (URL, URL) in
            let dest = dir.appendingPathComponent(name + file.lastPathComponent.dropFirst(stem.count))
            if fm.fileExists(atPath: dest.path) {
                let insensitive = try dir.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
                    .volumeSupportsCaseSensitiveNames == false
                guard insensitive, name.caseInsensitiveCompare(stem) == .orderedSame,
                      try !fm.contentsOfDirectory(atPath: dir.path).contains(dest.lastPathComponent) else {
                    throw DesktopError("A file named “\(dest.lastPathComponent)” already exists.")
                }
            }
            return (file, dest)
        }
        // Stage in the same folder to handle case-only changes and roll back partial moves.
        var undo: [(URL, URL)] = []
        do {
            let staged = try moves.map { from, to -> (URL, URL) in
                let temp = dir.appendingPathComponent(".moviestream-\(UUID().uuidString)")
                try fm.moveItem(at: from, to: temp)
                undo.append((temp, from))
                return (temp, to)
            }
            for (temp, to) in staged {
                try fm.moveItem(at: temp, to: to)
                undo.append((to, temp))
            }
        } catch {
            for (from, to) in undo.reversed() { try? fm.moveItem(at: from, to: to) }
            throw error
        }
    }

    func trash(_ relative: String, confirmed: [URL]) throws {
        let files = try group(relative)
        guard files == confirmed else { throw DesktopError("The files changed. Check the list again.") }
        for file in files { try fm.trashItem(at: file, resultingItemURL: nil) }
    }
}
