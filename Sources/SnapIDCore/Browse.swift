import Foundation

extension PreviewCache {
    public static func browse(photos: [Photo], targetPixels: Int) -> PreviewCache {
        PreviewCache(count: photos.count) { index, tier in
            try autoreleasepool {
                try Task.checkCancellation()
                let jpeg = try PreviewReader(photos[index].id.rawURL).read()
                try Task.checkCancellation()
                let image = try tier == .full ? jpeg.decode() : jpeg.browse(targetPixels: targetPixels)
                return Preview(image: image, pixels: CGSize(width: jpeg.width, height: jpeg.height))
            }
        }
    }
}
