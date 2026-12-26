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
