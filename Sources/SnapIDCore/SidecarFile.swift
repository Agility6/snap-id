import CSnapIDRust
import Foundation

extension SidecarWriter {
    @discardableResult
    public static func save(_ photo: Photo, from expected: Cull, to target: Cull) throws -> Bool {
        guard photo.sidecarState != .blocked else { throw Failure.unsafeFile }
        return try SidecarFile.path(photo.id.rawURL) { raw in
            try SidecarFile.path(photo.sidecarURL) { xmp in
                try SidecarFile.check(sid_save_write(raw, xmp, photo.sidecarState == .existing ? 1 : 0,
                                                     SidSaveCull(expected), SidSaveCull(target))) == 2
            }
        }
    }
}

enum SidecarFile {
    fileprivate static func check(_ status: Int32) throws -> Int32 {
        switch status {
        case 1, 2: return status
        case -1: throw SidecarWriter.Failure.unsafeFile
        case -2: throw SidecarWriter.Failure.changed
        case -3: throw SidecarWriter.Failure.invalidPacket
        case -4: throw CocoaError(.fileReadUnknown)
        default: throw CocoaError(.fileWriteUnknown)
        }
    }

    fileprivate static func path<T>(_ url: URL, _ body: (SidSaveBytes) throws -> T) throws -> T {
        guard url.isFileURL else { throw SidecarWriter.Failure.unsafeFile }
        return try Data(url.path.utf8).borrow(body)
    }

    static func read(_ url: URL) throws -> Data? {
        try path(url) { path in
            var data = SidSaveBytes()
            guard try check(sid_save_read(path, &data)) == 2 else { return nil }
            defer { sid_save_free(data) }
            guard let ptr = data.ptr else { throw CocoaError(.fileReadUnknown) }
            return Data(bytes: ptr, count: data.len)
        }
    }

    static func replace(_ url: URL, original: Data?, with output: Data) throws {
        try path(url) { path in
            try (original ?? Data()).borrow { before in
                try output.borrow { after in
                    _ = try check(sid_save_replace(path, original == nil ? 0 : 1, before, after))
                }
            }
        }
    }
}

private extension Data {
    func borrow<T>(_ body: (SidSaveBytes) throws -> T) rethrows -> T {
        try withUnsafeBytes { bytes in
            try body(SidSaveBytes(ptr: bytes.bindMemory(to: UInt8.self).baseAddress, len: bytes.count))
        }
    }
}
