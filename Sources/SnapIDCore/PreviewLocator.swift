import Foundation
import ImageIO

public enum PreviewLocator {
    /// File-relative ranges, largest first. The caller checks the JPEG data and dimensions.
    public static func candidates(in header: Data, fileSize: Int) -> [Range<Int>] {
        guard fileSize >= 8, let tiff = TIFF(header.prefix(min(fileSize, header.count))) else { return [] }
        var pending = [tiff.firstIFD]
        var visited = Set<Int>()
        var ranges = Set<Range<Int>>()

        // Overlapping IFDs and reused pointer arrays can multiply work even without cycles.
        // Allow one full 512 KiB header's worth of directory and pointer data.
        var budget = 512 * 1024
        while let offset = pending.popLast() {
            guard visited.insert(offset).inserted, let directory = tiff.directory(at: offset),
                  directory.size <= budget else { continue }
            budget -= directory.size
            if directory.next != 0 { pending.append(directory.next) }

            var start: Int?
            var length: Int?
            for entry in directory.entries {
                let type = tiff.u16(entry + 2)
                let count = tiff.u32(entry + 4)
                let value = tiff.u32(entry + 8)
                switch tiff.u16(entry) {
                case 0x0201 where type == 4 && count == 1:
                    start = value
                case 0x0202 where type == 4 && count == 1:
                    length = value
                case 0x014A where type == 4 || type == 13: // SubIFDs, LONG or IFD
                    if count == 1 {
                        pending.append(value)
                    } else if count > 1, count * 4 <= budget, value >= 8,
                              value + count * 4 <= tiff.bytes.count {
                        budget -= count * 4
                        for i in 0..<count { pending.append(tiff.u32(value + 4 * i)) }
                    }
                default:
                    break
                }
            }
            if let start, let length, start >= 8, length > 0, start + length <= fileSize {
                ranges.insert(start..<(start + length))
            }
        }
        return ranges.sorted {
            $0.count == $1.count ? $0.lowerBound < $1.lowerBound : $0.count > $1.count
        }
    }

    public static func metadata(in header: Data) -> (captureDate: Date?, orientation: CGImagePropertyOrientation) {
        guard let tiff = TIFF(header), let root = tiff.directory(at: tiff.firstIFD) else { return (nil, .up) }
        var orientation: CGImagePropertyOrientation = .up
        var exifOffset: Int?
        var fallback: Int?
        for entry in root.entries {
            switch tiff.u16(entry) {
            case 0x0112 where tiff.u16(entry + 2) == 3 && tiff.u32(entry + 4) == 1:
                orientation = CGImagePropertyOrientation(rawValue: UInt32(tiff.u16(entry + 8))) ?? .up
            case 0x8769 where tiff.u16(entry + 2) == 4 && tiff.u32(entry + 4) == 1:
                exifOffset = tiff.u32(entry + 8)
            case 0x0132:
                fallback = entry
            default:
                break
            }
        }
        if let exifOffset, let exif = tiff.directory(at: exifOffset),
           let original = exif.entries.first(where: { tiff.u16($0) == 0x9003 }),
           let date = tiff.date(at: original) {
            return (date, orientation)
        }
        return (fallback.flatMap { tiff.date(at: $0) }, orientation)
    }
}

private struct TIFF {
    let bytes: Data
    let littleEndian: Bool
    var firstIFD: Int { u32(4) }

    init?(_ header: Data) {
        guard header.count >= 8 else { return nil }
        bytes = header
        switch header.prefix(2) {
        case Data([0x49, 0x49]): littleEndian = true
        case Data([0x4D, 0x4D]): littleEndian = false
        default: return nil
        }
        guard u16(2) == 42 else { return nil }
    }

    func u16(_ offset: Int) -> Int {
        let index = bytes.startIndex + offset
        let a = Int(bytes[index]), b = Int(bytes[index + 1])
        return littleEndian ? a | b << 8 : a << 8 | b
    }

    func u32(_ offset: Int) -> Int {
        let a = u16(offset), b = u16(offset + 2)
        return littleEndian ? a | b << 16 : a << 16 | b
    }

    func directory(at offset: Int) -> (entries: StrideTo<Int>, next: Int, size: Int)? {
        guard offset >= 8, offset + 2 <= bytes.count else { return nil }
        let first = offset + 2
        let end = first + 12 * u16(offset)
        guard end + 4 <= bytes.count else { return nil }
        return (stride(from: first, to: end, by: 12), u32(end), end + 4 - offset)
    }

    // Encode the camera's wall time in UTC so ordering is independent of the Mac's time zone.
    private static let timestamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter
    }()

    func date(at entry: Int) -> Date? {
        guard u16(entry + 2) == 2, u32(entry + 4) == 20 else { return nil }
        let offset = u32(entry + 8)
        guard offset >= 8, offset + 20 <= bytes.count else { return nil }
        let start = bytes.startIndex + offset
        guard bytes[start + 19] == 0,
              let text = String(data: bytes[start..<(start + 19)], encoding: .ascii),
              let date = Self.timestamp.date(from: text), Self.timestamp.string(from: date) == text else { return nil }
        return date
    }
}
