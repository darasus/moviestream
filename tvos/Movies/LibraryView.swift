import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var featuredIndex = 0
    @State private var playing: Movie?
    private enum Destination { case search }
    @Namespace private var library

    private var continueWatching: [Movie] {
        model.movies
            .filter { $0.resumePosition != nil }
            .sorted { ($0.watchedAt ?? 0) > ($1.watchedAt ?? 0) }
    }

    private var recentlyAdded: [Movie] {
        Array(model.movies.sorted { $0.added > $1.added }.prefix(12))
    }

    private var featured: [Movie] {
        let sorted = model.movies.sorted {
            if ($0.status == .ready) != ($1.status == .ready) { return $0.status == .ready }
            if ($0.backdropURL != nil) != ($1.backdropURL != nil) { return $0.backdropURL != nil }
            return $0.added > $1.added
        }
        return Array(sorted.prefix(5))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 32) {
                    if model.movies.isEmpty {
                        header
                        emptyState
                    } else {
                        spotlight(featured)
                        if let error = model.loadError {
                            Label(error, systemImage: "wifi.exclamationmark")
                                .font(.callout).foregroundStyle(.orange)
                        }
                        if !continueWatching.isEmpty {
                            WideRow(title: "Continue Watching", movies: continueWatching)
                        }
                        if model.movies.count > 8 {
                            PosterRow(title: "Recently Added", movies: recentlyAdded)
                        }
                        Text("All Movies").font(.title3.bold())
                        MovieGrid(movies: model.movies)
                    }
                    if model.movies.contains(where: { $0.posterURL != nil || $0.overview != nil }) {
                        Text("Movie details and pictures from TMDB. This product uses the TMDB API but is not endorsed or certified by TMDB.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.bottom, 60)
            }
            .focusScope(library)
            .background {
                if model.movies.isEmpty { Horizon() }
                else { Color.black.ignoresSafeArea() }
            }
            .navigationDestination(for: Destination.self) { _ in MovieSearch() }
            .navigationDestination(for: Movie.self) { MovieDetailView(movie: $0) }
            .fullScreenCover(item: $playing) { movie in
                if let api = model.api {
                    PlayerView(url: api.url(movie.streamURL), movie: movie, startAt: movie.resumePosition ?? 0,
                               model: model) { playing = nil }
                        .ignoresSafeArea()
                }
            }
        }
        .task {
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
        HStack(spacing: 32) {
            Wordmark()
            Spacer()
            if !model.movies.isEmpty {
                NavigationLink(value: Destination.search) {
                    Label("Search", systemImage: "magnifyingglass")
                }
            }
            Menu {
                Button { Task { await model.refresh() } } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                Button { model.forgetServer() } label: {
                    Label("Change Server", systemImage: "arrow.left.arrow.right")
                }
            } label: {
                Label(model.server?.name ?? "Server", systemImage: "desktopcomputer")
                    .lineLimit(1).frame(maxWidth: 390)
            }
        }
        .focusSection()
    }

    private func spotlight(_ picks: [Movie]) -> some View {
        let index = featuredIndex % picks.count
        let movie = picks[index]
        return VStack(alignment: .leading, spacing: 18) {
            header
            Spacer(minLength: 0)
            Text(movie.title)
                .font(.system(size: 78, weight: .bold))
                .lineLimit(2).minimumScaleFactor(0.65)
                .frame(maxWidth: 1120, alignment: .leading)
            if !movie.fullDetails.isEmpty {
                Text(movie.fullDetails).font(.callout.weight(.medium)).lineLimit(1)
            }
            if let overview = movie.overview {
                Text(overview).font(.callout).foregroundStyle(.white.opacity(0.84))
                    .frame(maxWidth: 1000, alignment: .leading).lineLimit(2)
            }
            HStack(spacing: 36) {
                if movie.status == .ready {
                    Button { playing = movie } label: {
                        Label(movie.resumePosition == nil ? "Play" : "Resume", systemImage: "play.fill")
                    }
                    .prefersDefaultFocus(true, in: library)
                }
                NavigationLink(value: movie) {
                    Label("More Info", systemImage: "info.circle")
                }
                Spacer()
                if picks.count > 1 {
                    HStack(spacing: 12) {
                        ForEach(picks.indices, id: \.self) { i in
                            Capsule().fill(.white.opacity(i == index ? 1 : 0.4))
                                .frame(width: i == index ? 38 : 12, height: 12)
                        }
                    }
                    .accessibilityLabel("Featured movie \(index + 1) of \(picks.count)")
                    Button { featuredIndex = (index + picks.count - 1) % picks.count } label: {
                        Image(systemName: "chevron.left").accessibilityLabel("Previous movie")
                    }
                    Button { featuredIndex = (index + 1) % picks.count } label: {
                        Image(systemName: "chevron.right").accessibilityLabel("Next movie")
                    }
                }
            }
            .padding(.top, 14)
            .focusSection()
        }
        .frame(minHeight: 535)
        .padding(.bottom, 28)
        .background {
            Artwork(primary: movie.backdropURL, fallback: movie.thumbURL, title: "")
                .overlay {
                    LinearGradient(colors: [.black.opacity(0.88), .clear], startPoint: .leading, endPoint: .trailing)
                    LinearGradient(stops: [.init(color: .black.opacity(0.55), location: 0),
                                           .init(color: .clear, location: 0.4),
                                           .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom)
                }
                .padding(.horizontal, -110).padding(.top, -95).padding(.bottom, -25)
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 26) {
            if let error = model.loadError {
                Label("Server unavailable", systemImage: "wifi.exclamationmark").font(.title.bold())
                Text(error)
                Button("Try Again") { Task { await model.refresh() } }
            } else if model.isLoading {
                ProgressView("Opening library…")
            } else {
                Text("Your library is empty").font(.title.bold())
                Text("Add videos to the shared folder on your computer. They’ll appear here automatically.")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: 950, alignment: .leading)
        .padding(.top, 230)
    }
}

private struct MovieSearch: View {
    @EnvironmentObject private var model: AppModel
    @State private var query = ""

    var body: some View {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let movies = model.movies.filter {
            search.isEmpty || $0.title.localizedStandardContains(search)
                || ($0.genres ?? []).contains { $0.localizedStandardContains(search) }
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 50) {
                TextField("Search by title or genre", text: $query)
                if movies.isEmpty {
                    Text("No matching movies").font(.title3).foregroundStyle(.secondary)
                } else {
                    MovieGrid(movies: movies)
                }
            }
            .padding(.vertical, 30)
        }
    }
}

private struct MovieGrid: View {
    let movies: [Movie]

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(PosterCard.width), spacing: 36),
                                 count: PosterCard.perRow), alignment: .leading, spacing: 48) {
            ForEach(movies) { PosterCard(movie: $0) }
        }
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

private extension Movie {
    var cardLabel: String {
        [title, timeLeft ?? details, isWatched && resumePosition == nil ? "Watched" : ""]
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// A movie's cover, 2:3, with its progress or a watched mark.
struct PosterCard: View {
    static let perRow = 6
    static let width: CGFloat = 256
    static let height: CGFloat = 384

    let movie: Movie

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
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
            .accessibilityLabel(movie.cardLabel)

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
    static let width: CGFloat = 490
    static let height: CGFloat = 276

    let movie: Movie

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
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
            .accessibilityLabel(movie.cardLabel)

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
                } else if title.isEmpty {
                    Horizon()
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
