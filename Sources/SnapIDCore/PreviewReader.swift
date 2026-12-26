import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct PreviewReader {
    public enum Failure: Error {
        case noCandidates, previewTooLarge, noUsableJPEG, decodeFailed
    }

    public struct JPEG {
        public let bytes: Data
        public let width: Int
        public let height: Int
        public let range: Range<Int>

        public func decode() throws -> CGImage {
            try decode(maxPixelSize: max(width, height))
        }

        public func browse(targetPixels: Int) throws -> CGImage {
            var size = max(width, height)
            while size / 2 >= max(1, targetPixels) { size /= 2 }
            return try decode(maxPixelSize: size)
        }

        public func decode(maxPixelSize: Int) throws -> CGImage {
            let size = min(maxPixelSize, max(width, height))
            guard size > 0, let source = CGImageSourceCreateWithData(bytes as CFData, nil) else {
                throw Failure.decodeFailed
            }
            let decoded: CGImage?
            if size == max(width, height) {
                decoded = CGImageSourceCreateImageAtIndex(source, 0, [
                    kCGImageSourceShouldCacheImmediately: true
                ] as CFDictionary)
            } else {
                decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: size,
                    kCGImageSourceShouldCacheImmediately: true
                ] as CFDictionary)
            }
            guard let image = decoded, CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
                  max(image.width, image.height) == size else { throw Failure.decodeFailed }
            return image
        }
    }

    private let file: FileHandle
    private let ranges: [Range<Int>]

    public init(_ url: URL) throws {
        file = try FileHandle(forReadingFrom: url)
        let size = try file.seekToEnd()
        try file.seek(toOffset: 0)
        guard let length = Int(exactly: size),
              let header = try file.read(upToCount: 512 * 1024) else { throw Failure.noCandidates }
        ranges = PreviewLocator.candidates(in: header, fileSize: length)
        guard !ranges.isEmpty else { throw Failure.noCandidates }
    }

    public func read(forThumbnail: Bool = false) throws -> JPEG {
        var best: JPEG?
        var remaining = 64 * 1024 * 1024
        for range in ranges {
            guard range.count <= remaining else { throw Failure.previewTooLarge }
            remaining -= range.count
            try file.seek(toOffset: UInt64(range.lowerBound))
            guard let data = try file.read(upToCount: range.count), data.count == range.count,
                  data.starts(with: [0xff, 0xd8, 0xff]),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
                  let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = info[kCGImagePropertyPixelWidth] as? Int,
                  let height = info[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0, max(width, height) >= 1024,
                  width <= 120_000_000 / height else { continue }
            if let best {
                let pixels = width * height
                let previous = best.width * best.height
                if forThumbnail ? pixels >= previous : pixels <= previous { continue }
            }
            best = JPEG(bytes: data, width: width, height: height, range: range)
        }
        guard let best else { throw Failure.noUsableJPEG }
        return best
    }
}
