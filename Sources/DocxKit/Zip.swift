import Compression
import Foundation

/// The zip a .docx is: its members read, and the whole written again with some members replaced and the rest copied
/// as they were packed, byte for byte (their local headers, data and descriptors), so a part left alone can't
/// come back different. Stored or deflated members only, no ZIP64 or encryption: Word writes neither.
public struct ZipFile: Sendable {
    public struct Member: Sendable {
        public let name: String
        let method: UInt16
        let flags: UInt16
        let time: UInt16
        let date: UInt16
        let crc: UInt32
        let compressedSize: Int
        let size: Int
        let localOffset: Int
        /// The member's local header, data and any data descriptor, as they lie in the file.
        let localRange: Range<Int>
        /// Its central directory record as it was, offset and all (the offset is put right on writing).
        let central: Data
    }

    public enum Failure: Error, Equatable {
        case notZip, unsupported, corrupt, tooBig
        /// A member named so that it could point outside the package (`../x`, `/x`), or named twice.
        case badName(String)
    }

    /// Above this, a member unpacked is a zip bomb: the longest pleading's document.xml is a few megabytes.
    public static let maxMemberBytes = 256 << 20
    /// All the members unpacked in one reading of a file (`read(_:budget:)`), at most this.
    public static let maxArchiveBytes = 512 << 20

    public let data: Data
    /// The members in the order the central directory lists them (the order they're written back in).
    public private(set) var members: [Member] = []
    private var index: [String: Int] = [:]

    public init(url: URL) throws {
        try self.init(data: Data(contentsOf: url))
    }

    public init(data given: Data) throws {
        // Its own copy, counted from 0, so a slice handed in can't shift the offsets below.
        let data = Data(given)
        self.data = data
        guard data.count >= 22 else { throw Failure.notZip }
        // The end of central directory record: 22 bytes, then a comment of up to 64 KB.
        var end = -1
        var position = data.count - 22
        let lowest = max(0, data.count - 22 - 0xFFFF)
        while position >= lowest {
            if u32(position) == 0x0605_4B50 { end = position; break }
            position -= 1
        }
        guard end >= 0 else { throw Failure.notZip }
        let count = Int(u16(end + 10)), directorySize = Int(u32(end + 12)), directoryOffset = Int(u32(end + 16))
        guard count != 0xFFFF, directoryOffset != 0xFFFF_FFFF else { throw Failure.unsupported }
        guard directoryOffset + directorySize <= data.count else { throw Failure.corrupt }
        var cursor = directoryOffset
        for _ in 0..<count {
            guard cursor + 46 <= data.count, u32(cursor) == 0x0201_4B50 else { throw Failure.corrupt }
            let nameLength = Int(u16(cursor + 28)), extraLength = Int(u16(cursor + 30))
            let commentLength = Int(u16(cursor + 32))
            let recordEnd = cursor + 46 + nameLength + extraLength + commentLength
            guard recordEnd <= data.count else { throw Failure.corrupt }
            let name = String(decoding: data[cursor + 46 ..< cursor + 46 + nameLength], as: UTF8.self)
            guard Self.isSafe(name), index[name] == nil else { throw Failure.badName(name) }
            let flags = u16(cursor + 8), method = u16(cursor + 10)
            guard flags & 1 == 0 else { throw Failure.unsupported }                 // encrypted
            let compressedSize = Int(u32(cursor + 20)), size = Int(u32(cursor + 24))
            let localOffset = Int(u32(cursor + 42))
            guard compressedSize != 0xFFFF_FFFF, size != 0xFFFF_FFFF, localOffset != 0xFFFF_FFFF
            else { throw Failure.unsupported }
            guard localOffset + 30 <= data.count, u32(localOffset) == 0x0403_4B50 else { throw Failure.corrupt }
            let start = localOffset + 30 + Int(u16(localOffset + 26)) + Int(u16(localOffset + 28))
            var stop = start + compressedSize
            guard stop <= data.count else { throw Failure.corrupt }
            // A data descriptor follows the data when bit 3 is set: CRC and sizes, with or without its signature.
            if flags & 8 != 0 {
                stop += stop + 4 <= data.count && u32(stop) == 0x0807_4B50 ? 16 : 12
                guard stop <= data.count else { throw Failure.corrupt }
            }
            index[name] = members.count
            members.append(Member(name: name, method: method, flags: flags, time: u16(cursor + 12),
                                  date: u16(cursor + 14), crc: u32(cursor + 16), compressedSize: compressedSize,
                                  size: size, localOffset: localOffset, localRange: localOffset ..< stop,
                                  central: Data(data[cursor ..< recordEnd])))
            cursor = recordEnd
        }
    }

