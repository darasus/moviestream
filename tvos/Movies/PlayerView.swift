import AVKit
import SwiftUI

/// The system Apple TV player: scrubbing, audio and subtitle menus, info panel.
struct PlayerView: UIViewControllerRepresentable {
    let url: URL
    let movie: Movie
    let startAt: Double
    let model: AppModel
    let onFinish: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let item = AVPlayerItem(url: url)
        item.externalMetadata = [
            metadata(.commonIdentifierTitle, movie.title),
            metadata(.iTunesMetadataTrackSubTitle, movie.details),
        ]
        let player = AVPlayer(playerItem: item)
        let controller = AVPlayerViewController()
        controller.player = player
        context.coordinator.start(player: player, item: item)
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.stop()
    }

    private func metadata(_ id: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = id
        item.value = value as NSString
        item.extendedLanguageTag = "und"
        return item
    }

    @MainActor
    final class Coordinator {
        private let parent: PlayerView
        private var player: AVPlayer?
        private var timeObserver: Any?
        private var endObserver: NSObjectProtocol?
        private var finished = false

        init(_ parent: PlayerView) { self.parent = parent }

        func start(player: AVPlayer, item: AVPlayerItem) {
            self.player = player
            if parent.startAt > 1 {
                player.seek(to: CMTime(seconds: parent.startAt, preferredTimescale: 600),
                            toleranceBefore: .zero, toleranceAfter: .zero)
            }
            player.play()

            timeObserver = player.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 5, preferredTimescale: 1), queue: .main
            ) { [weak self] time in
                MainActor.assumeIsolated { self?.save(time.seconds) }
            }
            endObserver = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.finished = true
                    self.parent.model.markWatched(self.parent.movie.id)
                    self.parent.onFinish()
                }
            }
        }

        func stop() {
            if let player {
                if !finished { save(player.currentTime().seconds) }
                player.pause()
                if let timeObserver { player.removeTimeObserver(timeObserver) }
            }
            if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
            player = nil
            timeObserver = nil
            endObserver = nil
        }

        private func save(_ position: Double) {
            var duration = player?.currentItem?.duration.seconds ?? .nan
            if !duration.isFinite { duration = parent.movie.duration }
            parent.model.recordProgress(parent.movie.id, position: position, duration: duration)
        }
    }
}
