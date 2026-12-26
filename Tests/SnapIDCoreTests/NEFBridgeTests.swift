import Foundation
import SnapIDCore
import Testing

@Test(arguments: [true, false])
func nefInlineOrientationAndMissingDate(littleEndian: Bool) {
    var tiff = TIFFFixture(littleEndian: littleEndian)
    for value in UInt32(0)...9 {
        tiff.ifd(8, [(0x112, 3, 1, value), (0x8769, 4, 1, .max)])
        let result = PreviewLocator.metadata(in: tiff.data)
        #expect(result.orientation.rawValue == ((1...8).contains(value) ? value : 1))
        #expect(result.captureDate == nil)
    }
}

@Test func nefCandidateTiesAndFileBoundary() {
    var tiff = TIFFFixture()
    tiff.ifd(8, [(0x201, 4, 1, 160), (0x202, 4, 1, 20)], next: 64)
    tiff.ifd(64, [(0x201, 4, 1, 100), (0x202, 4, 1, 20)], next: 128)
    tiff.ifd(128, [(0x201, 4, 1, 100), (0x202, 4, 1, 20)], next: 8)
    #expect(PreviewLocator.candidates(in: tiff.data, fileSize: 180) == [100..<120, 160..<180])
    #expect(PreviewLocator.candidates(in: tiff.data, fileSize: 120) == [100..<120])
}

@Test func nefCumulativeReadLimitIncludesInvalidPreviews() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".NEF")
    var tiff = TIFFFixture()
    let half: UInt32 = 32 * 1024 * 1024
    tiff.ifd(8, [(0x201, 4, 1, 256), (0x202, 4, 1, half + 1)], next: 64)
    tiff.ifd(64, [(0x201, 4, 1, 257), (0x202, 4, 1, half)])
    try tiff.data.write(to: url, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: url) }
    let file = try FileHandle(forWritingTo: url)
    try file.truncate(atOffset: UInt64(257 + half))
    try file.close()
    let reader = try PreviewReader(url)
    #expect(throws: PreviewReader.Failure.previewTooLarge) { try reader.read() }
}
