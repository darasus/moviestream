import AVFoundation
import UniformTypeIdentifiers

/// AVPlayer can request the same 64 KB ranges repeatedly when reading multiple
/// tracks. Share aligned reads across requests, including overlapping seeks.
@MainActor
final class StreamLoader: NSObject, @preconcurrency AVAssetResourceLoaderDelegate {
    private static let blockSize: Int64 = 1 << 20
    private let url: URL
    // At most 64 blocks, split between recent playback and read-ahead.
    private var cache: [Int64: (start: Int64, bytes: Data)] = [:]
    private var reads: [Int64: Task<Data, Error>] = [:]
    private var requests: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var prefetch: Task<Void, Never>?
    private var lastBlock: Int64?
    private var nextRead: Int64 = 0
    private var readAheadEnd: Int64 = 0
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
        prefetch?.cancel()
        for request in requests.values { request.cancel() }
        for read in reads.values { read.cancel() }
        cache.removeAll()
    }

    private func serve(_ request: AVAssetResourceLoadingRequest) async throws {
        if length == 0 {
            var head = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
            head.httpMethod = "HEAD"
            let (_, response) = try await URLSession.shared.data(for: head)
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
            readAhead(after: start)
            let from = Int(offset - start)
            let to = min(block.count, Int(end - start))
            data.respond(with: block[from..<to])
        }
    }

    // Let sequential playback build a cushion even if the player itself
    // only asks for a couple of seconds. Don't follow isolated index reads.
    private func readAhead(after start: Int64) {
        defer { lastBlock = start }
        guard let lastBlock, start == lastBlock + Self.blockSize else { return }
        let next = start + Self.blockSize
        let target = min(length, next + (32 << 20))
        if next > readAheadEnd || target < readAheadEnd {
            prefetch?.cancel()
            prefetch = nil
            nextRead = next
        }
        readAheadEnd = target
        nextRead = max(nextRead, next)
        guard prefetch == nil, nextRead < readAheadEnd else { return }
        prefetch = Task {
            defer { if !Task.isCancelled { prefetch = nil } }
            while !Task.isCancelled, nextRead < readAheadEnd {
                let offset = nextRead
                guard (try? await read(offset)) != nil, !Task.isCancelled else { break }
                nextRead = max(nextRead, offset + Self.blockSize)
            }
        }
    }

    private func read(_ start: Int64) async throws -> Data {
        let slot = (start / Self.blockSize) % 64
        if let block = cache[slot], block.start == start { return block.bytes }
        if let pending = reads[start] { return try await pending.value }

        let end = min(start + Self.blockSize, length)
        var range = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        range.setValue("bytes=\(start)-\(end - 1)", forHTTPHeaderField: "Range")
        let task = Task {
            let (bytes, response) = try await URLSession.shared.data(for: range)
            guard let http = response as? HTTPURLResponse, http.statusCode == 206,
                  http.value(forHTTPHeaderField: "Content-Range") == "bytes \(start)-\(end - 1)/\(length)",
                  bytes.count == end - start else { throw URLError(.badServerResponse) }
            return bytes
        }
        reads[start] = task
        defer { reads[start] = nil }
        let bytes = try await task.value
        if !stopped { cache[slot] = (start, bytes) }
        return bytes
    }
}
