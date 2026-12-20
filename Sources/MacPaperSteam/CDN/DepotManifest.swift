import Foundation

public enum DepotManifestError: Error, LocalizedError, Sendable {
    case invalidMagic(UInt32)
    case truncatedSection(String)
    case missingPayload
    case missingMetadata
    case missingDepotKey
    case invalidEncryptedFilename(String)
    case pathTraversalDetected(String)

    public var errorDescription: String? {
        switch self {
        case .invalidMagic(let magic):
            return String(format: "Unknown depot manifest magic: 0x%08X.", magic)
        case .truncatedSection(let name):
            return "Truncated depot manifest section: \(name)."
        case .missingPayload:
            return "Depot manifest is missing payload section."
        case .missingMetadata:
            return "Depot manifest is missing metadata section."
        case .missingDepotKey:
            return "Depot decryption key is required to decrypt manifest filenames."
        case .invalidEncryptedFilename(let detail):
            return "Failed to decrypt manifest filename: \(detail)."
        case .pathTraversalDetected(let path):
            return "Unsafe manifest file path rejected: \(path)."
        }
    }
}

public struct DepotManifestChunk: Sendable, Equatable, Hashable {
    public let sha: Data
    public let checksum: UInt32 // Steam Adler-32 (seed 0)
    public let offset: UInt64
    public let originalSize: UInt32
    public let compressedSize: UInt32

    public var chunkIDHex: String {
        SteamCrypto.hexString(from: sha)
    }

    public init(sha: Data, checksum: UInt32, offset: UInt64, originalSize: UInt32, compressedSize: UInt32) {
        self.sha = sha
        self.checksum = checksum
        self.offset = offset
        self.originalSize = originalSize
        self.compressedSize = compressedSize
    }
}

public struct DepotManifestFile: Sendable, Equatable {
    public var filename: String
    public var size: UInt64
    public var flags: UInt32
    public var shaFilename: Data
    public var shaContent: Data
    public var chunks: [DepotManifestChunk]
    public var linkTarget: String

    public var isDirectory: Bool {
        (flags & 0x40) != 0
    }

    public var normalizedRelativePath: String {
        filename
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
    }

    public init(
        filename: String,
        size: UInt64 = 0,
        flags: UInt32 = 0,
        shaFilename: Data = Data(),
        shaContent: Data = Data(),
        chunks: [DepotManifestChunk] = [],
        linkTarget: String = ""
    ) {
        self.filename = filename
        self.size = size
        self.flags = flags
        self.shaFilename = shaFilename
        self.shaContent = shaContent
        self.chunks = chunks
        self.linkTarget = linkTarget
    }
}

public struct DepotManifestMetadata: Sendable, Equatable {
    public var depotID: UInt32 = 0
    public var manifestID: UInt64 = 0
    public var creationTime: UInt32 = 0
    public var filenamesEncrypted: Bool = false
    public var totalUncompressedSize: UInt64 = 0
    public var totalCompressedSize: UInt64 = 0
    public var uniqueChunks: UInt32 = 0
    public var crcEncrypted: UInt32 = 0
    public var crcClear: UInt32 = 0

    public init(
        depotID: UInt32 = 0,
        manifestID: UInt64 = 0,
        creationTime: UInt32 = 0,
        filenamesEncrypted: Bool = false,
        totalUncompressedSize: UInt64 = 0,
        totalCompressedSize: UInt64 = 0,
        uniqueChunks: UInt32 = 0,
        crcEncrypted: UInt32 = 0,
        crcClear: UInt32 = 0
    ) {
        self.depotID = depotID
        self.manifestID = manifestID
        self.creationTime = creationTime
        self.filenamesEncrypted = filenamesEncrypted
        self.totalUncompressedSize = totalUncompressedSize
        self.totalCompressedSize = totalCompressedSize
        self.uniqueChunks = uniqueChunks
        self.crcEncrypted = crcEncrypted
        self.crcClear = crcClear
    }
}

