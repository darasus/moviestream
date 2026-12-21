import AVFoundation

/// Run on macOS with a MovieStream URL for a movie over a minute long.
/// No progress is sent to the server. See docs/development.md.
@main
@MainActor
struct PlaybackTest {
    static func wait(_ message: String, until condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        fatalError(message)
    }

    static func main() async throws {
        let url = URL(string: CommandLine.arguments[1])!
        var lastPosition = 0.0
        var results: [Bool] = []
        let session = PlaybackSession(url: url, startAt: 20) { seconds, _ in
            lastPosition = seconds
        } finish: { results.append($0) }
        let player = session.player
        player.isMuted = true
        var preparing = false
        session.onPreparing = { preparing = $0 }
        session.start()
        defer { session.stop() }

        precondition(preparing)
        try await wait("Could not resume") { lastPosition >= 20 }
        precondition(!preparing)
        let first = player.currentItem!
        precondition((first.asset as? AVURLAsset)?.url.scheme == "moviestream")
        if CommandLine.arguments.contains("--outage") {
            // Only the loopback test server implements this control endpoint.
            precondition(url.host == "127.0.0.1")
            try await Task.sleep(for: .seconds(15))
            let (_, response) = try await URLSession.shared.data(from: url.appendingPathComponent("interrupt"))
            precondition((response as? HTTPURLResponse)?.statusCode == 204)
            let start = player.currentTime().seconds
            for _ in 0..<80 {
                try await Task.sleep(for: .milliseconds(250))
                precondition(player.currentItem === first && player.timeControlStatus == .playing,
                             "Playback stalled or reloaded during the outage")
            }
            precondition(player.currentTime().seconds - start >= 19 && results.isEmpty)
            print("Passed 16-second network interruption without pausing or reloading")
            return
        }
        player.pause()
        let paused = player.currentTime().seconds
        try await Task.sleep(for: .seconds(17))
        precondition(player.timeControlStatus == .paused && player.currentItem === first)
        precondition(abs(player.currentTime().seconds - paused) < 0.1)
        player.play()

        // Each failure must replace the item without restarting the movie.
        for _ in 0..<2 {
            let item = player.currentItem!
            NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: item)
            try await wait("Did not recover from failure") {
                player.currentItem !== item && player.currentItem?.status == .readyToPlay && player.timeControlStatus == .playing
            }
            precondition(player.currentTime().seconds >= paused - 1.5, "Recovered at \(player.currentTime().seconds), expected \(paused)")
            precondition(results.isEmpty)
        }
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: player.currentItem)
        try await wait("Retries did not stop") { !results.isEmpty }
        precondition(results == [false] && lastPosition >= paused - 1.5)
        precondition(player.currentItem == nil)
        print("Passed resume, manual pause, recovery and retry limit")
    }
}
