import Foundation
import Network

/// The chosen server and its movie list.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var server: Server?
    @Published private(set) var movies: [Movie] = []
    @Published private(set) var loadError: String?
    @Published private(set) var isLoading = false

    private let serverKey = "server"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: serverKey) {
            server = try? JSONDecoder().decode(Server.self, from: data)
        }
    }

    var api: API? { server.map(API.init) }

    func connect(_ server: Server, remember: Bool = true) {
        self.server = server
        movies = []
        loadError = nil
        if remember {
            defaults.set(try? JSONEncoder().encode(server), forKey: serverKey)
        } else {
            defaults.removeObject(forKey: serverKey)
        }
    }

    func forgetServer() {
        server = nil
        loadError = nil
        movies = []
        defaults.removeObject(forKey: serverKey)
    }

    func refresh() async {
        guard let api else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let result = try await api.movies()
            guard api.server == server, !Task.isCancelled else { return }
            movies = result
            loadError = nil
            await moveLocalProgressToServer(api)
        } catch is CancellationError {
        } catch {
            guard api.server == server, !Task.isCancelled else { return }
            loadError = "Can't reach “\(api.server.name)”. Is the server running on your computer?"
        }
    }

    func update(_ movie: Movie) {
        if let i = movies.firstIndex(where: { $0.id == movie.id }) {
            movies[i] = movie
        }
    }

    func movie(_ id: String) -> Movie? { movies.first { $0.id == id } }

    // MARK: Watch progress, kept on the server

    /// Where playback is, reported every few seconds by the player. The list updates right
    /// away; the server follows.
    func recordProgress(_ id: String, position: Double, duration: Double) {
        guard let api, position.isFinite, duration.isFinite, duration > 0, position >= 15 else { return }
        if position / duration >= 0.95 {
            // The credits: count it as watched, once.
            if let movie = movie(id), !(movie.isWatched && movie.resumePosition == nil) { markWatched(id) }
            return
        }
        change(id) { $0.position = position; $0.watchedAt = Date.now.timeIntervalSince1970 }
        Task { _ = try? await api.saveProgress(id, position: position, duration: duration) }
    }

    func markWatched(_ id: String) {
        guard let api, let movie = movie(id) else { return }
        change(id) { $0.position = nil; $0.watched = true; $0.watchedAt = Date.now.timeIntervalSince1970 }
        Task {
            if let updated = try? await api.saveProgress(id, position: 0, duration: movie.duration, watched: true) {
                update(updated)
            }
        }
    }

    /// "Start Over" and "Mark as Unwatched".
    func clearProgress(_ id: String) {
        guard let api else { return }
        change(id) { $0.position = nil; $0.watched = nil }
        Task {
            if let updated = try? await api.clearProgress(id) { update(updated) }
        }
    }

    private func change(_ id: String, _ body: (inout Movie) -> Void) {
        if let i = movies.firstIndex(where: { $0.id == id }) { body(&movies[i]) }
    }

    /// Versions before 0.3 kept progress on the Apple TV. Hand it to the server once, for
    /// movies the server has nothing for, then forget it here.
    private func moveLocalProgressToServer(_ api: API) async {
        struct Entry: Decodable { var position: Double; var duration: Double }
        let key = "watchProgress"
        guard let data = defaults.data(forKey: key),
              let entries = try? JSONDecoder().decode([String: Entry].self, from: data)
        else { return }
        for (id, entry) in entries {
            guard let movie = movie(id), movie.resumePosition == nil, !movie.isWatched,
                  let updated = try? await api.saveProgress(id, position: entry.position, duration: entry.duration)
            else { continue }
            update(updated)
        }
        defaults.removeObject(forKey: key)
    }
}

/// Finds moviestream servers on the network over Bonjour.
@MainActor
final class ServerBrowser: ObservableObject {
    struct Found: Identifiable, Hashable {
        let name: String
        let endpoint: NWEndpoint
        var id: String { name }
    }

    @Published private(set) var found: [Found] = []
    private var browser: NWBrowser?

    func start() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjour(type: "_moviestream._tcp", domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.compactMap { result -> Found? in
                guard case let .service(name, _, _, _) = result.endpoint else { return nil }
                return Found(name: name, endpoint: result.endpoint)
            }
            .sorted { $0.name < $1.name }
            Task { @MainActor in self?.found = found }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func stop() {
        browser?.cancel()
        browser = nil
    }

    /// Turns a Bonjour service into an http:// address by connecting to it once.
    nonisolated static func resolve(_ endpoint: NWEndpoint) async throws -> URL {
        let parameters = NWParameters.tcp
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = .v4
        }
        let connection = NWConnection(to: endpoint, using: parameters)
        let once = Once()
        return try await withCheckedThrowingContinuation { continuation in
            let finish: @Sendable (Result<URL, Error>) -> Void = { result in
                once.run {
                    connection.cancel()
                    continuation.resume(with: result)
                }
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if case let .hostPort(host, port) = connection.currentPath?.remoteEndpoint,
                       let url = makeURL(host: host, port: port) {
                        finish(.success(url))
                    } else {
                        finish(.failure(URLError(.cannotFindHost)))
                    }
                case .failed(let error), .waiting(let error):
                    finish(.failure(error))
                default:
                    break
                }
            }
            connection.start(queue: .main)
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                finish(.failure(URLError(.timedOut)))
            }
        }
    }

    private nonisolated static func makeURL(host: NWEndpoint.Host, port: NWEndpoint.Port) -> URL? {
        let text: String
        switch host {
        case .ipv4(let address):
            text = "\(address)".components(separatedBy: "%")[0]
        case .ipv6(let address):
            text = "[\("\(address)".replacingOccurrences(of: "%", with: "%25"))]"
        case .name(let name, _):
            text = name
        @unknown default:
            return nil
        }
        return URL(string: "http://\(text):\(port.rawValue)")
    }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func run(_ body: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return }
        done = true
        body()
    }
}
