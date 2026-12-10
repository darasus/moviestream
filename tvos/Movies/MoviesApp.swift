import SwiftUI

@main
struct MoviesApp: App {
    @StateObject private var model = AppModel()
    @StateObject private var progress = WatchProgressStore()

    init() {
        // Room for thumbnails, so the grid doesn't reload them all the time.
        URLCache.shared = URLCache(memoryCapacity: 64 << 20, diskCapacity: 256 << 20)
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if model.server == nil {
                    ServerPickerView()
                } else {
                    LibraryView()
                }
            }
            .environmentObject(model)
            .environmentObject(progress)
        }
    }
}

struct ServerPickerView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var browser = ServerBrowser()
    @State private var address = ""
    @State private var connecting: String?
    @State private var error: String?

    var body: some View {
        VStack(spacing: 44) {
            Image(systemName: "film.stack")
                .font(.system(size: 100))
                .foregroundStyle(.tint)
            Text("Choose your movie server")
                .font(.title2.bold())

            if browser.found.isEmpty {
                VStack(spacing: 20) {
                    HStack(spacing: 20) {
                        ProgressView()
                        Text("Looking for servers on your network…")
                    }
                    Text("Start it on your computer with:  moviestream ~/Movies")
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                }
            } else {
                VStack(spacing: 24) {
                    ForEach(browser.found) { server in
                        Button {
                            Task { await connect(server) }
                        } label: {
                            HStack(spacing: 24) {
                                Image(systemName: "desktopcomputer")
                                Text(server.name)
                                Spacer()
                                if connecting == server.name { ProgressView() }
                            }
                            .frame(width: 760)
                        }
                    }
                }
            }

            if let error {
                Text(error).foregroundStyle(.red).multilineTextAlignment(.center)
            }

            HStack(spacing: 30) {
                TextField("Or type its address, like 192.168.1.20:8765", text: $address)
                    .frame(width: 760)
                    .onSubmit { Task { await connectToAddress() } }
                Button("Connect") { Task { await connectToAddress() } }
                    .disabled(address.isEmpty)
            }
        }
        .padding(80)
        .onAppear { browser.start() }
        .onDisappear { browser.stop() }
    }

    private func connect(_ found: ServerBrowser.Found) async {
        connecting = found.name
        defer { connecting = nil }
        do {
            let url = try await ServerBrowser.resolve(found.endpoint)
            let name = try await API.serverName(at: url)
            model.connect(Server(name: name, url: url))
        } catch {
            self.error = "Couldn't connect to “\(found.name)”. \(error.localizedDescription)"
        }
    }

    private func connectToAddress() async {
        var text = address.trimmingCharacters(in: .whitespaces)
        if !text.contains("://") { text = "http://" + text }
        guard var parts = URLComponents(string: text), parts.host?.isEmpty == false else {
            error = "That doesn't look like an address."
            return
        }
        if parts.port == nil { parts.port = 8765 }
        parts.path = ""
        guard let url = parts.url else { return }
        do {
            let name = try await API.serverName(at: url)
            model.connect(Server(name: name, url: url))
        } catch {
            self.error = "No movie server answered at \(url.host() ?? text). \(error.localizedDescription)"
        }
    }
}
