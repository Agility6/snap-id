import AppKit
import Observation
import SnapIDCore
import os

@MainActor @Observable
final class Browser {
    struct Frame {
        let photo: Photo
        let preview: PreviewCache.Preview
        let cache: PreviewCache
        let index: Int
        let requested: TimeInterval
        let hit: Bool
    }

    @ObservationIgnored private var selection: Session?
    private(set) var session: Session?
    @ObservationIgnored weak var canvas: PhotoCanvasView.Canvas?
    private(set) var frame: Frame? {
        didSet {
            canvas?.show(frame)
            if let opened, frame != nil, canvas?.window != nil {
                trace("first_frame_ms=\((ProcessInfo.processInfo.systemUptime - opened) * 1000)")
                self.opened = nil
            }
        }
    }
    private(set) var scanning = false
    private(set) var message: String?
    private(set) var issueCount = 0
    private(set) var subfolders: [URL] = []
    private(set) var parentFolder: URL?
    var showsFilmstrip = true
    let saves = SaveQueue()
    private var switchingFolder = false
    private var quitting = false
    @ObservationIgnored private var cache: PreviewCache?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var request: Task<Void, Never>?
    @ObservationIgnored private var autoplay: Task<Void, Never>?
    @ObservationIgnored private var pixels = 3024
    private static let log = OSLog(subsystem: "app.snapid.SnapID", category: .pointsOfInterest)

    @ObservationIgnored private let replayMode = ProcessInfo.processInfo.environment["SNAPID_AUTOPLAY"]
    @ObservationIgnored private var opened: TimeInterval?
    @ObservationIgnored private var replayFolder: URL?
    @ObservationIgnored private var keyStart: TimeInterval?
    @ObservationIgnored private var expectedCull: Cull?

    private func trace(_ message: String) {
        FileHandle.standardOutput.write(Data((message + "\n").utf8))
    }

    var canEdit: Bool {
        guard let frame, !switchingFolder, !quitting else { return false }
        return frame.photo.sidecarState != .blocked && frame.photo.id == selection?.currentPhoto?.id
    }

    func finishSaving() async -> Bool {
        quitting = true
        let saved = await saves.flush()
        if saved, let keyStart, replayFolder != nil {
            trace("drain_ms=\((ProcessInfo.processInfo.systemUptime - keyStart) * 1000)")
        }
        if !saved { quitting = false }
        return saved
    }

    func discardAndReload() {
        guard !saves.saving, let folder = session?.folder else { return }
        saves.discardFailures()
        open(folder, parent: parentFolder)
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "打开文件夹"
        panel.directoryURL = session?.folder
        if panel.runModal() == .OK, let folder = panel.url { open(folder) }
    }

