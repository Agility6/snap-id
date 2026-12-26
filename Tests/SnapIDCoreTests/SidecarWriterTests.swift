import Foundation
import Testing
@testable import SnapIDCore

private struct Album {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    var raw: URL { folder.appendingPathComponent("a.NEF") }
    var url: URL { folder.appendingPathComponent("a.xmp") }
    let original = Data("not a real RAW".utf8)
    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try original.write(to: raw)
    }
    func remove() { try? FileManager.default.removeItem(at: folder) }
    func scan() throws -> Session { try FolderScanner.scan(folder).session }
    func photo() throws -> Photo { try #require(scan().currentPhoto) }
}

struct SidecarWriterTests {
    private func packet(_ body: String) -> Data {
        Data("""
        <?xpacket begin="﻿"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
        <rdf:RDF xmlns:rdf="\(XMPPacket.rdf)" xmlns:meta="\(XMPPacket.xmp)" xmlns:d="\(XMPPacket.dm)">
        \(body)
        </rdf:RDF></x:xmpmeta>
        <?xpacket end="w"?>
        """.utf8)
    }

    @Test func onlyChangesRatingBytesInLightroomStylePacket() throws {
        let body = """
        <!-- meta:Rating='1' -->
        <rdf:Description rdf:about="" xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
          crs:Note="meta:Rating='1' > 中文 &amp; =" meta:Label="Red"
          meta:Rating  =  '1' crs:Exposure2012="+0.35" d:pick="1" d:good="True">
          <crs:Mask><![CDATA[meta:Rating='1']]></crs:Mask>
          <meta:Thumbnails><rdf:Description meta:Rating="1"/></meta:Thumbnails>
        </rdf:Description>
        """
        let target = Cull(rating: .five, flag: .pick)
        let result = try SidecarWriter.patch(packet(body), to: target)
        #expect(result == packet(body.replacingOccurrences(of: "  =  '1'", with: "  =  '5'")))
        #expect(try SidecarWriter.patch(result, to: target) == result)
    }

    @Test func elementValuesKeepWhitespaceAndUnrelatedDescriptions() throws {
        let input = packet("<rdf:Description meta:Label='Select'/><rdf:Description><meta:Rating>\r\n  4 </meta:Rating><d:pick>1</d:pick><d:good>True</d:good></rdf:Description>")
        let changed = try SidecarWriter.patch(input, to: Cull(rating: .two, flag: .reject))
        #expect(changed == packet("<rdf:Description meta:Label='Select'/><rdf:Description><meta:Rating>\r\n  2 </meta:Rating><d:pick>-1</d:pick><d:good>False</d:good></rdf:Description>"))
        let cleared = try SidecarWriter.patch(changed, to: Cull())
        #expect(cleared == packet("<rdf:Description meta:Label='Select'/><rdf:Description><meta:Rating>\r\n  0 </meta:Rating><d:pick>0</d:pick></rdf:Description>"))
    }

    @Test func addsMissingAttributesWithoutShadowingOtherNamespaces() throws {
        let data = packet("<rdf:Description xmlns:xmp='urn:other' xmp:Rating='3' meta:Label='Red' />")
        let output = try SidecarWriter.patch(data, to: Cull(rating: .five, flag: .reject))
        let text = String(decoding: output, as: UTF8.self)
        #expect(text.contains("xmp:Rating='3' meta:Label='Red'"))
        #expect(text.contains("xmp1:Rating=\"5\""))
        #expect(text.contains("xmpDM:pick=\"-1\""))
        #expect(text.contains("xmpDM:good=\"False\""))
        #expect(try XMPPacket(output).cull == Cull(rating: .five, flag: .reject))
    }

    @Test func noFlagDoesNotMeanRejectedOrUnrated() throws {
        let before = packet("<rdf:Description meta:Rating='5' d:good='False'/>")
        #expect(try XMPPacket(before).flag == .reject)
        let clear = try SidecarWriter.patch(before, to: Cull(rating: .five))
        #expect(!String(decoding: clear, as: UTF8.self).contains("d:good"))
        #expect(try XMPPacket(clear).cull == Cull(rating: .five))
    }

