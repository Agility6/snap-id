import Foundation
import ImageIO
import SnapIDCore
import Testing
import UniformTypeIdentifiers

private func jpeg(width: Int) throws -> Data {
    let context = try #require(CGContext(data: nil, width: width, height: width / 2, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let image = try #require(context.makeImage())
    let output = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    try #require(CGImageDestinationFinalize(destination))
    return output as Data
}

private func withPreviews(_ first: Data, _ second: Data, run: (PreviewReader) throws -> Void) throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".NEF")
    var tiff = TIFFFixture(size: 68)
    tiff.ifd(8, [(0x201, 4, 1, 68), (0x202, 4, 1, UInt32(first.count))], next: 38)
    tiff.ifd(38, [(0x201, 4, 1, UInt32(68 + first.count)), (0x202, 4, 1, UInt32(second.count))])
    tiff.data.append(first)
    tiff.data.append(second)
    try tiff.data.write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    try run(PreviewReader(url))
}

@Test func selectsByPixelsInsteadOfCompressedLengthAndDecodesTheSelectedBytes() throws {
    let large = try jpeg(width: 2048)
    var medium = try jpeg(width: 1024)
    medium.append(Data(count: large.count))
    try withPreviews(medium, large) { reader in
        let result = try reader.read()
        #expect(result.bytes == large)
        #expect(result.range.lowerBound == 68 + medium.count)
        let decoded = try result.decode()
        #expect(decoded.width == 2048)
        #expect(decoded.height == 1024)
    }
}

@Test func rejectsThumbnailOnlyAndNonJPEGData() throws {
    try withPreviews(jpeg(width: 160), Data([0, 1, 2, 3])) { reader in
        #expect(throws: PreviewReader.Failure.noUsableJPEG) { try reader.read() }
    }
}

@Test func browseUsesTheSmallestPowerOfTwoTierThatCoversTheCanvas() throws {
    try withPreviews(jpeg(width: 2048), jpeg(width: 1024)) { reader in
        let original = try reader.read()
        #expect(try original.browse(targetPixels: 1025).width == 2048)
        #expect(try original.browse(targetPixels: 1024).width == 1024)
        #expect(try original.browse(targetPixels: 420).width == 512)
        #expect(try original.browse(targetPixels: 4096).width == 2048)
        let thumbnail = try reader.read(forThumbnail: true)
        #expect(thumbnail.width == 1024)
        #expect(try thumbnail.decode(maxPixelSize: 192).width == 192)
    }
}
