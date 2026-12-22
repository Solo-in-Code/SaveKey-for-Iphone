// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import CZlib

/// Reads files out of a small ZIP archive, in memory: enough for the ones Safari exports.
/// Archives over 4 GB (ZIP64) aren't supported.
struct ZipReader {
    enum Failure: Error { case notAZip, encrypted, damaged, tooLarge }

    struct Entry {
        let name: String
        fileprivate let method: UInt16
        fileprivate let isEncrypted: Bool
        fileprivate let compressedSize: Int
        let size: Int
        fileprivate let headerOffset: Int
    }

    let entries: [Entry]
    private let bytes: [UInt8]

    static func isZip(_ data: Data) -> Bool { data.starts(with: [0x50, 0x4B, 0x03, 0x04]) }

    init(_ data: Data) throws {
        bytes = [UInt8](data)
        guard bytes.count >= 22 else { throw Failure.notAZip }
        // The end record is last, before a comment of at most 65535 bytes.
        var end = bytes.count - 22
        let stop = max(0, end - 65_535)
        while end >= stop, ZipReader.u32(bytes, end) != 0x0605_4B50 { end -= 1 }
        guard end >= stop else { throw Failure.notAZip }

        let count = Int(ZipReader.u16(bytes, end + 10) ?? 0)
        var at = Int(ZipReader.u32(bytes, end + 16) ?? 0)
        var found: [Entry] = []
        for _ in 0..<count {
            guard ZipReader.u32(bytes, at) == 0x0201_4B50,
                  let flags = ZipReader.u16(bytes, at + 8), let method = ZipReader.u16(bytes, at + 10),
                  let compressed = ZipReader.u32(bytes, at + 20), let size = ZipReader.u32(bytes, at + 24),
                  let nameLength = ZipReader.u16(bytes, at + 28), let extraLength = ZipReader.u16(bytes, at + 30),
                  let commentLength = ZipReader.u16(bytes, at + 32), let offset = ZipReader.u32(bytes, at + 42),
                  at + 46 + Int(nameLength) <= bytes.count else { throw Failure.damaged }
            let name = String(decoding: bytes[(at + 46)..<(at + 46 + Int(nameLength))], as: UTF8.self)
            found.append(Entry(name: name, method: method, isEncrypted: flags & 1 != 0,
                               compressedSize: Int(compressed), size: Int(size), headerOffset: Int(offset)))
            at += 46 + Int(nameLength) + Int(extraLength) + Int(commentLength)
        }
        entries = found
    }

    /// The contents of `entry`; never more than `limit` bytes, whatever the archive claims.
    func contents(of entry: Entry, limit: Int) throws -> Data {
        guard !entry.isEncrypted else { throw Failure.encrypted }
        guard entry.size <= limit else { throw Failure.tooLarge }
        let at = entry.headerOffset
        guard ZipReader.u32(bytes, at) == 0x0403_4B50,
              let nameLength = ZipReader.u16(bytes, at + 26), let extraLength = ZipReader.u16(bytes, at + 28)
        else { throw Failure.damaged }
        let start = at + 30 + Int(nameLength) + Int(extraLength)
        guard start + entry.compressedSize <= bytes.count else { throw Failure.damaged }
        let packed = Array(bytes[start..<(start + entry.compressedSize)])
        switch entry.method {
        case 0: return Data(packed)
        case 8: return try ZipReader.inflateRaw(packed, limit: limit)
        default: throw Failure.damaged
        }
    }

    private static func inflateRaw(_ packed: [UInt8], limit: Int) throws -> Data {
        guard !packed.isEmpty else { return Data() }
        var stream = z_stream()
        // Negative window bits: raw deflate data, without a zlib or gzip header.
        guard inflateInit2_(&stream, -15, zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw Failure.damaged
        }
        defer { inflateEnd(&stream) }
        var input = packed
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        let chunk = buffer.count
        try input.withUnsafeMutableBufferPointer { source in
            stream.next_in = source.baseAddress
            stream.avail_in = uInt(source.count)
            var status = Z_OK
            while status != Z_STREAM_END {
                try buffer.withUnsafeMutableBufferPointer { target in
                    stream.next_out = target.baseAddress
                    stream.avail_out = uInt(chunk)
                    status = inflate(&stream, Z_NO_FLUSH)
                    let written = chunk - Int(stream.avail_out)
                    guard status == Z_OK || status == Z_STREAM_END, written > 0 || status == Z_STREAM_END else {
                        throw Failure.damaged
                    }
                    output.append(target.baseAddress!, count: written)
                    guard output.count <= limit else { throw Failure.tooLarge }
                }
            }
        }
        return output
    }

    // Little-endian numbers; nil past the end of the file.
    private static func u16(_ b: [UInt8], _ at: Int) -> UInt16? {
        guard at >= 0, at + 2 <= b.count else { return nil }
        return UInt16(b[at]) | UInt16(b[at + 1]) << 8
    }

    private static func u32(_ b: [UInt8], _ at: Int) -> UInt32? {
        guard let low = u16(b, at), let high = u16(b, at + 2) else { return nil }
        return UInt32(low) | UInt32(high) << 16
    }
}
