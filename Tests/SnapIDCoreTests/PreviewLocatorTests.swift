import Foundation
import ImageIO
import SnapIDCore
import Testing

@Test(arguments: [true, false])
func locatesJPEGsAcrossSubIFDsAndNextChains(littleEndian: Bool) {
    var tiff = TIFFFixture(littleEndian: littleEndian, size: 512 * 1024)
    tiff.ifd(8, [(0x201, 4, 1, 600_000), (0x202, 4, 1, 100), (0x14A, 4, 2, 64)], next: 144)
    tiff.write(UInt32(96), at: 64)
    tiff.write(UInt32(204_800), at: 68)
    tiff.ifd(96, [(0x201, 4, 1, 700_000), (0x202, 4, 1, 150)])
    tiff.ifd(204_800, [(0x14A, 4, 1, 192)])
    tiff.ifd(144, [(0x201, 4, 1, 800_000), (0x202, 4, 1, 200)], next: 8)
    tiff.ifd(192, [(0x201, 4, 1, 900_000), (0x202, 4, 1, 100_000)], next: 240)
    tiff.ifd(240, [(0x201, 4, 1, 700_000), (0x202, 4, 1, 150)], next: 288)
    tiff.ifd(288, [(0x201, 4, 1, 750_000), (0x202, 4, 1, 300), (0x14A, 13, 1, 192)])
    let slice = (Data([1, 2, 3]) + tiff.data).dropFirst(3)
    #expect(PreviewLocator.candidates(in: slice, fileSize: 1_000_000) == [
        900_000..<1_000_000, 750_000..<750_300, 800_000..<800_200, 700_000..<700_150, 600_000..<600_100,
    ])
}

@Test func rejectsUnpairedAndMalformedJPEGTags() {
    var tiff = TIFFFixture()
    tiff.ifd(8, [(0x201, 4, 1, 800)], next: 32)
    tiff.ifd(32, [(0x202, 4, 1, 100)], next: 56)
    tiff.ifd(56, [(0x111, 4, 1, 800), (0x117, 4, 1, 100)], next: 96)
    tiff.ifd(96, [(0x201, 4, 2, 800), (0x202, 4, 1, 100)], next: 136)
    tiff.ifd(136, [(0x201, 4, 1, 800), (0x202, 2, 1, 100)])
    #expect(PreviewLocator.candidates(in: tiff.data, fileSize: 1_000).isEmpty)
}

@Test func rejectsOutOfBoundsJPEGs() {
    var tiff = TIFFFixture()
    for (offset, length): (UInt32, UInt32) in [(0, 100), (900, 0), (901, 100), (.max, 1), (900, .max)] {
        tiff.ifd(8, [(0x201, 4, 1, offset), (0x202, 4, 1, length)])
        #expect(PreviewLocator.candidates(in: tiff.data, fileSize: 1_000).isEmpty)
    }
    tiff.ifd(8, [(0x201, 4, 1, 900), (0x202, 4, 1, 100)])
    #expect(PreviewLocator.candidates(in: tiff.data, fileSize: Int.min).isEmpty)
}

@Test func handlesUnsignedOffsetsInLargeFiles() {
    var tiff = TIFFFixture()
    tiff.ifd(8, [(0x201, 4, 1, 0xFFFF_F000), (0x202, 4, 1, 4096)])
    let slice = (Data([1]) + tiff.data).dropFirst()
    #expect(PreviewLocator.candidates(in: slice, fileSize: Int.max) == [0xFFFF_F000..<0x1_0000_0000])
    #expect(PreviewLocator.candidates(in: slice, fileSize: 0xFFFF_FFFF).isEmpty)
}

@Test func skipsBrokenSubIFDsAndContinuesAlongNextChain() {
    var tiff = TIFFFixture()
    tiff.ifd(80, [(0x201, 4, 1, 800), (0x202, 4, 1, 100)], next: .max)
    for (count, offset): (UInt32, UInt32) in [(.max, 64), (2, 252), (1, .max), (1, 254), (0, 80)] {
        tiff.ifd(8, [(0x14A, 4, count, offset)], next: 80)
        #expect(PreviewLocator.candidates(in: tiff.data, fileSize: 1_000) == [800..<900])
    }
}

@Test func ignoresTruncatedAndUnrecognizedTIFFHeaders() {
    var tiff = TIFFFixture()
    tiff.ifd(8, [(0x201, 4, 1, 800), (0x202, 4, 1, 100)])
    for end in 0..<38 {
        let prefix = tiff.data.prefix(end)
        #expect(PreviewLocator.candidates(in: prefix, fileSize: 1_000).isEmpty)
        #expect(PreviewLocator.metadata(in: prefix).captureDate == nil)
    }
    for index in [1, 2, 7, 9] {
        var corrupt = tiff.data
        corrupt[index] = 0xFF
        #expect(PreviewLocator.candidates(in: corrupt, fileSize: 1_000).isEmpty)
    }
}

@Test(arguments: [true, false])
func prefersExifOriginalAndReadsInlineOrientation(littleEndian: Bool) {
    var tiff = TIFFFixture(littleEndian: littleEndian)
    tiff.ifd(8, [(0x112, 3, 1, 6), (0x132, 2, 20, 128), (0x8769, 4, 1, 80)])
    tiff.ifd(80, [(0x9003, 2, 20, 160)])
    tiff.data.replaceSubrange(128..<148, with: "1970:01:01 00:00:00\0".utf8)
    tiff.data.replaceSubrange(160..<180, with: "2000:01:01 01:02:03\0".utf8)
    let slice = (Data([1]) + tiff.data).dropFirst()
    let metadata = PreviewLocator.metadata(in: slice)
    #expect(metadata.captureDate == Date(timeIntervalSince1970: 946_688_523))
    #expect(metadata.orientation == .right)
}

@Test func fallsBackToTIFFDateAndDefaultOrientation() {
    var tiff = TIFFFixture()
    tiff.ifd(8, [(0x112, 3, 1, 9), (0x132, 2, 20, 128), (0x8769, 4, 1, 80)])
    tiff.ifd(80, [(0x9003, 2, 20, 160)])
    tiff.data.replaceSubrange(128..<148, with: "1970:01:01 00:00:00\0".utf8)
    tiff.data.replaceSubrange(160..<180, with: "2001:02:29 01:02:03\0".utf8)
    let metadata = PreviewLocator.metadata(in: tiff.data)
    #expect(metadata.orientation == .up)
    #expect(metadata.captureDate == Date(timeIntervalSince1970: 0))
    #expect(PreviewLocator.metadata(in: tiff.data.prefix(179)).captureDate == Date(timeIntervalSince1970: 0))
    #expect(PreviewLocator.metadata(in: tiff.data.prefix(147)).captureDate == nil)
    #expect(PreviewLocator.metadata(in: Data()).orientation == .up)
}
