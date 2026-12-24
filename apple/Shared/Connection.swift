import Foundation
import Network

extension Server {
    static func connection(endpoint: NWEndpoint?, address: String) async throws -> Server {
        let url: URL
        if let endpoint { url = try await ServerBrowser.resolve(endpoint) }
        else {
            let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
            guard var parts = URLComponents(string: text.contains("://") ? text : "http://\(text)"),
                  ["http", "https"].contains(parts.scheme), parts.host?.isEmpty == false,
                  parts.user == nil, parts.password == nil else { throw URLError(.badURL) }
            if parts.port == nil && parts.scheme == "http" { parts.port = 8765 }
            parts.path = ""; parts.fragment = nil; parts.query = nil
            guard let resolved = parts.url else { throw URLError(.badURL) }
            url = resolved
        }
        let name = try await API.serverName(at: url)
        return Server(name: name, url: url)
    }
}