    /// A name that stays inside the package: no absolute path, no `..`, no backslashes or NULs.
    static func isSafe(_ name: String) -> Bool {
        guard !name.isEmpty, !name.hasPrefix("/"), !name.contains("\\"), !name.contains("\0") else { return false }
        return !name.split(separator: "/", omittingEmptySubsequences: false).contains("..")
    }

    public func contains(_ name: String) -> Bool { index[name] != nil }

    /// The unpacked bytes of member `name`, or nil when there's no such member. Throws `tooBig` past
    /// `maxMemberBytes`.
    public func read(_ name: String) throws -> Data? {
        var budget = Self.maxArchiveBytes
        return try read(name, budget: &budget)
    }

    /// The same, counted against `budget`, the bytes a reading of several members may still unpack (start it at
    /// `maxArchiveBytes`): throws `tooBig` when the member would take more, and takes its size off when it doesn't.
    /// The budget is the caller's, so the archive holds nothing that changes and can be read from any thread.
    public func read(_ name: String, budget: inout Int) throws -> Data? {
        guard let at = index[name] else { return nil }
        let member = members[at]
        if member.method == 0, member.compressedSize != member.size { throw Failure.corrupt }
        guard member.size <= Self.maxMemberBytes, member.size <= budget else { throw Failure.tooBig }
        budget -= member.size
        let start = member.localOffset + 30 + Int(u16(member.localOffset + 26)) + Int(u16(member.localOffset + 28))
        let packed = data[start ..< start + member.compressedSize]
        let out: Data
        switch member.method {
        case 0: out = Data(packed)
        case 8: out = try Self.inflate(packed, size: member.size)
        default: throw Failure.unsupported
        }
        guard Self.crc32(out) == member.crc else { throw Failure.corrupt }
        return out
    }

    /// The zip again: each member in `replacing` written anew (deflated), the rest copied as they were packed; names
    /// not in it yet are added at the end, in the order given.
    public func rewritten(replacing: [(name: String, data: Data)]) throws -> Data {
        var fresh: [String: Data] = [:]
        var added: [(String, Data)] = []
        for (name, data) in replacing {
            guard Self.isSafe(name) else { throw Failure.badName(name) }
            if index[name] != nil { fresh[name] = data } else { added.append((name, data)) }
        }
        var writer = Writer()
        for member in members {
            if let data = fresh[member.name] {
                writer.add(member.name, data, time: member.time, date: member.date)
            } else {
                writer.copy(member, from: data)
            }
        }
        let (time, date) = Self.dosNow()
        for (name, data) in added { writer.add(name, data, time: time, date: date) }
        return writer.finish()
    }

    /// A new zip of these members, in this order (for tests, and for new documents).
    public static func make(_ members: [(name: String, data: Data)]) -> Data {
        var writer = Writer()
        let (time, date) = dosNow()
        for (name, data) in members { writer.add(name, data, time: time, date: date) }
        return writer.finish()
    }

    private struct Writer {
        var out = Data()
        var directory = Data()
        var count = 0

        mutating func copy(_ member: Member, from source: Data) {
            let offset = out.count
            out.append(source[member.localRange])
            var central = member.central
            central.replaceSubrange(42 ..< 46, with: le32(UInt32(offset)))
            directory.append(central)
            count += 1
        }

