import SwiftUI

struct Catalog: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.scenePhase) private var phase
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    private var inset: CGFloat { sizeClass == .regular ? 20 : 16 }
    private var landscapeWidth: CGFloat { sizeClass == .regular ? 320 : 252 }
    @State private var search = ""
    @State private var playing: Movie?
    @State private var filter = "All"

    private var titles: [Movie] {
        model.movies.filter { m in
            let matches = search.isEmpty || ([m.title, m.episode?.series ?? ""] + (m.genres ?? []))
                .contains { $0.localizedStandardContains(search) }
            guard matches, filter == "All" || (filter == "Watched") == m.isWatched else { return false }
            guard let e = m.episode, e.count > 1, filter == "All",
                  search.isEmpty || e.series.localizedStandardContains(search) else { return true }
            return e.first
        }.sorted { ($0.episode?.latestAdded ?? $0.added) > ($1.episode?.latestAdded ?? $1.added) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if let error = model.loadError {
                        Label(error, systemImage: "wifi.exclamationmark").foregroundStyle(.orange)
                        Button("Try Again") { Task { await model.refresh() } }
                    }
                    let continuing = model.movies.filter { $0.resumePosition != nil }
                        .sorted { ($0.watchedAt ?? 0) > ($1.watchedAt ?? 0) }
                    if !continuing.isEmpty && search.isEmpty && filter == "All" {
                        Text("Continue Watching").font(.title2.bold())
                        ScrollView(.horizontal) {
                            LazyHStack(alignment: .top, spacing: 14) {
                                ForEach(continuing) { m in
                                    NavigationLink(value: m.id) {
                                        VStack(alignment: .leading, spacing: 9) {
                                            Artwork(movie: m, wide: true, progress: m.watchedFraction)
                                                .aspectRatio(16/9, contentMode: .fit)
                                            Caption(title: m.title, subtitle: m.timeLeft ?? "")
                                        }.frame(width: landscapeWidth).contentShape(Rectangle())
                                    }.buttonStyle(.plain)
                                }
                            }
                        }.contentMargins(.horizontal, inset, for: .scrollContent)
                            .padding(.horizontal, -inset).scrollIndicators(.hidden).padding(.bottom, 14)
                    }
                    Text("Movies & Shows").font(.title2.bold())
                    Picker("Watch status", selection: $filter) {
                        ForEach(["All", "Unwatched", "Watched"], id: \.self) { Text($0) }
                    }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: sizeClass == .regular ? 370 : .infinity).padding(.bottom, 4)
                    if model.isLoading && model.movies.isEmpty {
                        ProgressView()
                    } else if titles.isEmpty && model.loadError == nil {
                        ContentUnavailableView(search.isEmpty ? "No titles here" : "No results",
                                               systemImage: "film")
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 245 : 138), spacing: 14)],
                              alignment: .leading, spacing: 22) {
                        ForEach(titles) { m in
                            NavigationLink(value: m.id) {
                                VStack(alignment: .leading, spacing: 9) {
                                    Artwork(movie: m).aspectRatio(2/3, contentMode: .fit)
                                    Caption(title: m.episode?.series ?? m.title,
                                            subtitle: m.episode.map { filter == "All" && $0.first ? "\($0.count) episodes" : $0.label } ?? m.details)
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
            .navigationTitle(model.server?.name ?? "MovieStream")
            .searchable(text: $search, prompt: "Movies, shows or genres")
            .refreshable { await model.refresh() }
            .toolbar {
                Button { Task { await model.refresh() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                Button {
                    model.forgetServer()
                } label: {
                    Label("Disconnect", systemImage: "eject")
                }
            }
            .navigationDestination(for: String.self) { id in
                Details(id: id, playing: $playing)
            }
        }
        .task(id: phase) { if phase == .active { await model.refresh() } }
        .fullScreenCover(item: $playing) { movie in
            if let api = model.api {
                PlayerView(url: api.url(movie.streamURL), movie: movie, startAt: movie.resumePosition ?? 0,
                           model: model) { playing = nil }.ignoresSafeArea()
                    .overlay(alignment: .topTrailing) {
                        Button { playing = nil } label: {
                            Image(systemName: "xmark.circle.fill").font(.title)
                                .foregroundStyle(.white, .black.opacity(0.65))
                        }.accessibilityLabel("Close player").padding(12)
                    }
            }
        }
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
    var progress: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let path = (wide ? movie.backdropURL : movie.posterURL) ?? movie.thumbURL
        let shape = RoundedRectangle(cornerRadius: wide ? 16 : 12, style: .continuous)
        Rectangle().fill(Color(uiColor: .secondarySystemBackground).gradient).overlay {
            AsyncImage(url: model.api?.url(path),
                       transaction: Transaction(animation: reduceMotion ? nil : .easeOut(duration: 0.22))) { phase in
                if let image = phase.image { image.resizable().scaledToFill() }
                else if phase.error != nil { Image(systemName: "film").font(.title).foregroundStyle(.secondary) }
            }
        }.clipped().accessibilityHidden(true)
        .overlay(alignment: .bottom) {
            if let progress {
                ProgressView(value: progress).tint(.white).padding(12).padding(.top, 20)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.74)], startPoint: .top, endPoint: .bottom))
            }
        }
        .clipShape(shape).overlay(shape.strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
        .allowsHitTesting(false)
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
                    VStack(alignment: .leading, spacing: 6) {
                        Text(m.episode?.series ?? m.title).font(.largeTitle.bold())
                        if let e = m.episode { Text(e.label).font(.headline) }
                        Text(m.fullDetails).font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.76))
                    }.padding(.vertical, 4)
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
                                }.padding(16).background(episode.id == current ? Color.cyan.opacity(0.16) : Color(uiColor: .secondarySystemBackground),
                                                         in: .rect(cornerRadius: 16))
                            }.buttonStyle(.plain)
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