    func open(_ folder: URL, parent: URL? = nil) {
        guard !switchingFolder, !quitting else { return }
        if saves.saving || !saves.errors.isEmpty {
            switchingFolder = true
            Task {
                let saved = await saves.flush()
                switchingFolder = false
                if saved { open(folder, parent: parent) }
            }
            return
        }
        let target: URL
        if replayMode == "save-fixture" {
            guard replayFolder == nil, folder.path == "/SNAPID-SYNTHETIC-ONLY" else { exit(2) }
            do { target = try makeReplayFolder() } catch { trace("fixture failed \(error)"); exit(2) }
            replayFolder = target
        } else { target = folder }
        if replayMode != nil { opened = ProcessInfo.processInfo.systemUptime }
        parentFolder = parent
        subfolders = []
        scanTask?.cancel()
        autoplay?.cancel()
        autoplay = nil
        closeCache()
        selection = nil
        session = nil
        frame = nil
        message = nil
        issueCount = 0
        scanning = true
        scanTask = Task {
            let work = Task.detached(priority: .userInitiated) { try FolderScanner.scan(target) }
            defer { if !Task.isCancelled { scanning = false } }
            do {
                let result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                guard !Task.isCancelled else { return }
                selection = result.session
                session = result.session
                issueCount = result.issues.count
                subfolders = result.subfolders
                guard !result.session.photos.isEmpty else {
                    if !subfolders.isEmpty { return }
                    message = issueCount == 0 ? "此文件夹没有 NEF 照片，请选择包含原片的子文件夹。" : "无法读取此文件夹中的照片。"
                    return
                }
                resetCache()
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }

    func resize(longEdge: CGFloat) {
        guard longEdge > 0 else { return }
        let target = longEdge > 3024 ? 6048 : (longEdge > 1512 ? 3024 : 1512)
        guard target != pixels else { return }
        pixels = target
        if session?.cursor != nil { resetCache() }
    }

    private func closeCache() {
        request?.cancel()
        if let previous = cache { Task { await previous.cancel() } }
        cache = nil
    }

    private func resetCache() {
        guard let session else { return }
        closeCache()
        cache = .browse(photos: session.photos, targetPixels: pixels)
        loadCurrent()
    }

    func navigate(_ action: SnapIDCore.Action) {
        let start = ProcessInfo.processInfo.systemUptime
        guard let selection, !quitting, !switchingFolder else { return }
        switch action {
        case .setRating, .setFlag:
            guard canEdit else { return }
        case .toggleAutoAdvance:
            self.selection = reduce(selection, action).0
            if let session { self.session = reduce(session, action).0 }
            return
        default: break
        }
        let (next, effects) = reduce(selection, action)
        self.selection = next
        for effect in effects {
            switch effect {
            case let .persist(id, cull):
                guard let frame, frame.photo.id == id else { return }
                session = reduce(next, .select(frame.index)).0
                saves.enqueue(frame.photo, from: selection.culls[id] ?? Cull(), to: cull)
                os_signpost(.event, log: Self.log, name: "Cull updated", "index=%d elapsed_ms=%.3f",
                            frame.index, (ProcessInfo.processInfo.systemUptime - start) * 1000)
            case .prefetch:
                loadCurrent(start: start)
            }
        }
    }

    private func loadCurrent(start: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard let cache, let selection, let index = selection.cursor, let photo = selection.currentPhoto else { return }
        request?.cancel()
        if message != nil { message = nil }
        os_signpost(.event, log: Self.log, name: "Select", "index=%d", index)
        request = Task {
            guard !Task.isCancelled else { return }
            do {
                let cached = await cache.select(index)
                let image: PreviewCache.Preview
                if let cached { image = cached } else { image = try await cache.image(at: index) }
                guard !Task.isCancelled else { return }
                frame = Frame(photo: photo, preview: image, cache: cache, index: index, requested: start, hit: cached != nil)
                session = self.selection
                if index == 0 && autoplay == nil { startReplayIfRequested() }
            } catch {
                guard !Task.isCancelled else { return }
                frame = nil
                session = self.selection
                message = "无法读取 \(photo.id.rawURL.lastPathComponent) 的内嵌预览。请切换到下一张。"
            }
        }
    }

    private func replayFocus(count: Int) async throws {
        try await Task.sleep(for: .seconds(2))
        guard let window = canvas?.window else { return }
        func space(_ type: NSEvent.EventType, repeatKey: Bool = false) {
            if let key = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: repeatKey, keyCode: 49) {
                window.sendEvent(key)
            }
        }
        for index in 0..<count {
            guard frame?.index == index else { return }
            space(.keyDown)
            try await Task.sleep(for: .milliseconds(100))
            space(.keyDown, repeatKey: true)
            try await Task.sleep(for: count == 1 ? .seconds(2) : .milliseconds(60))
            space(.keyUp)
            if index + 1 < count {
                navigate(.next)
                try await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func startReplayIfRequested() {
        let mode = replayMode
        if let replayFolder {
            autoplay = Task {
                do { try await replaySaves(in: replayFolder) }
                catch { trace("replay failed \(error)"); exit(2) }
            }
            return
        }
        if mode == "focus", let count = session?.photos.count {
            autoplay = Task { try? await replayFocus(count: min(count, 40)) }
            return
        }
        guard mode == "right@30hz" else { return }
        autoplay = Task {
            if let screen = NSScreen.screens.first(where: { $0.maximumFramesPerSecond == 120 }),
               let window = canvas?.window, window.screen != screen {
                let size = window.frame.size
                window.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX - size.width / 2,
                                              y: screen.visibleFrame.midY - size.height / 2))
            }
            let clock = ContinuousClock()
            var deadline = clock.now.advanced(by: .seconds(2))
            for step in 1...300 {
                do { try await clock.sleep(until: deadline) }
                catch { return }
                guard let window = canvas?.window,
                      let key = NSEvent.keyEvent(with: .keyDown, location: .zero,
                        modifierFlags: [.numericPad, .function], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil,
                        characters: "\u{F703}", charactersIgnoringModifiers: "\u{F703}",
                        isARepeat: step > 1, keyCode: 124) else { return }
                window.sendEvent(key)
                deadline = max(deadline + .nanoseconds(33_333_333), clock.now + .milliseconds(1))
            }
        }
    }
}


// scripts/equivalence.py supplies independent synthetic files in a private cwd.
// Never replay edits in SNAPID_FOLDER or reuse an existing destination.
extension Browser {
    private func makeReplayFolder() throws -> URL {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let folder = root.appendingPathComponent("album", isDirectory: true)
        guard mkdir(folder.path, 0o700) == 0 else { throw CocoaError(.fileWriteFileExists) }
        for i in 0..<10 {
            for ext in i.isMultiple(of: 2) ? ["NEF", "xmp"] : ["NEF"] {
                let name = "frame-\(i).\(ext)"
                let data = try Data(contentsOf: root.appendingPathComponent(name))
                try data.write(to: folder.appendingPathComponent(name), options: .withoutOverwriting)
            }
        }
        return folder
    }

    func ratingUpdated(_ cull: Cull) {
        guard let expectedCull, expectedCull == cull, let keyStart, let frame else { return }
        let elapsed = (ProcessInfo.processInfo.systemUptime - keyStart) * 1000
        trace("edit=\(frame.index) key=\(cull.flag == .reject ? "X" : "4") rating_ms=\(elapsed)")
        self.expectedCull = nil
    }

    private func replaySaves(in folder: URL) async throws {
        try await Task.sleep(for: .milliseconds(500))
        guard let window = canvas?.window, session?.photos.count == 10, issueCount == 0 else { exit(2) }
        func key(_ value: String, _ code: UInt16) {
            let now = ProcessInfo.processInfo.systemUptime
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: code == 124 ? [.numericPad, .function] : [], timestamp: now,
                windowNumber: window.windowNumber, context: nil, characters: value,
                charactersIgnoringModifiers: value, isARepeat: false, keyCode: code) else { exit(2) }
            if code != 124 { keyStart = now }
            window.sendEvent(event)
        }
        for i in 0..<10 {
            while frame?.index != i { try await Task.sleep(for: .milliseconds(1)) }
            try await Task.sleep(for: .milliseconds(60))
            guard let frame, canEdit, session?.folder == folder,
                  frame.photo.id.rawURL == folder.appendingPathComponent("frame-\(i).NEF"),
                  frame.photo.sidecarURL == folder.appendingPathComponent("frame-\(i).xmp"),
                  frame.photo.sidecarState == (i.isMultiple(of: 2) ? .existing : .missing),
                  let contents = canvas?.layer?.sublayers?.first?.contents,
                  contents as AnyObject === frame.preview.image else { exit(2) }
            // Sample the actual layer image in sRGB, independent of the cache key.
            let bitmap = NSBitmapImageRep(cgImage: frame.preview.image)
            guard let color = bitmap.colorAt(x: 10, y: 10)?.usingColorSpace(.sRGB) else { exit(2) }
            trace("frame=\(i) red=\(Int((color.redComponent * 255).rounded()))")
            expectedCull = Cull(rating: .four, flag: i.isMultiple(of: 2) ? .pick : .none)
            key("4", 21)
            while expectedCull != nil { try await Task.sleep(for: .milliseconds(1)) }
            try await Task.sleep(for: .milliseconds(20))
            guard canEdit, self.frame?.photo.id == frame.photo.id else { exit(2) }
            expectedCull = Cull(rating: .four, flag: .reject)
            key("x", 7)
            if i == 9 { NSApp.terminate(nil); return }
            while expectedCull != nil { try await Task.sleep(for: .milliseconds(1)) }
            try await Task.sleep(for: .milliseconds(20))
            key("\u{F703}", 124)
        }
    }
}
