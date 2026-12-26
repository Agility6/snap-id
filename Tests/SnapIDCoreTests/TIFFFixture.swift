import Foundation

struct TIFFFixture {
    var data: Data
    let littleEndian: Bool

    init(littleEndian: Bool = true, size: Int = 256) {
        self.littleEndian = littleEndian
        data = Data(repeating: 0, count: size)
        write(UInt16(littleEndian ? 0x4949 : 0x4D4D), at: 0)
        write(UInt16(42), at: 2)
        write(UInt32(8), at: 4)
    }

    mutating func write<T: FixedWidthInteger>(_ value: T, at offset: Int) {
        withUnsafeBytes(of: littleEndian ? value.littleEndian : value.bigEndian) { bytes in
            data.replaceSubrange(offset..<(offset + bytes.count), with: bytes)
        }
    }

    mutating func ifd(_ offset: Int, _ entries: [(UInt16, UInt16, UInt32, UInt32)], next: UInt32 = 0) {
        write(UInt16(entries.count), at: offset)
        var cursor = offset + 2
        for (tag, type, count, value) in entries {
            write(tag, at: cursor)
            write(type, at: cursor + 2)
            write(count, at: cursor + 4)
            if type == 3 && count == 1 {
                write(UInt16(value), at: cursor + 8)
            } else {
                write(value, at: cursor + 8)
            }
            cursor += 12
        }
        write(next, at: cursor)
    }
}
