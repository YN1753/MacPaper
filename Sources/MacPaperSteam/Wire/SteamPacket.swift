import Foundation
import zlib

public enum EMsg: UInt32, Sendable, Equatable {
    case invalid = 0
    case multi = 1
    case serviceMethodResponse = 147
    case serviceMethodCallFromClient = 151
    case clientHeartBeat = 703
    case clientLogOff = 706
    case clientLogOnResponse = 751
    case clientLicenseList = 780
    case clientGetDepotDecryptionKey = 5438
    case clientGetDepotDecryptionKeyResponse = 5439
    case clientLogon = 5514
    case serviceMethodCallFromClientNonAuthed = 9804
    case clientHello = 9805
}

public enum SteamPacketError: Error, LocalizedError, Sendable {
    case packetTooShort(Int)
    case headerLengthOutOfBounds(headerLen: Int, packetLen: Int)
    case nonProtoPacket(rawEMsg: UInt32)
    case multiDecompressFailed(Int32)
    case multiPayloadTruncated

    public var errorDescription: String? {
        switch self {
        case .packetTooShort(let len):
            return "Steam packet too short (\(len) bytes)."
        case .headerLengthOutOfBounds(let headerLen, let packetLen):
            return "Steam packet header length \(headerLen) exceeds packet length \(packetLen)."
        case .nonProtoPacket(let rawEMsg):
            return "Received non-protobuf Steam packet (EMsg=\(rawEMsg))."
        case .multiDecompressFailed(let code):
            return "Failed to inflate CMsgMulti payload (zlib error \(code))."
        case .multiPayloadTruncated:
            return "Truncated sub-packet inside CMsgMulti payload."
        }
    }
}

/// Subset of Valve's `CMsgProtoBufHeader` used for CM framing and RPC routing.
public struct CMsgProtoBufHeader: Sendable, Equatable {
    public var steamID: UInt64?
    public var clientSessionID: Int32?
    public var jobIDSource: UInt64?
    public var jobIDTarget: UInt64?
    public var targetJobName: String?
    public var eresult: Int32?
    public var errorMessage: String?

    public init(
        steamID: UInt64? = nil,
        clientSessionID: Int32? = nil,
        jobIDSource: UInt64? = nil,
        jobIDTarget: UInt64? = nil,
        targetJobName: String? = nil,
        eresult: Int32? = nil,
        errorMessage: String? = nil
    ) {
        self.steamID = steamID
        self.clientSessionID = clientSessionID
        self.jobIDSource = jobIDSource
        self.jobIDTarget = jobIDTarget
        self.targetJobName = targetJobName
        self.eresult = eresult
        self.errorMessage = errorMessage
    }

    public func encode() -> Data {
        var w = ProtobufWriter()
        if let steamID { w.writeFixed64Field(1, value: steamID) }
        if let clientSessionID { w.writeInt32Field(2, value: clientSessionID) }
        if let jobIDSource { w.writeFixed64Field(10, value: jobIDSource) }
        if let jobIDTarget { w.writeFixed64Field(11, value: jobIDTarget) }
        if let targetJobName { w.writeStringField(12, value: targetJobName) }
        if let eresult { w.writeInt32Field(13, value: eresult) }
        if let errorMessage { w.writeStringField(14, value: errorMessage) }
        return w.data
    }

    public static func decode(_ data: Data) throws -> CMsgProtoBufHeader {
        var header = CMsgProtoBufHeader()
        var reader = ProtobufReader(data: data)
        while let field = try reader.nextField() {
            switch field.fieldNumber {
            case 1:
                header.steamID = try reader.readFixed64()
            case 2:
                header.clientSessionID = try reader.readInt32()
            case 10:
                header.jobIDSource = try reader.readFixed64()
            case 11:
                header.jobIDTarget = try reader.readFixed64()
            case 12:
                header.targetJobName = try reader.readString()
            case 13:
                header.eresult = try reader.readInt32()
            case 14:
                header.errorMessage = try reader.readString()
            default:
                try reader.skipField(wireType: field.wireType)
            }
        }
        return header
    }
}

/// Framed protobuf message sent over Steam CM WebSockets (`wss://<host>/cmsocket/`).
public struct SteamPacket: Sendable, Equatable {
    public static let protoMask: UInt32 = 0x8000_0000

    public var rawEMsg: UInt32
    public var header: CMsgProtoBufHeader
    public var body: Data

    public var emsg: EMsg {
        EMsg(rawValue: rawEMsg) ?? .invalid
    }

    public init(emsg: EMsg, header: CMsgProtoBufHeader = CMsgProtoBufHeader(), body: Data = Data()) {
        self.rawEMsg = emsg.rawValue
        self.header = header
        self.body = body
    }

    public init(rawEMsg: UInt32, header: CMsgProtoBufHeader = CMsgProtoBufHeader(), body: Data = Data()) {
        self.rawEMsg = rawEMsg & ~Self.protoMask
        self.header = header
        self.body = body
    }

