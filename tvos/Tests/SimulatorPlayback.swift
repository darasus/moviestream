import AVKit
import SwiftUI

private func fail(_ message: String) -> Never {
    print("Playback check failed — \(message)")
    fflush(stdout)
    exit(1)
}

/// The macOS harness doesn't render video or exercise the tvOS track reader.
/// Run this app in a disposable simulator via simulator.sh and buffering.go.
@main
struct SimulatorPlayback: App {
    var body: some Scene {
        WindowGroup { TestPlayer().ignoresSafeArea() }
    }
}

private struct TestPlayer: UIViewControllerRepresentable {
    private let url = URL(string: CommandLine.arguments[1])!
    private let start = Double(CommandLine.arguments[2])!

    func makeCoordinator() -> PlaybackSession {
        precondition(url.host == "127.0.0.1")
        return PlaybackSession(url: url, startAt: start, progress: { _, _ in },
                               finish: { _ in fail("Playback ended unexpectedly") })
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let session = context.coordinator
        let controller = AVPlayerViewController()
        session.player.isMuted = true
        controller.player = session.player
        session.start()
        Task { @MainActor in
            do {
                try await exercise(session.player)
                session.stop()
                print("Passed tvOS multitrack playback")
                fflush(stdout)
                exit(0)
            } catch {
                fail(error.localizedDescription)
            }
        }
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}

    private func exercise(_ player: AVPlayer) async throws {
        let item = player.currentItem!
        let deadline = ContinuousClock.now + .seconds(30)
        while player.timeControlStatus != .playing {
            guard ContinuousClock.now < deadline else { fail("Could not start playback") }
            try await Task.sleep(for: .milliseconds(100))
        }
        let language = CommandLine.arguments[3]
        for kind in [AVMediaCharacteristic.legible, .audible] {
            guard let group = try await item.asset.loadMediaSelectionGroup(for: kind),
                  let option = group.options.first(where: { $0.extendedLanguageTag == language }) else {
                fail("Choose a language present in both the audio and subtitle menus")
            }
            item.select(option, in: group)
        }

        // Allow the track change to settle. Reach the point where older
        // samples start leaving the cache before interrupting the connection.
        while player.currentTime().seconds < start + 5 {
            guard ContinuousClock.now < deadline else { fail("Track change stalled") }
            try await Task.sleep(for: .milliseconds(100))
        }
        let position = player.currentTime().seconds
        for tick in 0..<240 {
            if tick == 120 {
                let (_, response) = try await URLSession.shared.data(from: url.appendingPathComponent("interrupt"))
                precondition((response as? HTTPURLResponse)?.statusCode == 204)
            }
            try await Task.sleep(for: .milliseconds(250))
            guard player.currentItem === item else { fail("Player reloaded the movie") }
            guard player.timeControlStatus == .playing else {
                fail("Stall at \(player.currentTime().seconds) seconds")
            }
        }
        guard player.currentTime().seconds - position >= 59 else { fail("Playback lost time") }
    }
}
