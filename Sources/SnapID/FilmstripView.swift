import SwiftUI
import SnapIDCore
import ImageIO

struct FilmstripView: View {
    let photos: [Photo]
    let culls: [PhotoID: Cull]
    let selected: Int
    let select: (Int) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 6) {
                    ForEach(photos.indices, id: \.self) { index in
                        let photo = photos[index]
                        Button { select(index) } label: {
                            Thumbnail(photo: photo)
                                .frame(width: 96, height: 66)
                                .background(Color.black.opacity(0.5))
                                .overlay(alignment: .bottomLeading) {
                                    if let cull = culls[photo.id], cull != Cull() {
                                        HStack(spacing: 3) {
                                            if cull.flag == .pick { Image(systemName: "flag.fill").foregroundStyle(.green) }
                                            if cull.flag == .reject { Image(systemName: "xmark").foregroundStyle(.red) }
                                            if cull.rating != .none {
                                                Text(String(repeating: "★", count: cull.rating.rawValue)).foregroundStyle(.yellow)
                                            }
                                        }
                                        .font(.caption2.bold()).padding(3).background(.black.opacity(0.8))
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                                .padding(2)
                                .overlay {
                                    if selected == index {
                                        RoundedRectangle(cornerRadius: 6).strokeBorder(.white, lineWidth: 2)
                                    }
                                }
                                .opacity(selected == index ? 1 : 0.78)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).focusable(false)
                        .help(photo.id.rawURL.lastPathComponent)
                        .accessibilityLabel(photo.id.rawURL.lastPathComponent)
                    }
                }
                .padding(.horizontal, 12)
            }
            .scrollIndicators(.hidden)
            .frame(height: 74)
            .padding(.bottom, 10)
            .onChange(of: selected, initial: true) { _, index in proxy.scrollTo(index, anchor: .center) }
        }
    }
}

private struct Thumbnail: View {
    let photo: Photo
    private typealias ThumbnailState = SwiftUI.State<CGImage?>
    @ThumbnailState private var image: CGImage? = nil
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .utility
        return queue
    }()

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1, orientation: photo.orientation.swiftUIOrientation)
                    .resizable().scaledToFit()
            } else {
                Image(systemName: "photo").foregroundStyle(.tertiary)
            }
        }
        .task(id: photo.id) {
            let url = photo.id.rawURL
            let loaded: CGImage? = await withCheckedContinuation { continuation in
                Self.queue.addOperation {
                    let thumbnail = try? autoreleasepool {
                        try PreviewReader(url).read(forThumbnail: true).decode(maxPixelSize: 192)
                    }
                    continuation.resume(returning: thumbnail)
                }
            }
            if !Task.isCancelled { image = loaded }
        }
    }
}

private extension CGImagePropertyOrientation {
    var swiftUIOrientation: Image.Orientation {
        switch self {
        case .up: .up
        case .down: .down
        case .left: .left
        case .right: .right
        case .upMirrored: .upMirrored
        case .downMirrored: .downMirrored
        case .leftMirrored: .leftMirrored
        case .rightMirrored: .rightMirrored
        @unknown default: .up
        }
    }
}
