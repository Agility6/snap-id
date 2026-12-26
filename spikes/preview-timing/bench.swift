import Foundation
import ImageIO
import CoreGraphics

func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }
func forceDecode(_ img: CGImage) -> Double {
    let t = now()
    let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
    return now() - t
}
func pct(_ a: [Double], _ p: Double) -> Double { let s = a.sorted(); return s[min(s.count-1, Int(Double(s.count-1)*p))] }
func report(_ name: String, _ a: [Double]) { print(String(format: "%-34@ n=%3d  p50=%7.2f  p90=%7.2f  max=%7.2f ms", name as NSString, a.count, pct(a,0.5), pct(a,0.9), a.max()!)) }

let dir = CommandLine.arguments[1]
let n = Int(CommandLine.arguments[2])!
let files = try FileManager.default.contentsOfDirectory(atPath: dir).filter { $0.uppercased().hasSuffix(".NEF") }.sorted().prefix(n).map { dir + "/" + $0 }

func pass(_ label: String, subsample: Int? = nil) {
    var extract: [Double] = [], decode: [Double] = [], total: [Double] = []
    var dims = Set<String>()
    for f in files {
        let t0 = now()
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: f) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { continue }
        var opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageIfAbsent: false, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: false]
        if let s = subsample { opts[kCGImageSourceThumbnailMaxPixelSize] = s }
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { print("no thumb", f); continue }
        let t1 = now()
        let d = forceDecode(img)
        extract.append(t1 - t0); decode.append(d); total.append(now() - t0)
        dims.insert("\(img.width)x\(img.height)")
    }
    print("--", label, "dims:", dims)
    report("extract (lazy CGImage)", extract); report("decode to bitmap", decode); report("total", total)
}
pass("cold, embedded full-size")
pass("warm, embedded full-size")
pass("warm, embedded @2560px", subsample: 2560)

// full RAW demosaic for comparison, 5 files
var raw: [Double] = []
for f in files.prefix(5) {
    let t = now()
    let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: f) as CFURL, nil)!
    let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
    _ = forceDecode(img); raw.append(now() - t)
}
report("full RAW decode (comparison)", raw)
