import AppKit

struct Storage: Decodable {
    let bytes: Int64
    let copies: Int
    let automatic: Bool
}

struct FilmMatch: Decodable, Identifiable {
    let id: Int
    let title: String
    let release_date: String?
}

struct LocalAPI {
    let base: URL

    private func request<T: Decodable>(_ path: String, post: Bool = false,
                                       query: [String: String] = [:]) async throws -> T {
        guard base.host == "127.0.0.1",
              var url = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        else { throw DesktopError("Start sharing a local folder first.") }
        if !query.isEmpty { url.queryItems = query.map(URLQueryItem.init) }
        guard let target = url.url else { throw URLError(.badURL) }
        var request = URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        request.httpMethod = post ? "POST" : "GET"
        request.setValue("1", forHTTPHeaderField: "X-MovieStream-Desktop")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw DesktopError(String(decoding: data.prefix(320), as: UTF8.self))
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    func storage(_ action: String? = nil) async throws -> Storage {
        try await request("api/storage", post: action != nil, query: action.map { ["action": $0] } ?? [:])
    }

    func search(_ title: String) async throws -> [FilmMatch] {
        try await request("api/matches", query: ["title": title])
    }

    func match(_ movie: Movie, _ tmdb: Int) async throws -> Movie {
        try await request("api/movies/\(movie.id)/match", post: true, query: ["tmdb": String(tmdb)])
    }

    func rescan() async throws -> [Movie] { try await request("api/rescan", post: true) }
}

@MainActor
final class LibraryHost: ObservableObject {
    @Published private(set) var preferences: Preferences
    @Published private(set) var folder: URL?
    @Published private(set) var busy: String?
    @Published private(set) var addresses = [String]()
    @Published private(set) var log = [String]()
    @Published var error: String?
    @Published var settings = false
    @Published var find = 0
    @Published var visible = true
    let model: AppModel
    let player = MacPlayer()
    let updater = Updater()
    private var child: Process?
    private var input: Pipe?
    private var polling: Task<Void, Never>?
    private var launched = false
    var running: Bool { child?.isRunning == true && busy == nil }
    var local: LocalAPI? {
        guard running, let base = model.server?.url, base.host == "127.0.0.1" else { return nil }
        return LocalAPI(base: base)
    }
    var files: LibraryFiles? { local == nil ? nil : folder.map(LibraryFiles.init) }

    init() {
        let isolated = ProcessInfo.processInfo.environment["MOVIESTREAM_PROFILE"] != nil
        model = AppModel(defaults: isolated ? UserDefaults(suiteName: "dev.moviestream.tests.\(getpid())")! : .standard)
        let config = Preferences.read()
        preferences = config
        let first = CommandLine.arguments.dropFirst().first
        let override = first.flatMap { $0.hasPrefix("-") ? nil : $0 }
        folder = (override ?? config.folder).map { URL(fileURLWithPath: $0, isDirectory: true) }
        append("MovieStream \(Updater.version)")
    }

