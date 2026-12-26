import Foundation
import ImageIO

public struct PhotoID: Hashable, Sendable {
    public let rawURL: URL

    public init(rawURL: URL) {
        self.rawURL = rawURL
    }
}

public struct Photo: Identifiable, Equatable, Sendable {
    public let id: PhotoID
    public let sidecarURL: URL
    public let captureDate: Date?
    public let orientation: CGImagePropertyOrientation

    public enum SidecarState: Sendable { case missing, existing, blocked }
    public let sidecarState: SidecarState

    public init(id: PhotoID, sidecarURL: URL, captureDate: Date?, orientation: CGImagePropertyOrientation,
                sidecarState: SidecarState = .missing) {
        self.sidecarState = sidecarState
        self.id = id
        self.sidecarURL = sidecarURL
        self.captureDate = captureDate
        self.orientation = orientation
    }
}

public enum Flag: Equatable, Sendable {
    case none, pick, reject
}

public struct Cull: Equatable, Sendable {
    public var rating: Rating
    public var flag: Flag

    public init(rating: Rating = .none, flag: Flag = .none) {
        self.rating = rating
        self.flag = flag
    }
}
