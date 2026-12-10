import Foundation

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
    let year: Int?
    let duration: Double
    let size: Int64
    let added: Double
    let status: Status
    let progress: Double
    let error: String?
    let streamURL: String
    let thumbURL: String

    var details: String {
        [year.map(String.init), duration > 0 ? formatDuration(duration) : nil]
            .compactMap { $0 }
            .joined(separator: " · ")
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
