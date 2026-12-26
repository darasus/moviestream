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

extension View {
    @ViewBuilder func movieButton(primary: Bool = false) -> some View {
        if #available(iOS 26, *) {
            if primary { buttonStyle(.glassProminent).tint(.white).foregroundStyle(.black) }
            else { buttonStyle(.glass) }
        } else if primary {
            buttonStyle(.borderedProminent).tint(.white).foregroundStyle(.black)
        } else {
            buttonStyle(.bordered)
        }
    }
}

private struct Connect: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var browser = ServerBrowser()
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var address = ""
    @State private var error: String?
    @State private var busy = false

    private static let background = UIImage(named: "horizon.jpg") ?? UIImage()
    private static let mark = UIImage(named: "mark.png")

    var body: some View {
        ZStack {
            GeometryReader { geo in
                Image(uiImage: Self.background).resizable().scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height).clipped()
                    .overlay(LinearGradient(colors: [.black.opacity(0.13), .black.opacity(0.95)],
                                            startPoint: .top, endPoint: .bottom))
            }.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 6) {
                        if let mark = Self.mark {
                            Image(uiImage: mark).resizable().frame(width: 26, height: 26).accessibilityHidden(true)
                        }
                        Text("MovieStream").font(.headline)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Connect to your library").font(.largeTitle.bold())
                        Text("Choose a computer on your home network or enter its address.")
                            .foregroundStyle(.secondary).lineSpacing(3)
                    }
                    if browser.found.isEmpty {
                        HStack { ProgressView().controlSize(.small); Text("Looking for servers…") }.font(.subheadline)
                    }
                    ForEach(browser.found) { found in
                        Button { connect(found.endpoint) } label: {
                            Label(found.name, systemImage: "desktopcomputer").frame(maxWidth: .infinity)
                        }.movieButton()
                    }
                    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
                    layout {
                        TextField("192.168.1.20:8765", text: $address)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .textFieldStyle(.plain).padding(.horizontal, 14).frame(minHeight: 48)
                            .background(.fill.tertiary, in: Capsule())
                            .onSubmit { connect() }
                        Button("Connect") { connect() }.movieButton(primary: true).disabled(address.isEmpty)
                    }
                    if busy { ProgressView() }
                    if let error { Text(error).foregroundStyle(.orange) }
                }
                .controlSize(.large).padding(24).background(.regularMaterial, in: .rect(cornerRadius: 32))
                .overlay(RoundedRectangle(cornerRadius: 32).strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
                .frame(maxWidth: 480).padding(20).disabled(busy)
            }.scrollBounceBehavior(.basedOnSize).scrollDismissesKeyboard(.interactively)
                .defaultScrollAnchor(typeSize.isAccessibilitySize ? .top : .center)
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
