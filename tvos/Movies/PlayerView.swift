import AVKit
import SwiftUI

/// The system Apple TV player: scrubbing, audio and subtitle menus, info panel.
struct PlayerView: View {
    let url: URL
    let movie: Movie
    let startAt: Double
    let model: AppModel
    let onFinish: () -> Void

    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        SystemPlayer(url: url, movie: movie, startAt: attempt == 0 ? startAt : model.movie(movie.id)?.resumePosition ?? startAt,
                     model: model) { playedToEnd in
            if playedToEnd { onFinish() } else { failed = true }
        }
        .id(attempt)
        .alert("Playback stopped", isPresented: $failed) {
            Button("Try Again") { attempt += 1 }
            Button("Cancel", role: .cancel, action: onFinish)
        } message: {
            Text("Check that the computer is still sharing and both devices are on the same network.")
        }
    }
}

private struct SystemPlayer: UIViewControllerRepresentable {
    let url: URL
    let movie: Movie
    let startAt: Double
    let model: AppModel
    let onFinish: (Bool) -> Void

    func makeCoordinator() -> PlaybackSession {
        PlaybackSession(url: url, startAt: startAt) { position, duration in
            model.recordProgress(movie.id, position: position, duration: duration.isFinite ? duration : movie.duration)
        } finish: { playedToEnd in
            if playedToEnd { model.markWatched(movie.id) }
            onFinish(playedToEnd)
        }
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        let session = context.coordinator
        controller.player = session.player
        if let overlay = controller.contentOverlayView {
            let spinner = UIActivityIndicatorView(style: .large)
            spinner.translatesAutoresizingMaskIntoConstraints = false
            spinner.accessibilityLabel = "Buffering"
            overlay.addSubview(spinner)
            NSLayoutConstraint.activate([
                spinner.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
                spinner.centerYAnchor.constraint(equalTo: overlay.centerYAnchor),
            ])
            session.onPreparing = { [weak spinner] preparing in
                if preparing { spinner?.startAnimating() } else { spinner?.stopAnimating() }
            }
        }
        session.start()
        session.player.currentItem?.externalMetadata = [
            metadata(.commonIdentifierTitle, movie.title),
            metadata(.iTunesMetadataTrackSubTitle, movie.details),
        ]
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: PlaybackSession) {
        // The last progress report updates the library after SwiftUI has removed the view.
        Task { @MainActor in coordinator.stop() }
    }

    private func metadata(_ id: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = id
        item.value = value as NSString
        item.extendedLanguageTag = "und"
        return item
    }
}
