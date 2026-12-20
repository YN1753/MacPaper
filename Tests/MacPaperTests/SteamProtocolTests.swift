import Darwin
import Foundation
import Security
import Testing
import zlib
@testable import MacPaperCore
@testable import MacPaperSteam

@Suite("SteamProtocol")
struct SteamProtocolTests {
    @Test func protobufWireRoundTripAndUnknownFieldSkip() throws {
        var writer = ProtobufWriter()
        writer.writeUInt64Field(1, value: 76561198012345678)
        writer.writeSInt32Field(2, value: -12345)
        writer.writeFixed32Field(3, value: 0xDEAD_BEEF)
        writer.writeFixed64Field(4, value: 0x0102_0304_0506_0708)
        writer.writeStringField(5, value: "MacPaper Steam ✨")
        writer.writeBytesField(6, value: Data([0xAA, 0xBB, 0xCC]))
        writer.writeStringField(99, value: "unknown-field-to-skip")
        writer.writeSInt64Field(7, value: -9876543210123)
        writer.writeBoolField(8, value: true)

        var reader = ProtobufReader(data: writer.data)
        var gotU64: UInt64 = 0
        var gotS32: Int32 = 0
        var gotF32: UInt32 = 0
        var gotF64: UInt64 = 0
        var gotStr = ""
        var gotBytes = Data()
        var gotS64: Int64 = 0
        var gotBool = false
        var sawUnknown = false

        while let field = try reader.nextField() {
            switch field.fieldNumber {
            case 1: gotU64 = try reader.readUInt64()
            case 2: gotS32 = try reader.readSInt32()
            case 3: gotF32 = try reader.readFixed32()
            case 4: gotF64 = try reader.readFixed64()
            case 5: gotStr = try reader.readString()
            case 6: gotBytes = try reader.readBytes()
            case 7: gotS64 = try reader.readSInt64()
            case 8: gotBool = try reader.readBool()
            case 99:
                sawUnknown = true
                try reader.skipField(wireType: field.wireType)
            default:
                try reader.skipField(wireType: field.wireType)
            }
        }

        #expect(gotU64 == 76561198012345678)
        #expect(gotS32 == -12345)
        #expect(gotF32 == 0xDEAD_BEEF)
        #expect(gotF64 == 0x0102_0304_0506_0708)
        #expect(gotStr == "MacPaper Steam ✨")
        #expect(gotBytes == Data([0xAA, 0xBB, 0xCC]))
        #expect(gotS64 == -9876543210123)
        #expect(gotBool)
        #expect(sawUnknown)
    }

    @Test func cMsgMultiGzipUnpackingAndPacketFraming() throws {
        let p1 = SteamPacket(
            emsg: .clientHeartBeat,
            header: CMsgProtoBufHeader(steamID: 1234, clientSessionID: 42, jobIDSource: 7),
            body: Data([1, 2, 3])
        ).encode()
        let p2 = SteamPacket(
            emsg: .serviceMethodResponse,
            header: CMsgProtoBufHeader(jobIDTarget: 99, targetJobName: "PublishedFile.GetUserFiles#1", eresult: 1),
            body: Data("hello".utf8)
        ).encode()

        var rawMulti = Data()
        for pkt in [p1, p2] {
            var lenLE = UInt32(pkt.count).littleEndian
            withUnsafeBytes(of: &lenLE) { rawMulti.append(contentsOf: $0) }
            rawMulti.append(pkt)
        }

        let gzipped = try gzipCompress(rawMulti)
        let multi = CMsgMulti(sizeUnzipped: UInt32(rawMulti.count), messageBody: gzipped)
        let decodedMulti = try CMsgMulti.decode(multi.encode())
        let unpacked = try decodedMulti.unpackPackets()

        #expect(unpacked.count == 2)
        let out1 = try SteamPacket.decode(unpacked[0])
        let out2 = try SteamPacket.decode(unpacked[1])
        #expect(out1.emsg == .clientHeartBeat)
        #expect(out1.header.steamID == 1234)
        #expect(out1.header.clientSessionID == 42)
        #expect(out1.body == Data([1, 2, 3]))
        #expect(out2.emsg == .serviceMethodResponse)
        #expect(out2.header.jobIDTarget == 99)
        #expect(out2.header.targetJobName == "PublishedFile.GetUserFiles#1")
        #expect(out2.body == Data("hello".utf8))
    }

    @Test func rsaPKCS1DERAndPasswordEncryption() throws {
        // Generate an ephemeral 2048-bit RSA keypair using Security.framework
        let keyAttrs: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits: 2048
        ]
        var err: Unmanaged<CFError>?
        let privateKey = try #require(SecKeyCreateRandomKey(keyAttrs as CFDictionary, &err))
        let publicKey = try #require(SecKeyCopyPublicKey(privateKey))
        let rawPublicDER = try #require(SecKeyCopyExternalRepresentation(publicKey, &err) as Data?)

