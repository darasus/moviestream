import SwiftUI

private struct LibraryTitle: Identifiable, Hashable {
    let movie: Movie
    let series: Episode?

    var id: String { series?.seriesID ?? movie.id }
    var name: String { series?.series ?? movie.title }
    var added: Double { series?.latestAdded ?? movie.added }
    var summary: String? { series.map { "\($0.count) episodes" } }

    init?(_ movie: Movie, search: String = "") {
        self.movie = movie
        if let episode = movie.episode, episode.count > 1,
           search.isEmpty || episode.series.localizedStandardContains(search) {
            guard episode.first else { return nil }
            series = episode
        } else {
            guard search.isEmpty || movie.title.localizedStandardContains(search)
                || (movie.genres ?? []).contains(where: { $0.localizedStandardContains(search) }) else { return nil }
            series = nil
        }
    }
}

struct LibraryView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var featuredIndex = 0
    @State private var playing: Movie?
    private enum Destination { case search }
    @Namespace private var library

    private var continueWatching: [Movie] {
        model.movies
            .filter { $0.resumePosition != nil }
            .sorted { ($0.watchedAt ?? 0) > ($1.watchedAt ?? 0) }
    }

    var body: some View {
        let titles = model.movies.compactMap { LibraryTitle($0) }
        let recent = titles.sorted { $0.added > $1.added }
        let featured = titles.sorted {
            let a = $0.movie, b = $1.movie
            if (a.status == .ready) != (b.status == .ready) { return a.status == .ready }
            if (a.backdropURL != nil) != (b.backdropURL != nil) { return a.backdropURL != nil }
            return $0.added > $1.added
        }
        return NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 30) {
                    if titles.isEmpty {
                        header
                        emptyState
                    } else {
                        spotlight(Array(featured.prefix(5)))
                        if let error = model.loadError {
                            Label(error, systemImage: "wifi.exclamationmark")
                                .font(.callout).foregroundStyle(.orange)
                        }
                        if !continueWatching.isEmpty {
                            WideRow(title: "Continue Watching", movies: continueWatching)
                        }
                        if titles.count > 8 {
                            PosterRow(title: "Recently Added", titles: Array(recent.prefix(12)))
                        }
                        Text(titles.count < model.movies.count ? "Movies & Shows" : "All Movies").font(.title3.bold())
                        MovieGrid(titles: titles)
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
            .navigationDestination(for: LibraryTitle.self) { title in
                if let series = title.series {
                    EpisodeList(series: series)
                } else {
                    MovieDetailView(movie: title.movie)
                }
            }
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

    private func spotlight(_ picks: [LibraryTitle]) -> some View {
        let index = featuredIndex % picks.count
        let title = picks[index]
        let movie = title.movie
        return VStack(alignment: .leading, spacing: 18) {
            header
            Spacer(minLength: 0)
            Text(title.name)
                .font(.system(size: 82, weight: .bold)).tracking(-1.8)
                .lineLimit(2).minimumScaleFactor(0.65)
                .frame(maxWidth: 1120, alignment: .leading)
            MovieMetadata(movie: movie, series: title.series).font(.callout.weight(.medium))
            if title.series == nil, let left = movie.timeLeft, let fraction = movie.watchedFraction {
                HStack(spacing: 18) {
                    PlaybackTrack(fraction: fraction, thickness: 7).frame(width: 230)
                    Text(left).font(.caption).monospacedDigit()
                }
            }
            if title.series == nil, let overview = movie.overview {
                Text(overview).font(.callout).lineSpacing(4).foregroundStyle(.white.opacity(0.86))
                    .frame(maxWidth: 1000, alignment: .leading).lineLimit(2)
            }
            HStack(spacing: 36) {
                if title.series == nil, movie.status == .ready {
                    Button { playing = movie } label: {
                        Label(movie.resumePosition == nil ? "Play" : "Resume", systemImage: "play.fill")
                    }
                    .prefersDefaultFocus(true, in: library)
                }
                NavigationLink(value: title) {
                    if title.series != nil {
                        Label("View Episodes", systemImage: "list.bullet")
                    } else {
                        Label("More Info", systemImage: "info.circle")
                    }
                }
                .prefersDefaultFocus(title.series != nil, in: library)
                Spacer()
                if picks.count > 1 {
                    HStack(spacing: 12) {
                        ForEach(picks.indices, id: \.self) { i in
                            Capsule().fill(.white.opacity(i == index ? 1 : 0.4))
                                .frame(width: i == index ? 38 : 12, height: 12)
                                .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: index)
                        }
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: index)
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
        .frame(minHeight: 494)
        .padding(.bottom, 20)
        .background {
            Artwork(primary: movie.backdropURL, fallback: movie.thumbURL, title: "")
                .id(movie.id).transition(.opacity)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.32), value: movie.id)
                .overlay {
                    BackdropShade()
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

struct BackdropShade: View {
    var body: some View {
        LinearGradient(stops: [
            .init(color: .black.opacity(0.84), location: 0),
            .init(color: .black.opacity(0.55), location: 0.35),
            .init(color: .clear, location: 0.84)
        ], startPoint: .leading, endPoint: .trailing)
        LinearGradient(stops: [
            .init(color: .black.opacity(0.64), location: 0),
            .init(color: .clear, location: 0.35),
            .init(color: .black.opacity(0.18), location: 0.56),
            .init(color: .black, location: 1)
        ], startPoint: .top, endPoint: .bottom)
    }
}

private struct MovieSearch: View {
    @EnvironmentObject private var model: AppModel
    @State private var query = ""

    var body: some View {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let titles = model.movies.compactMap { LibraryTitle($0, search: search) }
        ScrollView {
            VStack(alignment: .leading, spacing: 50) {
                TextField("Search by title or genre", text: $query)
                if titles.isEmpty {
                    Text("No matching titles").font(.title3).foregroundStyle(.secondary)
                } else {
                    MovieGrid(titles: titles)
                }
            }
            .padding(.vertical, 30)
        }
    }
}

private struct EpisodeList: View {
    @EnvironmentObject private var model: AppModel
    let series: Episode

    var body: some View {
        let episodes = model.movies.filter { $0.episode?.seriesID == series.seriesID }
        let seasons = Dictionary(grouping: episodes) { $0.episode?.season ?? 0 }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                Text(series.series).font(.largeTitle.bold())
                if episodes.isEmpty {
                    Text("No episodes are available.").foregroundStyle(.secondary)
                }
                ForEach(seasons.keys.sorted(), id: \.self) { season in
                    Text(season == 0 ? "Specials" : "Season \(season)").font(.title3.bold())
                    ForEach(seasons[season] ?? []) { movie in
                        NavigationLink(value: movie) {
                            HStack(spacing: 32) {
                                Artwork(primary: movie.backdropURL, fallback: movie.thumbURL,
                                        title: "", width: 256, height: 144)
                                    .overlay(alignment: .bottom) {
                                        if let fraction = movie.watchedFraction {
                                            ProgressBar(fraction: fraction).onArtwork(inset: 10)
                                        }
                                    }
                                    .overlay(alignment: .topTrailing) { StatusBadge(movie: movie) }
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(movie.episode?.label ?? movie.title).font(.headline).lineLimit(2)
                                    Text(movie.episode?.label ?? movie.details).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                            }
                            .padding(14)
                        }
                        .buttonStyle(.card)
                    }
                }
            }
            .padding(.vertical, 40)
        }
    }
}

private struct MovieGrid: View {
    let titles: [LibraryTitle]

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(PosterCard.width), spacing: 36),
                                 count: PosterCard.perRow), alignment: .leading, spacing: 48) {
            ForEach(titles) { PosterCard(title: $0) }
        }
    }
}

