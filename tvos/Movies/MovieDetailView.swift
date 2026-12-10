import SwiftUI

struct MovieDetailView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var progress: WatchProgressStore
    @State var movie: Movie
    @State private var playback: Playback?

    struct Playback: Identifiable {
        let id = UUID()
        let start: Double
    }

    private var resumeAt: Double? { progress.position(for: movie.id) }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Thumbnail(url: model.api?.url(movie.thumbURL), title: "")
                .ignoresSafeArea()
            // Darken the bottom-left corner so the text stays readable on bright pictures.
            LinearGradient(stops: [.init(color: .clear, location: 0.3), .init(color: .black.opacity(0.95), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            LinearGradient(colors: [.black.opacity(0.7), .clear], startPoint: .leading, endPoint: .center)
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 28) {
                Text(movie.title)
                    .font(.system(size: 76, weight: .bold))
                    .lineLimit(2)
                Text(movie.details)
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.75))
                actions
            }
            .shadow(color: .black.opacity(0.5), radius: 8)
            .padding(.bottom, 30)
        }
        .task(id: movie.id) { await followPreparation(start: true) }
        .fullScreenCover(item: $playback) { playback in
            if let api = model.api {
                PlayerView(url: api.url(movie.streamURL), movie: movie, startAt: playback.start,
                           progress: progress) { self.playback = nil }
                    .ignoresSafeArea()
            }
        }
    }

    @ViewBuilder
    private var actions: some View {
        switch movie.status {
        case .ready:
            HStack(spacing: 30) {
                if let resumeAt {
                    Button {
                        playback = Playback(start: resumeAt)
                    } label: {
                        Label("Resume from \(formatTimestamp(resumeAt))", systemImage: "play.fill")
                    }
                    Button {
                        progress.clear(movie.id)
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
            }
        case .needsPrep, .queued, .preparing:
            VStack(alignment: .leading, spacing: 16) {
                Text(movie.status == .preparing
                     ? "Getting this movie ready for Apple TV… \(Int(movie.progress * 100))%"
                     : "Waiting to get this movie ready…")
                ProgressView(value: movie.progress)
                    .frame(width: 800)
                Text("Its format has to be converted once. After that it plays right away.")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.75))
            }
        case .failed:
            VStack(alignment: .leading, spacing: 20) {
                Text("Can't play this file: \(movie.error ?? "unknown error")")
                    .foregroundStyle(.red)
                Button("Try Again") {
                    Task { await followPreparation(start: true) }
                }
            }
        }
    }

    /// Asks the server to prepare the movie if needed and keeps the progress up to date.
    private func followPreparation(start: Bool) async {
        guard let api = model.api else { return }
        if start, movie.status == .needsPrep || movie.status == .failed,
           let updated = try? await api.prepare(movie.id) {
            apply(updated)
        }
        while !Task.isCancelled, [.needsPrep, .queued, .preparing].contains(movie.status) {
            try? await Task.sleep(for: .seconds(1))
            if let updated = try? await api.movie(movie.id) {
                apply(updated)
            }
        }
    }

    private func apply(_ updated: Movie) {
        movie = updated
        model.update(updated)
    }
}
