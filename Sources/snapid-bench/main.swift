import Foundation
import SnapIDCore

private let usage = """
Usage: snapid-bench <folder> [--all] [--expect-size WIDTHxHEIGHT]
       snapid-bench <folder> --snapshot
       snapid-bench <folder> --scan
       snapid-bench <folder> --focus [count]
       snapid-bench <folder> --replay right@30hz [count]
  --focus    Time first full-size requests after browsing (default: 40 photos).
  --replay   Select 200 photos by default, counting only already decoded hits.
  --all    Decode NEF previews recursively instead of only the current folder.
  --scan   Read the current folder's metadata and sidecar ratings without decoding.
"""

private func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

private func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
private func ms(_ ticks: UInt64) -> Double { Double(ticks) / 1_000_000 }

private func scan(_ folder: URL) throws {
    let start = now()
    let result = try FolderScanner.scan(folder)
    let time = ms(now() - start)
    let photos = result.session.photos
    let dated = photos.lazy.filter { $0.captureDate != nil }.count
    print("photos=\(photos.count) ratings=\(result.ratingCount) dated=\(dated) issues=\(result.issues.count)",
          String(format: "scan_ms=%.3f", time))
    for issue in result.issues { print("ERROR \(issue.url.path): \(issue.error)") }
    if !result.issues.isEmpty { exit(1) }
}

private struct Sample {
    let locate: Double
    let read: Double
    let decode: Double
    let size: String
    var extraction: Double { locate + read }
    var total: Double { extraction + decode }
}

private func measure(_ url: URL) throws -> Sample {
    let start = now()
    let reader = try PreviewReader(url)
    let located = now()
    let jpeg = try reader.read()
    let read = now()
    let image = try jpeg.decode()
    let decoded = now()
    return Sample(locate: ms(located - start), read: ms(read - located), decode: ms(decoded - read),
                  size: "\(image.width)x\(image.height)")
}

private func report(_ label: String, _ values: [Double]) {
    let sorted = values.sorted()
    let count = sorted.count
    let p50 = sorted[(count - 1) / 2]
    let p90 = sorted[(count * 9 - 1) / 10]
    print(label, String(format: "p50=%.3f p90=%.3f max=%.3f ms", p50, p90, sorted[count - 1]))
}

private func benchmark(_ folder: URL, recursive: Bool, expected: String?) throws {
    var options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]
    if !recursive { options.insert(.skipsSubdirectoryDescendants) }
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
    guard let urls = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys),
        options: options, errorHandler: { url, error in fail("\(url.path): \(error)") }) else {
        fail("Cannot enumerate \(folder.path)")
    }
    var files: [URL] = []
    for case let url as URL in urls where url.pathExtension.lowercased() == "nef" {
        let values = try url.resourceValues(forKeys: keys)
        if values.isRegularFile == true && values.isSymbolicLink != true { files.append(url) }
    }
    guard !files.isEmpty else { fail("No NEF files in \(folder.path)") }
    var samples: [Sample] = []
    var dimensions: [String: Int] = [:]
    for file in files.sorted(by: { $0.path < $1.path }) {
        do {
            let sample = try autoreleasepool { try measure(file) }
            dimensions[sample.size, default: 0] += 1
            if let expected, expected != sample.size {
                print("ERROR \(file.path): expected \(expected), got \(sample.size)")
                continue
            }
            samples.append(sample)
        } catch {
            print("ERROR \(file.path): \(error)")
        }
    }
    print("files=\(files.count) ok=\(samples.count) failed=\(files.count - samples.count) sizes=\(dimensions)")
    if !samples.isEmpty {
        report("locate", samples.map(\.locate))
        report("read+select", samples.map(\.read))
        report("locate+read", samples.map(\.extraction))
        report("decode", samples.map(\.decode))
        report("total", samples.map(\.total))
    }
    if samples.count != files.count { exit(1) }
}