/// Parser for Steam binary depot manifests (`0x71F617D0` payload, `0x1F4812BE` metadata,
/// `0x1B81B817` signature, `0x32C415AB` end marker).
public struct DepotManifest: Sendable, Equatable {
    public static let payloadMagic: UInt32 = 0x71F6_17D0
    public static let metadataMagic: UInt32 = 0x1F48_12BE
    public static let signatureMagic: UInt32 = 0x1B81_B817
    public static let endOfManifestMagic: UInt32 = 0x32C4_15AB

    public var metadata: DepotManifestMetadata
    public var files: [DepotManifestFile]

    public init(metadata: DepotManifestMetadata, files: [DepotManifestFile]) {
        self.metadata = metadata
        self.files = files
    }

    /// Parses a manifest downloaded from Steam CDN (automatically unzips PKZIP `"z"` archives).
    public static func parse(archiveOrRawData data: Data, depotKey: Data? = nil) throws -> DepotManifest {
        let rawData: Data
        if data.count >= 4,
           data[data.startIndex] == 0x50,
           data[data.startIndex + 1] == 0x4B,
           data[data.startIndex + 2] == 0x03,
           data[data.startIndex + 3] == 0x04 {
            rawData = try SteamDecompressor.unzipSingleEntry(data, preferredName: "z")
        } else {
            rawData = data
        }
        return try parseRaw(rawData, depotKey: depotKey)
    }

    public static func parseRaw(_ data: Data, depotKey: Data? = nil) throws -> DepotManifest {
        let bytes = [UInt8](data)
        var offset = 0
        var metadata: DepotManifestMetadata?
        var files: [DepotManifestFile]?

        while offset + 4 <= bytes.count {
            let magic = readUInt32LE(bytes, at: offset)
            offset += 4

            if magic == endOfManifestMagic {
                break
            }

            guard offset + 4 <= bytes.count else {
                throw DepotManifestError.truncatedSection("length")
            }
            let length = Int(readUInt32LE(bytes, at: offset))
            offset += 4
            guard length >= 0, offset + length <= bytes.count else {
                throw DepotManifestError.truncatedSection(String(format: "0x%08X", magic))
            }
            let sectionData = Data(bytes[offset..<(offset + length)])
            offset += length

            switch magic {
            case payloadMagic:
                files = try decodePayload(sectionData)
            case metadataMagic:
                metadata = try decodeMetadata(sectionData)
            case signatureMagic:
                // Signature section verified by Steam's CDN/manifest request code.
                break
            default:
                throw DepotManifestError.invalidMagic(magic)
            }
        }

        guard var parsedMetadata = metadata else {
            throw DepotManifestError.missingMetadata
        }
        guard var parsedFiles = files else {
            throw DepotManifestError.missingPayload
        }

        if parsedMetadata.filenamesEncrypted {
            guard let depotKey, !depotKey.isEmpty else {
                throw DepotManifestError.missingDepotKey
            }
            for i in parsedFiles.indices {
                let decryptedName = try decryptFilename(parsedFiles[i].filename, key: depotKey)
                parsedFiles[i].filename = decryptedName
                if !parsedFiles[i].linkTarget.isEmpty {
                    parsedFiles[i].linkTarget = try decryptFilename(parsedFiles[i].linkTarget, key: depotKey)
                }
            }
            parsedMetadata.filenamesEncrypted = false
        }

        return DepotManifest(metadata: parsedMetadata, files: parsedFiles)
    }

    /// Decrypts a single base64-encoded manifest filename using the depot AES-256 key.
    /// Uses `.ignoreUnknownCharacters` because Valve line-wraps base64 strings longer than 72 chars with `\n`.
    public static func decryptFilename(_ base64Ciphertext: String, key: Data) throws -> String {
        guard let encrypted = Data(base64Encoded: base64Ciphertext, options: .ignoreUnknownCharacters), !encrypted.isEmpty else {
            throw DepotManifestError.invalidEncryptedFilename("Invalid base64 string.")
        }
        let decrypted = try SteamCrypto.decryptBuffer(encrypted, key: key)
        // Trim trailing null terminators added by Steam.
        var bytes = [UInt8](decrypted)
        while let last = bytes.last, last == 0 {
            bytes.removeLast()
        }
        guard let str = String(bytes: bytes, encoding: .utf8) else {
            throw DepotManifestError.invalidEncryptedFilename("Decrypted filename is not valid UTF-8.")
        }
        return str.replacingOccurrences(of: "\\", with: "/")
    }

