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
    /// Keep the label's custom hit area, including grouped controls like the feature pager.
    @ViewBuilder func movieGlass(tint: Color? = nil, shape: some Shape = Capsule()) -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular.tint(tint).interactive(), in: shape)
        } else {
            background(tint ?? .clear, in: shape)
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(.white.opacity(0.16), lineWidth: 0.6).allowsHitTesting(false))
        }
    }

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

struct MovieStreamMark: View {
    private static let image = UIImage(named: "mark.png") ?? UIImage()

    var body: some View {
        Image(uiImage: Self.image).resizable().accessibilityHidden(true)
    }
}

struct Connect: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var browser = ServerBrowser()
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var address = ""
    @State private var error: String?
    @State private var busy = false
    @State private var connection: Task<Void, Never>?

    private static let background = UIImage(named: "horizon.jpg") ?? UIImage()

    var body: some View {
        ZStack {
            GeometryReader { geo in
                Image(uiImage: Self.background).resizable().scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height).clipped()
                    .overlay(LinearGradient(colors: [.black.opacity(0.13), .black.opacity(0.95)],
                                            startPoint: .top, endPoint: .bottom))
            }.ignoresSafeArea()
            GeometryReader { viewport in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        HStack(spacing: 6) {
                            MovieStreamMark().frame(width: 26, height: 26)
                            Text("MovieStream").font(.headline)
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text(model.server == nil ? "Connect to your library" : "Switch Server").font(.largeTitle.bold())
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
                    .frame(minHeight: viewport.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .onAppear { browser.start() }
        .onDisappear { browser.stop(); connection?.cancel() }
    }

    private func connect(_ endpoint: Network.NWEndpoint? = nil) {
        guard !busy else { return }
        busy = true
        error = nil
        connection = Task {
            defer { busy = false }
            do {
                let server = try await Server.connection(endpoint: endpoint, address: address)
                guard !Task.isCancelled else { return }
                if model.server == server { dismiss() }
                else { model.connect(server) }
            } catch { self.error = "Couldn’t connect. Check the address and make sure sharing is on." }
        }
    }
}