        // Parse modulus and exponent from DER SEQUENCE { INTEGER mod, INTEGER exp }
        let (derModData, expData) = try parseRSAPublicDER(rawPublicDER)
        // Strip DER sign padding byte so we explicitly test buildRSAPublicKeyDER adding 0x00 when MSB >= 0x80.
        let unsignedMod = (derModData.first == 0x00) ? derModData.dropFirst() : derModData[...]
        let modData = Data(unsignedMod)
        #expect((modData.first ?? 0) >= 0x80)

        let rebuiltDER = SteamCrypto.buildRSAPublicKeyDER(modulus: modData, exponent: expData)
        #expect(rebuiltDER[0] == 0x30)
        // Confirm DER SEQUENCE INTEGER modulus actually starts with 0x00 padding byte
        let (rebuiltMod, _) = try parseRSAPublicDER(rebuiltDER)
        #expect(rebuiltMod.first == 0x00)

        let secretPassword = "S3cr3t!SteamPassword"
        let base64Cipher = try SteamCrypto.rsaEncryptPassword(
            password: secretPassword,
            modulusHex: SteamCrypto.hexString(from: modData),
            exponentHex: SteamCrypto.hexString(from: expData)
        )
        let cipherData = try #require(Data(base64Encoded: base64Cipher))
        let decrypted = try #require(
            SecKeyCreateDecryptedData(privateKey, .rsaEncryptionPKCS1, cipherData as CFData, &err) as Data?
        )
        #expect(String(data: decrypted, encoding: .utf8) == secretPassword)
    }

    @Test func steamAES256RoundTripAndAdler32SeedZero() throws {
        let key = Data((0..<32).map { UInt8($0 * 7 + 3) })
        let plaintext = Data("materials/aurora_nebula_4k.tex\0".utf8)
        let encrypted = try SteamCrypto.encryptBuffer(plaintext, key: key)
        #expect(encrypted.count >= 32)
        #expect(encrypted.count % 16 == 0)

        let decrypted = try SteamCrypto.decryptBuffer(encrypted, key: key)
        #expect(decrypted == plaintext)

        // Verify Steam Adler-32 uses initial seed 0 (unlike zlib's seed 1)
        let sample = Data("Wikipedia".utf8)
        let steamAdler = SteamCrypto.adler32(sample) // seed = 0
        let zlibAdler = SteamCrypto.adler32(sample, seed: 1)
        #expect(steamAdler != zlibAdler)
        #expect(zlibAdler == 0x11E6_0398) // Standard RFC 1950 vector for "Wikipedia"
        // For seed = 0, s1 = sum(bytes) % 65521, s2 = sum(prefixSums) % 65521
        let expectedS1: UInt32 = sample.reduce(0) { ($0 + UInt32($1)) % 65_521 }
        #expect((steamAdler & 0xFFFF) == expectedS1)
    }

    @Test func chunkDecompressorsPKDeflateVZaAndVSZa() throws {
        let status = SteamDecompressor.selfCheck()
        #expect(status.zlibAvailable)
        #expect(status.liblzmaAvailable)
        #expect(status.libzstdAvailable)

        let payload = Data(repeating: 0x42, count: 2048) + Data("MacPaper-Steam-Chunk-Payload-Check-1234567890".utf8)
        let crc = SteamCrypto.crc32(payload)

        // 1. PKZIP raw Deflate (PK\x03\x04)
        let pkzip = try buildPKZIPSingleEntry(name: "z", payload: payload, crc: crc)
        let fromPK = try SteamDecompressor.decompressChunk(pkzip, expectedSize: payload.count)
        #expect(fromPK == payload)
        let fromUnzip = try SteamDecompressor.unzipSingleEntry(pkzip, preferredName: "z")
        #expect(fromUnzip == payload)

        // 2. VZa (VZip LZMA1 via system liblzma.5.dylib)
        let lzmaAlone = try encodeLZMAAlone(payload)
        #expect(lzmaAlone.count > 13)
        let props = lzmaAlone.prefix(5)
        let rawLZMA = lzmaAlone.dropFirst(13)
        var vza = Data([0x56, 0x5A, 0x61, 0x01, 0x02, 0x03, 0x04]) // "VZa" + 4B header
        vza.append(props)
        vza.append(rawLZMA)
        appendUInt32LE(crc, to: &vza)
        appendUInt32LE(UInt32(payload.count), to: &vza)
        appendUInt16LE(0x767A, to: &vza)

        let fromVZa = try SteamDecompressor.decompressChunk(vza, expectedSize: payload.count)
        #expect(fromVZa == payload)

        // 3. VSZa (VZstd via libzstd.1.dylib)
        let zstdCompressed = try encodeZstd(payload)
        var vsza = Data([0x56, 0x53, 0x5A, 0x61]) // "VSZa"
        appendUInt32LE(crc, to: &vsza)
        vsza.append(zstdCompressed)
        appendUInt32LE(crc, to: &vsza)
        appendUInt32LE(UInt32(payload.count), to: &vsza)
        appendUInt32LE(0, to: &vsza) // 4B reserved
        vsza.append(contentsOf: [0x7A, 0x73, 0x76]) // "zsv"

        let fromVSZa = try SteamDecompressor.decompressChunk(vsza, expectedSize: payload.count)
        #expect(fromVSZa == payload)
    }

    @Test func depotManifestEncryptedFilenamesAndPathTraversalProtection() throws {
        let depotKey = Data((0..<32).map { UInt8(0xA0 ^ ($0 * 3)) })
        let chunkData = Data("hello-depot".utf8)
        let chunk = DepotManifestChunk(
            sha: SteamCrypto.sha1(chunkData),
            checksum: SteamCrypto.adler32(chunkData),
            offset: 0,
            originalSize: UInt32(chunkData.count),
            compressedSize: UInt32(chunkData.count)
        )
        let files = [
            DepotManifestFile(
                filename: "materials\\scene.pkg",
                size: UInt64(chunkData.count),
                flags: 0,
                chunks: [chunk]
            )
        ]
        let meta = DepotManifestMetadata(
            depotID: 431960,
            manifestID: 9988776655,
            creationTime: 1700000000,
            filenamesEncrypted: true,
            totalUncompressedSize: UInt64(chunkData.count),
            totalCompressedSize: UInt64(chunkData.count),
            uniqueChunks: 1
        )

        let rawManifest = try DepotManifest.encodeRawForTesting(
            metadata: meta,
            files: files,
            encryptFilenamesWithKey: depotKey
        )
        let parsed = try DepotManifest.parseRaw(rawManifest, depotKey: depotKey)
        #expect(parsed.metadata.depotID == 431960)
        #expect(parsed.metadata.manifestID == 9988776655)
        #expect(!parsed.metadata.filenamesEncrypted)
        #expect(parsed.files.count == 1)
        #expect(parsed.files[0].filename == "materials/scene.pkg")
        #expect(parsed.files[0].chunks.count == 1)
        #expect(parsed.files[0].chunks[0].checksum == chunk.checksum)

        // Missing depot key fails loudly
        #expect(throws: DepotManifestError.self) {
            _ = try DepotManifest.parseRaw(rawManifest, depotKey: nil)
        }

        // Strict path traversal rejection
        let root = URL(fileURLWithPath: "/tmp/macpaper-root", isDirectory: true)
        let safe = try DepotManifest.validatedDestinationURL(for: "assets\\bg.tex", under: root)
        #expect(safe.path == "/tmp/macpaper-root/assets/bg.tex")

        for unsafePath in ["../escape.txt", "a/../../escape.txt", "/etc/passwd", "C:/Windows/win.ini", ""] {
            #expect(throws: DepotManifestError.self) {
                _ = try DepotManifest.validatedDestinationURL(for: unsafePath, under: root)
            }
        }
    }

    @Test func keychainSteamAccountSessionCodableRoundTrip() throws {
        let now = Date(timeIntervalSince1970: 1_735_000_000)
        let session = KeychainStore.SteamAccountSession(
            accountName: "mac_user",
            steamID: "76561198012345678",
            refreshToken: "eyJhbGciOiJFZERTQSJ9.test.sig",
            guardData: "guard-token-abc",
            savedAt: now
        )
        let encoded = try JSONEncoder().encode(session)
        let decoded = try JSONDecoder().decode(KeychainStore.SteamAccountSession.self, from: encoded)
        #expect(decoded == session)
    }

    @Test func keychainStoreEncryptedFilePersistenceAndPermissions() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
            .appendingPathComponent("MacPaperKeychainFileTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempDir) }

        let store = KeychainStore(
            service: "com.macpaper.test",
            storageDirectory: tempDir
        )

        let session = KeychainStore.SteamAccountSession(
            accountName: "secret_mac_user",
            steamID: "76561198012345678",
            refreshToken: "SUPER_SECRET_REFRESH_TOKEN_XYZ",
            guardData: "GUARD_DATA_SECRET",
            savedAt: Date(timeIntervalSince1970: 1_735_000_000)
        )
        #expect(store.saveSteamSession(session))
        #expect(store.saveAPIKey("MY_PRIVATE_STEAM_API_KEY_123"))

        let sessionFile = tempDir.appendingPathComponent("steam_session.enc")
        let apiKeyFile = tempDir.appendingPathComponent("steam_api_key.enc")
        #expect(fm.fileExists(atPath: sessionFile.path))
        #expect(fm.fileExists(atPath: apiKeyFile.path))

        // Verify POSIX 0600 permissions
        let sessionAttrs = try fm.attributesOfItem(atPath: sessionFile.path)
        let apiAttrs = try fm.attributesOfItem(atPath: apiKeyFile.path)
        #expect((sessionAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect((apiAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        // Verify on-disk contents are NOT plaintext
        let rawSessionBytes = try Data(contentsOf: sessionFile)
        let rawAPIBytes = try Data(contentsOf: apiKeyFile)
        #expect(rawSessionBytes.range(of: Data("SUPER_SECRET_REFRESH_TOKEN_XYZ".utf8)) == nil)
        #expect(rawSessionBytes.range(of: Data("secret_mac_user".utf8)) == nil)
        #expect(rawAPIBytes.range(of: Data("MY_PRIVATE_STEAM_API_KEY_123".utf8)) == nil)

        // Verify round-trip read and delete
        #expect(store.readSteamSession() == session)
        #expect(store.readAPIKey() == "MY_PRIVATE_STEAM_API_KEY_123")
        #expect(store.deleteSteamSession())
        #expect(store.deleteAPIKey())
        #expect(store.readSteamSession() == nil)
        #expect(store.readAPIKey() == nil)
    }

    @MainActor
    @Test func parseWorkshopIDFromNumericAndURLs() {
        #expect(SteamSessionManager.parseWorkshopID(from: "2948123456") == 2948123456)
        #expect(SteamSessionManager.parseWorkshopID(from: "  123456789 \n") == 123456789)
        #expect(SteamSessionManager.parseWorkshopID(from: "https://steamcommunity.com/sharedfiles/filedetails/?id=3099887766") == 3099887766)
        #expect(SteamSessionManager.parseWorkshopID(from: "https://steamcommunity.com/workshop/filedetails/?l=schinese&id=88776655") == 88776655)
        #expect(SteamSessionManager.parseWorkshopID(from: "not-a-workshop-id") == nil)
        #expect(SteamSessionManager.parseWorkshopID(from: "") == nil)
    }

    @MainActor
    @Test func libraryStoreIngestDownloadedWorkshopItem() async throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
            .appendingPathComponent("MacPaperIngestTests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let appSupport = tempDir.appendingPathComponent("AppSupport", isDirectory: true)
        let store = WallpaperLibraryStore(
            appSupportURL: appSupport,
            steamRootURL: tempDir.appendingPathComponent("NoSteam", isDirectory: true),
            autoScanOnInit: false
        )

        #expect(store.workshopDirectoryURL.path.hasSuffix("Workshop/431960"))
        #expect(fm.fileExists(atPath: store.workshopDirectoryURL.path))
        #expect(!store.isWorkshopItemInstalled("31415926"))

        let itemDir = store.workshopDirectoryURL.appendingPathComponent("31415926", isDirectory: true)
        try fm.createDirectory(at: itemDir, withIntermediateDirectories: true)
        try Data("<html><body>Steam Web Wallpaper</body></html>".utf8)
            .write(to: itemDir.appendingPathComponent("index.html"))
        try Data(#"{"title":"Workshop Aurora","type":"web","file":"index.html"}"#.utf8)
            .write(to: itemDir.appendingPathComponent("project.json"))

        let ingested = await store.ingestDownloadedWorkshopItem(at: itemDir, workshopID: "31415926")
        let item = try #require(ingested)
        #expect(item.id == "workshop-31415926")
        #expect(item.workshopID == "31415926")
        #expect(item.source == .steamLocal)
        #expect(item.title == "Workshop Aurora")
        #expect(store.isWorkshopItemInstalled("31415926"))
        #expect(store.installedWallpaper(forWorkshopID: "31415926")?.id == "workshop-31415926")
    }

    @Test func steam3CMCorrectedProtobufFieldNumbers() throws {
        // 1. EMsg.clientHello == 9805 and CMsgClientHello encodes field 1 = 65580
        #expect(EMsg.clientHello.rawValue == 9805)
        let helloData = CMsgClientHello(protocolVersion: 65580).encode()
        var helloReader = ProtobufReader(data: helloData)
        var helloProtoVer: UInt32 = 0
        while let field = try helloReader.nextField() {
            if field.fieldNumber == 1 { helloProtoVer = try helloReader.readUInt32() }
            else { try helloReader.skipField(wireType: field.wireType) }
        }
        #expect(helloProtoVer == 65580)

        // 2. CMsgClientLogon encodes fields 1, 3, 5, 6, 7, 8, 50, 96, 102, 108
        let logonData = CMsgClientLogon(
            protocolVersion: 65580,
            cellID: 42,
            clientPackageVersion: 1771,
            clientLanguage: "schinese",
            clientOSType: UInt32(bitPattern: -102),
            shouldRememberPassword: true,
            accountName: "testuser",
            machineName: "MacPaper-M5",
            supportsRateLimitResponse: true,
            accessToken: "jwt-token-xyz"
        ).encode()
        var seenLogonFields = Set<Int>()
        var logonAccountName = ""
        var logonToken = ""
        var logonMachine = ""
        var logonPkgVer: UInt32 = 0
        var logonLang = ""
        var logonSupportsRateLimit = false
        var logonReader = ProtobufReader(data: logonData)
        while let field = try logonReader.nextField() {
            seenLogonFields.insert(field.fieldNumber)
            switch field.fieldNumber {
            case 5: logonPkgVer = try logonReader.readUInt32()
            case 6: logonLang = try logonReader.readString()
            case 50: logonAccountName = try logonReader.readString()
            case 96: logonMachine = try logonReader.readString()
            case 102: logonSupportsRateLimit = try logonReader.readBool()
            case 108: logonToken = try logonReader.readString()
            default: try logonReader.skipField(wireType: field.wireType)
            }
        }
        #expect(seenLogonFields == [1, 3, 5, 6, 7, 8, 50, 96, 102, 108])
        #expect(logonPkgVer == 1771)
        #expect(logonLang == "schinese")
        #expect(logonAccountName == "testuser")
        #expect(logonMachine == "MacPaper-M5")
        #expect(logonSupportsRateLimit)
        #expect(logonToken == "jwt-token-xyz")

        // 3. CMsgClientLogonResponse decodes fields 1, 2, 3, 7, 20, 21
        var respW = ProtobufWriter()
        respW.writeInt32Field(1, value: 1)
        respW.writeInt32Field(2, value: 15)
        respW.writeInt32Field(3, value: 9)
        respW.writeUInt32Field(7, value: 108)
        respW.writeFixed64Field(20, value: 76561198000000001)
        respW.writeStringField(21, value: "US")
        let logonResp = try CMsgClientLogonResponse.decode(respW.data)
        #expect(logonResp.eresult == 1)
        #expect(logonResp.legacyOutOfGameHeartbeatSeconds == 15)
        #expect(logonResp.heartbeatSeconds == 9)
        #expect(logonResp.cellID == 108)
        #expect(logonResp.clientSuppliedSteamID == 76561198000000001)
        #expect(logonResp.ipCountryCode == "US")

        // 4. PublishedFileGetUserFilesResponse decodes field 1 (total), 2 (startIndex), 3 (publishedfiledetails)
        var itemW = ProtobufWriter()
        itemW.writeFixed64Field(2, value: 2948123456)
        itemW.writeStringField(16, value: "Cyberpunk Rain")
        var userFilesW = ProtobufWriter()
        userFilesW.writeUInt32Field(1, value: 75)
        userFilesW.writeUInt32Field(2, value: 50)
        userFilesW.writeBytesField(3, value: itemW.data)
        let userFilesResp = try PublishedFileGetUserFilesResponse.decode(userFilesW.data)
        #expect(userFilesResp.total == 75)
        #expect(userFilesResp.startIndex == 50)
        #expect(userFilesResp.items.count == 1)
        #expect(userFilesResp.items[0].publishedFileID == 2948123456)
        #expect(userFilesResp.items[0].title == "Cyberpunk Rain")

        // 5. SteamContentServer decodes field 13 (allowedAppIDs) and field 15 (priorityClass)
        var srvW = ProtobufWriter()
        srvW.writeStringField(1, value: "CDN")
        srvW.writeStringField(8, value: "cache.steamcontent.com")
        srvW.writeUInt32Field(13, value: 431960)
        srvW.writeUInt32Field(15, value: 2)
        let server = try SteamContentServer.decode(srvW.data)
        #expect(server.allowedAppIDs == [431960])
        #expect(server.priorityClass == 2)
    }

    @Test func workshopQueryAndSubscribeProtobufFields() throws {
        // 1. PublishedFileQueryFilesRequest encodes fields 1,3,5,6,7,8,11,14,17,18,20,21,22,37,39
        let qReqData = PublishedFileQueryFilesRequest(
            queryType: SteamWorkshopQueryType.textSearch.rawValue,
            page: 1,
            numPerPage: 24,
            appID: 431960,
            requiredTags: ["Scene", "4K"],
            excludedTags: ["Mature"],
            matchAllTags: true,
            searchText: "aurora",
            days: 30,
            cursor: "cursor_abc"
        ).encode()
        var qFields = Set<Int>()
        var qQueryType: UInt32 = 0
        var qAppID: UInt32 = 0
        var qSearch = ""
        var qCursor = ""
        var qReqTags: [String] = []
        var qExclTags: [String] = []
        var qr = ProtobufReader(data: qReqData)
        while let field = try qr.nextField() {
            qFields.insert(field.fieldNumber)
            switch field.fieldNumber {
            case 1: qQueryType = try qr.readUInt32()
            case 5: qAppID = try qr.readUInt32()
            case 6: qReqTags.append(try qr.readString())
            case 7: qExclTags.append(try qr.readString())
            case 11: qSearch = try qr.readString()
            case 39: qCursor = try qr.readString()
            default: try qr.skipField(wireType: field.wireType)
            }
        }
        let expectedFields: Set<Int> = [1, 3, 5, 6, 7, 8, 11, 14, 17, 18, 20, 21, 22, 37, 39]
        #expect(expectedFields.isSubset(of: qFields))
        #expect(qQueryType == 12)
        #expect(qAppID == 431960)
        #expect(qReqTags == ["Scene", "4K"])
        #expect(qExclTags == ["Mature"])
        #expect(qSearch == "aurora")
        #expect(qCursor == "cursor_abc")

        // 2. PublishedFileQueryFilesResponse decodes fields 1 (total), 2 (items), 3 (nextCursor)
        var itemW = ProtobufWriter()
        itemW.writeUInt64Field(2, value: 333444555)
        itemW.writeStringField(16, value: "Aurora M5")
        var respW = ProtobufWriter()
        respW.writeUInt32Field(1, value: 1200)
        respW.writeBytesField(2, value: itemW.data)
        respW.writeStringField(3, value: "next_cursor_123")
        let qResp = try PublishedFileQueryFilesResponse.decode(respW.data)
        #expect(qResp.total == 1200)
        #expect(qResp.items.count == 1)
        #expect(qResp.items[0].publishedFileID == 333444555)
        #expect(qResp.items[0].title == "Aurora M5")
        #expect(qResp.nextCursor == "next_cursor_123")

        // 3. PublishedFileSubscribeRequest encodes fields 1,2,3,4
        let subData = PublishedFileSubscribeRequest(
            publishedFileID: 333444555,
            listType: 1,
            appID: 431960,
            notifyClient: false
        ).encode()
        var sFields = Set<Int>()
        var sID: UInt64 = 0
        var sList: UInt32 = 0
        var sApp: Int32 = 0
        var sNotify = true
        var sr = ProtobufReader(data: subData)
        while let field = try sr.nextField() {
            sFields.insert(field.fieldNumber)
            switch field.fieldNumber {
            case 1: sID = try sr.readUInt64()
            case 2: sList = try sr.readUInt32()
            case 3: sApp = try sr.readInt32()
            case 4: sNotify = try sr.readBool()
            default: try sr.skipField(wireType: field.wireType)
            }
        }
        #expect(sFields == [1, 2, 3, 4])
        #expect(sID == 333444555)
        #expect(sList == 1)
        #expect(sApp == 431960)
        #expect(!sNotify)
    }

    @Test func decodeEncryptedChunkFormatCDNTokenAndThumbnailURL() throws {
        // 1. decodeEncryptedChunk: compress with PKZIP Deflate -> AES-256 encrypt -> decodeEncryptedChunk
        let depotKey = Data((0..<32).map { UInt8((0x55 ^ ($0 * 11)) & 0xFF) })
        let payload = Data("MacPaper-Encrypted-Workshop-Chunk-Test-Data!".utf8) + Data(repeating: 0x3A, count: 512)
        let pkzip = try buildPKZIPSingleEntry(name: "chunk", payload: payload, crc: SteamCrypto.crc32(payload))
        let encryptedChunk = try SteamCrypto.encryptBuffer(pkzip, key: depotKey)
        let expectedAdler = SteamCrypto.adler32(payload, seed: 0)

        let decoded = try WorkshopDownloadManager.decodeEncryptedChunk(
            encryptedChunk,
            depotKey: depotKey,
            expectedSize: payload.count,
            expectedChecksum: expectedAdler
        )
        #expect(decoded == payload)

        // Wrong Adler-32 checksum must throw
        #expect(throws: (any Error).self) {
            _ = try WorkshopDownloadManager.decodeEncryptedChunk(
                encryptedChunk,
                depotKey: depotKey,
                expectedSize: payload.count,
                expectedChecksum: expectedAdler ^ 1
            )
        }

        // 2. formatCDNTokenQuery
        #expect(WorkshopDownloadManager.formatCDNTokenQuery(nil) == "")
        #expect(WorkshopDownloadManager.formatCDNTokenQuery("") == "")
        #expect(WorkshopDownloadManager.formatCDNTokenQuery("?token=abc") == "?token=abc")
        #expect(WorkshopDownloadManager.formatCDNTokenQuery("token=abc") == "?token=abc")
        #expect(WorkshopDownloadManager.formatCDNTokenQuery("rawtok") == "?t=rawtok")

        // 3. SteamWorkshopItem.thumbnailURL(width:height:)
        let steamItem = SteamWorkshopItem(
            workshopID: 123,
            title: "Test",
            previewURL: URL(string: "https://images.steamusercontent.com/ugc/123/abc/")
        )
        let thumb = try #require(steamItem.thumbnailURL(width: 512, height: 288))
        let comps = try #require(URLComponents(url: thumb, resolvingAgainstBaseURL: false))
        let queryItems = comps.queryItems ?? []
        #expect(queryItems.first(where: { $0.name == "imw" })?.value == "512")
        #expect(queryItems.first(where: { $0.name == "imh" })?.value == "288")
        #expect(queryItems.first(where: { $0.name == "ima" })?.value == "fit")

        let externalItem = SteamWorkshopItem(
            workshopID: 456,
            title: "Other",
            previewURL: URL(string: "https://example.com/preview.png")
        )
        #expect(externalItem.thumbnailURL(width: 512, height: 288)?.absoluteString == "https://example.com/preview.png")
    }

    // MARK: - Test helpers

    private func gzipCompress(_ input: Data) throws -> Data {
        var stream = z_stream()
        let rc = deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard rc == Z_OK else { throw SteamPacketError.multiDecompressFailed(rc) }
        defer { deflateEnd(&stream) }

        var output = Data()
        var buf = [UInt8](repeating: 0, count: 16_384)
        let status: Int32 = input.withUnsafeBytes { rawIn in
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: rawIn.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(input.count)
            var st: Int32 = Z_OK
            repeat {
                let produced = buf.withUnsafeMutableBytes { rawOut in
                    stream.next_out = rawOut.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(rawOut.count)
                    st = deflate(&stream, Z_FINISH)
                    return rawOut.count - Int(stream.avail_out)
                }
                if produced > 0 { output.append(contentsOf: buf[0..<produced]) }
            } while st == Z_OK
            return st
        }
        guard status == Z_STREAM_END else { throw SteamPacketError.multiDecompressFailed(status) }
        return output
    }

    private func deflateRaw(_ input: Data) throws -> Data {
        var stream = z_stream()
        let rc = deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard rc == Z_OK else { throw SteamDecompressorError.zlibError(rc) }
        defer { deflateEnd(&stream) }

        var output = Data()
        var buf = [UInt8](repeating: 0, count: 16_384)
        let status: Int32 = input.withUnsafeBytes { rawIn in
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: rawIn.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(input.count)
            var st: Int32 = Z_OK
            repeat {
                let produced = buf.withUnsafeMutableBytes { rawOut in
                    stream.next_out = rawOut.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(rawOut.count)
                    st = deflate(&stream, Z_FINISH)
                    return rawOut.count - Int(stream.avail_out)
                }
                if produced > 0 { output.append(contentsOf: buf[0..<produced]) }
            } while st == Z_OK
            return st
        }
        guard status == Z_STREAM_END else { throw SteamDecompressorError.zlibError(status) }
        return output
    }

    private func buildPKZIPSingleEntry(name: String, payload: Data, crc: UInt32) throws -> Data {
        let compressed = try deflateRaw(payload)
        let nameBytes = Data(name.utf8)

        var out = Data()
        // Local File Header
        appendUInt32LE(0x0403_4B50, to: &out)
        appendUInt16LE(20, to: &out) // version needed
        appendUInt16LE(0, to: &out) // flags
        appendUInt16LE(8, to: &out) // method = Deflate
        appendUInt16LE(0, to: &out) // mod time
        appendUInt16LE(0, to: &out) // mod date
        appendUInt32LE(crc, to: &out)
        appendUInt32LE(UInt32(compressed.count), to: &out)
        appendUInt32LE(UInt32(payload.count), to: &out)
        appendUInt16LE(UInt16(nameBytes.count), to: &out)
        appendUInt16LE(0, to: &out) // extra length
        out.append(nameBytes)
        out.append(compressed)

        // Central Directory Header
        let cdOffset = UInt32(out.count)
        appendUInt32LE(0x0201_4B50, to: &out)
        appendUInt16LE(20, to: &out)
        appendUInt16LE(20, to: &out)
        appendUInt16LE(0, to: &out)
        appendUInt16LE(8, to: &out)
        appendUInt16LE(0, to: &out)
        appendUInt16LE(0, to: &out)
        appendUInt32LE(crc, to: &out)
        appendUInt32LE(UInt32(compressed.count), to: &out)
        appendUInt32LE(UInt32(payload.count), to: &out)
        appendUInt16LE(UInt16(nameBytes.count), to: &out)
        appendUInt16LE(0, to: &out)
        appendUInt16LE(0, to: &out)
        appendUInt16LE(0, to: &out)
        appendUInt16LE(0, to: &out)
        appendUInt32LE(0, to: &out)
        appendUInt32LE(0, to: &out) // local header offset
        out.append(nameBytes)
        let cdSize = UInt32(out.count) - cdOffset

        // End of Central Directory
        appendUInt32LE(0x0605_4B50, to: &out)
        appendUInt16LE(0, to: &out)
        appendUInt16LE(0, to: &out)
        appendUInt16LE(1, to: &out)
        appendUInt16LE(1, to: &out)
        appendUInt32LE(cdSize, to: &out)
        appendUInt32LE(cdOffset, to: &out)
        appendUInt16LE(0, to: &out)
        return out
    }

    private func encodeLZMAAlone(_ input: Data) throws -> Data {
        struct LZMAStream {
            var nextIn: UnsafePointer<UInt8>?
            var availIn: Int = 0
            var totalIn: UInt64 = 0
            var nextOut: UnsafeMutablePointer<UInt8>?
            var availOut: Int = 0
            var totalOut: UInt64 = 0
            var allocator: UnsafeRawPointer?
            var `internal`: UnsafeMutableRawPointer?
            var reservedPtr1: UnsafeMutableRawPointer?
            var reservedPtr2: UnsafeMutableRawPointer?
            var reservedPtr3: UnsafeMutableRawPointer?
            var reservedPtr4: UnsafeMutableRawPointer?
            var reservedInt1: UInt64 = 0
            var reservedInt2: UInt64 = 0
            var reservedInt3: Int = 0
            var reservedInt4: Int = 0
            var reservedEnum1: Int32 = 0
            var reservedEnum2: Int32 = 0
        }
        struct LZMAOptions {
            var dictSize: UInt32 = 0
            var presetDict: UnsafePointer<UInt8>? = nil
            var presetDictSize: UInt32 = 0
            var lc: UInt32 = 0
            var lp: UInt32 = 0
            var pb: UInt32 = 0
            var mode: Int32 = 0
            var niceLen: UInt32 = 0
            var mf: Int32 = 0
            var depth: UInt32 = 0
            var reservedInt1: UInt32 = 0
            var reservedInt2: UInt32 = 0
            var reservedInt3: UInt32 = 0
            var reservedInt4: UInt32 = 0
            var reservedInt5: UInt32 = 0
            var reservedInt6: UInt32 = 0
            var reservedInt7: UInt32 = 0
            var reservedInt8: UInt32 = 0
            var reservedEnum1: Int32 = 0
            var reservedEnum2: Int32 = 0
            var reservedEnum3: Int32 = 0
            var reservedEnum4: Int32 = 0
            var reservedPtr1: UnsafeRawPointer? = nil
            var reservedPtr2: UnsafeRawPointer? = nil
        }

        let handle = try #require(dlopen("/usr/lib/liblzma.5.dylib", RTLD_LAZY))
        let presetFn = unsafeBitCast(try #require(dlsym(handle, "lzma_lzma_preset")), to: (@convention(c) (UnsafeMutableRawPointer, UInt32) -> UInt8).self)
        let encoderFn = unsafeBitCast(try #require(dlsym(handle, "lzma_alone_encoder")), to: (@convention(c) (UnsafeMutableRawPointer, UnsafeRawPointer) -> Int32).self)
        let codeFn = unsafeBitCast(try #require(dlsym(handle, "lzma_code")), to: (@convention(c) (UnsafeMutableRawPointer, Int32) -> Int32).self)
        let endFn = unsafeBitCast(try #require(dlsym(handle, "lzma_end")), to: (@convention(c) (UnsafeMutableRawPointer) -> Void).self)

        var opts = LZMAOptions()
        let presetRC = withUnsafeMutablePointer(to: &opts) { presetFn(UnsafeMutableRawPointer($0), 6) }
        #expect(presetRC == 0)

        var stream = LZMAStream()
        let initRC = withUnsafeMutablePointer(to: &stream) { sPtr in
            withUnsafePointer(to: &opts) { oPtr in
                encoderFn(UnsafeMutableRawPointer(sPtr), UnsafeRawPointer(oPtr))
            }
        }
        #expect(initRC == 0)
        defer {
            withUnsafeMutablePointer(to: &stream) { endFn(UnsafeMutableRawPointer($0)) }
        }

        var output = Data(count: input.count + 4096)
        var produced = 0
        var rc: Int32 = 0
        input.withUnsafeBytes { rawIn in
            stream.nextIn = rawIn.bindMemory(to: UInt8.self).baseAddress
            stream.availIn = rawIn.count
            output.withUnsafeMutableBytes { rawOut in
                stream.nextOut = rawOut.bindMemory(to: UInt8.self).baseAddress
                stream.availOut = rawOut.count
                rc = withUnsafeMutablePointer(to: &stream) { codeFn(UnsafeMutableRawPointer($0), 3) }
                produced = rawOut.count - stream.availOut
            }
        }
        #expect(rc == 1)
        output.count = produced
        return output
    }

    private func encodeZstd(_ input: Data) throws -> Data {
        let paths = ["/opt/homebrew/lib/libzstd.1.dylib", "/usr/local/lib/libzstd.1.dylib"]
        var handle: UnsafeMutableRawPointer?
        for p in paths {
            if let h = dlopen(p, RTLD_LAZY) { handle = h; break }
        }
        let lib = try #require(handle)
        let boundFn = unsafeBitCast(try #require(dlsym(lib, "ZSTD_compressBound")), to: (@convention(c) (Int) -> Int).self)
        let compressFn = unsafeBitCast(try #require(dlsym(lib, "ZSTD_compress")), to: (@convention(c) (UnsafeMutableRawPointer?, Int, UnsafeRawPointer?, Int, Int32) -> Int).self)
        let isErrFn = unsafeBitCast(try #require(dlsym(lib, "ZSTD_isError")), to: (@convention(c) (Int) -> UInt32).self)

        let maxOut = boundFn(input.count)
        var out = Data(count: maxOut)
        let size = out.withUnsafeMutableBytes { rawOut in
            input.withUnsafeBytes { rawIn in
                compressFn(rawOut.baseAddress, maxOut, rawIn.baseAddress, input.count, 3)
            }
        }
        #expect(isErrFn(size) == 0)
        out.count = size
        return out
    }

    private func parseRSAPublicDER(_ der: Data) throws -> (Data, Data) {
        let bytes = [UInt8](der)
        var pos = 0
        func readLength() throws -> Int {
            let b = bytes[pos]; pos += 1
            if b < 0x80 { return Int(b) }
            let count = Int(b & 0x7F)
            var len = 0
            for _ in 0..<count {
                len = (len << 8) | Int(bytes[pos]); pos += 1
            }
            return len
        }
        #expect(bytes[pos] == 0x30); pos += 1
        _ = try readLength()
        #expect(bytes[pos] == 0x02); pos += 1
        let modLen = try readLength()
        let mod = Data(bytes[pos..<(pos + modLen)]); pos += modLen
        #expect(bytes[pos] == 0x02); pos += 1
        let expLen = try readLength()
        let exp = Data(bytes[pos..<(pos + expLen)])
        return (mod, exp)
    }

    private func appendUInt16LE(_ v: UInt16, to data: inout Data) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func appendUInt32LE(_ v: UInt32, to data: inout Data) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}
