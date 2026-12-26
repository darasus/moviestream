import SwiftUI

@main
struct MoviesApp: App {
    @StateObject private var model = AppModel()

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
        }
    }
}

struct ServerPickerView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var browser = ServerBrowser()
    @FocusState private var focusedServer: String?
    @State private var address = ""
    @State private var connecting: String?
    @State private var error: String?

    var body: some View {
        ZStack(alignment: .leading) {
            Horizon()
            VStack(alignment: .leading, spacing: 40) {
                Wordmark()
                VStack(alignment: .leading, spacing: 16) {
                    Text("Connect to your library")
                        .font(.system(size: 72, weight: .bold)).tracking(-1.6)
                    Text("Open MovieStream on a computer connected to the same network as this Apple TV.")
                        .font(.callout).lineSpacing(4)
                        .foregroundStyle(.white.opacity(0.86))
                        .frame(maxWidth: 850, alignment: .leading)
                }

                if browser.found.isEmpty {
                    HStack(spacing: 24) {
                        ProgressView()
                        Text("Looking for servers…").font(.headline)
                    }
                    .padding(.vertical, 16)
                } else {
                    ScrollView {
                        VStack(spacing: 26) {
                            ForEach(browser.found) { server in
                                Button {
                                    Task { await connect(server) }
                                } label: {
                                    HStack(spacing: 24) {
                                        Image(systemName: "desktopcomputer")
                                        Text(server.name).lineLimit(1)
                                        Spacer()
                                        if connecting == server.name { ProgressView() }
                                        else { Image(systemName: "chevron.right") }
                                    }
                                    .frame(width: 780)
                                }
                                .focused($focusedServer, equals: server.name)
                            }
                        }
                    }
                    .frame(width: 880, height: min(CGFloat(browser.found.count) * 120, 240))
                    .scrollClipDisabled()
                }
                VStack(alignment: .leading, spacing: 20) {
                    Text("Connect manually").font(.headline)
                    HStack(spacing: 32) {
                        TextField("Server address or IP", text: $address)
                            .frame(width: 620)
                            .onSubmit { Task { await connectToAddress() } }
                        Button {
                            Task { await connectToAddress() }
                        } label: {
                            if connecting == address { ProgressView() }
                            else { Text("Connect") }
                        }
                        .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange).font(.callout).lineLimit(3)
                }
            }
            .frame(width: 985, alignment: .leading)
            .padding(.leading, 50)
        }
        .onChange(of: browser.found) { old, servers in
            if old.isEmpty && address.isEmpty { focusedServer = servers.first?.name }
        }
        .onAppear { browser.start() }
        .onDisappear { browser.stop() }
    }

    private func connect(_ found: ServerBrowser.Found) async {
        guard connecting == nil else { return }
        error = nil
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
        guard connecting == nil else { return }
        error = nil
        connecting = address
        defer { connecting = nil }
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

struct Wordmark: View {
    var body: some View {
        HStack(spacing: 12) {
            Image("MovieStreamMark")
                .resizable().frame(width: 52, height: 52)
                .accessibilityHidden(true)
            Text("MovieStream")
                .font(.system(size: 40, weight: .bold))
                .tracking(-1.3)
                .foregroundStyle(.white)
        }
    }
}

struct Horizon: View {
    private static let image = Bundle.main.path(forResource: "horizon", ofType: "jpg")
        .flatMap { UIImage(contentsOfFile: $0) }

    var body: some View {
        Color.black.overlay {
            if let image = Self.image {
                Image(uiImage: image).resizable().scaledToFill()
            }
        }
        .clipped()
        .overlay {
            LinearGradient(colors: [.black.opacity(0.82), .black.opacity(0.48), .clear], startPoint: .leading, endPoint: .trailing)
        }
        .ignoresSafeArea()
    }
}
