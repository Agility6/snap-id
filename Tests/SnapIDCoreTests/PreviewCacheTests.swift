import CoreGraphics
import Foundation
import SnapIDCore
import Testing

private enum DecodeError: Error { case unreadable, timeout }

private func bitmap(rows: Int = 1) -> CGImage {
    CGContext(data: nil, width: 5, height: rows, bitsPerComponent: 8, bytesPerRow: 64,
              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        .makeImage()!
}

// The decoder runs concurrently, including while a test changes the selection.
private final class Decoder: @unchecked Sendable {
    private let lock = NSLock()
    private var starts: [Int] = []
    private var active = 0
    private var peak = 0
    private let gate = DispatchSemaphore(value: 0)
    private let blocked: Set<Int>

    init(blocked: Set<Int> = []) { self.blocked = blocked }

    var calls: [Int] { lock.withLock { starts } }
    var maxActive: Int { lock.withLock { peak } }

    func decode(_ index: Int, _ tier: PreviewCache.Tier) throws -> PreviewCache.Preview {
        lock.withLock {
            starts.append(index)
            active += 1
            peak = max(peak, active)
        }
        defer { lock.withLock { active -= 1 } }
        if blocked.contains(index), gate.wait(timeout: .now() + 5) == .timedOut {
            throw DecodeError.timeout
        }
        return PreviewCache.Preview(image: bitmap(), pixels: CGSize(width: 10, height: 2))
    }

    func release() { gate.signal() }
}

private func eventually(_ condition: () async -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !(await condition()) {
        guard ContinuousClock.now < deadline else { throw DecodeError.timeout }
        try await Task.sleep(for: .milliseconds(2))
    }
}

struct PreviewCacheTests {
    @Test func hitMovesImageToMostRecentAndEvictionUsesPaddedBytes() async throws {
        let one = bitmap()
        let three = bitmap(rows: 3)
        let cache = PreviewCache(count: 41, budget: 192, workers: 1) { index, tier in
            guard index.isMultiple(of: 10) else { throw DecodeError.unreadable }
            return PreviewCache.Preview(image: index == 40 ? three : one, pixels: CGSize(width: 5, height: 3))
        }
        for index in [0, 10, 20] {
            #expect(await cache.select(index) == nil)
            _ = try await cache.image(at: index)
        }
        #expect(await cache.residentBytes == 192)
        #expect(await cache.select(0)?.image === one)
        #expect(await cache.select(30) == nil)
        _ = try await cache.image(at: 30)
        #expect(await cache.select(20)?.image === one)
        #expect(await cache.select(0)?.image === one)
        #expect(await cache.select(10) == nil)
        await cache.select(40)
        #expect(try await cache.image(at: 40).image === three)
        #expect(await cache.residentBytes == 192)
        #expect(await cache.peakBytes == 192)
        #expect(await cache.select(0) == nil)
        await cache.cancel()
    }

    @Test func hitsAdvanceTheWindowAndReverseDirection() async throws {
        let decoder = Decoder()
        let cache = PreviewCache(count: 15, workers: 1, decode: decoder.decode)
        #expect(await cache.select(6) == nil)
        try await eventually { await cache.residentBytes == 7 * 64 }
        #expect(Set(decoder.calls) == Set(5...11))
        #expect(await cache.select(7) != nil)
        try await eventually { await cache.residentBytes == 8 * 64 }
        #expect(decoder.calls.last == 12)
        #expect(await cache.select(6) != nil)
        #expect(await cache.select(6) != nil)
        try await eventually { await cache.residentBytes == 12 * 64 }
        #expect(decoder.calls.sorted() == Array(1...12))
    }

    @Test func jumpsDropQueuedWorkAndRunningCallsStillOccupySlots() async throws {
        let decoder = Decoder(blocked: [0, 1])
        defer { decoder.release(); decoder.release() }
        let cache = PreviewCache(count: 40, workers: 2, decode: decoder.decode)
        await cache.select(0)
        try await eventually { decoder.calls.count == 2 }
        let stale = Task { try await cache.image(at: 0) }
        await cache.select(30)
        await cache.select(10)
        await #expect(throws: CancellationError.self) { try await stale.value }
        await #expect(throws: CancellationError.self) { try await cache.image(at: 30) }
        decoder.release()
        try await eventually { await cache.residentBytes == 7 * 64 }
        #expect(decoder.calls.prefix(2).sorted() == [0, 1])
        let afterJump = decoder.calls.dropFirst(2)
        #expect(afterJump.first == 10)
        #expect(afterJump.sorted() == Array(5...11))
        #expect(decoder.maxActive == 2)
        await cache.cancel()
    }

    @Test func concurrentWaitersShareOneDecodeAndCancellationIsLocal() async throws {
        let decoder = Decoder(blocked: [0])
        defer { decoder.release() }
        let cache = PreviewCache(count: 1, decode: decoder.decode)
        await cache.select(0)
        try await eventually { decoder.calls == [0] }
        let cancelled = Task { try await cache.image(at: 0) }
        async let first = cache.image(at: 0)
        #expect(await cache.select(0) == nil)
        async let second = cache.image(at: 0)
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        decoder.release()
        let (a, b) = try await (first, second)
        #expect(a.image === b.image)
        #expect(await cache.select(0)?.image === a.image)
        #expect(decoder.calls == [0])
    }

    @Test func lateWaiterGetsOversizedImageOrErrorWithoutRetry() async throws {
        let decoder = Decoder()
        let cache = PreviewCache(count: 4, budget: 63, workers: 1) { index, tier in
            let image = try decoder.decode(index, tier)
            if index == 2 { throw DecodeError.unreadable }
            return image
        }
        await cache.select(0)
        // A single worker starts the next image only after publishing the previous result.
        try await eventually { decoder.calls.count == 4 }
        #expect(try await cache.image(at: 0).image.width == 5)
        #expect(await cache.select(2) == nil)
        try await eventually { decoder.calls.count >= 6 }
        await #expect(throws: DecodeError.unreadable) { try await cache.image(at: 2) }
        #expect(decoder.calls.filter { $0 == 0 }.count == 1)
        #expect(decoder.calls.filter { $0 == 2 }.count == 2)
        #expect(await cache.residentBytes == 0)
        #expect(await cache.peakBytes == 0)
    }

    @Test func retiringFolderCancelsRequestsAndClearsCache() async throws {
        let decoder = Decoder(blocked: [1])
        defer { decoder.release() }
        let cache = PreviewCache(count: 6, workers: 1, decode: decoder.decode)
        await cache.select(0)
        try await eventually { decoder.calls == [0, 1] }
        await cache.select(1)
        let request = Task { try await cache.image(at: 1) }
        await cache.cancel()
        await #expect(throws: CancellationError.self) { try await request.value }
        #expect(await cache.residentBytes == 0)
        #expect(await cache.peakBytes == 64)
        #expect(await cache.select(0) == nil)
        #expect(decoder.calls == [0, 1])
    }
}

extension PreviewCacheTests {
    @Test func fullResolutionIsOnDemandAndSharesTheBrowseBudget() async throws {
        let full = Decoder()
        let cache = PreviewCache(count: 3, budget: 192, workers: 1) { index, tier in
            if tier == .full { _ = try full.decode(index, tier) }
            return PreviewCache.Preview(image: bitmap(rows: tier == .full ? 2 : 1), pixels: CGSize(width: 5, height: 2))
        }
        await cache.select(0)
        try await eventually { await cache.residentBytes == 192 }
        #expect(full.calls.isEmpty)
        let image = try await cache.fullResolution(at: 0)
        #expect(image.height == 2)
        #expect(try await cache.fullResolution(at: 0) === image)
        #expect(full.calls == [0])
        #expect(await cache.peakBytes == 192)
        await cache.select(1)
        await #expect(throws: CancellationError.self) { try await cache.fullResolution(at: 0) }
        await cache.cancel()
    }

    @Test func changingSelectionRejectsLateFocusDecode() async throws {
        let gated = Decoder(blocked: [0])
        defer { gated.release() }
        let cache = PreviewCache(count: 2) { index, tier in
            if tier == .full { _ = try gated.decode(index, tier) }
            return PreviewCache.Preview(image: bitmap(rows: tier == .full ? 2 : 1), pixels: CGSize(width: 5, height: 2))
        }
        await cache.select(0)
        _ = try await cache.image(at: 0)
        let focus = Task { try await cache.fullResolution(at: 0) }
        try await eventually { gated.calls == [0] }
        await cache.select(1)
        await #expect(throws: CancellationError.self) { try await focus.value }
        #expect(try await cache.fullResolution(at: 1).height == 2)
        await cache.cancel()
    }

    @Test func releasingAndRefocusingReusesAnInFlightDecode() async throws {
        let full = Decoder(blocked: [0])
        defer { full.release() }
        let cache = PreviewCache(count: 1) { index, tier in
            if tier == .full { _ = try full.decode(index, tier) }
            return PreviewCache.Preview(image: bitmap(rows: tier == .full ? 2 : 1), pixels: CGSize(width: 5, height: 2))
        }
        await cache.select(0)
        let preview = try await cache.image(at: 0)
        let first = Task { try await cache.fullResolution(at: 0) }
        try await eventually { full.calls == [0] }
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        let second = Task { try await cache.fullResolution(at: 0) }
        full.release()
        #expect(try await second.value.height == 2)
        #expect(full.calls == [0])
        #expect(try await cache.image(at: 0).image === preview.image)
    }

    @Test func failedUpgradePreservesBrowseAndAllowsRetry() async throws {
        let full = Decoder()
        let cache = PreviewCache(count: 1) { index, tier in
            if tier == .full {
                _ = try full.decode(index, tier)
                if full.calls.count == 1 { throw DecodeError.unreadable }
            }
            return PreviewCache.Preview(image: bitmap(rows: tier == .full ? 2 : 1), pixels: CGSize(width: 5, height: 2))
        }
        await cache.select(0)
        let preview = try await cache.image(at: 0)
        await #expect(throws: DecodeError.unreadable) { try await cache.fullResolution(at: 0) }
        #expect(try await cache.image(at: 0).image === preview.image)
        #expect(try await cache.fullResolution(at: 0).height == 2)
    }

    @Test func oversizedNativeDeliverySurvivesInvalidSelectionUntilRetirement() async throws {
        let cache = PreviewCache(count: 1, budget: 0) { _, tier in
            guard tier == .browse else { throw DecodeError.unreadable }
            return PreviewCache.Preview(image: bitmap(), pixels: CGSize(width: 5, height: 1))
        }
        await cache.select(0)
        let frame = try await cache.image(at: 0)
        #expect(await cache.select(-1) == nil)
        #expect(await cache.select(Int.max) == nil)
        #expect(try await cache.fullResolution(at: 0) === frame.image)
        #expect(await cache.peakBytes == 0)
        await cache.cancel()
        await #expect(throws: CancellationError.self) { try await cache.image(at: 0) }
        await #expect(throws: CancellationError.self) { try await cache.fullResolution(at: 0) }
        #expect(frame.image.width == 5)
    }

    @Test func nativeBrowseDoesNotDecodeTwice() async throws {
        let cache = PreviewCache(count: 1) { _, tier in
            guard tier == .browse else { throw DecodeError.unreadable }
            return PreviewCache.Preview(image: bitmap(), pixels: CGSize(width: 5, height: 1))
        }
        await cache.select(0)
        let preview = try await cache.image(at: 0)
        #expect(try await cache.fullResolution(at: 0) === preview.image)
    }
}
