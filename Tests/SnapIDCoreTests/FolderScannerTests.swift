import Foundation
import SnapIDCore
import Testing

private func withFolder(_ run: (URL) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    try run(folder)
}

@Test func scansOnlyTopLevelNEFsAndReadsMatchingRatings() throws {
    try withFolder { folder in
        for name in ["B.NEF", "B.jpg", "A.nef", "other.JPG", ".hidden.NEF"] {
            try Data().write(to: folder.appendingPathComponent(name))
        }
        let subdirectory = folder.appendingPathComponent("sub.NEF")
        try FileManager.default.createDirectory(at: subdirectory, withIntermediateDirectories: false)
        try Data().write(to: subdirectory.appendingPathComponent("C.NEF"))
        let sidecar = folder.appendingPathComponent("B.XMP")
        let xml = Data("""
        <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="4"/>
        </rdf:RDF>
        """.utf8)
        try xml.write(to: sidecar)
        let scan = try FolderScanner.scan(folder)
        #expect(scan.subfolders.map(\.lastPathComponent) == ["sub.NEF"])
        let photos = scan.session.photos
        #expect(photos.map { $0.id.rawURL.lastPathComponent } == ["A.nef", "B.NEF"])
        let photo = try #require(photos.last)
        #expect(photo.sidecarURL.standardizedFileURL == sidecar.standardizedFileURL)
        #expect(scan.session.culls[photo.id]?.rating == .four)
        #expect(scan.ratingCount == 1)
        #expect(try Data(contentsOf: sidecar) == xml)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("A.xmp").path))
    }
}

@Test func badSidecarDoesNotAbortTheSessionOrInventARating() throws {
    try withFolder { folder in
        #expect(try FolderScanner.scan(folder).session.photos.isEmpty)
        try Data().write(to: folder.appendingPathComponent("image.NEF"))
        let sidecar = folder.appendingPathComponent("image.xmp")
        try Data("<incomplete".utf8).write(to: sidecar)
        let scan = try FolderScanner.scan(folder)
        #expect(scan.session.photos.count == 1)
        #expect(scan.ratingCount == 0)
        #expect(scan.issues.contains { $0.url.standardizedFileURL == sidecar.standardizedFileURL })
    }
}

@Test func ordersByCameraTimeThenFilenameWithUndatedFilesLast() throws {
    try withFolder { folder in
        for (name, date) in [("Z", "2026:10:01"), ("B", "2026:10:02"), ("C", "2026:10:02")] {
            var fixture = TIFFFixture()
            fixture.ifd(8, [(0x132, 2, 20, 128), (0x112, 3, 1, 6)])
            fixture.data.replaceSubrange(128..<148, with: "\(date) 12:00:00\0".utf8)
            try fixture.data.write(to: folder.appendingPathComponent(name + ".NEF"))
        }
        try Data().write(to: folder.appendingPathComponent("A.NEF"))
        let session = try FolderScanner.scan(folder).session
        #expect(session.photos.map { $0.id.rawURL.lastPathComponent } == ["Z.NEF", "B.NEF", "C.NEF", "A.NEF"])
        #expect(session.currentPhoto?.orientation == .right)
    }
}

@Test func pairsEquivalentUnicodeButPreservesSpellingAndCase() throws {
    try withFolder { folder in
        let raw = folder.appendingPathComponent("Caf\u{e9}.NeF")
        let sidecar = folder.appendingPathComponent("Cafe\u{301}.XMP")
        let xml = Data("""
        <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="0"
            xmlns:d="http://ns.adobe.com/xmp/1.0/DynamicMedia/" d:pick="-1"/>
        </rdf:RDF>
        """.utf8)
        let original = Data("not a real RAW".utf8)
        try original.write(to: raw)
        try xml.write(to: sidecar)
        try original.write(to: folder.appendingPathComponent("lower.NEF"))
        try xml.write(to: folder.appendingPathComponent("Lower.xmp"))
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        let scan = try FolderScanner.scan(folder)
        #expect(scan.issues.isEmpty)
        #expect(scan.session.photos.count == 2)
        let photo = try #require(scan.session.currentPhoto)
        #expect(photo.sidecarState == .existing)
        let listedRaw = try #require(names.first { $0 == raw.lastPathComponent })
        let listedXMP = try #require(names.first { $0 == sidecar.lastPathComponent })
        #expect(photo.id.rawURL.lastPathComponent.utf8.elementsEqual(listedRaw.utf8))
        #expect(photo.sidecarURL.lastPathComponent.utf8.elementsEqual(listedXMP.utf8))
        #expect(scan.ratingCount == 1)
        #expect(scan.session.culls[photo.id] == Cull(rating: .none, flag: .reject))
        #expect(scan.session.photos.last?.sidecarState == .missing)
        #expect(try Data(contentsOf: raw) == original)
        #expect(try Data(contentsOf: sidecar) == xml)
    }
}

@Test func separatesFolderAndPhotoOrderingAndBlocksNonRegularSidecars() throws {
    try withFolder { folder in
        let fm = FileManager.default
        for name in ["2", "10", "Sample.app", "10.xmp"] {
            try fm.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: false)
        }
        for name in ["2.NEF", "10.NEF"] { try Data().write(to: folder.appendingPathComponent(name)) }
        for name in ["2.XMP", "link.NEF", "linkedFolder"] {
            try fm.createSymbolicLink(at: folder.appendingPathComponent(name),
                                      withDestinationURL: folder.appendingPathComponent(name == "linkedFolder" ? "2" : "10.NEF"))
        }
        var hidden = folder.appendingPathComponent("hidden.NEF")
        try Data().write(to: hidden)
        var values = URLResourceValues()
        values.isHidden = true
        try hidden.setResourceValues(values)
        let before = try fm.contentsOfDirectory(atPath: folder.path).sorted()
        for _ in 0..<3 {
            let scan = try FolderScanner.scan(folder)
            #expect(scan.subfolders.map(\.lastPathComponent) == ["2", "10"])
            #expect(scan.session.photos.map { $0.id.rawURL.lastPathComponent } == ["10.NEF", "2.NEF"])
            #expect(scan.session.photos.allSatisfy { $0.sidecarState == .blocked })
            #expect(scan.issues.map { $0.url.lastPathComponent } == ["10.xmp", "2.XMP"])
            #expect(scan.session.culls.isEmpty)
        }
        #expect(try fm.contentsOfDirectory(atPath: folder.path).sorted() == before)
        #expect(throws: (any Error).self) { try FolderScanner.scan(folder.appendingPathComponent("10.NEF")) }
    }
}

@Test func cancelledScanDoesNotPublishASession() async {
    let cancelled = await Task.detached {
        withUnsafeCurrentTask { $0?.cancel() }
        do {
            _ = try FolderScanner.scan(FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
            return false
        } catch { return error is CancellationError }
    }.value
    #expect(cancelled)
}
