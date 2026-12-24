import Foundation

struct Episode: Codable, Hashable {
    let seriesID: String
    let series: String
    let label: String
    let season: Int
    let count: Int
    let first: Bool
    let latestAdded: Double
}

struct Movie: Codable, Identifiable, Hashable {
    enum Status: String, Codable {
        case ready
        case needsPrep = "needs_prep"
        case queued
        case preparing
        case failed
    }

    let id: String
    let title: String
    let episode: Episode?
    let year: Int?
    let duration: Double
    let size: Int64
    let added: Double
    let status: Status
    let progress: Double
    let queuePosition: Int?
    let remainingSeconds: Int?
    let error: String?
    let streamURL: String
    let thumbURL: String

    var file: String?
    var fileTitle: String?
    var format: String?
    var plan: String?
    var manualMatch: Bool?
    var trailerURL: String?

    // From TMDB, when the server has a key and found the movie.
    var overview: String?
    var tagline: String?
    var genres: [String]?
    var rating: Double?
    var posterURL: String?
    var backdropURL: String?
    /// The YouTube video id of its trailer.
    var trailer: String?

    // Kept on the server, so every Apple TV sees it.
    var position: Double?
    var watched: Bool?
    var watchedAt: Double?

    var preparationStatus: String {
        if status == .queued, let queuePosition { return "Queue position · \(queuePosition)" }
        guard status == .preparing else { return "Waiting to prepare…" }
        let percent = "Preparing · \(Int(progress * 100))%"
        guard let seconds = remainingSeconds else { return percent }
        let eta = seconds < 60 ? "\(seconds) sec" : formatDuration(Double(seconds))
        return "\(percent) · About \(eta) left"
    }

    var details: String {
        [year.map(String.init), duration > 0 ? formatDuration(duration) : nil]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    /// Year, length, genres and rating, for the detail screen.
    var fullDetails: String {
        var parts = [details].filter { !$0.isEmpty }
        if let genres, !genres.isEmpty { parts.append(genres.prefix(3).joined(separator: ", ")) }
        if let rating, rating > 0 { parts.append(String(format: "★ %.1f", rating)) }
        return parts.joined(separator: " · ")
    }

    var resumePosition: Double? { (position ?? 0) > 0 ? position : nil }

    var isWatched: Bool { watched == true }

    /// How far along you are, for progress bars.
    var watchedFraction: Double? {
        guard let resumePosition, duration > 0 else { return nil }
        return min(resumePosition / duration, 1)
    }

    var timeLeft: String? {
        guard let resumePosition, duration > resumePosition else { return nil }
        return "\(formatDuration(duration - resumePosition)) left"
    }
}

struct Server: Codable, Hashable {
    var name: String
    var url: URL
}

func formatDuration(_ seconds: Double) -> String {
    let minutes = max(Int((seconds / 60).rounded()), 1)
    return minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
}

func formatTimestamp(_ seconds: Double) -> String {
    let t = Int(seconds)
    let (h, m, s) = (t / 3600, t / 60 % 60, t % 60)
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

/// Talks to the moviestream server on your computer.
struct API {
    let server: Server

    func url(_ path: String) -> URL {
        URL(string: path, relativeTo: server.url)!.absoluteURL
    }

    func movies() async throws -> [Movie] { try await send(URLRequest(url: url("/api/movies"))) }

    func movie(_ id: String) async throws -> Movie { try await send(URLRequest(url: url("/api/movies/\(id)"))) }

    func prepare(_ id: String) async throws -> Movie {
        var request = URLRequest(url: url("/api/movies/\(id)/prepare"))
        request.httpMethod = "POST"
        return try await send(request)
    }

    /// Tells the server where playback is. `watched` says the movie was played to the end.
    func saveProgress(_ id: String, position: Double, duration: Double, watched: Bool = false) async throws -> Movie {
        struct Body: Encodable { let position: Double; let duration: Double; let watched: Bool }
        var request = URLRequest(url: url("/api/movies/\(id)/progress"))
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Body(position: position, duration: duration, watched: watched))
        return try await send(request)
    }

    /// Forgets where playback stopped and that the movie was watched.
    func clearProgress(_ id: String) async throws -> Movie {
        var request = URLRequest(url: url("/api/movies/\(id)/progress"))
        request.httpMethod = "DELETE"
        return try await send(request)
    }

    /// Checks that a moviestream server answers at this address and returns its name.
    static func serverName(at base: URL) async throws -> String {
        struct Info: Decodable { let name: String }
        let info: Info = try await send(URLRequest(url: base.appending(path: "api/info")))
        return info.name
    }

    private func send<T: Decodable>(_ request: URLRequest) async throws -> T {
        try await Self.send(request)
    }

    private static func send<T: Decodable>(_ request: URLRequest) async throws -> T {
        var request = request
        request.timeoutInterval = 8
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}
