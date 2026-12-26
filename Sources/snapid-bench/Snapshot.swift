import Foundation
import SnapIDCore

// Separate from timed scans. Preserve scan order and on-disk spellings, but
// canonicalize issues because directory enumeration order is unspecified.
func snapshot(_ folder: URL) throws {
    let scan = try FolderScanner.scan(folder)
    let photos: [[String: Any]] = try scan.session.photos.map { photo in
        let raw = photo.id.rawURL
        let file = try FileHandle(forReadingFrom: raw)
        defer { try? file.close() }
        let size = try file.seekToEnd()
        try file.seek(toOffset: 0)
        let header = try file.read(upToCount: 512 * 1024) ?? Data()
        let ranges = PreviewLocator.candidates(in: header, fileSize: Int(size))
        let cull = scan.session.culls[photo.id]
        // A flag-only cull carries a zero in Session, even when the XMP rating is absent.
        let explicit = photo.sidecarState == .existing
            ? try SidecarReader.rating(in: Data(contentsOf: photo.sidecarURL)) : nil
        return ["explicitRating": explicit?.rawValue as Any, "raw": raw.lastPathComponent, "xmp": photo.sidecarURL.lastPathComponent,
                "state": String(describing: photo.sidecarState), "orientation": photo.orientation.rawValue,
                "dateUTC": photo.captureDate.map { Int($0.timeIntervalSince1970) } as Any,
                "rating": cull?.rating.rawValue as Any, "flag": String(describing: cull?.flag ?? .none),
                "jpeg": ranges.map { [$0.lowerBound, $0.upperBound] }]
    }
    let issues = scan.issues.map { issue -> [String] in
        let category: String
        switch issue.error {
        case let error as SidecarReader.ReadError: category = String(describing: error)
        case let error as SidecarWriter.Failure: category = String(describing: error)
        case let error as POSIXError: category = "posix-\(error.code.rawValue)"
        default: category = String(describing: issue.error) == "ambiguousSidecar" ? "ambiguousSidecar" : "io"
        }
        return [issue.url.lastPathComponent, category]
    }.sorted { $0.lexicographicallyPrecedes($1) }
    let output: [String: Any] = ["photos": photos, "ratingCount": scan.ratingCount, "issues": issues,
                                 "subfolders": scan.subfolders.map(\.lastPathComponent)]
    let data = try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys, .prettyPrinted])
    FileHandle.standardOutput.write(data + Data([10]))
}