    @Test func createUpdateRescanAndSkipIdenticalWrites() throws {
        let album = try Album()
        defer { album.remove() }
        let photo = try album.photo()
        let target = Cull(flag: .pick)
        let stray = album.folder.appendingPathComponent(".snapid-leftover.tmp")
        try Data("partial".utf8).write(to: stray)
        #expect(try !SidecarWriter.save(photo, from: Cull(), to: Cull()))
        #expect(!FileManager.default.fileExists(atPath: album.url.path))
        #expect(try SidecarWriter.save(photo, from: Cull(), to: target))
        let scan = try FolderScanner.scan(album.folder)
        #expect(scan.ratingCount == 0)
        #expect(scan.session.culls[photo.id] == target)
        let info = try FileManager.default.attributesOfItem(atPath: album.url.path)
        #expect(try !SidecarWriter.save(photo, from: Cull(), to: target))
        let after = try FileManager.default.attributesOfItem(atPath: album.url.path)
        #expect(info[.systemFileNumber] as? NSNumber == after[.systemFileNumber] as? NSNumber)
        let final = Cull(rating: .four, flag: .reject)
        #expect(try SidecarWriter.save(photo, from: target, to: final))
        #expect(try album.scan().culls[photo.id] == final)
        #expect(try Data(contentsOf: album.raw) == album.original)
        #expect(try Data(contentsOf: stray) == Data("partial".utf8))
    }

    @Test func refusesAmbiguousOrMalformedFieldsWithoutTouchingFiles() throws {
        let album = try Album()
        defer { album.remove() }
        for body in ["<rdf:Description meta:Rating='-1'/>", "<rdf:Description d:pick='1' d:good='False'/>",
                     "<rdf:Description d:pick='maybe'/>", "<rdf:Description meta:Rating='5'><meta:Rating>5</meta:Rating></rdf:Description>",
                     "<rdf:Description>", "<rdf:Description rdf:about='not-this-photo'/>", "<rdf:Description><meta:Rating/></rdf:Description>"] {
            let bytes = packet(body)
            try bytes.write(to: album.url)
            #expect(throws: (any Error).self) { try SidecarWriter.patch(bytes, to: Cull(rating: .two)) }
            let photo = try album.photo()
            #expect(photo.sidecarState == .blocked)
            #expect(throws: (any Error).self) { try SidecarWriter.save(photo, from: Cull(), to: Cull(rating: .five)) }
            #expect(try Data(contentsOf: album.url) == bytes)
        }
    }

