import Foundation
import CExpat

public enum SidecarReader {
    public enum ReadError: Error {
        case unsupportedDTD, invalidRating, invalidFlag, malformed, unsupportedPacket
    }

    public static func rating(in data: Data) throws -> Rating? {
        try XMPPacket(data).rating
    }
}

// Expat resolves namespace aliases and reports byte offsets into the original packet.
// Only scalar value spans are editable; serializing an XML tree would rewrite Lightroom edits.
final class XMPPacket {
    typealias Failure = SidecarReader.ReadError
    static let rdf = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
    static let xmp = "http://ns.adobe.com/xap/1.0/"
    static let dm = "http://ns.adobe.com/xmp/1.0/DynamicMedia/"
    static let limit = 8 * 1024 * 1024

    enum Field: String {
        case rating = "Rating", pick, good
        var namespace: String { self == .rating ? XMPPacket.xmp : XMPPacket.dm }
    }
    struct Span {
        let value: Range<Int>
        let whole: Range<Int>
    }
    struct Insertion {
        let offset: Int
        var namespaces: [String: String]
    }
    private(set) var fields: [Field: Span] = [:]
    private(set) var insertion: Insertion?
    private(set) var rating: Rating?
    private(set) var flag: Flag = .none
    var cull: Cull { Cull(rating: rating ?? .none, flag: flag) }

    private let bytes: Data
    private var failure: Failure?
    private var depth = 0
    private var rdfDepth: Int?
    private var inDescription = false
    private var element: (field: Field, tag: Range<Int>)?
    private var bindings: [String: [String]] = [:]
    private var pick: Flag?
    private var good: Flag?
    private var parser: XML_Parser!

    init(_ data: Data) throws {
        guard data.count <= Self.limit, !data.contains(0), let parser = XML_ParserCreateNS(nil, 31) else {
            throw Failure.unsupportedPacket
        }
        self.bytes = Data(data)
        self.parser = parser
        defer { XML_ParserFree(parser); self.parser = nil }
        XML_SetUserData(parser, Unmanaged.passUnretained(self).toOpaque())
        XML_SetReturnNSTriplet(parser, 1)
        XML_SetStartDoctypeDeclHandler(parser) { context, _, _, _, _ in packet(context).stop(.unsupportedDTD) }
        XML_SetProcessingInstructionHandler(parser) { context, name, content in
            guard let name, String(cString: name) == "xpacket", let content else { return }
            let instruction = String(cString: content).filter { !$0.isWhitespace }
            if instruction.contains("end=\"r\"") || instruction.contains("end='r'") {
                packet(context).stop(.unsupportedPacket)
            }
        }
        XML_SetXmlDeclHandler(parser) { context, _, encoding, _ in
            if let encoding, !["utf-8", "utf8", "us-ascii"].contains(String(cString: encoding).lowercased()) {
                packet(context).stop(.unsupportedPacket)
            }
        }
        XML_SetNamespaceDeclHandler(parser, { context, prefix, uri in
            if let prefix, let uri { packet(context).bindings[String(cString: prefix), default: []].append(String(cString: uri)) }
        }, { context, prefix in
            if let prefix { _ = packet(context).bindings[String(cString: prefix)]?.popLast() }
        })
        XML_SetElementHandler(parser, { context, name, attributes in
            packet(context).start(Name(name!), attributes: attributes!)
        }, { context, _ in packet(context).end() })
        let status = bytes.withUnsafeBytes { XML_Parse(parser, $0.baseAddress?.assumingMemoryBound(to: CChar.self), Int32($0.count), 1) }
        if let failure { throw failure }
        guard status == XML_STATUS_OK else { throw Failure.malformed }
        guard insertion != nil else { throw Failure.unsupportedPacket }
        if let pick, let good, pick != good { throw Failure.invalidFlag }
        flag = pick ?? good ?? .none
    }

    private func stop(_ error: Failure) {
        failure = failure ?? error
        XML_StopParser(parser, 0)
    }

    private struct Name {
        let uri: String
        let local: String
        let qualified: String
        init(_ name: UnsafePointer<CChar>) {
            let parts = String(cString: name).components(separatedBy: "\u{1f}")
            uri = parts.count > 1 ? parts[0] : ""
            local = parts.count > 1 ? parts[1] : parts[0]
            qualified = parts.count > 2 ? parts[2] + ":" + local : local
        }
        var field: Field? {
            guard let field = Field(rawValue: local), field.namespace == uri else { return nil }
            return field
        }
    }

    private var tag: Range<Int> {
        let start = Int(XML_GetCurrentByteIndex(parser))
        return start..<(start + Int(XML_GetCurrentByteCount(parser)))
    }

