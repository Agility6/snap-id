import CSnapIDRust
import Foundation

public enum SidecarReader {
    public enum ReadError: Error {
        case unsupportedDTD, invalidRating, invalidFlag, malformed, unsupportedPacket
    }

    public static func rating(in data: Data) throws -> Rating? {
        try XMPPacket(data).rating
    }
}

struct XMPPacket {
    static let rdf = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
    static let xmp = "http://ns.adobe.com/xap/1.0/"
    static let dm = "http://ns.adobe.com/xmp/1.0/DynamicMedia/"
    static let limit = 8 * 1024 * 1024

    let rating: Rating?
    let flag: Flag
    var cull: Cull { Cull(rating: rating ?? .none, flag: flag) }

    init(_ data: Data) throws {
        let result = data.withUnsafeBytes { bytes in
            sid_xmp_parse(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
        }
        try Self.check(result.status)
        rating = Rating(rawValue: Int(result.rating))
        guard result.rating == -1 || rating != nil else { throw SidecarReader.ReadError.invalidRating }
        switch result.flag {
        case -1: flag = .reject
        case 0: flag = .none
        case 1: flag = .pick
        default: throw SidecarReader.ReadError.invalidFlag
        }
    }

    static func check(_ status: Int32) throws {
        if status != SID_XMP_OK { throw readError(status) }
    }

    static func readError(_ status: Int32) -> SidecarReader.ReadError {
        switch Int(status) {
        case SID_XMP_DTD: .unsupportedDTD
        case SID_XMP_RATING: .invalidRating
        case SID_XMP_FLAG: .invalidFlag
        case SID_XMP_MALFORMED: .malformed
        default: .unsupportedPacket
        }
    }
}