        mutating func add(_ name: String, _ data: Data, time: UInt16, date: UInt16) {
            let packed = ZipFile.deflate(data)
            let method: UInt16 = packed == nil ? 0 : 8
            let body = packed ?? data
            let crc = ZipFile.crc32(data)
            let nameBytes = Data(name.utf8)
            // Bit 11: the name is UTF-8.
            let flags: UInt16 = nameBytes.allSatisfy({ $0 < 0x80 }) ? 0 : 0x0800
            let offset = out.count
            var local = Data()
            local.append(le32(0x0403_4B50)); local.append(le16(20)); local.append(le16(flags))
            local.append(le16(method)); local.append(le16(time)); local.append(le16(date)); local.append(le32(crc))
            local.append(le32(UInt32(body.count))); local.append(le32(UInt32(data.count)))
            local.append(le16(UInt16(nameBytes.count))); local.append(le16(0)); local.append(nameBytes)
            out.append(local)
            out.append(body)
            var central = Data()
            central.append(le32(0x0201_4B50)); central.append(le16(20)); central.append(le16(20))
            central.append(le16(flags)); central.append(le16(method)); central.append(le16(time))
            central.append(le16(date)); central.append(le32(crc)); central.append(le32(UInt32(body.count)))
            central.append(le32(UInt32(data.count))); central.append(le16(UInt16(nameBytes.count)))
            central.append(le16(0)); central.append(le16(0)); central.append(le16(0)); central.append(le16(0))
            central.append(le32(0)); central.append(le32(UInt32(offset))); central.append(nameBytes)
            directory.append(central)
            count += 1
        }

        mutating func finish() -> Data {
            let offset = out.count
            out.append(directory)
            out.append(le32(0x0605_4B50)); out.append(le16(0)); out.append(le16(0))
            out.append(le16(UInt16(count))); out.append(le16(UInt16(count)))
            out.append(le32(UInt32(directory.count))); out.append(le32(UInt32(offset))); out.append(le16(0))
            return out
        }
    }

    // MARK: Packing

    /// Raw DEFLATE (RFC 1951, what a zip holds: Compression's ZLIB is that), or nil when packing doesn't pay.
    static func deflate(_ data: Data) -> Data? {
        guard data.count > 64 else { return nil }
        let capacity = data.count + data.count / 16 + 1024
        var out = Data(count: capacity)
        let written = out.withUnsafeMutableBytes { target in
            data.withUnsafeBytes { source in
                compression_encode_buffer(target.bindMemory(to: UInt8.self).baseAddress!, capacity,
                                          source.bindMemory(to: UInt8.self).baseAddress!, data.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0, written < data.count else { return nil }
        return out.prefix(written)
    }

    /// `data` as gzip (RFC 1952), for an answer sent compressed; nil when packing doesn't pay.
    public static func gzip(_ data: Data) -> Data? {
        guard let packed = deflate(data) else { return nil }
        var out = Data([0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 3])
        out.append(packed)
        out.append(le32(crc32(data)))
        out.append(le32(UInt32(truncatingIfNeeded: data.count)))
        return out
    }

    static func inflate(_ packed: Data, size: Int) throws -> Data {
        if size == 0 { return Data() }
        var out = Data(count: size)
        let written = out.withUnsafeMutableBytes { target in
            packed.withUnsafeBytes { source in
                compression_decode_buffer(target.bindMemory(to: UInt8.self).baseAddress!, size,
                                          source.bindMemory(to: UInt8.self).baseAddress!, packed.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw Failure.corrupt }
        return out
    }

    private static let crcTable: [UInt32] = (0..<256).map { n in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { bytes in
            for byte in bytes { crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        }
        return crc ^ 0xFFFF_FFFF
    }

    static func dosNow() -> (UInt16, UInt16) {
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date())
        let hour: Int = parts.hour ?? 0, minute: Int = parts.minute ?? 0, second: Int = parts.second ?? 0
        let year: Int = max(0, (parts.year ?? 1980) - 1980), month: Int = parts.month ?? 1, day: Int = parts.day ?? 1
        let time = UInt16(truncatingIfNeeded: hour << 11 | minute << 5 | second / 2)
        let date = UInt16(truncatingIfNeeded: year << 9 | month << 5 | day)
        return (time, date)
    }

    private func u16(_ offset: Int) -> UInt16 {
        UInt16(data[data.startIndex + offset]) | UInt16(data[data.startIndex + offset + 1]) << 8
    }

    private func u32(_ offset: Int) -> UInt32 {
        UInt32(u16(offset)) | UInt32(u16(offset + 2)) << 16
    }
}

private func le16(_ value: UInt16) -> Data { Data([UInt8(value & 0xFF), UInt8(value >> 8)]) }
private func le32(_ value: UInt32) -> Data { le16(UInt16(value & 0xFFFF)) + le16(UInt16(value >> 16)) }