    /// Validates that a manifest relative path stays strictly inside `rootURL` (blocks path traversal & symlink escape).
    public static func validatedDestinationURL(for relativePath: String, under rootURL: URL) throws -> URL {
        let normalized = relativePath
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\0"))

        if normalized.isEmpty {
            throw DepotManifestError.pathTraversalDetected(relativePath)
        }
        if normalized.hasPrefix("/") || normalized.hasPrefix("~") || normalized.contains("\0") {
            throw DepotManifestError.pathTraversalDetected(relativePath)
        }
        // Reject Windows drive-letter prefixes like "C:/..." without blocking macOS names like "a:b.mp4".
        let utf8 = Array(normalized.utf8)
        if utf8.count >= 3,
           ((utf8[0] >= 65 && utf8[0] <= 90) || (utf8[0] >= 97 && utf8[0] <= 122)),
           utf8[1] == 58,
           utf8[2] == 47 {
            throw DepotManifestError.pathTraversalDetected(relativePath)
        }

        let components = normalized.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.isEmpty else {
            throw DepotManifestError.pathTraversalDetected(relativePath)
        }
        for comp in components {
            if comp == "." || comp == ".." {
                throw DepotManifestError.pathTraversalDetected(relativePath)
            }
        }

        let standardizedRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL
        let destination = components.reduce(standardizedRoot) { acc, part in
            acc.appendingPathComponent(String(part))
        }.resolvingSymlinksInPath().standardizedFileURL

        let rootPath = standardizedRoot.path.hasSuffix("/") ? standardizedRoot.path : standardizedRoot.path + "/"
        guard destination.path.hasPrefix(rootPath) else {
            throw DepotManifestError.pathTraversalDetected(relativePath)
        }
        return destination
    }

    /// Serializes a minimal raw manifest binary (useful for round-trip unit tests).
    public static func encodeRawForTesting(
        metadata: DepotManifestMetadata,
        files: [DepotManifestFile],
        encryptFilenamesWithKey depotKey: Data? = nil
    ) throws -> Data {
        var metaOut = metadata
        var filesOut = files

        if let depotKey {
            metaOut.filenamesEncrypted = true
            for i in filesOut.indices {
                let nameBytes = Data((filesOut[i].filename + "\0").utf8)
                let encrypted = try SteamCrypto.encryptBuffer(nameBytes, key: depotKey)
                filesOut[i].filename = encrypted.base64EncodedString()
            }
        }

        var payloadWriter = ProtobufWriter()
        for file in filesOut {
            payloadWriter.writeMessageField(1) { fw in
                fw.writeStringField(1, value: file.filename)
                fw.writeUInt64Field(2, value: file.size)
                fw.writeUInt32Field(3, value: file.flags)
                if !file.shaFilename.isEmpty { fw.writeBytesField(4, value: file.shaFilename) }
                if !file.shaContent.isEmpty { fw.writeBytesField(5, value: file.shaContent) }
                for chunk in file.chunks {
                    fw.writeMessageField(6) { cw in
                        cw.writeBytesField(1, value: chunk.sha)
                        cw.writeFixed32Field(2, value: chunk.checksum)
                        cw.writeUInt64Field(3, value: chunk.offset)
                        cw.writeUInt32Field(4, value: chunk.originalSize)
                        cw.writeUInt32Field(5, value: chunk.compressedSize)
                    }
                }
                if !file.linkTarget.isEmpty { fw.writeStringField(7, value: file.linkTarget) }
            }
        }

        var metaWriter = ProtobufWriter()
        metaWriter.writeUInt32Field(1, value: metaOut.depotID)
        metaWriter.writeUInt64Field(2, value: metaOut.manifestID)
        metaWriter.writeUInt32Field(3, value: metaOut.creationTime)
        metaWriter.writeBoolField(4, value: metaOut.filenamesEncrypted)
        metaWriter.writeUInt64Field(5, value: metaOut.totalUncompressedSize)
        metaWriter.writeUInt64Field(6, value: metaOut.totalCompressedSize)
        metaWriter.writeUInt32Field(7, value: metaOut.uniqueChunks)
        metaWriter.writeUInt32Field(8, value: metaOut.crcEncrypted)
        metaWriter.writeUInt32Field(9, value: metaOut.crcClear)

        var out = Data()
        appendSection(magic: payloadMagic, data: payloadWriter.data, to: &out)
        appendSection(magic: metadataMagic, data: metaWriter.data, to: &out)
        appendSection(magic: signatureMagic, data: Data(), to: &out)
        var end = endOfManifestMagic.littleEndian
        withUnsafeBytes(of: &end) { out.append(contentsOf: $0) }
        return out
    }

