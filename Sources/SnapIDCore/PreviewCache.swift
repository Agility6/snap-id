import CoreGraphics
import Foundation
import os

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

    private struct Key: Hashable {
        let index: Int
        let tier: Tier
    }

    public private(set) var peakBytes = 0
    public private(set) var residentBytes = 0

    private let count: Int
    private let budget: Int
    private let workers: Int
    private let decode: @Sendable (Int, Tier) throws -> Preview

    private var direction = 1
    private var window: [Int] = []
    private var pending: [Key] = []
    private var running: [Key: Job] = [:]
    private var stopped = false

    // Dispatch may still be waiting for a thread. Only the worker or cancellation can claim a job.
    private struct Job: Sendable {
        private let queued = OSAllocatedUnfairLock(initialState: true)

        func claim() -> Bool {
            queued.withLock { available in
                defer { available = false }
                return available
            }
        }
    }

    // A miss can finish before image(at:) arrives, even if the bitmap cannot fit in the LRU.
    private var delivery: Result<Preview, Error>?
    private var waiters: [UUID: (tier: Tier, continuation: CheckedContinuation<Preview, Error>)] = [:]

    private struct Entry {
        let preview: Preview
        let bytes: Int
        var older: Key?
        var newer: Key?
    }
    private var entries: [Key: Entry] = [:]
    private var oldest: Key?
    private var newest: Key?

    public init(count: Int, budget: Int = 512 * 1024 * 1024, workers: Int = 4,
                decode: @escaping @Sendable (Int, Tier) throws -> Preview) {
        self.count = max(0, count)
        self.budget = max(0, budget)
        self.workers = max(1, workers)
        self.decode = decode
    }

    @discardableResult
    public func select(_ index: Int) -> Preview? {
        guard !stopped, (0..<count).contains(index) else { return nil }
        if let previous = window.first, index != previous {
            direction = index > previous ? 1 : -1
            resumeWaiters(with: .failure(CancellationError()))
            remove(Key(index: previous, tier: .full))
        }
        let current = Key(index: index, tier: .browse)
        let hit = entries[current]?.preview
        if let hit { store(hit, at: current) }
        delivery = hit.map { .success($0) }
        window = [0, 1, 2, 3, 4, 5, -1].map { index &+ ($0 * direction) }
            .filter { (0..<count).contains($0) }
        for (key, job) in running where !needed(key) && job.claim() {
            running[key] = nil
        }
        pending = pending.filter { $0.tier == .full && needed($0) }
        pending += window.map { Key(index: $0, tier: .browse) }
            .filter { entries[$0] == nil && running[$0] == nil }
        startPending()
        return hit
    }

    public func image(at index: Int) async throws -> Preview {
        try Task.checkCancellation()
        guard index == window.first else { throw CancellationError() }
        if let delivery { return try delivery.get() }
        return try await wait(for: .browse)
    }

    public func fullResolution(at index: Int) async throws -> CGImage {
        try Task.checkCancellation()
        guard index == window.first else { throw CancellationError() }
        if let preview = try delivery?.get(), preview.isNative { return preview.image }
        let key = Key(index: index, tier: .full)
        if let cached = entries[key]?.preview { return cached.image }
        if running[key] == nil && !pending.contains(key) {
            pending.insert(key, at: 0)
            startPending()
        }
        return try await wait(for: .full).image
    }

    private func needed(_ key: Key) -> Bool {
        key.tier == .full ? key.index == window.first : window.contains(key.index)
    }

    private func wait(for tier: Tier) async throws -> Preview {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiters[id] = (tier, $0) }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    /// Retire this folder. Synchronous decodes already underway may finish, but cannot publish.
    public func cancel() {
        stopped = true
        pending.removeAll()
        window.removeAll()
        for job in running.values { _ = job.claim() }
        running.removeAll()
        resumeWaiters(with: .failure(CancellationError()))
        delivery = nil
        entries.removeAll()
        oldest = nil
        newest = nil
        residentBytes = 0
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
        while running.count < workers, !pending.isEmpty {
            let key = pending.removeFirst()
            let job = Job()
            running[key] = job
            DispatchQueue.global(qos: .userInitiated).async { [weak self, decode] in
                guard job.claim() else { return }
                let result = Result { try decode(key.index, key.tier) }
                Task { [weak self] in await self?.finished(key, result) }
            }
        }
    }

    private func finished(_ key: Key, _ result: Result<Preview, Error>) {
        running[key] = nil
        if needed(key) {
            if case .success(let preview) = result { store(preview, at: key) }
            if key.index == window.first {
                if key.tier == .browse { delivery = result }
                resumeWaiters(for: key.tier, with: result)
            }
        }
        startPending()
    }

    private func store(_ preview: Preview, at index: Key) {
        let image = preview.image
        let (bytes, overflow) = image.bytesPerRow.multipliedReportingOverflow(by: image.height)
        guard !overflow, bytes <= budget else { return }
        remove(index)
        while residentBytes > budget - bytes, let oldest { remove(oldest) }
        entries[index] = Entry(preview: preview, bytes: bytes, older: newest)
        if let newest { entries[newest]?.newer = index } else { oldest = index }
        newest = index
        residentBytes += bytes
        peakBytes = max(peakBytes, residentBytes)
    }

    private func remove(_ index: Key) {
        guard let entry = entries.removeValue(forKey: index) else { return }
        if let older = entry.older { entries[older]?.newer = entry.newer } else { oldest = entry.newer }
        if let newer = entry.newer { entries[newer]?.older = entry.older } else { newest = entry.older }
        residentBytes -= entry.bytes
    }
}
