import Foundation
import Testing
@testable import SnapIDCore

@MainActor
struct SaveQueueBridgeTests {
    private func fixture(_ folder: String) -> Photo {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(folder)
        return Photo(id: PhotoID(rawURL: root.appendingPathComponent("a.NEF")),
                     sidecarURL: root.appendingPathComponent("a.xmp"), captureDate: nil, orientation: .up)
    }

    @Test func failedInFlightEditUsesConfirmedValueForNextWrite() async {
        let photo = fixture("first")
        let gate = DispatchSemaphore(value: 0)
        let (events, sink) = AsyncStream<Cull>.makeStream()
        let queue = SaveQueue { item, before, after in
            #expect(!Thread.isMainThread)
            #expect(item.id == photo.id)
            #expect(before == Cull())
            sink.yield(after)
            if after.rating == .one {
                #expect(gate.wait(timeout: .now() + 5) == .success)
                throw SidecarWriter.Failure.changed
            }
        }
        var stream = events.makeAsyncIterator()
        let first = Cull(rating: .one)
        let final = Cull(rating: .five, flag: .reject)
        queue.enqueue(photo, from: Cull(), to: first)
        #expect(await stream.next() == first)
        queue.enqueue(photo, from: first, to: final)
        gate.signal()
        #expect(await queue.flush())
        sink.finish()
        #expect(await stream.next() == final)
        #expect(await stream.next() == nil)
        #expect(queue.errors.isEmpty)
    }

    @Test func separatePhotoIDsKeepSeparateFailuresAndDiscardClearsRetry() async {
        let a = fixture("first"), b = fixture("second")
        let queue = SaveQueue { item, _, _ in
            if item.id == a.id { throw SidecarWriter.Failure.unsafeFile }
        }
        queue.enqueue(a, from: Cull(), to: Cull(flag: .pick))
        queue.enqueue(b, from: Cull(), to: Cull(flag: .reject))
        #expect(await !queue.flush())
        #expect(Set(queue.errors.keys) == [a.id])
        queue.discardFailures()
        queue.retry()
        #expect(await queue.flush())
        #expect(queue.errors.isEmpty)
    }
}
