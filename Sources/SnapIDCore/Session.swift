import Foundation

public struct Session: Equatable, Sendable {
    public let folder: URL
    public let photos: [Photo]
    public internal(set) var cursor: Int?
    public internal(set) var culls: [PhotoID: Cull]
    public internal(set) var autoAdvance: Bool

    public var currentPhoto: Photo? {
        cursor.map { photos[$0] }
    }

    public init(folder: URL, photos: [Photo], culls: [PhotoID: Cull] = [:], autoAdvance: Bool = false) {
        self.folder = folder
        self.photos = photos
        self.cursor = photos.indices.first
        self.culls = culls
        self.autoAdvance = autoAdvance
    }
}
