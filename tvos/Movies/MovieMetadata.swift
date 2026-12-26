import SwiftUI

/// The year and runtime stay together as the available width changes.
struct MovieMetadata: View {
    let movie: Movie
    var series: Episode? = nil
    var compact = false

    private var summary: String {
        if let series { return "\(series.count) episodes" }
        return movie.details
    }

    var body: some View {
        HStack(spacing: 12) {
            if !summary.isEmpty { Text(summary).layoutPriority(1) }
            if series == nil, let rating = movie.rating, rating > 0 {
                HStack(spacing: 4) {
                    Image(systemName: "star.fill").imageScale(.small).foregroundStyle(.yellow)
                    Text(rating, format: .number.precision(.fractionLength(1))).monospacedDigit()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Rating \(rating, specifier: "%.1f") out of 10")
                .layoutPriority(1)
            }
            if series == nil, let genres = movie.genres, !genres.isEmpty {
                Text(genres.prefix(compact ? 1 : 2).joined(separator: ", ")).foregroundStyle(.white.opacity(0.78))
            }
        }
        .lineLimit(1).foregroundStyle(.white.opacity(0.94))
    }
}

/// A non-interactive playhead for art tiles and the featured title.
struct PlaybackTrack: View {
    let fraction: Double
    var thickness: CGFloat = 4

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.32))
                Capsule().fill(.white).frame(width: geo.size.width * min(1, max(0, fraction)))
            }
        }
        .frame(height: thickness).accessibilityHidden(true)
    }
}
