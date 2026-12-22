import AVFoundation

/// Keep the same system player and controls when a stalled connection needs a new item.
@MainActor
final class PlaybackSession {
    let player = AVPlayer()
    var onPreparing: ((Bool) -> Void)?
    private let url: URL
    private let progress: (Double, Double) -> Void
    private let finish: (Bool) -> Void
    private var loader: StreamLoader?
    private var startup: Task<Void, Never>?
    private var monitor: Task<Void, Never>?
    private var selection: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var position: Double
    private var lastSave = -5.0
    private var retries = 0
    private var stationary = 0
    private var reprimed = false
    private var advancing = 0
    private var failed = false
    private var finished = false

    init(url: URL, startAt: Double, progress: @escaping (Double, Double) -> Void,
         finish: @escaping (Bool) -> Void) {
        self.url = url
        position = startAt
        self.progress = progress
        self.finish = finish
    }

    func start() {
        load()
        // A media-time observer stops firing as soon as the playhead stalls.
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.checkPlayback()
            }
        }
    }

    private func load() {
        clearItem()
        let old = player.currentItem
        let item: AVPlayerItem
        if retries == 2 {
            // Give the native HTTP loader a final attempt if range loading fails.
            item = AVPlayerItem(url: url)
        } else {
            let loader = StreamLoader(url: url)
            self.loader = loader
            item = AVPlayerItem(asset: loader.asset())
        }
        if let old {
            #if os(tvOS)
            item.externalMetadata = old.externalMetadata
            #endif
            restoreTracks(from: old, to: item)
        }
        failed = false
        stationary = 0
        reprimed = false
        advancing = 0
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                               object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.complete(playedToEnd: true) }
            },
            center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification,
                               object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.failed = true }
            },
        ]
        player.pause()
        player.replaceCurrentItem(with: item)
        if position > 0 {
            player.seek(to: CMTime(seconds: position, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero)
        }
        if let loader {
            prime(item, loader: loader)
        } else {
            player.play()
        }
    }

    private func prime(_ item: AVPlayerItem, loader: StreamLoader) {
        onPreparing?(true)
        startup = Task { [weak self] in
            defer {
                if !Task.isCancelled { self?.onPreparing?(false) }
            }
            // Wait for a real reserve while paused. AVPlayer alone can
            // report only a couple seconds even with many more in the loader.
            let deadline = ContinuousClock.now + .seconds(12)
            while ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self, player.currentItem === item,
                      player.timeControlStatus == .paused, item.status != .failed else { return }
                guard item.status == .readyToPlay else { continue }
                loader.updateBuffer(for: item)
                let ready = playableSeconds(item)
                if ready >= StreamLoader.startupSeconds || (ready > 0 && loader.hasStartupBuffer) {
                    player.playImmediately(atRate: player.defaultRate)
                    return
                }
            }
            // Some files only supply media after play() is requested.
            guard !Task.isCancelled, let self, player.currentItem === item else { return }
            player.play()
        }
    }

    private func playableSeconds(_ item: AVPlayerItem) -> Double {
        let current = player.currentTime().seconds
        for value in item.loadedTimeRanges {
            let range = value.timeRangeValue
            if range.start.seconds <= current + 0.05, range.end.seconds > current {
                return range.end.seconds - current
            }
        }
        return 0
    }

    private func restoreTracks(from old: AVPlayerItem, to item: AVPlayerItem) {
        let selected = old.currentMediaSelection
        selection = Task {
            for characteristic in [AVMediaCharacteristic.audible, .legible] {
                guard let group = try? await old.asset.loadMediaSelectionGroup(for: characteristic),
                      let replacement = try? await item.asset.loadMediaSelectionGroup(for: characteristic),
                      !Task.isCancelled else { continue }
                if let option = selected.selectedMediaOption(in: group) {
                    if let match = replacement.mediaSelectionOption(withPropertyList: option.propertyList()) {
                        item.select(match, in: replacement)
                    }
                } else if replacement.allowsEmptySelection {
                    item.select(nil, in: replacement)
                }
            }
        }
    }

    private func checkPlayback() {
        guard let item = player.currentItem, !finished else { return }
        if failed || item.status == .failed {
            retry()
            return
        }
        // A remote Play command or slow metadata can end priming early.
        if item.status == .readyToPlay { loader?.updateBuffer(for: item) }
        guard player.timeControlStatus != .paused else {
            stationary = 0
            reprimed = false
            return
        }
        let current = player.currentTime().seconds
        if item.status == .readyToPlay, current.isFinite, current > 0, abs(current - position) > 0.1 {
            if current > position && current - position < 3 {
                advancing += 1
                if advancing >= 30 { retries = 0 }
            }
            position = current
            stationary = 0
            reprimed = false
            if abs(current - lastSave) >= 5 { save() }
            return
        }
        stationary += 1
        if stationary >= 2, player.reasonForWaitingToPlay == .toMinimizeStalls,
           playableSeconds(item) >= (loader?.hasStartupBuffer == true ? 0.5 : 5) {
            player.playImmediately(atRate: player.defaultRate)
        }
        // A stalled item can stop requesting bytes despite a full local
        // buffer. Re-seek once without replacing the item or losing tracks.
        // A pending range can finish or time out after the third tick.
        if stationary >= 3, !reprimed, current.isFinite, current > 0, loader?.canReprime == true,
           playableSeconds(item) < 0.5 {
            reprimed = true
            player.seek(to: player.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        if stationary >= 15 { retry() }
    }

    private func retry() {
        guard retries < 2 else { complete(playedToEnd: false); return }
        retries += 1
        load()
    }

    private func complete(playedToEnd: Bool) {
        guard !finished else { return }
        if !playedToEnd { save() }
        finished = true
        stop()
        finish(playedToEnd)
    }

    private func save() {
        lastSave = position
        progress(position, player.currentItem?.duration.seconds ?? .nan)
    }

    private func clearItem() {
        startup?.cancel()
        startup = nil
        onPreparing?(false)
        selection?.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        loader?.stop()
        loader = nil
    }

    func stop() {
        monitor?.cancel()
        if !finished, player.currentItem?.status == .readyToPlay {
            let current = player.currentTime().seconds
            if current.isFinite && current > 0 { position = current }
            save()
        }
        player.pause()
        clearItem()
        player.replaceCurrentItem(with: nil)
    }
}
