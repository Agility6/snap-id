import Darwin
import Foundation

public enum SidecarWriter {
    public enum Failure: LocalizedError {
        case unsafeFile, changed, invalidPacket
        public var errorDescription: String? {
            switch self {
            case .unsafeFile: "文件不安全或不可写，未修改。"
            case .changed: "XMP 已被其他程序修改或移除，请重新打开相册。"
            case .invalidPacket: "无法无损修改此 XMP。"
            }
        }
    }

    static func patch(_ data: Data, to target: Cull) throws -> Data {
        let packet = try XMPPacket(data)
        if packet.cull == target { return data }
        guard var insertion = packet.insertion else { throw Failure.invalidPacket }
        var additions = ""
        var edits: [(Range<Int>, String)] = []
        func set(_ field: XMPPacket.Field, _ value: String?) {
            if let span = packet.fields[field] {
                if let value { edits.append((span.value, value)) }
                else { edits.append((span.whole, "")) }
            } else if let value {
                let preferred = field == .rating ? "xmp" : "xmpDM"
                var prefix = preferred
                var suffix = 0
                while let bound = insertion.namespaces[prefix], bound != field.namespace {
                    suffix += 1
                    prefix = preferred + String(suffix)
                }
                if insertion.namespaces[prefix] == nil {
                    additions += " xmlns:\(prefix)=\"\(field.namespace)\""
                    insertion.namespaces[prefix] = field.namespace
                }
                additions += " \(prefix):\(field.rawValue)=\"\(value)\""
            }
        }
        if target.rating != packet.cull.rating { set(.rating, String(target.rating.rawValue)) }
        if target.flag != packet.flag {
            switch target.flag {
            case .none: set(.pick, "0"); set(.good, nil)
            case .pick: set(.pick, "1"); set(.good, "True")
            case .reject: set(.pick, "-1"); set(.good, "False")
            }
        }
        if !additions.isEmpty { edits.append((insertion.offset..<insertion.offset, additions)) }
        var output = Data(data)
        for (range, value) in edits.sorted(by: { $0.0.lowerBound > $1.0.lowerBound }) {
            output.replaceSubrange(range, with: value.utf8)
        }
        guard try XMPPacket(output).cull == target else { throw Failure.invalidPacket }
        return output
    }

    private static let blank = Data("""
    <x:xmpmeta xmlns:x="adobe:ns:meta/">
      <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description rdf:about=""/>
      </rdf:RDF>
    </x:xmpmeta>

    """.utf8)

    @discardableResult
    public static func save(_ photo: Photo, from expected: Cull, to target: Cull) throws -> Bool {
        let raw = photo.id.rawURL
        let url = photo.sidecarURL
        var rawInfo = stat()
        guard photo.sidecarState != .blocked, raw.isFileURL, url.isFileURL,
              raw.pathExtension.lowercased() == "nef", url.pathExtension.lowercased() == "xmp",
              raw.deletingPathExtension().standardizedFileURL == url.deletingPathExtension().standardizedFileURL,
              lstat(raw.path, &rawInfo) == 0, rawInfo.st_mode & S_IFMT == S_IFREG
        else { throw Failure.unsafeFile }
        let original = try SidecarFile.read(url)
        if original == nil && (photo.sidecarState == .existing || expected != Cull()) { throw Failure.changed }
        let input = original ?? blank
        let current = try XMPPacket(input).cull
        if current == target { return false }
        guard current == expected else { throw Failure.changed }
        let output = try patch(input, to: target)
        try SidecarFile.replace(url, original: original, with: output)
        return true
    }
}

enum SidecarFile {
    static func read(_ url: URL) throws -> Data? {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size <= XMPPacket.limit else { throw SidecarWriter.Failure.unsafeFile }
        let data = try file.read(upToCount: XMPPacket.limit + 1) ?? Data()
        guard data.count == info.st_size else { throw SidecarWriter.Failure.changed }
        return data
    }

    static func replace(_ url: URL, original: Data?, with output: Data) throws {
        let temp = url.deletingLastPathComponent().appendingPathComponent(".snapid-\(UUID().uuidString).tmp")
        let fd = open(temp.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close(); try? FileManager.default.removeItem(at: temp) }
        try file.write(contentsOf: output)
        if original != nil {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_nlink == 1, info.st_mode & S_IFMT == S_IFREG,
                  info.st_mode & 0o222 != 0, access(url.path, W_OK) == 0,
                  fchmod(fd, info.st_mode & 0o777) == 0 else { throw SidecarWriter.Failure.unsafeFile }
        }
        try file.synchronize()
        try file.close()
        guard try read(url) == original else { throw SidecarWriter.Failure.changed }
        let flags = original == nil ? UInt32(RENAME_EXCL) : 0
        guard renamex_np(temp.path, url.path, flags) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
