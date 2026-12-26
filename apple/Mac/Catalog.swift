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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let id = selected, let movie = model.movie(id) {
                MacDetails(movie: movie) { selected = nil }.id(id)
            } else if let id = series, model.movies.contains(where: { $0.episode?.seriesID == id }) {
                episodes(id).padding(.top, 62)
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
        .overlay(alignment: .top) {
            WindowHeader {
                if selected == nil && series == nil && !model.movies.isEmpty { tools }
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
            let inset = min(60, max(28, geo.size.width * 0.039))
            let columns = max(1, Int((geo.size.width - 2 * inset + 18) / 176))
            let width = min(260, (geo.size.width - 2 * inset + 18) / CGFloat(columns) - 18)
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if browsing && !titles.isEmpty {
                        spotlight(titles, size: geo.size, inset: inset)
                    }
                    LazyVStack(alignment: .leading, spacing: 26) {
                        if browsing && !continuing.isEmpty {
                            Rail(title: "Continue Watching", items: continuing,
                                 width: min(390, max(252, geo.size.width * 0.26)), wide: true, open: open)
                        }
                        if browsing && titles.count > 8 {
                            Rail(title: "Recently Added", items: Array(recent.prefix(12)), width: width,
                                 wide: false, open: open)
                        }
                        VStack(alignment: .leading, spacing: 14) {
                            HStack {
                                Text(!query.isEmpty ? "Search Results" : filter != .all ? filter.rawValue :
                                     titles.contains { $0.series != nil } ? "Movies & Shows" : "All Movies")
                                    .font(.system(size: 23, weight: .bold)).tracking(-0.5)
                                if !browsing {
                                    Spacer()
                                    Button("Clear Filters") { query = ""; filter = .all }.movieAction()
                                }
                            }
                            if titles.isEmpty { Text("No titles match your search and watch status.").foregroundStyle(.secondary) }
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 18), count: columns),
                                      alignment: .leading, spacing: 22) {
                                ForEach(titles) { item in
                                    MovieCard(item: item, wide: false) { open(item) }
                                }
                            }
                        }
                        Text("Movie details and artwork from TMDB. This product is not endorsed or certified by TMDB.")
                            .foregroundStyle(.secondary).font(.caption)
                    }.padding(.horizontal, inset).padding(.bottom, 36).padding(.top, browsing ? 0 : 84)
                }
            }.id(query + ":" + filter.rawValue)
        }
    }

    private var tools: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.white.opacity(0.9))
            TextField("Search", text: $query).textFieldStyle(.plain)
                .focused($searching).onSubmit { searching = false }
                .onExitCommand { query = ""; searching = false }
                .help("Search titles, file names and genres (⌘F)")
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).help("Clear Search")
            }
            Divider().frame(height: 17)
            Menu {
                Picker("Watch status", selection: $filter) {
                    ForEach(WatchFilter.allCases, id: \.self) { Text($0.rawValue) }
                }.pickerStyle(.inline)
            } label: {
                Image(systemName: filter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    .font(.system(size: 16)).foregroundStyle(filter == .all ? Color.white : .cyan)
            }.menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize().help("Filter by watch status")
        }.padding(.horizontal, 13).frame(minWidth: 120, maxWidth: searching ? 320 : 218)
            .frame(height: 34).movieGlass()
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: searching)
    }

    private func spotlight(_ titles: [LibraryTitle], size: CGSize, inset: CGFloat) -> some View {
        let picks = titles.sorted { a, b in
            if (a.movie.status == .ready) != (b.movie.status == .ready) { return a.movie.status == .ready }
            if (a.movie.backdropURL == nil) != (b.movie.backdropURL == nil) { return a.movie.backdropURL != nil }
            return a.added > b.added
        }.prefix(5)
        let index = feature % picks.count
        let item = picks[index]
        let movie = item.movie
        let height = min(640, max(306, size.height * 0.565))
        return ZStack(alignment: .bottomLeading) {
            MacArtwork(movie: movie, wide: true)
                .id(item.id).transition(.opacity)
                .overlay(LinearGradient(colors: [.black.opacity(0.77), .black.opacity(0.39), .clear],
                                        startPoint: .leading, endPoint: .trailing))
                .overlay(LinearGradient(stops: [.init(color: .clear, location: 0.28),
                                                .init(color: Color.cinema.opacity(0.33), location: 0.65),
                                                .init(color: .cinema, location: 1)],
                                        startPoint: .top, endPoint: .bottom))
            VStack(alignment: .leading, spacing: 11) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(item.name).font(.system(size: min(65, size.width * 0.046), weight: .bold))
                        .tracking(-1.6).lineLimit(height < 380 ? 1 : 2).minimumScaleFactor(0.65)
                    Text(item.series == nil ? movie.fullDetails : item.subtitle).font(.headline).lineLimit(1)
                    if let overview = movie.overview, !overview.isEmpty, item.series == nil, height > 335 {
                        Text(overview).font(.system(size: 15)).lineSpacing(2).lineLimit(2)
                            .foregroundStyle(.white.opacity(0.82)).frame(maxWidth: 510, alignment: .leading)
                    }
                }.frame(maxWidth: size.width * 0.63, alignment: .leading).id(item.id)
                HStack(spacing: 12) {
                    if item.series == nil, movie.status == .ready, let api = model.api {
                        Button { host.player.play(movie, api: api) } label: {
                            Label(movie.resumePosition != nil ? "Resume" : "Play", systemImage: "play.fill")
                                .font(.headline).padding(.horizontal, 13).padding(.vertical, 4)
                        }.movieAction(primary: true)
                    }
                    Button { open(item) } label: {
                        Label(item.series == nil ? "More Info" : "Episodes",
                              systemImage: item.series == nil ? "info.circle" : "list.bullet")
                            .font(.headline).padding(.horizontal, 10).padding(.vertical, 4)
                    }.movieAction()
                    Spacer()
                    if picks.count > 1 {
                        HStack(spacing: 6) {
                            ForEach(picks.indices, id: \.self) { i in
                                Button { feature = i } label: {
                                    Capsule().fill(.white.opacity(index == i ? 1 : 0.42))
                                        .frame(width: index == i ? 22 : 6, height: 6)
                                        .frame(height: 24).contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityLabel("Show " + picks[i].name)
                            }
                        }.padding(.trailing, 5)
                        ForEach([-1, 1], id: \.self) { delta in
                            Button { feature = (index + picks.count + delta) % picks.count } label: {
                                Image(systemName: delta < 0 ? "chevron.left" : "chevron.right")
                                    .font(.headline).frame(width: 14, height: 20)
                            }.movieAction().help(delta < 0 ? "Previous featured title" : "Next featured title")
                        }
                    }
                }.controlSize(.large).padding(.top, 8)
            }.padding(.horizontal, inset).padding(.bottom, max(31, height * 0.105))
        }.frame(height: height).clipped()
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.32), value: index)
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
                    Text(title).font(.system(size: 23, weight: .bold)).tracking(-0.5)
                    Spacer()
                    ForEach([-1, 1], id: \.self) { delta in
                        Button {
                            page = min(items.count - 1, max(0, page + delta * (wide ? 2 : 3)))
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                                reader.scrollTo(items[page].id, anchor: .leading)
                            }
                        } label: { Image(systemName: delta < 0 ? "chevron.left" : "chevron.right").frame(width: 14, height: 16) }
                        .movieAction().help(delta < 0 ? "Previous titles" : "More titles")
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
                            GeometryReader { track in
                                Capsule().fill(.white.opacity(0.34))
                                Capsule().fill(.white).frame(width: track.size.width * min(1, max(0, fraction)))
                            }.frame(height: 4).padding(.horizontal, 13).padding(.bottom, 11)
                                .padding(.top, 26).background(LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .top, endPoint: .bottom))
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(hovering ? 0.85 : 0.11), lineWidth: hovering ? 2 : 1))
                Text(item.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Text(item.subtitle).foregroundStyle(.secondary).lineLimit(1)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovering = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
    }
}
