import Foundation
import SnapIDCore
import Testing

struct SidecarReaderTests {
    private func packet(_ content: String) -> Data {
        Data("""
        <?xpacket begin=""?>
        <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"
                 xmlns:meta="http://ns.adobe.com/xap/1.0/">
          \(content)
        </rdf:RDF>
        <?xpacket end="w"?>
        """.utf8)
    }

    @Test func distinguishesZeroFromMissing() throws {
        let zero = packet(#"<rdf:Description meta:Rating="0"/>"#)
        #expect(try SidecarReader.rating(in: zero) == Rating.none)
        let unrelated = packet("""
        <rdf:Description xmlns:xmp="urn:other" xmp:Rating="5" Rating="3" meta:Label="Red">
          <xmp:Rating>2</xmp:Rating>
        </rdf:Description>
        """)
        #expect(try SidecarReader.rating(in: unrelated) == nil)
    }

    @Test func readsAttributeAndElementByNamespace() throws {
        let attribute = packet(#"<rdf:Description meta:Rating="4"/>"#)
        #expect(try SidecarReader.rating(in: attribute) == .four)
        let element = packet("""
        <rdf:Description><Rating xmlns="http://ns.adobe.com/xap/1.0/">
          5
        </Rating></rdf:Description>
        """)
        #expect(try SidecarReader.rating(in: element) == .five)
    }

    @Test(arguments: ["-1", "6", "3.5", "unknown", "", "999999999999999999999999"])
    func rejectsUnsupportedRatings(_ text: String) {
        let data = packet("<rdf:Description><meta:Rating>\(text)</meta:Rating></rdf:Description>")
        #expect(throws: SidecarReader.ReadError.invalidRating) { try SidecarReader.rating(in: data) }
    }

    @Test func rejectsMalformedOrAmbiguousMetadata() {
        let truncated = packet(#"<rdf:Description meta:Rating="2">"#)
        #expect(throws: (any Error).self) { try SidecarReader.rating(in: truncated) }
        let duplicate = packet(#"<rdf:Description meta:Rating="1"><meta:Rating>2</meta:Rating></rdf:Description>"#)
        #expect(throws: SidecarReader.ReadError.invalidRating) { try SidecarReader.rating(in: duplicate) }
    }

    @Test func rejectsDocumentTypeWithExternalEntity() {
        let data = Data("""
        <!DOCTYPE doc [<!ENTITY other SYSTEM "file:///synthetic/unused">]>
        <doc xmlns:xmp="http://ns.adobe.com/xap/1.0/"><xmp:Rating>&other;</xmp:Rating></doc>
        """.utf8)
        #expect(throws: (any Error).self) { try SidecarReader.rating(in: data) }
    }
}

extension SidecarReaderTests {
    @Test func ignoresRatingsInsideNestedResources() throws {
        let data = packet("""
        <rdf:Description meta:Rating="4">
          <meta:Thumbnails><rdf:Description meta:Rating="1"/></meta:Thumbnails>
        </rdf:Description>
        """)
        #expect(try SidecarReader.rating(in: data) == .four)
    }
}
