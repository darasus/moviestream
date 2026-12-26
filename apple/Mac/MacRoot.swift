import SwiftUI
import Network

struct MacRoot: View {
    @EnvironmentObject var host: LibraryHost
    @EnvironmentObject var model: AppModel
    @State private var remote = false

    var body: some View {
        VStack(spacing: 0) {
            if host.settings {
                MacSettings().padding(.top, 62)
            } else if let server = model.server {
                MacCatalog().id(server)
            } else {
                welcome.overlay(alignment: .top) { WindowHeader { EmptyView() } }
            }
        }
        .overlay(alignment: .top) {
            if host.settings { WindowHeader { EmptyView() } }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let error = host.error ?? model.loadError {
                HStack {
                    Label(error, systemImage: "exclamationmark.triangle")
                    Spacer()
                    if host.error != nil { Button("Dismiss") { host.error = nil } }
                }.padding(.horizontal, 22).padding(.vertical, 10).background(.orange.opacity(0.18))
            }
        }
        .background(Color.cinema)
        .frame(minWidth: 820, maxWidth: .infinity, minHeight: 520, maxHeight: .infinity)
        .ignoresSafeArea()
        .sheet(isPresented: $remote) { RemotePicker() }
    }

    private var welcome: some View {
        ZStack(alignment: .leading) {
            Color.black.overlay {
                if let url = Bundle.main.url(forResource: "horizon", withExtension: "jpg"),
                   let image = NSImage(contentsOf: url) {
                    Image(nsImage: image).resizable().scaledToFill()
                }
            }.clipped().allowsHitTesting(false)
            LinearGradient(colors: [.black.opacity(0.88), .black.opacity(0.55), .clear],
                           startPoint: .leading, endPoint: .trailing)
            VStack(alignment: .leading, spacing: 20) {
                if let busy = host.busy {
                    ProgressView().controlSize(.small)
                    Text(busy).font(.largeTitle.bold())
                    if let line = host.log.last { Text(line).foregroundStyle(.secondary).lineLimit(3) }
                    Button("Cancel") { Task { await host.stop() } }.disabled(busy == "Stopping…")
                } else {
                    Text(host.folder == nil ? "Your home cinema" : "Sharing is off")
                        .font(.system(size: 48, weight: .bold)).tracking(-1.2)
                    Text(host.folder?.path ?? "Watch on this Mac or share your movies with other devices on your home network.")
                        .font(.system(size: 17)).lineSpacing(4).foregroundStyle(.white.opacity(0.84)).textSelection(.enabled)
                    HStack {
                        Button(host.folder == nil ? "Choose Folder…" : "Start Sharing") {
                            if host.folder == nil { host.chooseFolder() } else { host.start() }
                        }.movieAction(primary: true)
                        Button("Connect to Server…") { remote = true }.movieAction()
                    }.controlSize(.large).padding(.vertical, 5)
                    Text("Anyone on your network can watch while sharing is on. Use a trusted network.")
                        .foregroundStyle(.secondary)
                }
            }.padding(.top, 50).frame(maxWidth: 475, alignment: .leading).padding(56)
        }
    }
}

