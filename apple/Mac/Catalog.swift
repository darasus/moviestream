import SwiftUI

enum WatchFilter: String, CaseIterable {
    case all = "All", unwatched = "Unwatched", continuing = "In Progress", watched = "Watched"

    func includes(_ movie: Movie) -> Bool {
        switch self {
        case .all: return true
        case .continuing: return movie.resumePosition != nil
        case .unwatched: return !movie.isWatched && movie.resumePosition == nil
        case .watched: return movie.isWatched && movie.resumePosition == nil
        }
    }
}

struct LibraryTitle: Identifiable {
    let movie: Movie
    var series: Episode?
    var id: String { series?.seriesID ?? movie.id }
    var name: String { series?.series ?? movie.title }
    var added: Double { series?.latestAdded ?? movie.added }
    var subtitle: String {
        if let series { return "\(series.count) episodes" }
        return movie.timeLeft ?? (movie.isWatched ? "Watched" : movie.details)
    }

    static func select(_ movies: [Movie], query: String = "", filter: WatchFilter = .all) -> [Self] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return movies.compactMap { movie in
            guard filter.includes(movie) else { return nil }
            if filter == .all, let episode = movie.episode, episode.count > 1,
               term.isEmpty || episode.series.localizedStandardContains(term) {
                return episode.first ? Self(movie: movie, series: episode) : nil
            }
            let fields = [movie.title, movie.episode?.series ?? "", movie.file ?? ""] + (movie.genres ?? [])
            guard term.isEmpty || fields.contains(where: { $0.localizedStandardContains(term) }) else { return nil }
            return Self(movie: movie)
        }
    }
}

struct MacArtwork: View {
    @EnvironmentObject var model: AppModel
    let movie: Movie
    var wide = false

