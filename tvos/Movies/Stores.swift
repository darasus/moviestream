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

    init() {
        if let data = UserDefaults.standard.data(forKey: serverKey) {
            server = try? JSONDecoder().decode(Server.self, from: data)
        }
    }

    var api: API? { server.map(API.init) }

    func connect(_ server: Server) {
        self.server = server
        movies = []
        loadError = nil
        UserDefaults.standard.set(try? JSONEncoder().encode(server), forKey: serverKey)
    }

    func forgetServer() {
        server = nil
        movies = []
        UserDefaults.standard.removeObject(forKey: serverKey)
    }

    func refresh() async {
        guard let api else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            movies = try await api.movies()
            loadError = nil
        } catch is CancellationError {
        } catch {
            loadError = "Can't reach “\(api.server.name)”. Is the server running on your computer?"
        }
    }

    func update(_ movie: Movie) {
        if let i = movies.firstIndex(where: { $0.id == movie.id }) {
            movies[i] = movie
        }
    }
}

/// Where you stopped watching each movie, kept on the Apple TV.
@MainActor
final class WatchProgressStore: ObservableObject {
    struct Entry: Codable {
        var position: Double
        var duration: Double
        var updated: Date
    }

    @Published private(set) var entries: [String: Entry] = [:]
    private let key = "watchProgress"

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = saved
        }
    }

    func position(for id: String) -> Double? { entries[id]?.position }

    func fraction(for id: String) -> Double? {
        guard let e = entries[id], e.duration > 0 else { return nil }
        return e.position / e.duration
    }

    /// Movie ids, most recently watched first.
    var recentIDs: [String] {
        entries.sorted { $0.value.updated > $1.value.updated }.map(\.key)
    }

    func record(id: String, position: Double, duration: Double) {
        guard position.isFinite, duration.isFinite, duration > 0 else { return }
        if position / duration > 0.95 {
            clear(id) // finished
        } else if position >= 15 { // ignore the first seconds, e.g. while seeking to the resume point
            entries[id] = Entry(position: position, duration: duration, updated: .now)
            save()
        }
    }

    func clear(_ id: String) {
        guard entries.removeValue(forKey: id) != nil else { return }
        save()
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(entries), forKey: key)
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