private struct RemotePicker: View {
    @EnvironmentObject var host: LibraryHost
    @Environment(\.dismiss) var dismiss
    @StateObject private var browser = ServerBrowser()
    @State private var address = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Connect to a library").font(.title.bold())
            ForEach(browser.found) { found in
                Button { connect(found.endpoint) } label: { Label(found.name, systemImage: "desktopcomputer") }
            }
            TextField("192.168.1.20:8765", text: $address).textFieldStyle(.roundedBorder)
            if let error { Text(error).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Connect") { connect() }.keyboardShortcut(.defaultAction).disabled(address.isEmpty)
            }
        }.disabled(busy).padding(26).frame(width: 440)
        .onAppear { browser.start() }.onDisappear { browser.stop() }
    }

    private func connect(_ endpoint: NWEndpoint? = nil) {
        busy = true
        Task {
            defer { busy = false }
            do {
                let server = try await Server.connection(endpoint: endpoint, address: address)
                host.connect(server)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct MacSettings: View {
    @EnvironmentObject var host: LibraryHost
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var updater: Updater
    @State private var storage: Storage?
    @State private var changing = false
    @State private var clearing = false
    @State private var storageError: String?

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Button { host.settings = false } label: { Label("Back", systemImage: "chevron.left") }
                    .movieAction().keyboardShortcut(.cancelAction)
                Text("Settings").font(.title.bold())
            }.frame(maxWidth: 704, alignment: .leading)
                .frame(maxWidth: .infinity).padding(.top, 16)
            Form {
                Section("Sharing") {
                    Text(host.busy ?? (host.running ? "Sharing on port \(host.preferences.port)" :
                        model.server.map { "Connected to \($0.name)" } ?? "Not sharing"))
                    ForEach(host.addresses, id: \.self) { Text($0).textSelection(.enabled) }
                    Text("Closing the window keeps sharing active. Anyone on your network can watch.").foregroundStyle(.secondary)
                    HStack {
                        if model.server != nil {
                            Button(host.running ? "Stop Sharing" : "Disconnect") { Task { await host.stop() } }
                            Button("Open in Browser") { host.openBrowser() }
                        } else {
                            Button("Start Sharing") { host.start() }.disabled(host.folder == nil)
                        }
                    }.disabled(host.busy != nil)
                }
                if host.running {
                    Section("Library License") {
                        Text("14-day trial · US$9.99 once for up to five devices, including this Mac.")
                            .foregroundStyle(.secondary)
                        Button("Manage License") { host.manageLicense() }
                    }
                }
                Section("Movies Folder") {
                    Text(host.folder?.path ?? "No folder chosen").textSelection(.enabled)
                    HStack {
                        Button("Choose Folder…") { host.chooseFolder() }.disabled(host.busy != nil)
                        if let folder = host.folder { Button("Open Folder") { NSWorkspace.shared.open(folder) } }
                    }
                }
                Section("Converted Copies") {
                    if host.local == nil { Text("Start sharing to manage storage.") }
                    else if let storage {
                        Text("\(ByteCountFormatter.string(fromByteCount: storage.bytes, countStyle: .file)) · \(storage.copies) cached copies across all folders")
                        Toggle("Prepare automatically", isOn: Binding(get: { storage.automatic }, set: { enabled in
                            Task { await update(enabled ? "automatic" : "on-demand") }
                        })).disabled(changing)
                        Text("Turn this off to prepare files only when you request them.").foregroundStyle(.secondary)
                        Button("Clear Unused Copies…") { clearing = true }.disabled(changing)
                    } else if storageError == nil { ProgressView().controlSize(.small) }
                    if let storageError { Text(storageError).foregroundStyle(.orange) }
                }
                Section("Updates") {
                    Text("MovieStream \(Updater.version)")
                    Text(updater.message).textSelection(.enabled)
                    Toggle("Check automatically", isOn: Binding(get: { host.preferences.auto_update },
                                                                set: { _ in host.toggleUpdates() }))
                    if updater.ready != nil { Button("Restart to Update") { updater.restart() } }
                    else { Button("Check for Updates") { updater.check() }.disabled(!updater.canCheck) }
                }
                Section("Server Log") {
                    ScrollViewReader { reader in
                        ScrollView {
                            Text(host.log.joined(separator: "\n")).font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            Color.clear.frame(height: 1).id("end")
                        }.frame(height: 155)
                        .onAppear { reader.scrollTo("end") }
                        .onChange(of: host.log.last) { _ in reader.scrollTo("end") }
                    }
                    Button("Copy Log") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(host.log.joined(separator: "\n"), forType: .string)
                    }
                }
            }.formStyle(.grouped).scrollContentBackground(.hidden)
        }
        .alert("Clear unused converted copies?", isPresented: $clearing) {
            Button("Cancel", role: .cancel) {}
            Button("Clear Copies", role: .destructive) { Task { await update("clear") } }
        } message: {
            Text("Removes idle copies across all folders and turns off automatic preparation for this folder. Original movies, active streams and watch history are kept.")
        }
        .task(id: model.server) {
            storage = nil
            while !Task.isCancelled {
                if host.visible { await update(nil) }
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    private func update(_ action: String?) async {
        guard let local = host.local, !changing else { return }
        changing = true
        defer { changing = false }
        do {
            let result = try await local.storage(action)
            guard !Task.isCancelled, local.base == host.local?.base else { return }
            storage = result
            storageError = nil
            if action != nil { await model.refresh() }
        } catch { if !Task.isCancelled { storageError = error.localizedDescription } }
    }
}

private struct TitleBar: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { window?.performZoom(nil) }
            else { window?.performDrag(with: event) }
        }
    }

    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ view: NSView, context: Context) {}
}