private func replay(_ folder: URL, rate: Int, count: Int) async throws {
    let photos = try FolderScanner.scan(folder).session.photos
    guard photos.count > count else { fail("Replay requires a start photo plus \(count) NEFs") }
    let cache = PreviewCache.browse(photos: photos, targetPixels: 3024)
    _ = await cache.select(0)
    let first = try await cache.image(at: 0).image
    let interval = 1_000_000_000 / UInt64(rate)
    var hits = 0
    var late = 0
    var elapsed: [Double] = []
    let start = now()
    for index in 1...count {
        let deadline = start + UInt64(index) * interval
        let current = now()
        if current < deadline { try await Task.sleep(nanoseconds: deadline - current) }
        let requested = now()
        if requested > deadline + interval { late += 1 }
        if await cache.select(index) != nil {
            hits += 1
        } else {
            _ = try await cache.image(at: index)
        }
        elapsed.append(ms(now() - requested))
    }
    let peak = await cache.peakBytes
    await cache.cancel()
    print("rate=\(rate)Hz first=\(first.width)x\(first.height) hits=\(hits)/\(count) late=\(late) peak_cache_bytes=\(peak)",
          String(format: "hit_rate=%.2f%%", Double(hits) * 100 / Double(count)))
    report("request+wait", elapsed)
    if peak > 512 * 1024 * 1024 || (rate == 30 && (hits * 100 < count * 95 || late > 0)) { exit(1) }
}

private func focus(_ folder: URL, count: Int) async throws {
    let photos = try FolderScanner.scan(folder).session.photos
    guard photos.count >= count else { fail("Focus requires at least \(count) NEFs") }
    let cache = PreviewCache.browse(photos: photos, targetPixels: 3024)
    var samples: [Double] = []
    var reused = 0
    for index in 0..<count {
        await cache.select(index)
        let preview = try await cache.image(at: index)
        let start = now()
        let full = try await cache.fullResolution(at: index)
        let latency = ms(now() - start)
        guard CGSize(width: full.width, height: full.height) == preview.pixels else {
            fail("Unexpected full resolution for index \(index)")
        }
        if preview.isNative { reused += 1 } else { samples.append(latency) }
    }
    let peak = await cache.peakBytes
    await cache.cancel()
    print("checked=\(count) already_native=\(reused) upgrades=\(samples.count) peak_cache_bytes=\(peak)")
    guard !samples.isEmpty else { fail("No downsampled previews to upgrade") }
    report("full-resolution", samples)
    if peak > 512 * 1024 * 1024 || samples.sorted()[(samples.count * 9 - 1) / 10] > 60 { exit(1) }
}

SnapIDEngine.checkABI()
private var args = CommandLine.arguments.dropFirst()
if args.first == "--help" { print(usage); exit(0) }
guard let path = args.popFirst(), !path.hasPrefix("--") else { fail(usage, code: 2) }
let folder = URL(fileURLWithPath: path, isDirectory: true)
do {
    if args.elementsEqual(["--snapshot"]) {
        try snapshot(folder)
    } else if args.elementsEqual(["--scan"]) {
        try scan(folder)
    } else if args.first == "--focus" {
        args.removeFirst()
        guard let count = Int(args.popFirst() ?? "40"), count > 0, args.isEmpty else { fail(usage, code: 2) }
        try await focus(folder, count: count)
    } else if args.first == "--replay" {
        args.removeFirst()
        guard let spec = args.popFirst(), let match = spec.wholeMatch(of: /right@([0-9]+)hz/),
              let rate = Int(match.1), (1...120).contains(rate),
              let count = Int(args.popFirst() ?? "200"), count > 0, args.isEmpty else { fail(usage, code: 2) }
        try await replay(folder, rate: rate, count: count)
    } else {
        var recursive = false
        var expected: String?
        while let arg = args.popFirst() {
            switch arg {
            case "--all": recursive = true
            case "--expect-size":
                guard let size = args.popFirst(), size.wholeMatch(of: /[1-9][0-9]*x[1-9][0-9]*/) != nil else {
                    fail(usage, code: 2)
                }
                expected = size
            default: fail(usage, code: 2)
            }
        }
        try benchmark(folder, recursive: recursive, expected: expected)
    }
} catch {
    fail(String(describing: error))
}
