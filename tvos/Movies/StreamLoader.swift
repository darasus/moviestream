import AVFoundation
import UniformTypeIdentifiers

/// AVPlayer can request the same 64 KB ranges repeatedly when reading multiple
/// tracks. Share aligned reads across requests, including overlapping seeks.
@MainActor
final class StreamLoader: NSObject, @preconcurrency AVAssetResourceLoaderDelegate {
    private static let blockSize: Int64 = 1 << 20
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
    private var insertionOrder: [Int64] = []
    private var reads: [Int64: Task<Data, Error>] = [:]
    private var requests: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var prefetch: [Int64: Task<Void, Never>] = [:]
    private var lastBlock: Int64?
    private var sequentialBlocks = 0
    private var frontier: Int64?
    private var bytesPerSecond = 0.0
    private var nextRead: Int64 = 0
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
            let from = Int(offset - start)
            let to = min(block.count, Int(end - start))
            data.respond(with: block[from..<to])
            // Give AVFoundation a chance to cancel an open-ended range
            // before feeding it the whole in-memory window.
            if data.currentOffset < end { await Task.yield() }
        }
    }

    // Size the window from the actual MP4 served by the Mac. The original
    // movie can have a very different bitrate from its prepared copy.
    func configureIfNeeded(duration: Double) {
        guard length > 0, bytesPerSecond == 0 else { return }
        bytesPerSecond = duration.isFinite && duration > 0 ? Double(length) / duration : Double(2 << 20)
        // A short or low-bitrate movie can be ready after a single block.
        if frontier == nil, let lastBlock {
            frontier = lastBlock + Self.blockSize
            nextRead = lastBlock + Self.blockSize
        }
        fillWindow()
    }

    private var windowSize: Int64 {
        Int64(min(max(bytesPerSecond * Self.forwardSeconds, Double(8 << 20)), Double(144 << 20)))
    }

    // Only count uninterrupted data directly after the player's reads.
    // AVPlayer's loadedTimeRanges does not include these cached bytes.
    var hasStartupBuffer: Bool {
        guard bytesPerSecond > 0, let frontier else { return false }
        let target = min(length, frontier + Int64(min(bytesPerSecond * Self.startupSeconds, Double(48 << 20))))
        var offset = frontier
        while offset < target {
            guard cache[offset] != nil else { return false }
            offset += Self.blockSize
        }
        return true
    }

    private func readAhead(after start: Int64) {
        guard start != lastBlock else { return }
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
            nextRead = next
        }
        frontier = next
        nextRead = max(nextRead, next)
        fillWindow()
    }

    private func fillWindow() {
        guard !stopped, bytesPerSecond > 0, let frontier else { return }
        let end = min(length, frontier + windowSize)
        // A small pipeline keeps the connection busy between range responses
        // and leaves capacity for high-priority seeks.
        while prefetch.count < 3, nextRead < end {
            let start = nextRead
            nextRead += Self.blockSize
            guard cache[start] == nil, reads[start] == nil, prefetch[start] == nil else { continue }
            prefetch[start] = Task {
                let success = (try? await read(start)) != nil
                prefetch[start] = nil
                if success {
                    fillWindow()
                } else if let current = self.frontier, start >= current, start < current + windowSize {
                    // Retry a missing block when another read makes progress.
                    nextRead = min(nextRead, start)
                }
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
                cache[insertionOrder.removeFirst()] = nil
            }
            insertionOrder.append(start)
            // Keep only the payload, not the network buffer's spare capacity.
            cache[start] = bytes.withUnsafeBytes { Data($0) }
        }
        return bytes
    }
}