private struct PosterRow: View {
    let title: String
    let titles: [LibraryTitle]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title3.bold())
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 40) {
                    ForEach(titles) { PosterCard(title: $0) }
                }
                .padding(.vertical, 22)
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
                LazyHStack(alignment: .top, spacing: 40) {
                    ForEach(movies) { WideCard(movie: $0) }
                }
                .padding(.vertical, 22)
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
private struct PosterCard: View {
    static let perRow = 6
    static let width: CGFloat = 256
    static let height: CGFloat = 384

    let title: LibraryTitle
    private var movie: Movie { title.movie }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            NavigationLink(value: title) {
                Artwork(primary: movie.posterURL, fallback: movie.thumbURL, title: title.name,
                        width: Self.width, height: Self.height, showsTitle: true)
                    .overlay(alignment: .bottom) {
                        if title.series == nil, let fraction = movie.watchedFraction {
                            ProgressBar(fraction: fraction).onArtwork(inset: 14)
                        }
                    }
                    .overlay(alignment: .topTrailing) { if title.series == nil { StatusBadge(movie: movie) } }
            }
            .buttonStyle(.card)
            .accessibilityLabel(title.summary.map { "\(title.name), \($0)" } ?? movie.cardLabel)

            VStack(alignment: .leading, spacing: 6) {
                Text(title.name).font(.caption.weight(.semibold)).lineLimit(1)
                Text(title.summary ?? movie.timeLeft ?? movie.details).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: Self.width, alignment: .leading)
        }
    }
}

/// A wide picture, for Continue Watching: shows how much is left.
struct WideCard: View {
    static let width: CGFloat = 448
    static let height: CGFloat = 252

    let movie: Movie

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            NavigationLink(value: movie) {
                Artwork(primary: movie.backdropURL, fallback: movie.thumbURL, title: movie.title,
                        width: Self.width, height: Self.height, showsTitle: false)
                    .overlay(alignment: .bottom) {
                        if let fraction = movie.watchedFraction {
                            VStack(alignment: .leading, spacing: 10) {
                                if let left = movie.timeLeft {
                                    Label(left, systemImage: "play.fill").font(.caption2.weight(.semibold))
                                }
                                PlaybackTrack(fraction: fraction, thickness: 6)
                            }
                            .padding(20).padding(.top, 36)
                            .background(LinearGradient(colors: [.clear, .black.opacity(0.86)], startPoint: .top, endPoint: .bottom))
                        }
                    }
                    .overlay(alignment: .topTrailing) { StatusBadge(movie: movie) }
            }
            .buttonStyle(.card)
            .accessibilityLabel(movie.cardLabel)

            VStack(alignment: .leading, spacing: 2) {
                Text(movie.title).font(.callout).lineLimit(1)
                Text(movie.episode?.label ?? movie.details).font(.caption).foregroundStyle(.secondary).lineLimit(1)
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
                .font(.caption.bold())
                .frame(width: 50, height: 50)
                .foregroundStyle(.white)
                .background(.black.opacity(0.72), in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.2)))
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var fade: Transaction { Transaction(animation: reduceMotion ? nil : .easeOut(duration: 0.25)) }

    var body: some View {
        // A fixed-size base with the pictures as overlays: a filling picture can't then make
        // the card (or the title on it) wider than the card.
        Color.white.opacity(0.06)
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil, maxHeight: height == nil ? .infinity : nil)
            .overlay {
                AsyncImage(url: primary.flatMap { model.api?.url($0) }, transaction: fade) { phase in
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
        AsyncImage(url: model.api?.url(fallback), transaction: fade) { phase in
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

    func onArtwork(inset: CGFloat) -> some View {
        padding(inset).padding(.top, 44)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.68)], startPoint: .top, endPoint: .bottom))
    }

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
