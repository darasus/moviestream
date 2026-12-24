import SwiftUI
import AVKit
import Network

@main
struct MovieStreamApp: App {
    @StateObject private var model = AppModel()

    init() {
        URLCache.shared = URLCache(memoryCapacity: 64 << 20, diskCapacity: 256 << 20)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    var body: some Scene {
        WindowGroup { Root().environmentObject(model) }
    }
}

private struct Root: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        Group {
            if let server = model.server {
                Catalog().id(server)
            } else {
                Connect()
            }
        }
        .preferredColorScheme(.dark)
        .tint(.cyan)
    }
}

private struct Connect: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var browser = ServerBrowser()
    @State private var address = ""
    @State private var error: String?
    @State private var busy = false

    private var background: Image {
        return Image(uiImage: UIImage(contentsOfFile: Bundle.main.path(forResource: "horizon", ofType: "jpg") ?? "") ?? UIImage())
    }

    var body: some View {
        ZStack {
            GeometryReader { geo in
                background.resizable().scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height).clipped()
                    .overlay(LinearGradient(colors: [.black.opacity(0.13), .black.opacity(0.95)],
                                            startPoint: .top, endPoint: .bottom))
            }.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Label("MovieStream", systemImage: "play.fill").font(.title2.bold())
                    Text("Connect to your library").font(.largeTitle.bold())
                    Text("Choose a computer on your home network or enter its address.").foregroundStyle(.secondary)
                    if browser.found.isEmpty {
                        HStack { ProgressView().controlSize(.small); Text("Looking for servers…") }
                    }
                    ForEach(browser.found) { found in
                        Button { connect(found.endpoint) } label: {
                            Label(found.name, systemImage: "desktopcomputer").frame(maxWidth: .infinity)
                        }.buttonStyle(.bordered)
                    }
                    HStack {
                        TextField("192.168.1.20:8765", text: $address)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .textFieldStyle(.roundedBorder).onSubmit { connect() }
                        Button("Connect") { connect() }.buttonStyle(.borderedProminent).disabled(address.isEmpty)
                    }
                    if busy { ProgressView() }
                    if let error { Text(error).foregroundStyle(.orange) }
                }
                .controlSize(.large).padding(24).background(.ultraThinMaterial, in: .rect(cornerRadius: 28))
                .frame(maxWidth: 480).padding(20).padding(.top, 56).disabled(busy)
            }.scrollDismissesKeyboard(.interactively)
        }
        .onAppear { browser.start() }.onDisappear { browser.stop() }
    }

    private func connect(_ endpoint: Network.NWEndpoint? = nil) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                model.connect(try await Server.connection(endpoint: endpoint, address: address))
            } catch { self.error = "Couldn’t connect. Check the address and make sure sharing is on." }
        }
    }
}
