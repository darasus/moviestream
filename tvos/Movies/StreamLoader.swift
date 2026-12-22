import AVFoundation
import UniformTypeIdentifiers

/// AVPlayer can request the same 64 KB ranges repeatedly when reading multiple
/// tracks. Share aligned reads across requests, including overlapping seeks.
@MainActor
final class StreamLoader: NSObject, @preconcurrency AVAssetResourceLoaderDelegate {
    private static let blockSize: Int64 = 1 << 20
    private static let deliverySize = 128 << 10
    private static let cacheBlocks = 192
    static let startupSeconds = 12.0
    private static let forwardSeconds = 45.0
    private static let session: URLSession = {
        // The app's shared cache is for artwork. Never write movie ranges to it.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()
    private let url: URL
    // Keep room for recent reads and sparse subtitle/index requests outside
    // the forward window. A distant read must not evict a block by modulo.
    private var cache: [Int64: Data] = [:]
    private var evictionOrder: [Int64] = []
    private var reads: [Int64: Task<Data, Error>] = [:]
    private var requests: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var prefetch: [Int64: Task<Void, Never>] = [:]
    private var lastBlock: Int64?
    private var sequentialBlocks = 0
    private var frontier: Int64?
    private var bytesPerSecond = 0.0
    private let index = VideoIndex()
    private var lastLookup: Double?
    private var lookup: Task<Void, Never>?
    private var indexedWindow: VideoIndex.Window?
    private var stopped = false
    private var length: Int64 = 0
    private var type = UTType.mpeg4Movie

    init(url: URL) {
        self.url = url
        super.init()
    }

    func asset() -> AVURLAsset {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: true)!
        components.scheme = "moviestream"
        let asset = AVURLAsset(url: components.url!)
        asset.resourceLoader.setDelegate(self, queue: .main)
        return asset
    }

    func resourceLoader(_ loader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        guard !stopped else { return false }
        let id = ObjectIdentifier(request)
        requests[id] = Task {
            defer { requests[id] = nil }
            do {
                try await serve(request)
                if !request.isCancelled { request.finishLoading() }
            } catch {
                if !request.isCancelled { request.finishLoading(with: error) }
            }
        }
        return true
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
        requests[ObjectIdentifier(request)]?.cancel()
    }

    func stop() {
        stopped = true
        lookup?.cancel()
        for task in prefetch.values { task.cancel() }
        for request in requests.values { request.cancel() }
        for read in reads.values { read.cancel() }
        cache.removeAll()
    }

    private func serve(_ request: AVAssetResourceLoadingRequest) async throws {
        if length == 0 {
            var head = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
            head.httpMethod = "HEAD"
            let (_, response) = try await Self.session.data(for: head)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.value(forHTTPHeaderField: "Accept-Ranges") == "bytes", response.expectedContentLength > 0 else {
                throw URLError(.badServerResponse)
            }
            length = response.expectedContentLength
            if response.mimeType == "video/quicktime" { type = .quickTimeMovie }
        }
        try Task.checkCancellation()
        if let info = request.contentInformationRequest {
            info.contentLength = length
            info.contentType = type.identifier
            info.isByteRangeAccessSupported = true
        }
        guard let data = request.dataRequest else { return }
        guard data.requestedOffset >= 0, data.requestedOffset <= length else {
            throw URLError(.badServerResponse)
        }
        let end = data.requestsAllDataToEndOfResource ? length :
            data.requestedOffset + min(length - data.requestedOffset, Int64(data.requestedLength))
        while data.currentOffset < end {
            try Task.checkCancellation()
            if request.isCancelled { return }
            let offset = data.currentOffset
            let start = offset / Self.blockSize * Self.blockSize
            let block = try await read(start)
            try Task.checkCancellation()
            if request.isCancelled { return }
            readAhead(after: start)
            // tvOS repeatedly starts reads at the same older track offsets.
            // Retain these entry points without promoting an entire scan.
            if offset == data.requestedOffset, evictionOrder.last != start,
               let index = evictionOrder.firstIndex(of: start) {
                evictionOrder.remove(at: index)
                evictionOrder.append(start)
            }
            let from = Int(offset - start)
            let to = min(block.count, Int(end - start), from + Self.deliverySize)
            data.respond(with: block[from..<to])
            // A yield can immediately resume on the main actor. Give AVKit
            // time to cancel speculative reads before copying more cached
            // data. Small sample requests still complete in one pass.
            if data.currentOffset < end { try await Task.sleep(for: .microseconds(400)) }
        }
    }

    // A subtitle or audio read can be many seconds ahead of the picture.
    // Use the movie's sample index to follow the playhead, even on a seek
    // or when AVPlayer has stopped asking for data.
    func updateBuffer(for item: AVPlayerItem) {
        let seconds = item.currentTime().seconds
        guard !stopped, length > 0, lookup == nil, seconds.isFinite, seconds >= 0 else { return }
        if bytesPerSecond == 0 {
            let duration = item.duration.seconds
            bytesPerSecond = duration.isFinite && duration > 0 ? Double(length) / duration : Double(2 << 20)
        }
        guard seconds != lastLookup else { fillWindow(); return }
        lastLookup = seconds
        lookup = Task { [weak self, index] in
            let window = await index.window(for: item.asset, at: seconds,
                                            startup: Self.startupSeconds, forward: Self.forwardSeconds)
            guard !Task.isCancelled, let self else { return }
            lookup = nil
            if let window, window.start < length {
                indexedWindow = window
                frontier = window.start / Self.blockSize * Self.blockSize
            } else {
                // Some assets don't expose sample offsets. Follow sequential
                // requests and estimate the window using the served file size.
                indexedWindow = nil
                if frontier == nil, let lastBlock { frontier = lastBlock + Self.blockSize }
            }
            fillWindow()
        }
    }

