import CSnapIDRust
import Foundation
import ImageIO

private func scanCancelled() -> UInt8 { Task.isCancelled ? 1 : 0 }

public enum FolderScanner {
    public struct Issue: Sendable {
        public let url: URL
        public let error: Error
    }

    public struct Scan: Sendable {
        public let session: Session
        public let subfolders: [URL]
        public let ratingCount: Int
        public let issues: [Issue]
    }

    private enum ScanError: Error {
        case invalidResponse, ambiguousSidecar, unreadableSidecar(Int32)
    }

    private static func check(_ status: Int32, folder: URL) throws {
        switch Int(status) {
        case SID_SCAN_OK: return
        case SID_SCAN_CANCELLED: throw CancellationError()
        case SID_SCAN_UNREADABLE: throw CocoaError(.fileReadUnknown, userInfo: [NSURLErrorKey: folder])
        default: throw ScanError.invalidResponse
        }
    }

    public static func scan(_ folder: URL) throws -> Scan {
        try Task.checkCancellation()
        var listing = sid_scan_listing()
        let status = Array(folder.path.utf8).withUnsafeBufferPointer {
            sid_scan_list($0.baseAddress, $0.count, scanCancelled, &listing)
        }
        try check(status, folder: folder)
        defer { sid_scan_free(listing.handle) }
        guard let handle = listing.handle, let entries = listing.entries, listing.count >= 0 else {
            throw ScanError.invalidResponse
        }

        // Keep the exact spelling for URL identity. Only the integer keys cross
        // back to Rust, and only those keys use normalized strings.
        var urls: [URL] = []
        var keys: [Int] = []
        var stems: [String: Int] = [:]
        var issues: [Issue] = []
        for entry in UnsafeBufferPointer(start: entries, count: listing.count) {
            try Task.checkCancellation()
            guard let bytes = entry.name, entry.length > 0,
                  let name = String(bytes: UnsafeBufferPointer(start: bytes, count: entry.length), encoding: .utf8)
            else { throw ScanError.invalidResponse }
            let kind = Int(entry.kind)
            let directory = kind == SID_SCAN_FOLDER
            let url = folder.appendingPathComponent(name, isDirectory: directory)
            urls.append(url)
            switch kind {
            case SID_SCAN_STAT_ERROR: keys.append(1)
            case SID_SCAN_RAW, SID_SCAN_XMP, SID_SCAN_FOLDER:
                do {
                    let values = try url.resourceValues(forKeys: directory ? [.isHiddenKey, .isPackageKey] : [.isHiddenKey])
                    if values.isHidden == true || values.isPackage == true {
                        keys.append(0)
                        continue
                    }
                } catch {
                    // A dangling link must still block its matching RAW.
                    if kind != SID_SCAN_XMP {
                        issues.append(Issue(url: url, error: error))
                        keys.append(0)
                        continue
                    }
                }
                if directory {
                    keys.append(1)
                } else {
                    let stem = url.deletingPathExtension().lastPathComponent.precomposedStringWithCanonicalMapping
                    let key = stems[stem] ?? stems.count + 1
                    stems[stem] = key
                    keys.append(key)
                }
            default: throw ScanError.invalidResponse
            }
        }

        var result = sid_scan_result()
        let runStatus = keys.withUnsafeBufferPointer {
            sid_scan_run(handle, $0.baseAddress, $0.count, scanCancelled, &result)
        }
        try check(runStatus, folder: folder)
        guard let rows = result.rows, (0...urls.count).contains(result.count),
              (0...result.count).contains(result.rating_count) else { throw ScanError.invalidResponse }
        var photos: [Photo] = []
        var culls: [PhotoID: Cull] = [:]
        var subfolders: [URL] = []
        for row in UnsafeBufferPointer(start: rows, count: result.count) {
            try Task.checkCancellation()
            guard urls.indices.contains(row.index), urls.indices.contains(row.sidecar) else { throw ScanError.invalidResponse }
            let url = urls[row.index]
            let sidecar = row.sidecar == row.index ? url.deletingPathExtension().appendingPathExtension("xmp") : urls[row.sidecar]
            let state: Photo.SidecarState
            let error: Error?
            switch Int(row.state) {
            case SID_SCAN_DIRECTORY:
                subfolders.append(url)
                continue
            case SID_SCAN_ENTRY_ERROR, SID_SCAN_RAW_ERROR:
                issues.append(Issue(url: url, error: CocoaError(.fileReadUnknown)))
                continue
            case SID_SCAN_MISSING: state = .missing; error = nil
            case SID_SCAN_EXISTING: state = .existing; error = nil
            case SID_SCAN_AMBIGUOUS: state = .blocked; error = ScanError.ambiguousSidecar
            case SID_SCAN_UNSAFE: state = .blocked; error = SidecarWriter.Failure.unsafeFile
            case SID_SCAN_READ_ERROR: state = .blocked; error = ScanError.unreadableSidecar(row.detail)
            case SID_SCAN_INVALID_XMP: state = .blocked; error = XMPPacket.readError(row.detail)
            default: throw ScanError.invalidResponse
            }
            if let error { issues.append(Issue(url: sidecar, error: error)) }
            let id = PhotoID(rawURL: url)
            guard let orientation = CGImagePropertyOrientation(rawValue: row.orientation),
                  (-1...5).contains(row.rating), (-1...1).contains(row.flag) else { throw ScanError.invalidResponse }
            if row.rating >= 0 || row.flag != 0 {
                let flag: Flag = row.flag == 0 ? .none : row.flag == 1 ? .pick : .reject
                culls[id] = Cull(rating: Rating(rawValue: Int(row.rating)) ?? .none, flag: flag)
            }
            let date = row.seconds == .min ? nil : Date(timeIntervalSince1970: Double(row.seconds))
            photos.append(Photo(id: id, sidecarURL: sidecar, captureDate: date, orientation: orientation, sidecarState: state))
        }
        photos.sort {
            if $0.captureDate == $1.captureDate { return $0.id.rawURL.lastPathComponent < $1.id.rawURL.lastPathComponent }
            guard let left = $0.captureDate else { return false }
            guard let right = $1.captureDate else { return true }
            return left < right
        }
        subfolders.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        try Task.checkCancellation()
        let session = Session(folder: folder, photos: photos, culls: culls, autoAdvance: false)
        return Scan(session: session, subfolders: subfolders, ratingCount: result.rating_count, issues: issues)
    }
}