    @Test func preservesExternalEditsAndRefusesConflictingRatingsOrDeletion() throws {
        let album = try Album()
        defer { album.remove() }
        try packet("<rdf:Description meta:Rating='3'/>").write(to: album.url)
        let photo = try album.photo()
        let external = packet("<rdf:Description meta:Rating='3' meta:Label='Green'/>")
        try external.write(to: album.url)
        #expect(try SidecarWriter.save(photo, from: Cull(rating: .three), to: Cull(rating: .one)))
        let result = try Data(contentsOf: album.url)
        #expect(result == packet("<rdf:Description meta:Rating='1' meta:Label='Green'/>"))
        #expect(throws: SidecarWriter.Failure.changed) {
            try SidecarWriter.save(photo, from: Cull(rating: .three), to: Cull(rating: .five))
        }
        #expect(try Data(contentsOf: album.url) == result)
        try FileManager.default.removeItem(at: album.url)
        #expect(throws: SidecarWriter.Failure.changed) { try SidecarWriter.save(photo, from: Cull(), to: Cull(flag: .reject)) }
    }

    @Test func readOnlyPacketsAndFilesStayUntouched() throws {
        let album = try Album()
        defer { album.remove() }
        let original = packet("<rdf:Description meta:Rating='  1 '/>")
        let protected = String(decoding: original, as: UTF8.self).replacingOccurrences(of: "end=\"w\"", with: "end = 'r'")
        #expect(throws: (any Error).self) { try SidecarWriter.patch(Data(protected.utf8), to: Cull(rating: .four)) }
        try original.write(to: album.url)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: album.url.path)
        let photo = try album.photo()
        #expect(throws: SidecarWriter.Failure.unsafeFile) {
            try SidecarWriter.save(photo, from: Cull(rating: .one), to: Cull(rating: .five))
        }
        #expect(try Data(contentsOf: album.url) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: album.folder.path).count == 2)
        #expect(try SidecarWriter.patch(original, to: Cull(rating: .three)) == packet("<rdf:Description meta:Rating='  3 '/>"))
    }

    @Test func repeatedFlagCyclesDoNotGrowThePacket() throws {
        var data = packet("<rdf:Description meta:Label='Red'/>")
        data = try SidecarWriter.patch(data, to: Cull(flag: .pick))
        let original = data
        for _ in 0..<5 {
            data = try SidecarWriter.patch(data, to: Cull())
            data = try SidecarWriter.patch(data, to: Cull(flag: .pick))
        }
        #expect(data == original)
    }

    @Test func detectsAChangeBetweenReadAndReplacement() throws {
        let album = try Album()
        defer { album.remove() }
        let external = packet("<rdf:Description meta:Label='Blue'/>")
        try external.write(to: album.url)
        #expect(throws: SidecarWriter.Failure.changed) {
            try SidecarFile.replace(album.url, original: packet("<rdf:Description/>"), with: Data("stale".utf8))
        }
        #expect(try Data(contentsOf: album.url) == external)
        #expect(try FileManager.default.contentsOfDirectory(atPath: album.folder.path).count == 2)
    }

    @Test func rejectsSymlinksAndWrongDestinations() throws {
        let album = try Album()
        defer { album.remove() }
        let photo = try album.photo()
        try FileManager.default.createSymbolicLink(at: album.url, withDestinationURL: album.raw)
        #expect(try album.photo().sidecarState == .blocked)
        #expect(throws: (any Error).self) { try SidecarWriter.save(photo, from: Cull(), to: Cull(flag: .pick)) }
        let wrong = Photo(id: photo.id, sidecarURL: album.raw, captureDate: nil, orientation: .up)
        #expect(throws: SidecarWriter.Failure.unsafeFile) { try SidecarWriter.save(wrong, from: Cull(), to: Cull(flag: .reject)) }
        #expect(try Data(contentsOf: album.raw) == album.original)
    }

    @MainActor @Test func coalescesRapidEditsAndDrainsBeforeRescanning() async throws {
        let album = try Album()
        defer { album.remove() }
        let photo = try album.photo()
        let queue = SaveQueue { photo, before, after in
            #expect(!Thread.isMainThread)
            #expect(before == Cull())
            #expect(after == Cull(rating: .five, flag: .pick))
            try SidecarWriter.save(photo, from: before, to: after)
        }
        queue.enqueue(photo, from: Cull(), to: Cull(rating: .one))
        queue.enqueue(photo, from: Cull(rating: .one), to: Cull(rating: .five, flag: .pick))
        #expect(queue.saving)
        #expect(await queue.flush())
        #expect(!queue.saving)
        #expect(try album.scan().culls[photo.id] == Cull(rating: .five, flag: .pick))
    }

    @MainActor @Test func reportsWriteFailureAndCanRetry() async throws {
        let album = try Album()
        defer { album.remove() }
        let photo = try album.photo()
        try Data("broken".utf8).write(to: album.url)
        let queue = SaveQueue()
        queue.enqueue(photo, from: Cull(), to: Cull(flag: .pick))
        #expect(await !queue.flush())
        #expect(queue.errors[photo.id] != nil)
        #expect(try Data(contentsOf: album.url) == Data("broken".utf8))
        try FileManager.default.removeItem(at: album.url)
        queue.retry()
        #expect(await queue.flush())
        #expect(try album.scan().culls[photo.id]?.flag == .pick)
    }
}