    private func start(_ name: Name, attributes: UnsafeMutablePointer<UnsafePointer<CChar>?>) {
        depth += 1
        guard depth <= 128, element == nil else { return stop(.unsupportedPacket) }
        if depth == 1 && name.uri == "adobe:ns:meta/" && ["xmpmeta", "xapmeta"].contains(name.local) { return }
        if name.uri == Self.rdf, name.local == "RDF", depth <= 2 {
            guard rdfDepth == nil, insertion == nil else { return stop(.unsupportedPacket) }
            rdfDepth = depth
            return
        }
        guard let rdfDepth else { return stop(.unsupportedPacket) }
        if depth == rdfDepth + 2, inDescription, let field = name.field {
            guard attributes[0] == nil else { return stop(.unsupportedPacket) }
            element = (field, tag)
            return
        }
        guard depth == rdfDepth + 1, name.uri == Self.rdf, name.local == "Description" else { return }
        inDescription = true
        let opening = tag
        guard opening.count >= 3 else { return stop(.malformed) }
        if insertion == nil {
            let last = opening.upperBound - 1
            insertion = Insertion(offset: bytes[last - 1] == 47 ? last - 1 : last,
                                  namespaces: bindings.compactMapValues(\.last))
        }
        var i = 0
        while let key = attributes[i], let value = attributes[i + 1] {
            let attr = Name(key)
            if attr.uri == Self.rdf, attr.local == "about", value.pointee != 0 { return stop(.unsupportedPacket) }
            if let field = attr.field {
                guard let span = attribute(attr.qualified, in: opening) else { return stop(.malformed) }
                record(field, span: span, text: String(cString: value))
            }
            i += 2
        }
    }

    private func end() {
        defer { depth -= 1 }
        if let (field, opening) = element {
            element = nil
            let closing = tag
            guard opening.upperBound <= closing.lowerBound else { return stop(.malformed) }
            let range = trimmed(opening.upperBound..<closing.lowerBound)
            guard !bytes[range].contains(60) else { return stop(.unsupportedPacket) }
            record(field, span: Span(value: range, whole: opening.lowerBound..<closing.upperBound),
                   text: String(decoding: bytes[range], as: UTF8.self))
        }
        if let rdfDepth, depth == rdfDepth + 1 { inDescription = false }
        if depth == rdfDepth { rdfDepth = nil }
    }

    // Within an already validated opening tag, skip quoted values including embedded '>' and '='.
    private func attribute(_ name: String, in tag: Range<Int>) -> Span? {
        var i = tag.lowerBound
        while i < tag.upperBound {
            guard let eq = bytes[i..<tag.upperBound].firstIndex(of: 61) else { return nil }
            var end = eq
            while end > i && bytes[end - 1].isXMLSpace { end -= 1 }
            var start = end
            while start > i && !bytes[start - 1].isXMLSpace { start -= 1 }
            var quote = eq + 1
            while quote < tag.upperBound && bytes[quote].isXMLSpace { quote += 1 }
            guard quote < tag.upperBound, let close = bytes[(quote + 1)..<tag.upperBound].firstIndex(of: bytes[quote]) else { return nil }
            i = close + 1
            if bytes[start..<end].elementsEqual(name.utf8) {
                let wholeStart = start > tag.lowerBound && bytes[start - 1] == 32 ? start - 1 : start
                return Span(value: trimmed((quote + 1)..<close), whole: wholeStart..<i)
            }
        }
        return nil
    }

    private func trimmed(_ range: Range<Int>) -> Range<Int> {
        var start = range.lowerBound
        var end = range.upperBound
        while start < end && bytes[start].isXMLSpace { start += 1 }
        while start < end && bytes[end - 1].isXMLSpace { end -= 1 }
        return start..<end
    }

    private func record(_ field: Field, span: Span, text: String) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard fields[field] == nil else { return stop(field == .rating ? .invalidRating : .invalidFlag) }
        fields[field] = span
        switch field {
        case .rating:
            guard let number = Int(value), let parsed = Rating(rawValue: number) else { return stop(.invalidRating) }
            rating = parsed
        case .pick:
            switch value {
            case "1": pick = .pick
            case "0": pick = Flag.none
            case "-1": pick = .reject
            default: stop(.invalidFlag)
            }
        case .good:
            switch value.lowercased() {
            case "true", "1": good = .pick
            case "false", "0": good = .reject
            default: stop(.invalidFlag)
            }
        }
    }
}

private func packet(_ context: UnsafeMutableRawPointer?) -> XMPPacket {
    Unmanaged<XMPPacket>.fromOpaque(context!).takeUnretainedValue()
}

private extension UInt8 {
    var isXMLSpace: Bool { self == 32 || self == 9 || self == 10 || self == 13 }
}