    func launch() {
        guard !launched else { return }
        launched = true
        updater.schedule(enabled: preferences.auto_update)
        if folder != nil, model.server == nil { start() }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                if let self, self.visible, self.model.server != nil, !self.model.isLoading {
                    await self.model.refresh()
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func append(_ text: String) {
        log += text.split(separator: "\n").map(String.init)
        if log.count > 500 { log.removeFirst(log.count - 500) }
    }

    func show(_ problem: Error) {
        error = problem.localizedDescription
        append(problem.localizedDescription)
    }

    func save(_ changes: (inout Preferences) -> Void) {
        var next = preferences
        changes(&next)
        do {
            try next.save()
            preferences = next
        } catch { show(error) }
    }

    func toggleUpdates() {
        save { $0.auto_update.toggle() }
        updater.schedule(enabled: preferences.auto_update)
    }

    func chooseFolder() {
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.directoryURL = folder
        picker.prompt = "Start Sharing"
        picker.message = "Anyone on your network can watch these files. Only share on a trusted network."
        guard picker.runModal() == .OK, let chosen = picker.url else { return }
        Task {
            await stop()
            folder = chosen
            save { $0.folder = chosen.path }
            start()
        }
    }

    func connect(_ server: Server) {
        guard busy == nil, child == nil else { return }
        model.connect(server)
        settings = false
        Task { await model.refresh() }
    }

    func start() {
        guard let folder, child == nil, busy == nil else { return }
        model.forgetServer()
        error = nil
        let process = Process()
        let environment = ProcessInfo.processInfo.environment
        process.executableURL = environment["MOVIESTREAM_SERVER"].map { URL(fileURLWithPath: $0) }
            ?? Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("moviestream-server")
        var args = ["-report-ready", "-stop-with-stdin", "-port", String(preferences.port)]
        if let profile = environment["MOVIESTREAM_PROFILE"] {
            args += ["-loopback", "-data", profile, "-cache", profile + "/cache"]
        }
        process.arguments = args + [folder.path]
        var env = environment
        guard let bin = Bundle.main.executableURL?.deletingLastPathComponent(),
              ["ffmpeg", "ffprobe"].allSatisfy({
                  FileManager.default.isExecutableFile(atPath: bin.appendingPathComponent($0).path)
              }) else {
            show(DesktopError("MovieStream’s media tools are missing. Reinstall the app to share a library."))
            return
        }
        env["PATH"] = bin.path + ":/usr/bin:/bin"
        // The release build supplies the same distributable metadata key as earlier servers.
        let metadataKey = "" // release metadata key
        if !metadataKey.isEmpty, env["TMDB_TOKEN"] == nil, environment["MOVIESTREAM_SERVER"] == nil {
            env["TMDB_TOKEN"] = metadataKey
        }
        process.environment = env
        let control = Pipe(), output = Pipe(), diagnostics = Pipe()
        process.standardInput = control
        process.standardOutput = output
        process.standardError = diagnostics
        process.terminationHandler = { [weak self] finished in
            Task { @MainActor in
                guard let self, self.child === finished else { return }
                self.child = nil
                self.input = nil
                self.busy = nil
                self.addresses = []
                self.player.closeAll()
                self.model.forgetServer()
                self.show(DesktopError("Server stopped. Check the server log in Settings."))
            }
        }
        do {
            try process.run()
            child = process
            input = control
            busy = "Opening library…"
            append("Starting the server for \(folder.path)")
        } catch { show(error); return }
        // Drain stderr separately. Two FileHandle.AsyncBytes readers can
        // otherwise block each other while stdout waits for the ready line.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let handle = diagnostics.fileHandleForReading
            var buffer = Data()
            while true {
                let chunk = handle.availableData
                buffer.append(chunk)
                while let end = buffer.firstIndex(of: 10) {
                    let line = String(decoding: buffer[..<end], as: UTF8.self)
                    buffer.removeSubrange(...end)
                    DispatchQueue.main.async { [weak self] in self?.append(line) }
                }
                if chunk.isEmpty { break }
            }
        }
        Task {
            do {
                for try await line in output.fileHandleForReading.bytes.lines {
                    guard child === process, process.isRunning else { return }
                    let fields = line.split(separator: " ")
                    guard let port = fields.first, UInt16(port) == preferences.port,
                          let url = URL(string: "http://127.0.0.1:\(port)") else {
                        throw DesktopError("The server returned an invalid address.")
                    }
                    addresses = fields.dropFirst().map { "http://\($0):\(port)" }
                    model.connect(Server(name: folder.lastPathComponent, url: url), remember: false)
                    busy = nil
                    await model.refresh()
                    return
                }
            } catch {
                if child === process { await stop(); show(error) }
            }
        }
    }

    func stop() async {
        busy = "Stopping…"
        player.closeAll()
        await player.flush()
        let old = child
        child = nil
        addresses = []
        model.forgetServer()
        try? input?.fileHandleForWriting.close()
        input = nil
        if let old {
            for _ in 0..<80 {
                if !old.isRunning { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            if old.isRunning {
                old.terminate()
                for _ in 0..<20 {
                    if !old.isRunning { break }
                    try? await Task.sleep(for: .milliseconds(50))
                }
                if old.isRunning { kill(old.processIdentifier, SIGKILL) }
            }
            append("Stopped sharing.")
        }
        busy = nil
    }

    func quit() async {
        polling?.cancel()
        if child != nil { await stop() }
        else { player.closeAll(); await player.flush() }
        await updater.installIfReady()
    }

    func manageLicense() {
        guard let local else { return }
        NSWorkspace.shared.open(local.base.appendingPathComponent("license"))
    }

    func openBrowser() {
        if let url = model.server?.url { NSWorkspace.shared.open(url) }
    }

    func refreshFiles() async throws {
        if let local { _ = try await local.rescan() }
        await model.refresh()
    }
}
