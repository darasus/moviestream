import SwiftUI

struct Catalog: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.scenePhase) private var phase
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.displayScale) private var displayScale
    private var inset: CGFloat { sizeClass == .regular ? 20 : 16 }
    @State private var search = ""
    @State private var searching = false
    @State private var lastRefresh: Date?
    @FocusState private var searchFocused: Bool
    @State private var playing: Movie?
    @State private var filter = WatchFilter.all

    private var matchingMovies: [Movie] {
        model.movies.filter { m in
            search.isEmpty || ([m.title, m.episode?.series ?? ""] + (m.genres ?? []))
                .contains { $0.localizedStandardContains(search) }
        }.sorted { ($0.episode?.latestAdded ?? $0.added) > ($1.episode?.latestAdded ?? $1.added) }
    }

    @discardableResult
    private func refresh() async -> Bool {
        guard !model.isLoading else { return false }
        await model.refresh()
        guard !Task.isCancelled, model.loadError == nil else { return false }
        lastRefresh = Date()
        return true
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header.zIndex(1)
                FilmstripScrollView(refresh: refresh) {
                    library
                }
                // Let artwork pass behind the header without moving the pull-to-refresh origin.
                .scrollClipDisabled()
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: String.self) { id in
                Details(id: id, playing: $playing)
            }
        }
        .task(id: phase) { if phase == .active { await refresh() } }
        .fullScreenCover(item: $playing) { movie in
            if let api = model.api {
                PlayerView(url: api.url(movie.streamURL), movie: movie, startAt: movie.resumePosition ?? 0,
                           model: model) { playing = nil }.ignoresSafeArea()
            }
        }
    }

    private var header: some View {
        HStack(spacing: 9) {
            if searching {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Movies, shows or genres", text: $search)
                        .focused($searchFocused).submitLabel(.search).autocorrectionDisabled()
                        .onAppear { searchFocused = true }
                    if !search.isEmpty {
                        Button { search = "" } label: {
                            Image(systemName: "xmark.circle.fill").frame(width: 36, height: 44).contentShape(Rectangle())
                        }.accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 14).frame(minHeight: 46).movieGlass()
                Button {
                    search = ""
                    searching = false
                } label: { headerIcon("xmark") }
                .accessibilityLabel("Close search")
            } else {
                HStack(spacing: 5) {
                    MovieStreamMark().frame(width: 22, height: 22)
                    Text("MovieStream").font(.headline).tracking(-0.4)
                        .lineLimit(1).minimumScaleFactor(0.65)
                }.dynamicTypeSize(...DynamicTypeSize.xxLarge)
                Spacer(minLength: 0)
                Button { searching = true } label: { headerIcon("magnifyingglass") }
                    .accessibilityLabel("Search")
                NavigationLink {
                    LibrarySettings(lastRefresh: $lastRefresh, refresh: refresh)
                } label: { headerIcon("gearshape") }
                .accessibilityLabel("Settings")
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, inset).padding(.vertical, 5)
        .background {
            ZStack {
                if reduceTransparency {
                    Color.black
                } else {
                    Rectangle().fill(.ultraThinMaterial).opacity(0.82)
                    Color.black.opacity(0.48)
                }
            }
            .ignoresSafeArea(edges: .top)
        }
        .overlay(alignment: .bottom) {
            Color.white.opacity(0.13).frame(height: 1 / displayScale)
        }
    }

    private func headerIcon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 20, weight: .medium))
            .frame(width: 46, height: 46).contentShape(Circle()).movieGlass(shape: Circle())
    }

    private var library: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            if let error = model.loadError {
                Label(error, systemImage: "wifi.exclamationmark").foregroundStyle(.orange)
                Button("Try Again") { Task { await refresh() } }.movieButton().disabled(model.isLoading)
            }
            let continuing = model.movies.filter { $0.resumePosition != nil }
                .sorted { ($0.watchedAt ?? 0) > ($1.watchedAt ?? 0) }
            let matches = matchingMovies
            let titles = matches.filter { movie in
                guard let episode = movie.episode, episode.count > 1,
                      search.isEmpty || episode.series.localizedStandardContains(search) else { return true }
                return episode.first
            }
            if !searching, !titles.isEmpty {
                Feature(movies: Array((continuing.prefix(1) + titles.filter { $0.id != continuing.first?.id }).prefix(5)),
                        playing: $playing)
            }
            if !searching, !continuing.isEmpty {
                Text("Continue Watching").font(.title2.bold()).tracking(-0.5)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(continuing) { m in
                            NavigationLink(value: m.id) {
                                VStack(alignment: .leading, spacing: 7) {
                                    Artwork(movie: m, wide: true).frame(width: 235, height: 132)
                                        .overlay(alignment: .bottomLeading) {
                                            VStack(alignment: .leading, spacing: 8) {
                                                if let left = m.timeLeft {
                                                    Label(left, systemImage: "play.fill").font(.caption.weight(.semibold))
                                                }
                                                if let fraction = m.watchedFraction { PlaybackTrack(fraction: fraction) }
                                            }
                                            .padding(12).padding(.top, 20)
                                            .background(LinearGradient(colors: [.clear, .black.opacity(0.85)],
                                                                       startPoint: .top, endPoint: .bottom))
                                        }
                                        .clipShape(.rect(cornerRadius: 14))
                                    Caption(title: m.episode?.series ?? m.title, subtitle: m.episode?.label ?? m.details)
                                }.frame(width: 235, alignment: .leading).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel([m.title, m.episode?.label, m.timeLeft].compactMap { $0 }.joined(separator: ", "))
                            .accessibilityIdentifier("continue-\(m.id)")
                        }
                    }.scrollTargetLayout()
                }.scrollIndicators(.hidden).scrollTargetBehavior(.viewAligned).scrollClipDisabled()
            }
            let results = filter == .all ? titles : matches.filter { $0.isWatched == (filter == .watched) }
            HStack(alignment: .firstTextBaseline) {
                Text(!searching ? "Movies & Shows" : "Search Results").font(.title2.bold()).tracking(-0.5)
                Text(results.count, format: .number).font(.headline).foregroundStyle(.secondary).monospacedDigit()
                    .accessibilityIdentifier("catalog-count")
            }
            WatchTabs(selection: $filter)
                .frame(maxWidth: sizeClass == .regular ? 370 : .infinity).padding(.bottom, 4)
            if model.isLoading && model.movies.isEmpty {
                ProgressView()
            } else if results.isEmpty && model.loadError == nil {
                ContentUnavailableView(search.isEmpty ? "No titles here" : "No results",
                                       systemImage: "film")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 245 : 138), spacing: 14)],
                      alignment: .leading, spacing: 22) {
                ForEach(results) { m in
                    NavigationLink(value: m.id) {
                        VStack(alignment: .leading, spacing: 9) {
                            Artwork(movie: m).aspectRatio(2/3, contentMode: .fit)
                                .overlay(alignment: .bottom) {
                                    if m.episode == nil || filter != .all {
                                        if let fraction = m.watchedFraction {
                                            PlaybackTrack(fraction: fraction).padding(10).padding(.top, 26)
                                                .background(LinearGradient(colors: [.clear, .black.opacity(0.82)],
                                                                           startPoint: .top, endPoint: .bottom))
                                        } else if m.isWatched {
                                            Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette)
                                                .foregroundStyle(.black, .white).padding(9)
                                                .frame(maxWidth: .infinity, alignment: .trailing).accessibilityLabel("Watched")
                                        }
                                    }
                                }.clipShape(.rect(cornerRadius: 12))
                            Caption(title: m.episode?.series ?? m.title, subtitle: m.episode.map {
                                filter == .all && $0.first ? "\($0.count) episodes" : $0.label
                            } ?? m.details)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            if !model.movies.isEmpty {
                Text("Movie details and artwork from TMDB. This product is not endorsed or certified by TMDB.")
                    .foregroundStyle(.secondary).font(.caption)
            }
        }.padding(.horizontal, inset).padding(.top, 12).padding(.bottom, 28)
    }
}

