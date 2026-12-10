import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var progress: WatchProgressStore
    @Environment(\.scenePhase) private var scenePhase

    private var continueWatching: [Movie] {
        progress.recentIDs.compactMap { id in model.movies.first { $0.id == id } }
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
                        MovieRow(title: "Continue Watching", movies: continueWatching)
                    }
                    if model.movies.count > 8 {
                        MovieRow(title: "Recently Added", movies: recentlyAdded)
                    }
                    if !model.movies.isEmpty {
                        Text("All Movies").font(.title3.bold())
                        LazyVGrid(
                            columns: Array(repeating: GridItem(.fixed(MovieCard.width), spacing: 48), count: 4),
                            alignment: .leading,
                            spacing: 56
                        ) {
                            ForEach(model.movies) { MovieCard(movie: $0) }
                        }
                    }
                }
                .padding(.bottom, 60)
            }
            .navigationDestination(for: Movie.self) { MovieDetailView(movie: $0) }
        }
        .task {
            // Pick up new files and finished conversions while the app is open.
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

struct MovieRow: View {
    let title: String
    let movies: [Movie]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title3.bold())
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 48) {
                    ForEach(movies) { MovieCard(movie: $0) }
                }
                .padding(.vertical, 30)
            }
            .scrollClipDisabled()
        }
    }
}

struct MovieCard: View {
    static let width: CGFloat = 380
    static let height: CGFloat = 214

    let movie: Movie
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var progress: WatchProgressStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: movie) {
                Thumbnail(url: model.api?.url(movie.thumbURL), title: movie.title,
                          width: Self.width, height: Self.height)
                    .overlay(alignment: .bottom) {
                        if let fraction = progress.fraction(for: movie.id) {
                            ProgressBar(fraction: fraction).padding(14)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if movie.status != .ready {
                            Image(systemName: movie.status == .failed ? "exclamationmark.triangle.fill" : "hourglass")
                                .font(.callout)
                                .padding(10)
                                .background(.black.opacity(0.6), in: Circle())
                                .padding(12)
                        }
                    }
            }
            .buttonStyle(.card)

            VStack(alignment: .leading, spacing: 2) {
                Text(movie.title).font(.callout).lineLimit(1)
                Text(movie.details).font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: Self.width, alignment: .leading)
        }
    }
}

struct Thumbnail: View {
    let url: URL?
    let title: String
    var width: CGFloat?
    var height: CGFloat?

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: [.indigo.opacity(0.7), .black],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Text(title)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .padding()
                }
            }
        }
        .frame(width: width, height: height)
        .frame(maxWidth: width == nil ? .infinity : nil, maxHeight: height == nil ? .infinity : nil)
        .clipped()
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
    }
}