    // MARK: - Private decoding

    private static func appendSection(magic: UInt32, data: Data, to out: inout Data) {
        var m = magic.littleEndian
        var len = UInt32(data.count).littleEndian
        withUnsafeBytes(of: &m) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &len) { out.append(contentsOf: $0) }
        out.append(data)
    }

    private static func decodePayload(_ data: Data) throws -> [DepotManifestFile] {
        var files: [DepotManifestFile] = []
        var reader = ProtobufReader(data: data)
        while let field = try reader.nextField() {
            switch field.fieldNumber {
            case 1:
                let mappingData = try reader.readBytes()
                files.append(try decodeFileMapping(mappingData))
            default:
                try reader.skipField(wireType: field.wireType)
            }
        }
        return files
    }

    private static func decodeFileMapping(_ data: Data) throws -> DepotManifestFile {
        var file = DepotManifestFile(filename: "")
        var reader = ProtobufReader(data: data)
        while let field = try reader.nextField() {
            switch field.fieldNumber {
            case 1: file.filename = try reader.readString()
            case 2: file.size = try reader.readUInt64()
            case 3: file.flags = try reader.readUInt32()
            case 4: file.shaFilename = try reader.readBytes()
            case 5: file.shaContent = try reader.readBytes()
            case 6: file.chunks.append(try decodeChunkData(reader.readBytes()))
            case 7: file.linkTarget = try reader.readString()
            default: try reader.skipField(wireType: field.wireType)
            }
        }
        return file
    }

    private static func decodeChunkData(_ data: Data) throws -> DepotManifestChunk {
        var sha = Data()
        var crc: UInt32 = 0
        var offset: UInt64 = 0
        var originalSize: UInt32 = 0
        var compressedSize: UInt32 = 0

        var reader = ProtobufReader(data: data)
        while let field = try reader.nextField() {
            switch field.fieldNumber {
            case 1: sha = try reader.readBytes()
            case 2:
                crc = field.wireType == 5 ? try reader.readFixed32() : try reader.readUInt32()
            case 3: offset = try reader.readUInt64()
            case 4: originalSize = try reader.readUInt32()
            case 5: compressedSize = try reader.readUInt32()
            default: try reader.skipField(wireType: field.wireType)
            }
        }
        return DepotManifestChunk(
            sha: sha,
            checksum: crc,
            offset: offset,
            originalSize: originalSize,
            compressedSize: compressedSize
        )
    }

    private static func decodeMetadata(_ data: Data) throws -> DepotManifestMetadata {
        var meta = DepotManifestMetadata()
        var reader = ProtobufReader(data: data)
        while let field = try reader.nextField() {
            switch field.fieldNumber {
            case 1: meta.depotID = try reader.readUInt32()
            case 2: meta.manifestID = try reader.readUInt64()
            case 3: meta.creationTime = try reader.readUInt32()
            case 4: meta.filenamesEncrypted = try reader.readBool()
            case 5: meta.totalUncompressedSize = try reader.readUInt64()
            case 6: meta.totalCompressedSize = try reader.readUInt64()
            case 7: meta.uniqueChunks = try reader.readUInt32()
            case 8: meta.crcEncrypted = try reader.readUInt32()
            case 9: meta.crcClear = try reader.readUInt32()
            default: try reader.skipField(wireType: field.wireType)
            }
        }
        return meta
    }

    private static func readUInt32LE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }
}
