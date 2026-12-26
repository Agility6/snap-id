import Foundation
import ImageIO
import CoreGraphics

func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }
func pct(_ a: [Double], _ p: Double) -> Double { let s = a.sorted(); return s[min(s.count-1, Int(Double(s.count-1)*p))] }
func report(_ name: String, _ a: [Double]) { print(String(format: "%-30@ n=%3d  p50=%7.2f  p90=%7.2f  max=%7.2f ms", name as NSString, a.count, pct(a,0.5), pct(a,0.9), a.max()!)) }

// Minimal TIFF walker: find largest (JPEGInterchangeFormat, Length) pair among IFD0 + SubIFDs.
func findJpeg(_ fh: FileHandle) -> (Int, Int)? {
    fh.seek(toFileOffset: 0)
    let head = fh.readData(ofLength: 512*1024)
    let le = head[0] == 0x49
    func u16(_ d: Data, _ o: Int) -> Int { let a = Int(d[o]), b = Int(d[o+1]); return le ? a | b<<8 : a<<8 | b }
    func u32(_ d: Data, _ o: Int) -> Int { le ? u16(d,o) | u16(d,o+2)<<16 : u16(d,o)<<16 | u16(d,o+2) }
    var best: (Int, Int)? = nil
    var queue = [u32(head, 4)]
    var seen = Set<Int>()
    while let ifd = queue.popLast() {
        guard ifd > 0, ifd + 2 < head.count, !seen.contains(ifd) else { continue }
        seen.insert(ifd)
        let n = u16(head, ifd)
        var off: Int? = nil, len: Int? = nil
        for i in 0..<n {
            let e = ifd + 2 + i*12
            guard e + 12 <= head.count else { break }
            let tag = u16(head, e), cnt = u32(head, e+4), val = u32(head, e+8)
            switch tag {
            case 0x201: off = val
            case 0x202: len = val
            case 0x111 where cnt == 1: off = val
            case 0x117 where cnt == 1: len = val
            case 0x14A:
                if cnt == 1 { queue.append(val) } else { for k in 0..<cnt where val + k*4 + 4 <= head.count { queue.append(u32(head, val + k*4)) } }
            default: break
            }
        }
        if let o = off, let l = len, l > (best?.1 ?? 0), isJpeg(fh, o) { best = (o, l) }
        let next = ifd + 2 + n*12
        if next + 4 <= head.count { queue.append(u32(head, next)) }
    }
    return best
}

func isJpeg(_ fh: FileHandle, _ o: Int) -> Bool { fh.seek(toFileOffset: UInt64(o)); let d = fh.readData(ofLength: 3); return d == Data([0xFF,0xD8,0xFF]) }

let dir = CommandLine.arguments[1]
let start = Int(CommandLine.arguments[2])!, n = Int(CommandLine.arguments[3])!
let files = try FileManager.default.contentsOfDirectory(atPath: dir).filter { $0.uppercased().hasSuffix(".NEF") }.sorted().dropFirst(start).prefix(n).map { dir + "/" + $0 }

for maxPx in [0, 3024, 2560, 1512] { let label = "maxPx=\(maxPx)"
    var locate: [Double] = [], read: [Double] = [], decode: [Double] = [], total: [Double] = []
    var info = Set<String>()
    for f in files {
        let t0 = now()
        let fh = FileHandle(forReadingAtPath: f)!
        guard let (off, len) = findJpeg(fh) else { print("no jpeg", f); continue }
        let t1 = now()
        fh.seek(toFileOffset: UInt64(off)); let data = fh.readData(ofLength: len); try? fh.close()
        let t2 = now()
        let src = CGImageSourceCreateWithData(data as CFData, nil)!
        let img = maxPx == 0 ? CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)!
            : CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: maxPx, kCGImageSourceShouldCacheImmediately: true, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)!
        let t3 = now()
        locate.append(t1-t0); read.append(t2-t1); decode.append(t3-t2); total.append(t3-t0)
        info.insert("\(img.width)x\(img.height) \(img.bytesPerRow*img.height/1_000_000)MB")
    }
    print("--", label, info)
    report("locate (parse IFDs)", locate); report("read JPEG bytes", read); report("decode (CacheImmediately)", decode); report("total", total)
}
