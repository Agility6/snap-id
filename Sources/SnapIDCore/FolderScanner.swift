import Foundation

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
        case ambiguousSidecar
    }

    public static func scan(_ folder: URL) throws -> Scan {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .isPackageKey]
        let urls = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: Array(keys),
            options: .skipsHiddenFiles
        )
        var subfolders: [URL] = []
        var rawFiles: [URL] = []
        var sidecars: [String: [URL]] = [:]
        var issues: [Issue] = []
        for url in urls {
            try Task.checkCancellation()
            let ext = url.pathExtension.lowercased()
            guard url.hasDirectoryPath || ext == "nef" || ext == "xmp" else { continue }
            do {
                let values = try url.resourceValues(forKeys: keys)
                if ext == "xmp", values.isSymbolicLink == true || values.isRegularFile != true {
                    sidecars[url.deletingPathExtension().lastPathComponent, default: []].append(url)
                    continue
                }
                guard values.isSymbolicLink != true else { continue }
                if values.isDirectory == true, values.isPackage != true { subfolders.append(url) }
                guard values.isRegularFile == true else { continue }
                if ext == "nef" {
                    rawFiles.append(url)
                } else {
                    sidecars[url.deletingPathExtension().lastPathComponent, default: []].append(url)
                }
            } catch {
                issues.append(Issue(url: url, error: error))
            }
        }

        var photos: [Photo] = []
        var culls: [PhotoID: Cull] = [:]
        var ratingCount = 0
        let rawsByStem = Dictionary(grouping: rawFiles, by: { $0.deletingPathExtension().lastPathComponent })
        for raw in rawFiles {
            try Task.checkCancellation()
            let base = raw.deletingPathExtension()
            let matches = sidecars[base.lastPathComponent] ?? []
            let sidecar = matches.count == 1 ? matches[0] : base.appendingPathExtension("xmp")
            let id = PhotoID(rawURL: raw)
            let header: Data
            do {
                header = try prefix(of: raw, limit: 64 * 1024)
            } catch {
                issues.append(Issue(url: raw, error: error))
                continue
            }
            let metadata = PreviewLocator.metadata(in: header)
            var state = Photo.SidecarState.missing
            do {
                guard matches.count <= 1, rawsByStem[base.lastPathComponent]?.count == 1 else {
                    throw ScanError.ambiguousSidecar
                }
                if !matches.isEmpty {
                    guard let data = try SidecarFile.read(sidecar) else { throw ScanError.ambiguousSidecar }
                    let packet = try XMPPacket(data)
                    if packet.rating != nil { ratingCount += 1 }
                    if packet.rating != nil || packet.flag != .none { culls[id] = packet.cull }
                    state = .existing
                }
            } catch {
                state = .blocked
                issues.append(Issue(url: sidecar, error: error))
            }
            photos.append(Photo(id: id, sidecarURL: sidecar, captureDate: metadata.captureDate,
                                orientation: metadata.orientation, sidecarState: state))
        }
        photos.sort {
            let left = $0.captureDate ?? .distantFuture
            let right = $1.captureDate ?? .distantFuture
            return left == right ? $0.id.rawURL.lastPathComponent < $1.id.rawURL.lastPathComponent : left < right
        }
        let session = Session(folder: folder, photos: photos, culls: culls, autoAdvance: false)
        subfolders.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        return Scan(session: session, subfolders: subfolders, ratingCount: ratingCount, issues: issues)
    }

    private static func prefix(of url: URL, limit: Int) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        return try file.read(upToCount: limit) ?? Data()
    }
}
