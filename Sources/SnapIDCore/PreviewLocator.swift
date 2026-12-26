import CSnapIDRust
import Foundation
import ImageIO

public enum PreviewLocator {
    private static let headerLimit = 512 * 1024

    /// File-relative ranges, largest first. The caller checks the JPEG data and dimensions.
    public static func candidates(in header: Data, fileSize: Int) -> [Range<Int>] {
        guard fileSize >= 8 else { return [] }
        let result = header.withUnsafeBytes { bytes in
            sid_nef_candidates(bytes.bindMemory(to: UInt8.self).baseAddress,
                               min(bytes.count, headerLimit), UInt64(fileSize))
        }
        defer { sid_nef_candidates_free(result) }
        // Each candidate consumes at least a directory with two 12-byte entries.
        guard let data = result.data, (1...(headerLimit / 30)).contains(result.count) else { return [] }
        return UnsafeBufferPointer(start: data, count: result.count).compactMap { candidate in
            let start = Int(candidate.start), length = Int(candidate.length)
            guard start >= 8, length > 0, start <= fileSize - length else { return nil }
            return start..<(start + length)
        }
    }

    public static func metadata(in header: Data) -> (captureDate: Date?, orientation: CGImagePropertyOrientation) {
        let result = header.withUnsafeBytes { bytes in
            sid_nef_metadata(bytes.bindMemory(to: UInt8.self).baseAddress, min(bytes.count, headerLimit))
        }
        let date = result.has_date == 1 ? Date(timeIntervalSince1970: Double(result.seconds)) : nil
        return (date, CGImagePropertyOrientation(rawValue: result.orientation) ?? .up)
    }
}
