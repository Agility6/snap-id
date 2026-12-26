import Foundation
import Testing
@testable import SnapIDCore

@Test func bridgePreservesBinaryAndUnicodeInputs() throws {
    SnapIDEngine.checkABI()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("照片 Café.xmp")
    #expect(try SidecarFile.read(file) == nil)
    for data in [Data(), Data([0, 1, 255, 0])] {
        try data.write(to: file)
        #expect(try SidecarFile.read(file) == data)
        #expect(throws: SidecarReader.ReadError.self) { try SidecarReader.rating(in: data) }
    }
}

@Test func scannerAcceptsFoundationWhitespaceAroundXMPValues() throws {
    let xml = #"<r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns:m="http://ns.adobe.com/xap/1.0/"><r:Description m:Rating="&#x200b;4"/></r:RDF>"#
    #expect(try SidecarReader.rating(in: Data(xml.utf8)) == .four)
}
