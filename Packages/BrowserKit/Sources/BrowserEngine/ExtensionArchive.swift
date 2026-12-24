import Compression
import Foundation

/// Why a downloaded extension wasn't accepted.
enum ExtensionArchiveError: Error, Equatable, LocalizedError {
    case changed
    case invalidArchive(String)
    case tooLarge

    var errorDescription: String? {
        switch self {
        case .changed: "The download isn’t the version Oriv tested, so it wasn’t added."
        case .invalidArchive: "The download is damaged. Try again."
        case .tooLarge: "The download is larger than Oriv accepts."
        }
    }
}

/// A bounded reader for the ZIP archives inside extension packages.
/// Supports stored and DEFLATE entries; rejects ZIP64, encryption and unsafe paths.
enum ZipArchive {
    struct Entry: Equatable {
        let path: String
        let data: Data
    }
    static let maximumEntries = 4_096
    static let maximumExpandedSize = 128 * 1_024 * 1_024

    static func entries(_ archive: Data) throws -> [Entry] {
        func fail(_ reason: String) -> ExtensionArchiveError { .invalidArchive(reason) }
        guard archive.count >= 22 else { throw fail("no directory") }
        // The end-of-central-directory record is within the last 64 KiB + 22 bytes.
        let searchStart = max(0, archive.count - 22 - 65_535)
        var end: Int?
        var index = archive.count - 22
        while index >= searchStart {
            if archive.uint32LE(at: index) == 0x0605_4b50 { end = index; break }
            index -= 1
        }
        guard let end else { throw fail("no directory") }
        let count = Int(archive.uint16LE(at: end + 10))
        let directorySize = Int(archive.uint32LE(at: end + 12))
        let directoryOffset = Int(archive.uint32LE(at: end + 16))
        guard count <= maximumEntries else { throw ExtensionArchiveError.tooLarge }
        guard directoryOffset != 0xffff_ffff, directoryOffset + directorySize <= end else { throw fail("unsupported directory") }

        var result: [Entry] = []
        var expanded = 0
        var cursor = directoryOffset
        for _ in 0..<count {
            guard cursor + 46 <= end, archive.uint32LE(at: cursor) == 0x0201_4b50 else { throw fail("bad directory entry") }
            let flags = archive.uint16LE(at: cursor + 8)
            let method = archive.uint16LE(at: cursor + 10)
            let compressedSize = Int(archive.uint32LE(at: cursor + 20))
            let size = Int(archive.uint32LE(at: cursor + 24))
            let nameLength = Int(archive.uint16LE(at: cursor + 28))
            let extraLength = Int(archive.uint16LE(at: cursor + 30))
            let commentLength = Int(archive.uint16LE(at: cursor + 32))
            let localOffset = Int(archive.uint32LE(at: cursor + 42))
            guard cursor + 46 + nameLength <= end else { throw fail("bad directory entry") }
            let nameData = archive.subdata(in: cursor + 46..<cursor + 46 + nameLength)
            cursor += 46 + nameLength + extraLength + commentLength
            guard let name = String(data: nameData, encoding: .utf8) else { throw fail("bad file name") }
            if name.hasSuffix("/") { continue }
            guard flags & 0x1 == 0 else { throw fail("encrypted entry") }
            guard compressedSize != 0xffff_ffff, size != 0xffff_ffff, localOffset != 0xffff_ffff else { throw fail("ZIP64 entry") }
            let path = try safePath(name)
            expanded += size
            guard size <= maximumExpandedSize, expanded <= maximumExpandedSize else { throw ExtensionArchiveError.tooLarge }

            guard localOffset + 30 <= archive.count, archive.uint32LE(at: localOffset) == 0x0403_4b50 else { throw fail("bad file header") }
            let dataStart = localOffset + 30 + Int(archive.uint16LE(at: localOffset + 26)) + Int(archive.uint16LE(at: localOffset + 28))
            guard dataStart + compressedSize <= archive.count else { throw fail("truncated file") }
            let stored = archive.subdata(in: dataStart..<dataStart + compressedSize)
            let contents: Data
            switch method {
            case 0:
                guard stored.count == size else { throw fail("size mismatch") }
                contents = stored
            case 8:
                contents = try inflate(stored, expectedSize: size)
            default:
                throw fail("unsupported compression")
            }
            result.append(Entry(path: path, data: contents))
        }
        return result
    }

    /// Relative, normalized and inside the extension folder.
    static func safePath(_ name: String) throws -> String {
        let components = name.split(separator: "/", omittingEmptySubsequences: false)
        guard !name.isEmpty, !name.hasPrefix("/"), !name.contains("\\"), !name.contains("\0"),
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw ExtensionArchiveError.invalidArchive("unsafe path \(name)")
        }
        return name
    }

    static func inflate(_ data: Data, expectedSize: Int) throws -> Data {
        if expectedSize == 0 { return Data() }
        var output = Data(count: expectedSize)
        let written = output.withUnsafeMutableBytes { destination in
            data.withUnsafeBytes { source in
                // COMPRESSION_ZLIB is raw DEFLATE, the ZIP method 8 encoding.
                compression_decode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, expectedSize,
                                          source.bindMemory(to: UInt8.self).baseAddress!, data.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        guard written == expectedSize else { throw ExtensionArchiveError.invalidArchive("size mismatch") }
        return output
    }
}

extension Data {
    func uint16LE(at offset: Int) -> UInt16 {
        guard offset >= 0, offset + 2 <= count else { return 0 }
        return UInt16(self[startIndex + offset]) | UInt16(self[startIndex + offset + 1]) << 8
    }
    func uint32LE(at offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= count else { return 0 }
        return (0..<4).reduce(UInt32(0)) { $0 | UInt32(self[startIndex + offset + $1]) << (8 * UInt32($1)) }
    }
}