    public func encode() -> Data {
        let headerBytes = header.encode()
        var out = Data(capacity: 8 + headerBytes.count + body.count)
        var maskedEMsg = (rawEMsg | Self.protoMask).littleEndian
        var headerLen = UInt32(headerBytes.count).littleEndian
        withUnsafeBytes(of: &maskedEMsg) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: &headerLen) { out.append(contentsOf: $0) }
        out.append(headerBytes)
        out.append(body)
        return out
    }

    public static func decode(_ data: Data) throws -> SteamPacket {
        guard data.count >= 8 else {
            throw SteamPacketError.packetTooShort(data.count)
        }
        let bytes = [UInt8](data)
        let maskedEMsg = UInt32(bytes[0])
            | (UInt32(bytes[1]) << 8)
            | (UInt32(bytes[2]) << 16)
            | (UInt32(bytes[3]) << 24)
        guard (maskedEMsg & protoMask) != 0 else {
            throw SteamPacketError.nonProtoPacket(rawEMsg: maskedEMsg)
        }
        let headerLenU32 = UInt32(bytes[4])
            | (UInt32(bytes[5]) << 8)
            | (UInt32(bytes[6]) << 16)
            | (UInt32(bytes[7]) << 24)
        let headerLen = Int(headerLenU32)
        guard headerLen >= 0, 8 + headerLen <= bytes.count else {
            throw SteamPacketError.headerLengthOutOfBounds(headerLen: headerLen, packetLen: bytes.count)
        }
        let headerData = Data(bytes[8..<(8 + headerLen)])
        let bodyData = Data(bytes[(8 + headerLen)...])
        let header = try CMsgProtoBufHeader.decode(headerData)
        return SteamPacket(rawEMsg: maskedEMsg & ~protoMask, header: header, body: bodyData)
    }
}

/// Decoder for `CMsgMulti` (EMsg = 1), supporting zlib/gzip auto-detect via `inflateInit2_(47)`.
public struct CMsgMulti: Sendable, Equatable {
    public var sizeUnzipped: UInt32
    public var messageBody: Data

    public init(sizeUnzipped: UInt32 = 0, messageBody: Data = Data()) {
        self.sizeUnzipped = sizeUnzipped
        self.messageBody = messageBody
    }

    public func encode() -> Data {
        var w = ProtobufWriter()
        if sizeUnzipped > 0 {
            w.writeUInt32Field(1, value: sizeUnzipped)
        }
        if !messageBody.isEmpty {
            w.writeBytesField(2, value: messageBody)
        }
        return w.data
    }

    public static func decode(_ data: Data) throws -> CMsgMulti {
        var multi = CMsgMulti()
        var reader = ProtobufReader(data: data)
        while let field = try reader.nextField() {
            switch field.fieldNumber {
            case 1:
                multi.sizeUnzipped = try reader.readUInt32()
            case 2:
                multi.messageBody = try reader.readBytes()
            default:
                try reader.skipField(wireType: field.wireType)
            }
        }
        return multi
    }

    /// Unpacks all nested binary Steam packets inside this `CMsgMulti`.
    public func unpackPackets() throws -> [Data] {
        let payload: Data
        if sizeUnzipped > 0 {
            payload = try Self.inflateAutoDetect(messageBody, expectedSize: Int(sizeUnzipped))
        } else {
            payload = messageBody
        }

        let bytes = [UInt8](payload)
        var offset = 0
        var packets: [Data] = []
        while offset < bytes.count {
            guard offset + 4 <= bytes.count else {
                throw SteamPacketError.multiPayloadTruncated
            }
            let subLen = Int(
                UInt32(bytes[offset])
                    | (UInt32(bytes[offset + 1]) << 8)
                    | (UInt32(bytes[offset + 2]) << 16)
                    | (UInt32(bytes[offset + 3]) << 24)
            )
            offset += 4
            guard subLen >= 0, offset + subLen <= bytes.count else {
                throw SteamPacketError.multiPayloadTruncated
            }
            packets.append(Data(bytes[offset..<(offset + subLen)]))
            offset += subLen
        }
        return packets
    }

    static func inflateAutoDetect(_ input: Data, expectedSize: Int) throws -> Data {
        guard !input.isEmpty else { return Data() }
        let outCap = max(expectedSize, input.count * 2, 1024)
        var stream = z_stream()
        let initStatus = inflateInit2_(&stream, 47, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else {
            throw SteamPacketError.multiDecompressFailed(initStatus)
        }
        defer { inflateEnd(&stream) }

        var output = Data()
        output.reserveCapacity(outCap)
        var chunk = [UInt8](repeating: 0, count: 65_536)

        let inflateResult: Int32 = input.withUnsafeBytes { rawIn in
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: rawIn.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(input.count)

            var status: Int32 = Z_OK
            repeat {
                let produced: Int = chunk.withUnsafeMutableBytes { rawOut in
                    stream.next_out = rawOut.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(rawOut.count)
                    status = inflate(&stream, Z_NO_FLUSH)
                    return rawOut.count - Int(stream.avail_out)
                }
                if produced > 0 {
                    output.append(contentsOf: chunk[0..<produced])
                }
            } while status == Z_OK
            return status
        }

        guard inflateResult == Z_STREAM_END else {
            throw SteamPacketError.multiDecompressFailed(inflateResult)
        }
        return output
    }
}
