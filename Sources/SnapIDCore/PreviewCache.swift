import CoreGraphics
import CSnapIDRust
import Foundation

/// Indices refer to one immutable folder and browse size.
public actor PreviewCache {
    public enum Tier: Sendable { case browse, full }

    public struct Preview: Sendable {
        public let image: CGImage
        public let pixels: CGSize

        public init(image: CGImage, pixels: CGSize) {
            self.image = image
            self.pixels = pixels
        }

        public var isNative: Bool {
            image.width == Int(pixels.width) && image.height == Int(pixels.height)
        }
    }

    // Dispatch holds the generation through synchronous decoding, even if the
    // actor is released when the folder closes or the browse size changes.
    private final class Generation: Sendable {
        let handle: UInt64

        init(count: Int, budget: Int, workers: Int) {
            handle = sid_cache_create(max(0, count), max(0, budget), max(1, workers))
            precondition(handle != 0, "Could not create preview cache")
        }

        deinit { sid_cache_destroy(handle) }
    }

    private let generation: Generation
    private let decode: @Sendable (Int, Tier) throws -> Preview
    private var images: [UInt64: Preview] = [:]
    // A miss may finish before image(at:) arrives, even for an oversized bitmap.
    private var delivery: Result<Preview, Error>?
    private var waiters: [UUID: (tier: Tier, continuation: CheckedContinuation<Preview, Error>)] = [:]

    public var peakBytes: Int { sid_cache_stats(generation.handle).peak }
    public var residentBytes: Int { sid_cache_stats(generation.handle).resident }

    public init(count: Int, budget: Int = 512 * 1024 * 1024, workers: Int = 4,
                decode: @escaping @Sendable (Int, Tier) throws -> Preview) {
        generation = Generation(count: count, budget: budget, workers: workers)
        self.decode = decode
    }

    @discardableResult
    public func select(_ index: Int) -> Preview? {
        let selection = sid_cache_select(generation.handle, index)
        guard selection.accepted != 0 else { return nil }
        if selection.cancel_waiters != 0 { resumeWaiters(with: .failure(CancellationError())) }
        releaseEvictions()
        let hit = images[selection.image]
        delivery = hit.map { .success($0) }
        startPending()
        return hit
    }

    public func image(at index: Int) async throws -> Preview {
        try await request(index, .browse)
    }

    public func fullResolution(at index: Int) async throws -> CGImage {
        try await request(index, .full).image
    }

    private func request(_ index: Int, _ tier: Tier) async throws -> Preview {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let response = sid_cache_request(generation.handle, index, tier == .full ? 1 : 0)
            guard response.accepted != 0 else { throw CancellationError() }
            if response.delivery != 0, let delivery { return try delivery.get() }
            if let hit = images[response.image] { return hit }
            return try await withCheckedThrowingContinuation { continuation in
                waiters[id] = (tier, continuation)
                startPending()
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    /// Retire this folder. Synchronous decodes already underway may finish, but cannot publish.
    public func cancel() {
        sid_cache_cancel(generation.handle)
        resumeWaiters(with: .failure(CancellationError()))
        delivery = nil
        images.removeAll()
    }

    private func cancelWaiter(_ id: UUID) {
        waiters.removeValue(forKey: id)?.continuation.resume(throwing: CancellationError())
    }

    private func resumeWaiters(for tier: Tier? = nil, with result: Result<Preview, Error>) {
        for (id, waiter) in waiters where tier == nil || waiter.tier == tier {
            waiters[id] = nil
            waiter.continuation.resume(with: result)
        }
    }

    private func startPending() {
        for _ in 0..<sid_cache_reserve(generation.handle) {
            DispatchQueue.global(qos: .userInitiated).async { [weak self, generation, decode] in
                defer { withExtendedLifetime(generation) {} }
                let job = sid_cache_claim(generation.handle)
                guard job.task != 0 else { return }
                let result = Result { try decode(job.index, job.full == 0 ? .browse : .full) }
                Task { [weak self] in await self?.finished(job.task, result) }
            }
        }
    }

    private func finished(_ task: UInt64, _ result: Result<Preview, Error>) {
        var metadata = sid_cache_metadata()
        if case .success(let preview) = result {
            let image = preview.image
            metadata = sid_cache_metadata(width: image.width, height: image.height, stride: image.bytesPerRow,
                                          pixel_width: preview.pixels.width, pixel_height: preview.pixels.height,
                                          success: 1)
        }
        let completion = sid_cache_finish(generation.handle, task, metadata)
        releaseEvictions()
        if completion.stored != 0, case .success(let preview) = result { images[task] = preview }
        if completion.publish != 0 {
            let tier: Tier = completion.full == 0 ? .browse : .full
            if tier == .browse { delivery = result }
            resumeWaiters(for: tier, with: result)
        }
        startPending()
    }

    private func releaseEvictions() {
        while true {
            let image = sid_cache_eviction(generation.handle)
            guard image != 0 else { return }
            images[image] = nil
        }
    }
}
