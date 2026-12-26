import CSnapIDRust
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
}
