import SwiftUI

struct LibrarySettings: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var choosingServer = false
    @State private var refreshing = false
    @Binding var lastRefresh: Date?
    let refresh: () async -> Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if let server = model.server {
                    group("Server") {
                        HStack(spacing: 16) {
                            computer
                            VStack(alignment: .leading, spacing: 5) {
                                Text(server.name).font(.headline)
                                HStack {
                                    Circle().fill(model.loadError == nil ? .green : .orange).frame(width: 8, height: 8)
                                    Text(model.loadError == nil ? "Connected" : "Unreachable").font(.subheadline)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(20)
                        .background(LinearGradient(colors: [.cyan.opacity(0.13), .purple.opacity(0.09)],
                                                   startPoint: .leading, endPoint: .trailing))
                        row("Address", icon: "globe") {
                            Text(server.url.formatted(.url.scheme(.never).port(.always)))
                                .textSelection(.enabled)
                        }
                        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
                        layout {
                            action("Switch Server", icon: "arrow.left.arrow.right") { choosingServer = true }
                            action("Disconnect", icon: "eject", tint: .red.opacity(0.28)) { model.forgetServer() }
                        }.padding([.horizontal, .bottom], 12)
                    }
                }
                group("Library") {
                    row("Movies & Shows", icon: "film") {
                        Text(model.movies.filter { movie in
                            guard let episode = movie.episode else { return true }
                            return episode.count <= 1 || episode.first
                        }.count, format: .number)
                    }
                    Divider().padding(.leading, 50)
                    row("Last refreshed", icon: "clock") {
                        if let lastRefresh { Text("\(lastRefresh, style: .relative) ago") }
                        else { Text("Never") }
                    }
                    if let error = model.loadError {
                        Text(error).font(.footnote).foregroundStyle(.orange).padding([.horizontal, .bottom])
                    }
                    action(refreshing ? "Refreshing…" : "Refresh Library", icon: "arrow.clockwise",
                           tint: .cyan.opacity(0.2)) { refreshing = true }
                        .disabled(model.isLoading || refreshing)
                        .padding([.horizontal, .bottom], 12)
                }
                group("About") {
                    HStack {
                        MovieStreamMark().frame(width: 24, height: 24)
                        Text("MovieStream")
                        Spacer()
                        Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                            .foregroundStyle(.secondary)
                    }.padding()
                }
            }
            .frame(maxWidth: 560).padding(16)
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.large)
        .toolbar(.visible, for: .navigationBar)
        .sheet(isPresented: $choosingServer) {
            Connect()
                .presentationDragIndicator(.visible)
                .safeAreaInset(edge: .top, alignment: .trailing) {
                    Button { choosingServer = false } label: {
                        Image(systemName: "xmark").font(.headline)
                            .frame(width: 44, height: 44).contentShape(Circle())
                    }
                    .buttonStyle(.plain).movieGlass(shape: Circle())
                    .accessibilityLabel("Cancel server switch")
                    .padding([.top, .trailing], 16)
                }
        }
        .task(id: refreshing) {
            guard refreshing else { return }
            _ = await refresh()
            refreshing = false
        }
    }

    private var computer: some View {
        VStack(spacing: 0) {
            Image(uiImage: UIImage(named: "horizon.jpg") ?? UIImage())
                .resizable().scaledToFill().frame(width: 60, height: 39, alignment: .trailing)
                .clipped().padding(2).background(.black).clipShape(.rect(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(.white.opacity(0.55), lineWidth: 0.6))
            Capsule().fill(LinearGradient(colors: [.white, .gray], startPoint: .top, endPoint: .bottom))
                .frame(width: 74, height: 3)
        }.accessibilityHidden(true)
    }

    private func group(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader).padding(.leading, 14)
            VStack(spacing: 0, content: content)
                .background(Color(uiColor: .secondarySystemBackground))
                .clipShape(.rect(cornerRadius: 24))
        }
    }

    private func row(_ title: String, icon: String, @ViewBuilder value: () -> some View) -> some View {
        LabeledContent {
            value().font(.callout).foregroundStyle(.secondary)
        } label: {
            Label { Text(title) } icon: { Image(systemName: icon).foregroundStyle(.cyan) }
        }.padding(16)
    }

    private func action(_ title: String, icon: String, tint: Color? = nil,
                        perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Label(title, systemImage: icon)
                .font(.callout.weight(.semibold)).minimumScaleFactor(0.85)
                .padding(.horizontal, 6).frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Capsule())
        }.buttonStyle(.plain).movieGlass(tint: tint)
    }
}