private enum WatchFilter: String, CaseIterable {
    case all = "All", unwatched = "Unwatched", watched = "Watched"
}

private struct WatchTabs: View {
    @Binding var selection: WatchFilter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            ForEach(WatchFilter.allCases, id: \.self) { tab in
                let selected = selection == tab
                Button {
                    selection = tab
                } label: {
                    Text(tab.rawValue)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1).minimumScaleFactor(0.75)
                        .padding(.horizontal, 6).padding(.vertical, 8)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .movieGlass(tint: selected ? .cyan.opacity(0.34) : nil)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Watch status")
    }
}

private struct Caption: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(subtitle).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
        }.lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
    }
}

private struct Artwork: View {
    @EnvironmentObject var model: AppModel
    let movie: Movie
    var wide = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var alignment = Alignment.center
    var body: some View {
        let path = (wide ? movie.backdropURL : movie.posterURL) ?? movie.thumbURL
        Rectangle().fill(Color(uiColor: .secondarySystemBackground).gradient).overlay(alignment: alignment) {
            AsyncImage(url: model.api?.url(path),
                       transaction: Transaction(animation: reduceMotion ? nil : .easeOut(duration: 0.22))) { phase in
                if let image = phase.image { image.resizable().scaledToFill() }
                else if phase.error != nil { Image(systemName: "film").font(.title).foregroundStyle(.secondary) }
            }
        }.clipped().allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct Feature: View {
    let movies: [Movie]
    @Binding var playing: Movie?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page = 0

    var body: some View {
        let index = page % movies.count
        let movie = movies[index]
        let wide = sizeClass == .regular
        let group = (movie.episode?.count ?? 0) > 1 && movie.resumePosition == nil
        let inset: CGFloat = wide ? 28 : 18
        VStack(alignment: .leading, spacing: 10) {
            if movies.count > 1 {
                HStack(spacing: 0) {
                    ForEach([-1, 1], id: \.self) { step in
                        if step == 1 {
                            Text("\(index + 1) / \(movies.count)").monospacedDigit().font(.caption.bold())
                        }
                        Button { page = (index + movies.count + step) % movies.count } label: {
                            Image(systemName: step < 0 ? "chevron.left" : "chevron.right")
                                .font(.subheadline.bold()).frame(width: 44, height: 44).contentShape(Rectangle())
                        }.accessibilityLabel(step < 0 ? "Previous title" : "Next title")
                    }
                }
                .buttonStyle(.plain).movieGlass()
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            Spacer(minLength: 40)
            Text(movie.episode?.series ?? movie.title)
                .shadow(color: .black.opacity(0.55), radius: 5)
                .font(wide ? .system(.largeTitle, weight: .bold) : .title.bold()).tracking(-0.8)
                .lineLimit(2).minimumScaleFactor(0.75)
            MovieMetadata(movie: movie, series: group ? movie.episode : nil, compact: !wide).font(.subheadline.weight(.medium))
            if let episode = movie.episode, !group { Text(episode.label).font(.subheadline) }
            if wide, !group, let summary = movie.overview, !summary.isEmpty {
                Text(summary).font(.body).lineLimit(2).foregroundStyle(.white.opacity(0.86))
                    .frame(maxWidth: 450, alignment: .leading)
            }
            if let fraction = movie.watchedFraction, let left = movie.timeLeft {
                HStack(spacing: 12) {
                    PlaybackTrack(fraction: fraction).frame(maxWidth: 150)
                    Text(left).font(.caption.weight(.medium)).monospacedDigit()
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { actions(movie, group: group) }.fixedSize()
                VStack(alignment: .leading, spacing: 10) { actions(movie, group: group) }
            }.font(.body.weight(.semibold)).padding(.top, 6)
        }
        .padding(inset).frame(maxWidth: .infinity, minHeight: wide ? 375 : 322, alignment: .bottomLeading)
        .background {
            Artwork(movie: movie, wide: true, alignment: wide ? .center : .trailing).id(movie.id).transition(.opacity)
                .overlay(LinearGradient(colors: [.clear, .black.opacity(0.24), .black.opacity(0.95)],
                                        startPoint: .top, endPoint: .bottom))
                .overlay(LinearGradient(colors: [.black.opacity(wide ? 0.6 : 0.18), .clear],
                                        startPoint: .leading, endPoint: .trailing))
        }
        .clipShape(.rect(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(.white.opacity(0.15)))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.26), value: movie.id)
    }

    @ViewBuilder private func actions(_ movie: Movie, group: Bool) -> some View {
        if movie.status == .ready && !group {
            Button { playing = movie } label: {
                Label(movie.resumePosition == nil ? "Play" : "Resume", systemImage: "play.fill")
                    .padding(.horizontal, 20).frame(minHeight: 48).contentShape(Capsule())
            }.buttonStyle(.plain).movieGlass(tint: .white.opacity(0.27))
        }
        NavigationLink(value: movie.id) {
            Label(group ? "Episodes" : "More Info", systemImage: group ? "list.bullet" : "info.circle")
                .padding(.horizontal, 20).frame(minHeight: 48).contentShape(Capsule())
        }
        .buttonStyle(.plain).movieGlass()
        .accessibilityLabel(group ? "Episodes of \(movie.episode?.series ?? movie.title)" : "More info about \(movie.title)")
        .accessibilityIdentifier("featured-info")
    }
}

private struct Details: View {
    @EnvironmentObject var model: AppModel
    let id: String
    @Binding var playing: Movie?
    @State private var selected: String?
    @State private var pending = false
    @State private var error: String?
    @Environment(\.dynamicTypeSize) private var typeSize
    private var current: String { selected ?? id }

    var body: some View {
        ScrollView {
            if let m = model.movie(current) {
                VStack(alignment: .leading, spacing: 14) {
                    Artwork(movie: m, wide: true).aspectRatio(16/9, contentMode: .fit)
                        .overlay(alignment: .bottom) {
                            if let fraction = m.watchedFraction, let left = m.timeLeft {
                                HStack {
                                    PlaybackTrack(fraction: fraction)
                                    Text(left).font(.caption.bold())
                                }.padding(16).padding(.top, 30)
                                    .background(LinearGradient(colors: [.clear, .black.opacity(0.86)], startPoint: .top, endPoint: .bottom))
                            }
                        }.clipShape(.rect(cornerRadius: 20))
                    Text(m.episode?.series ?? m.title).font(.largeTitle.bold())
                    if let e = m.episode { Text(e.label).font(.headline) }
                    MovieMetadata(movie: m).font(.subheadline.weight(.medium))
                    if m.status == .preparing || m.status == .queued {
                        ProgressView(value: m.progress)
                        Text(m.preparationStatus)
                    }
                    if let message = error ?? m.error { Text(message).foregroundStyle(.orange) }
                    Button {
                        if m.status == .ready { playing = m }
                        else { error = nil; pending.toggle() }
                    } label: {
                        Label(m.status == .ready ? (m.resumePosition == nil ? "Play" : "Resume · \(formatTimestamp(m.position ?? 0))") :
                                (pending ? "Cancel Autoplay" : "Play When Ready"), systemImage: pending ? "xmark" : "play.fill")
                            .font(.headline).frame(maxWidth: .infinity)
                    }.movieButton(primary: true).controlSize(.large).accessibilityIdentifier("play-title")
                    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
                    layout {
                        if m.resumePosition != nil && m.status == .ready {
                            Button("Start Over") {
                                model.clearProgress(m.id)
                                var fresh = m
                                fresh.position = nil
                                playing = fresh
                            }
                        }
                        Button(m.isWatched ? "Mark Unwatched" : "Mark Watched") {
                            if m.isWatched { model.clearProgress(m.id) } else { model.markWatched(m.id) }
                        }
                        if let trailer = m.trailer, let url = URL(string: "https://www.youtube.com/watch?v=\(trailer)") {
                            Link("Trailer", destination: url)
                        }
                    }.movieButton().frame(maxWidth: .infinity)
                    if let overview = m.overview, !overview.isEmpty {
                        Text(overview).lineSpacing(4).foregroundStyle(.white.opacity(0.88)).padding(.top, 8)
                    }
                    if let series = m.episode?.seriesID {
                        Text("Episodes").font(.title2.bold()).padding(.top)
                        ForEach(model.movies.filter { $0.episode?.seriesID == series }
                            .sorted { ($0.episode?.label ?? "").localizedStandardCompare($1.episode?.label ?? "") == .orderedAscending }) { episode in
                            Button {
                                pending = false; error = nil; selected = episode.id
                            } label: {
                                HStack {
                                    Text(episode.episode?.label ?? episode.title).font(.subheadline.weight(.semibold))
                                    Spacer()
                                    if episode.isWatched { Image(systemName: "checkmark") }
                                    Text(episode.timeLeft ?? episode.details).font(.footnote).foregroundStyle(.secondary)
                                }.padding(16).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            .movieGlass(tint: episode.id == current ? .cyan.opacity(0.25) : nil,
                                        shape: RoundedRectangle(cornerRadius: 16))
                        }
                    }
                }.frame(maxWidth: 760, alignment: .leading).padding(20)
            } else {
                ContentUnavailableView("Title unavailable", systemImage: "film")
            }
        }
        .task(id: pending ? current : nil) {
            guard pending, let api = model.api else { return }
            let target = current
            do {
                var movie = try await api.prepare(target)
                while !Task.isCancelled && pending && target == current {
                    model.update(movie)
                    if movie.status == .ready { pending = false; playing = movie; return }
                    if movie.status == .failed { pending = false; return }
                    try await Task.sleep(for: .seconds(2))
                    movie = try await api.movie(target)
                }
            } catch {
                if !Task.isCancelled { pending = false; self.error = error.localizedDescription }
            }
        }
    }
}
