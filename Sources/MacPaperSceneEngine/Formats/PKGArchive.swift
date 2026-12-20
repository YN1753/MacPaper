import Foundation

public enum PKGError: Error, LocalizedError, Sendable {
    case invalidMagic(String)
    case unsupportedVersion(String)
    case truncatedHeader
    case invalidEntryPath
    case entryOutOfBounds(path: String)
    case tooManyEntries(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidMagic(let magic):
            return "Invalid PKG archive magic header: '\(magic)'."
        case .unsupportedVersion(let version):
            return "Unsupported PKG archive version: '\(version)'."
        case .truncatedHeader:
            return "PKG archive header is truncated or corrupt."
        case .invalidEntryPath:
            return "PKG archive contains an invalid UTF-8 entry path."
        case .entryOutOfBounds(let path):
            return "PKG archive entry '\(path)' exceeds file bounds."
        case .tooManyEntries(let count):
            return "PKG archive declares an unreasonable entry count: \(count)."
        }
    }
}

public struct PKGEntry: Sendable, Hashable, Identifiable {
    public var id: String { path }
    public let path: String
    public let offset: UInt32
    public let length: UInt32

    public init(path: String, offset: UInt32, length: UInt32) {
        self.path = path
        self.offset = offset
        self.length = length
    }
}

/// Reader and writer for Wallpaper Engine `PKGV0001`..`PKGV0022` binary archives.
public final class PKGArchive: @unchecked Sendable {
    public let version: String
    public let entries: [PKGEntry]

    private let rawData: Data
    private let dataStartOffset: Int
    private let lookupByNormalizedPath: [String: PKGEntry]

    public convenience init(url: URL) throws {
        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        try self.init(data: data)
    }

    public init(data: Data) throws {
        self.rawData = data
        var cursor = BinaryReader(data: data)

        let versionString = try cursor.readLengthPrefixedUTF8String()
        guard versionString.hasPrefix("PKGV"), versionString.count == 8 else {
            throw PKGError.invalidMagic(versionString)
        }
        let versionNumberString = String(versionString.dropFirst(4))
        guard let versionNumber = Int(versionNumberString), (1...99).contains(versionNumber) else {
            throw PKGError.unsupportedVersion(versionString)
        }
        self.version = versionString

        let entryCount = Int(try cursor.readUInt32())
        guard entryCount >= 0 && entryCount <= 100_000 else {
            throw PKGError.tooManyEntries(entryCount)
        }

        var parsedEntries: [PKGEntry] = []
        parsedEntries.reserveCapacity(entryCount)

        for _ in 0..<entryCount {
            let path = try cursor.readLengthPrefixedUTF8String()
            let offset = try cursor.readUInt32()
            let length = try cursor.readUInt32()
            parsedEntries.append(PKGEntry(path: path, offset: offset, length: length))
        }

        self.dataStartOffset = cursor.offset
        var lookup: [String: PKGEntry] = [:]
        lookup.reserveCapacity(parsedEntries.count)

        let totalSize = UInt64(data.count)
        let baseOffset = UInt64(dataStartOffset)
        for entry in parsedEntries {
            let start = baseOffset &+ UInt64(entry.offset)
            let end = start &+ UInt64(entry.length)
            guard end >= start && end <= totalSize else {
                throw PKGError.entryOutOfBounds(path: entry.path)
            }
            lookup[Self.normalizePath(entry.path)] = entry
        }

        self.entries = parsedEntries
        self.lookupByNormalizedPath = lookup
    }

    public func listPaths() -> [String] {
        entries.map(\.path)
    }

    public func contains(path: String) -> Bool {
        lookupByNormalizedPath[Self.normalizePath(path)] != nil
    }

    public func data(forPath path: String) -> Data? {
        guard let entry = lookupByNormalizedPath[Self.normalizePath(path)] else {
            return nil
        }
        let start = dataStartOffset + Int(entry.offset)
        let end = start + Int(entry.length)
        guard start >= 0 && end <= rawData.count && start <= end else {
            return nil
        }
        let sliceStart = rawData.startIndex + start
        let sliceEnd = rawData.startIndex + end
        return rawData.subdata(in: sliceStart..<sliceEnd)
    }

    /// Builds a valid Wallpaper Engine `PKGV00xx` archive from an array of `(path, data)` tuples.
    public static func build(entries: [(path: String, data: Data)], version: String = "PKGV0018") -> Data {
        var header = Data()
        appendLengthPrefixedUTF8(version, to: &header)
        appendUInt32(UInt32(entries.count), to: &header)

        var payload = Data()
        payload.reserveCapacity(entries.reduce(0) { $0 + $1.data.count })

        for (rawPath, content) in entries {
            let normalized = rawPath.replacingOccurrences(of: "\\", with: "/")
            let offset = UInt32(payload.count)
            let length = UInt32(content.count)
            appendLengthPrefixedUTF8(normalized, to: &header)
            appendUInt32(offset, to: &header)
            appendUInt32(length, to: &header)
            payload.append(content)
        }

        var archive = Data()
        archive.reserveCapacity(header.count + payload.count)
        archive.append(header)
        archive.append(payload)
        return archive
    }

    public static func normalizePath(_ path: String) -> String {
        var cleaned = path
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix("./") {
            cleaned.removeFirst(2)
        }
        while cleaned.hasPrefix("/") {
            cleaned.removeFirst()
        }
        return cleaned.lowercased()
    }

    private static func appendUInt32(_ value: UInt32, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendLengthPrefixedUTF8(_ string: String, to data: inout Data) {
        let utf8 = Array(string.utf8)
        appendUInt32(UInt32(utf8.count), to: &data)
        data.append(contentsOf: utf8)
    }

    private struct BinaryReader {
        let data: Data
        var offset: Int = 0

        mutating func readUInt32() throws -> UInt32 {
            guard offset + 4 <= data.count else {
                throw PKGError.truncatedHeader
            }
            let base = data.startIndex + offset
            let v = UInt32(data[base]) |
                    (UInt32(data[base + 1]) << 8) |
                    (UInt32(data[base + 2]) << 16) |
                    (UInt32(data[base + 3]) << 24)
            offset += 4
            return v
        }

        mutating func readLengthPrefixedUTF8String() throws -> String {
            let length = Int(try readUInt32())
            guard length >= 0 && length <= 4096 && offset + length <= data.count else {
                throw PKGError.truncatedHeader
            }
            let start = data.startIndex + offset
            let end = start + length
            let slice = data.subdata(in: start..<end)
            offset += length
            guard let str = String(data: slice, encoding: .utf8) else {
                throw PKGError.invalidEntryPath
            }
            return str
        }
    }
}
