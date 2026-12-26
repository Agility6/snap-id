import CSnapIDRust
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
        let flag: Int8 = switch target.flag {
        case .reject: -1
        case .none: 0
        case .pick: 1
        }
        let result = data.withUnsafeBytes { bytes in
            sid_xmp_patch(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count,
                          UInt8(target.rating.rawValue), flag)
        }
        defer { sid_xmp_free(result.bytes, result.len) }
        try XMPPacket.check(result.status)
        guard let bytes = result.bytes, (1...XMPPacket.limit).contains(result.len) else {
            throw Failure.invalidPacket
        }
        return Data(bytes: bytes, count: result.len)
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
