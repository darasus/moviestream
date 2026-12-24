import SwiftUI

struct MovieDetailView: View {
    @EnvironmentObject private var model: AppModel
    @State var movie: Movie
    @State private var playback: Playback?
    @State private var playWhenReady = false
    @State private var request = 0
    @State private var preparationError: String?
    @State private var needsYouTube = false
    @Environment(\.openURL) private var openURL

    struct Playback: Identifiable {
        let id = UUID()
        let start: Double
    }

    /// The list's copy has the latest progress (the player updates it there).
    private var current: Movie { model.movie(movie.id) ?? movie }
    private var resumeAt: Double? { current.resumePosition }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Artwork(primary: movie.backdropURL, fallback: movie.thumbURL, title: "")
                .ignoresSafeArea()
            // Darken the bottom-left corner so the text stays readable on bright pictures.
            LinearGradient(stops: [.init(color: .clear, location: 0.3), .init(color: .black.opacity(0.95), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            LinearGradient(colors: [.black.opacity(0.7), .clear], startPoint: .leading, endPoint: .center)
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 22) {
                Text(movie.title)
                    .font(.system(size: 82, weight: .bold))
                    .lineLimit(2).minimumScaleFactor(0.6)
                Text(movie.fullDetails)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.white.opacity(0.75))
                if let tagline = movie.tagline, !tagline.isEmpty {
                    Text(tagline).font(.headline).italic()
                }
                if let overview = movie.overview, !overview.isEmpty {
                    Text(overview)
                        .font(.callout)
                        .lineLimit(5)
                        .frame(maxWidth: 1100, alignment: .leading)
                }
                if let fraction = current.watchedFraction, let left = current.timeLeft {
                    HStack(spacing: 20) {
                        ProgressBar(fraction: fraction).frame(width: 300)
                        Text(left).font(.callout)
                    }
                } else if current.isWatched {
                    Label("Watched", systemImage: "checkmark.circle.fill").font(.callout)
                }
                actions
            }
            .shadow(color: .black.opacity(0.5), radius: 8)
            .padding(.bottom, 30)
        }
        .task(id: request) { await followPreparation() }
        .onDisappear { playWhenReady = false }
        .fullScreenCover(item: $playback) { playback in
            if let api = model.api {
                PlayerView(url: api.url(movie.streamURL), movie: movie, startAt: playback.start,
                           model: model) { self.playback = nil }
                    .ignoresSafeArea()
            }
        }
    }

    @ViewBuilder
    private var actions: some View {
        switch movie.status {
        case .ready:
            HStack(spacing: 26) {
                if let resumeAt {
                    Button {
                        playback = Playback(start: resumeAt)
                    } label: {
                        Label("Resume · \(formatTimestamp(resumeAt))", systemImage: "play.fill")
                    }
                    Button {
                        model.clearProgress(movie.id)
                        playback = Playback(start: 0)
                    } label: {
                        Label("Start Over", systemImage: "arrow.counterclockwise")
                    }
                } else {
                    Button {
                        playback = Playback(start: 0)
                    } label: {
                        Label("Play", systemImage: "play.fill")
                    }
                }
                trailerButton
                if current.isWatched && resumeAt == nil {
                    Button {
                        model.clearProgress(movie.id)
                    } label: {
                        Label("Mark as Unwatched", systemImage: "eye.slash")
                    }
                } else {
                    Button {
                        model.markWatched(movie.id)
                    } label: {
                        Label("Mark Watched", systemImage: "checkmark")
                    }
                }
            }
        case .needsPrep, .queued, .preparing:
            VStack(alignment: .leading, spacing: 16) {
                Text(movie.preparationStatus)
                ProgressView(value: movie.progress)
                    .frame(width: 800)
                if let preparationError {
                    Text(preparationError).font(.callout)
                    Button("Try Again") { request += 1 }
                } else {
                    HStack(spacing: 26) {
                        Button(playWhenReady ? "Cancel Autoplay" : "Play When Ready") {
                            playWhenReady.toggle()
                            if playWhenReady { request += 1 }
                        }
                        trailerButton
                    }
                }
            }
        case .failed:
            VStack(alignment: .leading, spacing: 20) {
                Text(preparationError ?? movie.error ?? "Can’t play this file.")
                    .foregroundStyle(.red)
                Button("Try Again") {
                    request += 1
                }
            }
        }
    }

    /// Trailers are on YouTube, which only plays in its own app on Apple TV.
    @ViewBuilder
    private var trailerButton: some View {
        if let key = movie.trailer, let url = URL(string: "youtube://watch/\(key)") {
            Button {
                openURL(url) { opened in
                    if !opened { needsYouTube = true }
                }
            } label: {
                Label("Trailer", systemImage: "film")
            }
            .alert("Trailers play in the YouTube app", isPresented: $needsYouTube) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Get YouTube from the App Store on this Apple TV, then try again.")
            }
        }
    }

    /// Asks the server to prepare the movie if needed and keeps the progress up to date.
    private func followPreparation() async {
        guard let api = model.api, movie.status != .ready else { return }
        preparationError = nil
        do {
            // Opening a queued movie promotes it, without interrupting the
            // conversion already running. A failed file needs an explicit retry.
            if movie.status == .needsPrep || movie.status == .queued || (movie.status == .failed && request > 0) {
                let updated = try await api.prepare(movie.id)
                try Task.checkCancellation()
                apply(updated)
            }
            while [.needsPrep, .queued, .preparing].contains(movie.status) {
                try await Task.sleep(for: .seconds(1))
                let updated = try await api.movie(movie.id)
                try Task.checkCancellation()
                apply(updated)
            }
            if movie.status == .ready && playWhenReady {
                playback = Playback(start: resumeAt ?? 0)
            }
            playWhenReady = false
        } catch {
            guard !Task.isCancelled else { return }
            playWhenReady = false
            preparationError = "Can’t reach the movie. Check that the computer is still sharing."
        }
    }

    private func apply(_ updated: Movie) {
        movie = updated
        model.update(updated)
    }
}