    private func windowEnd(from start: Int64) -> Int64 {
        let size = indexedWindow.map { $0.end - start } ??
            Int64(min(bytesPerSecond * Self.forwardSeconds, Double(144 << 20)))
        return min(length, start + min(max(size, 8 << 20), 144 << 20))
    }

    // AVPlayer's loadedTimeRanges does not include these cached bytes.
    var hasStartupBuffer: Bool {
        guard bytesPerSecond > 0, let frontier, indexedWindow != nil || lookup == nil else { return false }
        let estimate = Int64(min(bytesPerSecond * Self.startupSeconds, Double(48 << 20)))
        let target = min(length, frontier + (48 << 20), indexedWindow?.startupEnd ?? (frontier + estimate))
        var offset = frontier
        while offset < target {
            guard cache[offset] != nil else { return false }
            offset += Self.blockSize
        }
        return true
    }

    var canReprime: Bool {
        indexedWindow != nil && requests.isEmpty && hasStartupBuffer
    }

    private func readAhead(after start: Int64) {
        guard indexedWindow == nil, start != lastBlock else { return }
        sequentialBlocks = lastBlock == start - Self.blockSize ? sequentialBlocks + 1 : 1
        lastBlock = start
        let next = start + Self.blockSize
        if let frontier, next >= frontier - (24 << 20), next <= frontier + (8 << 20) {
            // Interleaved tracks often reread earlier blocks. Keep filling
            // the same window instead of starting over on every backtrack.
            guard next > frontier else { return }
        } else {
            // Follow actual seeks, not a single faraway metadata read.
            guard sequentialBlocks >= 3 else { return }
        }
        frontier = next
        fillWindow()
    }

    private func fillWindow() {
        guard !stopped, lookup == nil, bytesPerSecond > 0, let frontier else { return }
        let end = windowEnd(from: frontier)
        var nextRead = frontier
        // A small pipeline keeps the connection busy between range responses
        // and leaves capacity for high-priority seeks.
        while prefetch.count < 3, nextRead < end {
            let start = nextRead
            nextRead += Self.blockSize
            guard cache[start] == nil, reads[start] == nil, prefetch[start] == nil else { continue }
            prefetch[start] = Task {
                let success = (try? await read(start)) != nil
                prefetch[start] = nil
                // On failure the next playback tick will retry the gap,
                // even if all three transfers timed out together.
                if success { fillWindow() }
            }
        }
    }

    private func read(_ start: Int64) async throws -> Data {
        try Task.checkCancellation()
        if let block = cache[start] { return block }
        if let pending = reads[start] { return try await pending.value }

        let end = min(start + Self.blockSize, length)
        var range = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        range.setValue("bytes=\(start)-\(end - 1)", forHTTPHeaderField: "Range")
        let task = Task {
            let (bytes, response) = try await Self.session.data(for: range)
            guard let http = response as? HTTPURLResponse, http.statusCode == 206,
                  http.value(forHTTPHeaderField: "Content-Range") == "bytes \(start)-\(end - 1)/\(length)",
                  bytes.count == end - start else { throw URLError(.badServerResponse) }
            return bytes
        }
        reads[start] = task
        defer { reads[start] = nil }
        let bytes = try await task.value
        if !stopped {
            if cache.count >= Self.cacheBlocks {
                // Keep the entire forward window and recent playback. FIFO
                // eviction can discard the next block just before it is read.
                let anchor = frontier ?? 0
                let protected = (anchor - (24 << 20))..<windowEnd(from: anchor)
                let index = evictionOrder.firstIndex { !protected.contains($0) } ?? 0
                cache[evictionOrder.remove(at: index)] = nil
            }
            evictionOrder.append(start)
            // Keep only the payload, not the network buffer's spare capacity.
            cache[start] = bytes.withUnsafeBytes { Data($0) }
        }
        return bytes
    }
}

/// Keep synchronous sample lookups off the queue that serves AVFoundation's
/// resource requests. No video frames need to be decoded to find these offsets.
private actor VideoIndex {
    struct Window {
        let start: Int64
        let startupEnd: Int64
        let end: Int64
    }

    private var track: AVAssetTrack?
    private var checked = false

    func window(for asset: AVAsset, at seconds: Double, startup: Double, forward: Double) async -> Window? {
        if !checked {
            checked = true
            if let video = try? await asset.loadTracks(withMediaType: .video).first,
               (try? await video.load(.canProvideSampleCursors)) == true {
                track = video
            }
        }
        guard let track else { return nil }
        func sample(_ time: Double) -> AVSampleCursorStorageRange? {
            track.makeSampleCursor(presentationTimeStamp: CMTime(seconds: time, preferredTimescale: 600))?
                .currentSampleStorageRange
        }
        guard let first = sample(seconds), first.offset >= 0,
              let ready = sample(seconds + startup), ready.offset >= first.offset,
              let last = sample(seconds + forward), last.offset >= ready.offset else { return nil }
        return Window(start: first.offset, startupEnd: ready.offset + ready.length, end: last.offset + last.length)
    }
}
