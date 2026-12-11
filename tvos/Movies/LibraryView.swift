import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    private var continueWatching: [Movie] {
        model.movies
            .filter { $0.resumePosition != nil }
            .sorted { ($0.watchedAt ?? 0) > ($1.watchedAt ?? 0) }
    }

    private var recentlyAdded: [Movie] {
        Array(model.movies.sorted { $0.added > $1.added }.prefix(12))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 50) {
                    header

                    if model.movies.isEmpty {
                        emptyState
                    }
                    if !continueWatching.isEmpty {
                        WideRow(title: "Continue Watching", movies: continueWatching)
                    }
                    if model.movies.count > 8 {
                        PosterRow(title: "Recently Added", movies: recentlyAdded)
                    }
                    if !model.movies.isEmpty {
                        Text("All Movies").font(.title3.bold())
                        LazyVGrid(
                            columns: Array(repeating: GridItem(.fixed(PosterCard.width), spacing: 40),
                                           count: PosterCard.perRow),
                            alignment: .leading,
                            spacing: 50
                        ) {
                            ForEach(model.movies) { PosterCard(movie: $0) }
                        }
                    }
                    if model.movies.contains(where: { $0.posterURL != nil || $0.overview != nil }) {
                        // TMDB asks apps that use it to say so.
                        Text("Movie details and pictures from TMDB. This product uses the TMDB API but is not endorsed or certified by TMDB.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.bottom, 60)
            }
            .navigationDestination(for: Movie.self) { MovieDetailView(movie: $0) }
        }
        .task {
            // Pick up new files, finished conversions and progress from other TVs.
            while !Task.isCancelled {
                await model.refresh()
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await model.refresh() } }
        }
    }

    private var header: some View {
        HStack(spacing: 30) {
            Label(model.server?.name ?? "", systemImage: "desktopcomputer")
                .font(.title2.bold())
            Spacer()
            Button {
                Task { await model.refresh() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            Button {
                model.forgetServer()
            } label: {
                Label("Change Server", systemImage: "arrow.left.arrow.right")
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        VStack(spacing: 24) {
            if let error = model.loadError {
                Image(systemName: "wifi.exclamationmark").font(.system(size: 70))
                Text(error).multilineTextAlignment(.center)
            } else if model.isLoading {
                ProgressView()
            } else {
                Image(systemName: "film").font(.system(size: 70))
                Text("No movies in the server's folder yet.")
            }
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .padding(.top, 120)
    }
}

struct PosterRow: View {
    let title: String
    let movies: [Movie]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title3.bold())
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 40) {
                    ForEach(movies) { PosterCard(movie: $0) }
                }
                .padding(.vertical, 30)
            }
            .scrollClipDisabled()
        }
    }
}

struct WideRow: View {
    let title: String
    let movies: [Movie]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title3.bold())
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 48) {
                    ForEach(movies) { WideCard(movie: $0) }
                }
                .padding(.vertical, 30)
            }
            .scrollClipDisabled()
        }
    }
}

/// A movie's cover, 2:3, with its progress or a watched mark.
struct PosterCard: View {
    static let perRow = 6
    static let width: CGFloat = 260
    static let height: CGFloat = 390

    let movie: Movie
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: movie) {
                Artwork(primary: movie.posterURL, fallback: movie.thumbURL, title: movie.title,
                        width: Self.width, height: Self.height, showsTitle: true)
                    .overlay(alignment: .bottom) {
                        if let fraction = movie.watchedFraction {
                            ProgressBar(fraction: fraction).padding(12)
                        }
                    }
                    .overlay(alignment: .topTrailing) { StatusBadge(movie: movie) }
            }
            .buttonStyle(.card)

            VStack(alignment: .leading, spacing: 2) {
                Text(movie.title).font(.caption).lineLimit(1)
                Text(movie.timeLeft ?? movie.details).font(.caption2).foregroundStyle(.secondary)
            }
            .frame(width: Self.width, alignment: .leading)
        }
    }
}

/// A wide picture, for Continue Watching: shows how much is left.
struct WideCard: View {
    static let width: CGFloat = 480
    static let height: CGFloat = 270

    let movie: Movie

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: movie) {
                Artwork(primary: movie.backdropURL, fallback: movie.thumbURL, title: movie.title,
                        width: Self.width, height: Self.height, showsTitle: false)
                    .overlay(alignment: .bottom) {
                        if let fraction = movie.watchedFraction {
                            ProgressBar(fraction: fraction).padding(14)
                        }
                    }
                    .overlay(alignment: .topTrailing) { StatusBadge(movie: movie) }
            }
            .buttonStyle(.card)

            VStack(alignment: .leading, spacing: 2) {
                Text(movie.title).font(.callout).lineLimit(1)
                Text(movie.timeLeft ?? movie.details).font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: Self.width, alignment: .leading)
        }
    }
}

/// Converting, failed or watched, in the card's corner.
struct StatusBadge: View {
    let movie: Movie

    var body: some View {
        let symbol: String? = switch movie.status {
        case .failed: "exclamationmark.triangle.fill"
        case .needsPrep, .queued, .preparing: "hourglass"
        case .ready: movie.isWatched && movie.resumePosition == nil ? "checkmark" : nil
        }
        if let symbol {
            Image(systemName: symbol)
                .font(.callout.bold())
                .padding(10)
                .background(.black.opacity(0.6), in: Circle())
                .padding(12)
        }
    }
}

/// The movie's TMDB picture, or else the server's frame from the video, or else its title.
struct Artwork: View {
    let primary: String?
    let fallback: String
    let title: String
    var width: CGFloat?
    var height: CGFloat?
    /// Write the title over the frame from the video (a poster already shows it).
    var showsTitle = false

    @EnvironmentObject private var model: AppModel

    var body: some View {
        // A fixed-size base with the pictures as overlays: a filling picture can't then make
        // the card (or the title on it) wider than the card.
        Color.white.opacity(0.06)
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil, maxHeight: height == nil ? .infinity : nil)
            .overlay {
                AsyncImage(url: primary.flatMap { model.api?.url($0) }) { phase in
                    if let image = phase.image {
                        filling(image)
                    } else if primary != nil, phase.error == nil {
                        Color.clear // loading
                    } else {
                        frame
                    }
                }
            }
            .clipped()
    }

    private var frame: some View {
        AsyncImage(url: model.api?.url(fallback)) { phase in
            ZStack(alignment: .bottomLeading) {
                if let image = phase.image {
                    filling(image)
                } else {
                    LinearGradient(colors: [.indigo.opacity(0.7), .black],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
                if showsTitle || phase.image == nil, !title.isEmpty {
                    LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)
                    Text(title)
                        .font(.headline)
                        .lineLimit(3)
                        .padding(16)
                }
            }
        }
    }

    private func filling(_ image: Image) -> some View {
        Color.clear.overlay { image.resizable().scaledToFill() }.clipped()
    }
}

struct ProgressBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.3))
                Capsule().fill(.white).frame(width: geo.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: 8)
        .shadow(color: .black.opacity(0.5), radius: 4)
    }
}
