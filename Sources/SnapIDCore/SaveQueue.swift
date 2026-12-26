import CSnapIDRust
import Foundation
import Observation

@MainActor @Observable
public final class SaveQueue {
    private struct Change: Sendable {
        let photo: Photo
        var before: Cull
        var after: Cull
    }
    public typealias Write = @Sendable (Photo, Cull, Cull) throws -> Void
    private let write: Write
    @ObservationIgnored private var pending: [PhotoID: Change] = [:]
    @ObservationIgnored private var failed: [PhotoID: Change] = [:]
    @ObservationIgnored private var worker: Task<Void, Never>?
    public private(set) var errors: [PhotoID: String] = [:]
    public private(set) var saving = false

    public init(write: @escaping Write = { photo, before, after in
        try SidecarWriter.save(photo, from: before, to: after)
    }) {
        self.write = write
    }

    public func enqueue(_ photo: Photo, from before: Cull, to after: Cull) {
        let id = photo.id
        let previous = pending[id] ?? failed.removeValue(forKey: id)
        errors[id] = nil
        pending[id] = Change(photo: photo, before: previous?.before ?? before, after: after)
        guard worker == nil else { return }
        saving = true
        worker = Task {
            try? await Task.sleep(for: .milliseconds(60))
            while let (id, change) = pending.first {
                pending[id] = nil
                if change.before == change.after { continue }
                let result = await Task.detached(priority: .utility) { [write] in
                    Result { try write(change.photo, change.before, change.after) }
                }.value
                if case let .failure(error) = result {
                    if pending[id] != nil {
                        // The next edit must compare against the last successful write, not the failed one.
                        pending[id]?.before = change.before
                    } else {
                        failed[id] = change
                        errors[id] = error.localizedDescription
                    }
                }
            }
            worker = nil
            saving = false
        }
    }

    public func flush() async -> Bool {
        while let worker { await worker.value }
        return errors.isEmpty
    }

    public func retry() {
        for change in failed.values {
            enqueue(change.photo, from: change.before, to: change.after)
        }
    }

    public func discardFailures() {
        failed.removeAll()
        errors.removeAll()
    }
}

extension SidSaveCull {
    init(_ cull: Cull) {
        let flag: Int8 = switch cull.flag { case .none: 0; case .pick: 1; case .reject: -1 }
        self.init(rating: UInt8(cull.rating.rawValue), flag: flag)
    }

    var value: Cull? {
        guard let rating = Rating(rawValue: Int(rating)), (-1...1).contains(flag) else { return nil }
        return Cull(rating: rating, flag: flag == 0 ? .none : flag == 1 ? .pick : .reject)
    }
}