    var body: some View {
        let path = (wide ? movie.backdropURL : movie.posterURL) ?? movie.thumbURL
        Rectangle().fill(Color.white.opacity(0.06)).overlay {
            AsyncImage(url: model.api?.url(path)) { phase in
                if let image = phase.image { image.resizable().scaledToFill() }
                else { Image(systemName: "film").font(.largeTitle).foregroundStyle(.secondary) }
            }
        }.clipped().allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct MacCatalog: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var host: LibraryHost
    @State private var selected: String?
    @State private var series: String?
    @State private var query = ""
    @State private var filter = WatchFilter.all
    @State private var feature = 0
    @FocusState private var searching: Bool

    var body: some View {
        Group {
            if let id = selected, let movie = model.movie(id) {
                MacDetails(movie: movie) { selected = nil }.id(id)
            } else if let id = series, model.movies.contains(where: { $0.episode?.seriesID == id }) {
                episodes(id)
            } else if model.movies.isEmpty {
                VStack(spacing: 16) {
                    if model.isLoading { ProgressView() }
                    Text("Your library is empty").font(.largeTitle.bold())
                    Text("Add videos to the shared folder. They’ll appear here automatically.").foregroundStyle(.secondary)
                    if let root = host.files?.root { Button("Open Folder") { NSWorkspace.shared.open(root) } }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                library
            }
        }
        .onChange(of: host.find) { _ in
            selected = nil
            series = nil
            DispatchQueue.main.async { searching = true }
        }
        .onAppear { if host.find > 0 { searching = true } }
    }

    private func open(_ item: LibraryTitle) {
        if let show = item.series { series = show.seriesID }
        else { selected = item.movie.id }
    }

    private var library: some View {
        let titles = LibraryTitle.select(model.movies, query: query, filter: filter)
        let browsing = query.isEmpty && filter == .all
        let recent = titles.sorted { $0.added > $1.added }
        let continuing = model.movies.filter { $0.resumePosition != nil }
            .sorted { ($0.watchedAt ?? 0) > ($1.watchedAt ?? 0) }.map { LibraryTitle(movie: $0) }
        return GeometryReader { geo in
            let inset = min(40, max(20, geo.size.width * 0.028))
            let columns = max(1, Int((geo.size.width - 2 * inset + 20) / 175))
            let width = min(260, (geo.size.width - 2 * inset + 20) / CGFloat(columns) - 20)
            VStack(spacing: 0) {
                HStack(spacing: 16) {
                    Picker("Watch status", selection: $filter) {
                        ForEach(WatchFilter.allCases, id: \.self) { Text($0.rawValue) }
                    }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 400)
                    Spacer()
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Title, file name or genre", text: $query).textFieldStyle(.plain)
                            .focused($searching).onSubmit { searching = false }
                        if !query.isEmpty {
                            Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain)
                        }
                    }.padding(8).frame(width: 250).background(.thinMaterial, in: Capsule())
                    Button {
                        Task {
                            do { try await host.refreshFiles() } catch { host.show(error) }
                        }
                    } label: { Image(systemName: "arrow.clockwise") }.help("Refresh Library")
                }.padding(.horizontal, inset).padding(.vertical, 12)
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 26) {
                        if browsing && !titles.isEmpty {
                            spotlight(titles, height: min(515, max(286, geo.size.height * 0.46)))
                            if !continuing.isEmpty {
                                Rail(title: "Continue Watching", items: continuing, width: 310, wide: true, open: open)
                            }
                            if titles.count > 8 {
                                Rail(title: "Recently Added", items: Array(recent.prefix(12)), width: width,
                                     wide: false, open: open)
                            }
                        }
                        Text(query.isEmpty ? (titles.contains { $0.series != nil } ? "Movies & Shows" : "All Movies") : "Search Results")
                            .font(.title2.bold())
                        if titles.isEmpty { Text("No titles match your search and watch status.").foregroundStyle(.secondary) }
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 20), count: columns),
                                  alignment: .leading, spacing: 22) {
                            ForEach(titles) { item in
                                MovieCard(item: item, wide: false) { open(item) }
                            }
                        }
                        Text("Movie details and artwork from TMDB. This product is not endorsed or certified by TMDB.")
                            .foregroundStyle(.secondary).font(.caption)
                    }.padding(.horizontal, inset).padding(.bottom, 36)
                }.id(query + ":" + filter.rawValue)
            }
        }
    }

    private func spotlight(_ titles: [LibraryTitle], height: CGFloat) -> some View {
        let picks = titles.sorted { a, b in
            if (a.movie.status == .ready) != (b.movie.status == .ready) { return a.movie.status == .ready }
            if (a.movie.backdropURL == nil) != (b.movie.backdropURL == nil) { return a.movie.backdropURL != nil }
            return a.added > b.added
        }.prefix(5)
        let item = picks[feature % picks.count]
        let movie = item.movie
        return MacArtwork(movie: movie, wide: true).frame(height: height)
            .overlay(LinearGradient(colors: [.black.opacity(0.90), .black.opacity(0.5), .clear],
                                    startPoint: .leading, endPoint: .trailing))
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("FEATURED").font(.caption.bold()).tracking(3).foregroundStyle(.cyan)
                    Text(item.name).font(.system(size: 38, weight: .bold, design: .rounded)).lineLimit(2)
                    Text(item.series == nil ? movie.fullDetails : item.subtitle).lineLimit(1)
                    if let overview = movie.overview, item.series == nil, height > 335 {
                        Text(overview).lineLimit(2).foregroundStyle(.white.opacity(0.8))
                    }
                    HStack {
                        if item.series == nil, movie.status == .ready, let api = model.api {
                            Button { host.player.play(movie, api: api) } label: {
                                Label(movie.resumePosition != nil ? "Resume" : "Play", systemImage: "play.fill")
                            }.buttonStyle(.borderedProminent)
                        }
                        Button(item.series == nil ? "More Info" : "View Episodes") { open(item) }
                    }.controlSize(.large)
                }.frame(maxWidth: 490, alignment: .leading).padding(32)
            }
            .overlay(alignment: .bottomTrailing) {
                if picks.count > 1 {
                    HStack {
                        Button { feature = (feature + picks.count - 1) % picks.count } label: { Image(systemName: "chevron.left") }
                            .help("Previous featured title")
                        Button { feature = (feature + 1) % picks.count } label: { Image(systemName: "chevron.right") }
                            .help("Next featured title")
                    }.controlSize(.large).padding(20)
                }
            }.clipShape(RoundedRectangle(cornerRadius: 22))
    }

    private func episodes(_ id: String) -> some View {
        let list = model.movies.filter { $0.episode?.seriesID == id }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                Button("‹ Library") { series = nil }.keyboardShortcut(.cancelAction)
                Text(list.first?.episode?.series ?? "").font(.largeTitle.bold())
                ForEach(Array(Set(list.compactMap { $0.episode?.season })).sorted(), id: \.self) { season in
                    Text(season == 0 ? "Specials" : "Season \(season)").font(.title2.bold()).padding(.top)
                    ForEach(list.filter { $0.episode?.season == season }) { episode in
                        Button { selected = episode.id } label: {
                            HStack(spacing: 16) {
                                MacArtwork(movie: episode, wide: true).frame(width: 144, height: 81).cornerRadius(9)
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(episode.episode?.label ?? episode.title).font(.headline)
                                    Text(episode.status == .ready ? LibraryTitle(movie: episode).subtitle : episode.preparationStatus)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                            }.padding(10).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                        }.buttonStyle(.plain)
                    }
                }
            }.padding(28)
        }
    }
}

private struct Rail: View {
    let title: String
    let items: [LibraryTitle]
    let width: CGFloat
    let wide: Bool
    let open: (LibraryTitle) -> Void
    @State private var page = 0
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    var body: some View {
        ScrollViewReader { reader in
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(title).font(.title2.bold())
                    Spacer()
                    ForEach([-1, 1], id: \.self) { delta in
                        Button {
                            page = min(items.count - 1, max(0, page + delta * (wide ? 2 : 3)))
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                                reader.scrollTo(items[page].id, anchor: .leading)
                            }
                        } label: { Image(systemName: delta < 0 ? "chevron.left" : "chevron.right") }
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 18) {
                        ForEach(items) { item in
                            MovieCard(item: item, wide: wide) { open(item) }.frame(width: width).id(item.id)
                        }
                    }
                }
            }
        }
    }
}

private struct MovieCard: View {
    let item: LibraryTitle
    let wide: Bool
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                MacArtwork(movie: item.movie, wide: wide)
                    .aspectRatio(wide ? 16/9 : 2/3, contentMode: .fit)
                    .overlay(alignment: .bottom) {
                        if item.series == nil, let fraction = item.movie.watchedFraction {
                            ProgressView(value: fraction).tint(.cyan).padding(8).background(.black.opacity(0.5))
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.cyan.opacity(hovering ? 1 : 0), lineWidth: 2))
                Text(item.name).font(.headline).lineLimit(1)
                Text(item.subtitle).foregroundStyle(.secondary).lineLimit(1)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovering = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
    }
}