extension Color {
    static let cinema = Color(red: 0.035, green: 0.038, blue: 0.052)
}

// Keep the native material responsive to accessibility and window activation.
extension View {
    func moviePanel() -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return background(.white.opacity(0.055), in: shape)
            .overlay(shape.strokeBorder(.white.opacity(0.09), lineWidth: 0.75))
    }

    @ViewBuilder func movieIconButton() -> some View {
        if #available(macOS 26, *) {
            buttonStyle(.glass).buttonBorderShape(.circle)
        } else {
            buttonStyle(.bordered)
        }
    }

    @ViewBuilder func movieGlass() -> some View {
        if #available(macOS 26, *) {
            glassEffect(.regular, in: Capsule())
        } else {
            background(.regularMaterial, in: Capsule())
        }
    }

    @ViewBuilder func movieAction(primary: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if primary { buttonStyle(.glassProminent).tint(.white).foregroundStyle(.black) }
            else { buttonStyle(.glass).buttonBorderShape(.capsule) }
        } else if primary {
            buttonStyle(.borderedProminent)
        } else {
            buttonStyle(.bordered)
        }
    }
}

struct WindowHeader<Controls: View>: View {
    @EnvironmentObject private var host: LibraryHost
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var updater: Updater
    @ViewBuilder let controls: () -> Controls

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(nsImage: NSImage(named: "mark") ?? NSApp.applicationIconImage).resizable().frame(width: 29, height: 29).accessibilityHidden(true)
                Text("MovieStream").font(.system(size: 20, weight: .bold)).tracking(-0.7)
            }.fixedSize().shadow(radius: 5)
            Spacer(minLength: 4)
            if updater.ready != nil {
                Button("Restart to Update") { updater.restart() }.movieAction(primary: true)
            }
            controls()
            if let name = model.server?.name {
                Menu {
                    Button("Open in Browser") { host.openBrowser() }
                    if host.running { Button("Manage License") { host.manageLicense() } }
                    Button("Refresh Library") {
                        Task {
                            do { try await host.refreshFiles() } catch { host.show(error) }
                        }
                    }
                    Divider()
                    Button("Sharing Settings…") { host.settings = true }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: host.running ? "antenna.radiowaves.left.and.right" : "desktopcomputer")
                        Text(name).lineLimit(1).truncationMode(.middle)
                        Image(systemName: "chevron.down").font(.caption.bold())
                    }.padding(.horizontal, 13).frame(height: 36).contentShape(Capsule())
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 182).frame(height: 36).movieGlass().help(host.running ? "Sharing · " + name : name)
            }
            Button { host.settings.toggle() } label: {
                Image(systemName: host.settings ? "xmark" : "gearshape")
                    .font(.system(size: 16)).frame(width: 24, height: 24)
            }.movieIconButton().help(host.settings ? "Close Settings" : "Settings")
        }
        .padding(.leading, 86).padding(.trailing, 22).frame(height: 62)
        .background(TitleBar())
        .background(alignment: .top) {
            LinearGradient(colors: [.black.opacity(0.68), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 100).allowsHitTesting(false)
        }
    }
}
