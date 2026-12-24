import AVKit
import WebKit

/// The player and trailer live independently of the library window.
@MainActor
final class MacPlayer: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var trailer: NSWindow?
    private var session: PlaybackSession?
    private var playing: String?
    private var saving: Task<Void, Never>?
    private var ended = false
    var report: ((Error) -> Void)?

    private func makeWindow(_ title: String, _ view: NSView) -> NSWindow {
        let width = min(max((NSScreen.main?.visibleFrame.width ?? 1440) * 0.7, 640), 1600)
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: width * 9 / 16),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.titlebarAppearsTransparent = true
        panel.title = title
        panel.titleVisibility = .hidden
        panel.minSize = NSSize(width: 480, height: 270)
        panel.delegate = self
        panel.backgroundColor = .black
        panel.collectionBehavior = .fullScreenPrimary
        panel.contentView = view
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(view)
        return panel
    }

    func play(_ movie: Movie, api: API, restart: Bool = false) {
        if playing == movie.id, !restart, let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        window?.close()
        if restart { enqueue { _ = try await api.clearProgress(movie.id) } }
        playing = movie.id
        ended = false
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = true
        view.allowsPictureInPicturePlayback = true
        let item = PlaybackSession(url: api.url(movie.streamURL), startAt: restart ? 0 : movie.resumePosition ?? 0) {
            [weak self] position, duration in
            guard let self, position.isFinite, position >= 15, !self.ended else { return }
            let length = duration.isFinite && duration > 0 ? duration : movie.duration
            self.enqueue { _ = try await api.saveProgress(movie.id, position: position, duration: length) }
        } finish: { [weak self] completed in
            guard let self else { return }
            if completed {
                self.ended = true
                self.enqueue { _ = try await api.saveProgress(movie.id, position: 0, duration: movie.duration, watched: true) }
            } else {
                self.report?(DesktopError("Playback stopped. Check the server connection and try again."))
            }
            self.window?.close()
        }
        session = item
        view.player = item.player
        window = makeWindow(movie.title, view)
        item.start()
    }

    func showTrailer(_ movie: Movie, api: API) {
        guard let path = movie.trailerURL, path.hasPrefix("/trailer/") else { return }
        trailer?.close()
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.isElementFullscreenEnabled = true
        let web = WKWebView(frame: .zero, configuration: config)
        trailer = makeWindow(movie.title + " – Trailer", web)
        web.load(URLRequest(url: api.url(path)))
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow else { return }
        if closing === window {
            session?.stop()
            session = nil
            playing = nil
            window = nil
        } else if closing === trailer {
            let web = closing.contentView as? WKWebView
            web?.pauseAllMediaPlayback()
            web?.closeAllMediaPresentations(completionHandler: nil)
            web?.stopLoading()
            trailer = nil
        }
    }

    func closeAll() {
        window?.close()
        trailer?.close()
    }

    private func enqueue(_ operation: @escaping () async throws -> Void) {
        let previous = saving
        saving = Task {
            await previous?.value
            do { try await operation() } catch { report?(error) }
        }
    }

    func flush() async { await saving?.value }
}
