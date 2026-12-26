import CSnapIDRust
import Foundation
import Observation

@MainActor @Observable
public final class SaveQueue {
    public typealias Write = @Sendable (Photo, Cull, Cull) throws -> Void
    private let write: Write
    private let queue = sid_save_new()
    @ObservationIgnored private var serial: UInt64 = 0
    @ObservationIgnored private var ids: [PhotoID: UInt64] = [:]
    @ObservationIgnored private var photos: [UInt64: Photo] = [:]
    @ObservationIgnored private var worker: Task<Bool, Never>?
    public private(set) var errors: [PhotoID: String] = [:]
    public private(set) var saving = false

    public init(write: @escaping Write = { photo, before, after in
        try SidecarWriter.save(photo, from: before, to: after)
    }) {
        self.write = write
    }

    deinit { sid_save_drop(queue) }

    public func enqueue(_ photo: Photo, from before: Cull, to after: Cull) {
        serial += 1
        let id = ids[photo.id] ?? serial
        guard sid_save_enqueue(queue, id, SidSaveCull(before), SidSaveCull(after)) else {
            errors[photo.id] = "无法加入保存队列。"
            return
        }
        ids[photo.id] = id
        photos[id] = photo
        errors[photo.id] = nil
        start()
    }

    private func release(_ id: UInt64) {
        if let photo = photos.removeValue(forKey: id) { ids[photo.id] = nil }
    }

    private func start() {
        guard worker == nil else { return }
        saving = true
        worker = Task {
            defer { worker = nil; saving = false }
            while true {
                let step = sid_save_next(queue)
                switch Int(step.kind) {
                case SID_SAVE_DRAINED: return true
                case SID_SAVE_WAIT: try? await Task.sleep(nanoseconds: step.wait_ns)
                case SID_SAVE_SUBMIT:
                    let id = step.id
                    guard let photo = photos[id], let before = step.before.value,
                          let after = step.after.value else { return queueError() }
                    let message = await Task.detached(priority: .utility) { [write] () -> String? in
                        do { try write(photo, before, after); return nil }
                        catch { return error.localizedDescription }
                    }.value
                    switch Int(sid_save_finish(queue, id, message == nil)) {
                    case SID_SAVE_RELEASE: release(id)
                    case SID_SAVE_SUPERSEDED: continue
                    case SID_SAVE_RETAIN_FOR_RETRY: errors[photo.id] = message
                    default: return queueError()
                    }
                case SID_SAVE_SKIP: release(step.id)
                case SID_SAVE_FAILED: return false
                default: return queueError()
                }
            }
        }
    }

    private func queueError() -> Bool {
        for id in ids.keys { errors[id] = "保存队列出错。" }
        return false
    }

    public func flush() async -> Bool {
        var drained = true
        while let worker { drained = await worker.value }
        return drained && errors.isEmpty
    }

    public func retry() {
        guard sid_save_retry(queue) else { return }
        errors.removeAll()
        start()
    }

    public func discardFailures() {
        sid_save_discard(queue)
        for key in errors.keys {
            if let id = ids[key] { release(id) }
        }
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
