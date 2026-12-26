import SwiftUI

struct MacDetails: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var host: LibraryHost
    let movie: Movie
    let back: () -> Void
    @State private var matching = false
    @State private var autoplay = false
    @State private var working = false

    var body: some View {
        GeometryReader { window in
            let inset = min(60, max(28, window.size.width * 0.039))
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    CinemaBackdrop(movie: movie)
                        .frame(height: min(530, max(268, window.size.height * 0.46)))
                        .overlay(alignment: .bottomLeading) {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(movie.title).font(.system(size: min(64, window.size.width * 0.046), weight: .bold))
                                    .tracking(-1.3).lineLimit(2).minimumScaleFactor(0.65)
                                Text(movie.fullDetails).font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.9)).lineLimit(2)
                            }.padding(.horizontal, inset)
                        }
                        .overlay(alignment: .topLeading) {
                            Button(action: back) { Label("Back", systemImage: "chevron.left") }
                                .movieAction().keyboardShortcut(.cancelAction).padding(.leading, inset).padding(.top, 72)
                        }.padding(.horizontal, -inset)
                    if let api = model.api { controls(api) }
                    if let tagline = movie.tagline, !tagline.isEmpty { Text(tagline).font(.title3.italic()) }
                    if let overview = movie.overview, !overview.isEmpty {
                        Text(overview).font(.system(size: 16)).lineSpacing(5).foregroundStyle(.white.opacity(0.86))
                            .frame(maxWidth: 720, alignment: .leading)
                    }
                    if let file = movie.file { filePanel(file).padding(.top, 8) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, inset).padding(.bottom, 36)
            }
        }
        .onChange(of: host.visible) { visible in if !visible { autoplay = false } }
        .onChange(of: movie.status) { status in
            if status == .failed { autoplay = false }
            if status == .ready, autoplay, host.visible, !host.settings, let api = model.api {
                autoplay = false
                host.player.play(movie, api: api)
            }
        }
        .onDisappear { autoplay = false }
        .sheet(isPresented: $matching) {
            if let local = host.local { MatchPicker(movie: movie, api: local) }
        }
    }

    private func filePanel(_ file: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(file, systemImage: "film").textSelection(.enabled).font(.headline)
            Text([movie.format, ByteCountFormatter.string(fromByteCount: movie.size, countStyle: .file), movie.plan]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  ")).foregroundStyle(.secondary)
            if let files = host.files {
                HStack(spacing: 10) {
                    Button("Fix Match…") { matching = true }
                    Button("Rename…") { rename(files, file) }
                    Button("Show in Finder") {
                        do { NSWorkspace.shared.activateFileViewerSelecting([try files.video(file)]) }
                        catch { host.show(error) }
                    }
                    Button("Move to Trash…", role: .destructive) { trash(files, file) }
                }.disabled(working).padding(.top, 6)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(18).moviePanel()
    }

    @ViewBuilder private func controls(_ api: API) -> some View {
        if let fraction = movie.watchedFraction {
            HStack(spacing: 14) {
                ProgressView(value: fraction).tint(.white).frame(maxWidth: 250)
                Text(movie.timeLeft ?? "").foregroundStyle(.secondary).monospacedDigit()
            }
        } else if movie.isWatched {
            Label("Watched", systemImage: "checkmark.circle.fill").foregroundStyle(.mint)
        }
        if movie.status != .ready {
            if movie.status == .preparing { ProgressView(value: movie.progress) }
            Text(statusText).foregroundStyle(movie.status == .failed ? Color.orange : Color.secondary)
        }
        HStack(spacing: 12) {
            if movie.status == .ready {
                Button {
                    host.player.play(movie, api: api)
                } label: {
                    Label(movie.resumePosition.map { "Resume from \(formatTimestamp($0))" } ?? "Play", systemImage: "play.fill")
                }.movieAction(primary: true)
                if movie.resumePosition != nil {
                    Button("Start Over") { host.player.play(movie, api: api, restart: true) }
                }
            } else {
                Button(autoplay ? "Cancel Autoplay" : movie.status == .failed ? "Try Again" : "Play When Ready") {
                    if autoplay { autoplay = false }
                    else { prepare(api, play: true) }
                }.movieAction(primary: true)
                if !autoplay && (movie.status == .needsPrep || (movie.status == .queued && (movie.queuePosition ?? 0) > 1)) {
                    Button(movie.status == .queued ? "Prepare Next" : "Prepare Movie") { prepare(api, play: false) }
                }
            }
            if movie.trailerURL != nil {
                Button("Trailer") { host.player.showTrailer(movie, api: api) }
            }
            Button(movie.isWatched ? "Mark Unwatched" : "Mark Watched") {
                perform {
                    let result = try await (movie.isWatched ? api.clearProgress(movie.id)
                        : api.saveProgress(movie.id, position: 0, duration: movie.duration, watched: true))
                    if api.server == model.server { model.update(result) }
                }
            }
        }.font(.headline).movieAction().controlSize(.large).disabled(working)
    }

    private var statusText: String {
        switch movie.status {
        case .failed: return movie.error ?? "Preparation failed. Check the server log in Settings."
        case .needsPrep: return "This movie needs to be prepared before playback."
        default: return movie.preparationStatus
        }
    }

    private func prepare(_ api: API, play: Bool) {
        autoplay = play
        perform {
            let updated = try await api.prepare(movie.id)
            guard model.server == api.server else { return }
            if updated.status == .failed { autoplay = false }
            model.update(updated)
        }
    }

    private func perform(_ action: @escaping () async throws -> Void) {
        working = true
        Task {
            defer { working = false }
            do { try await action() }
            catch { autoplay = false; host.show(error) }
        }
    }

    private func rename(_ files: LibraryFiles, _ relative: String) {
        do {
            let group = try files.group(relative)
            let alert = NSAlert()
            alert.messageText = "Rename movie"
            alert.informativeText = "The file extension is kept. \(group.count - 1) matching companion files will be renamed."
            let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
            input.stringValue = group[0].deletingPathExtension().lastPathComponent
            alert.accessoryView = input
            alert.addButton(withTitle: "Rename")
            alert.addButton(withTitle: "Cancel")
            alert.window.initialFirstResponder = input
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            try files.rename(relative, to: input.stringValue)
            perform { try await host.refreshFiles() }
        } catch { host.show(error) }
    }

    private func trash(_ files: LibraryFiles, _ relative: String) {
        do {
            let group = try files.group(relative)
            let alert = NSAlert()
            alert.messageText = "Move \(group[0].lastPathComponent) to the Trash?"
            alert.informativeText = group.map(\.lastPathComponent).joined(separator: "\n")
            alert.addButton(withTitle: "Move to Trash").hasDestructiveAction = true
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            try files.trash(relative, confirmed: group)
            back()
            Task { do { try await host.refreshFiles() } catch { host.show(error) } }
        } catch { host.show(error) }
    }
}

private struct MatchPicker: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    let movie: Movie
    let api: LocalAPI
    @State private var query = ""
    @State private var results = [FilmMatch]()
    @State private var busy = false
    @State private var note = "Choose the correct movie to update its details on every screen."

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Fix Movie Match").font(.title.bold())
            HStack {
                TextField("Title", text: $query).textFieldStyle(.roundedBorder).onSubmit(search)
                Button("Search", action: search).disabled(query.isEmpty)
            }
            Text(note).foregroundStyle(.secondary)
            List(results) { result in
                Button { choose(result.id) } label: {
                    HStack {
                        Text(result.title)
                        Spacer()
                        Text(result.release_date?.prefix(4) ?? "").foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }.frame(height: 230)
            HStack {
                if movie.manualMatch == true { Button("Restore Automatic Match") { choose(0) } }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.disabled(busy).frame(width: 475).padding(24)
        .onAppear { query = movie.fileTitle ?? movie.title }
    }

    private func search() {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                results = try await api.search(query)
                note = results.isEmpty ? "No matches. Try another title." : "Select a title to apply the match."
            } catch { note = "\(error.localizedDescription) Check your connection and TMDB key." }
        }
    }

    private func choose(_ id: Int) {
        busy = true
        Task {
            defer { busy = false }
            do {
                let updated = try await api.match(movie, id)
                if model.server?.url == api.base { model.update(updated) }
                dismiss()
            } catch { note = error.localizedDescription }
        }
    }
}
