import Foundation

public enum ProtobufWireError: Error, LocalizedError, Sendable {
    case unexpectedEOF
    case invalidVarint
    case invalidWireType(UInt8)
    case invalidUTF8
    case negativeLength(Int64)
    case recursionLimitExceeded

    public var errorDescription: String? {
        switch self {
        case .unexpectedEOF:
            return "Unexpected end of protobuf buffer."
        case .invalidVarint:
            return "Invalid or overflowing protobuf varint."
        case .invalidWireType(let wireType):
            return "Unsupported protobuf wire type: \(wireType)."
        case .invalidUTF8:
            return "Invalid UTF-8 string in protobuf message."
        case .negativeLength(let length):
            return "Invalid negative length in protobuf message: \(length)."
        case .recursionLimitExceeded:
            return "Protobuf nesting limit exceeded."
        }
    }
}

/// Zero-dependency binary protobuf encoder supporting standard wire types 0, 1, 2, and 5.
public struct ProtobufWriter: Sendable {
    public private(set) var data: Data

    public init(capacity: Int = 64) {
        self.data = Data(capacity: capacity)
    }

    public mutating func writeTag(fieldNumber: Int, wireType: UInt8) {
        let key = (UInt64(fieldNumber) << 3) | UInt64(wireType & 0x07)
        appendVarint(key)
    }

    public mutating func appendVarint(_ value: UInt64) {
        var v = value
        while v >= 0x80 {
            data.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
        data.append(UInt8(v))
    }

    public mutating func appendFixed32(_ value: UInt32) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    public mutating func appendFixed64(_ value: UInt64) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    public static func zigzagEncode32(_ value: Int32) -> UInt32 {
        UInt32(bitPattern: (value << 1) ^ (value >> 31))
    }

    public static func zigzagEncode64(_ value: Int64) -> UInt64 {
        UInt64(bitPattern: (value << 1) ^ (value >> 63))
    }

    public mutating func writeUInt32Field(_ fieldNumber: Int, value: UInt32) {
        writeTag(fieldNumber: fieldNumber, wireType: 0)
        appendVarint(UInt64(value))
    }

    public mutating func writeUInt64Field(_ fieldNumber: Int, value: UInt64) {
        writeTag(fieldNumber: fieldNumber, wireType: 0)
        appendVarint(value)
    }

    public mutating func writeInt32Field(_ fieldNumber: Int, value: Int32) {
        writeTag(fieldNumber: fieldNumber, wireType: 0)
        // Standard protobuf encodes negative int32 as 64-bit two's complement varint (10 bytes).
        appendVarint(UInt64(bitPattern: Int64(value)))
    }

    public mutating func writeInt64Field(_ fieldNumber: Int, value: Int64) {
        writeTag(fieldNumber: fieldNumber, wireType: 0)
        appendVarint(UInt64(bitPattern: value))
    }

    public mutating func writeSInt32Field(_ fieldNumber: Int, value: Int32) {
        writeTag(fieldNumber: fieldNumber, wireType: 0)
        appendVarint(UInt64(Self.zigzagEncode32(value)))
    }

    public mutating func writeSInt64Field(_ fieldNumber: Int, value: Int64) {
        writeTag(fieldNumber: fieldNumber, wireType: 0)
        appendVarint(Self.zigzagEncode64(value))
    }

    public mutating func writeBoolField(_ fieldNumber: Int, value: Bool) {
        writeTag(fieldNumber: fieldNumber, wireType: 0)
        appendVarint(value ? 1 : 0)
    }

    public mutating func writeFixed32Field(_ fieldNumber: Int, value: UInt32) {
        writeTag(fieldNumber: fieldNumber, wireType: 5)
        appendFixed32(value)
    }

    public mutating func writeSFixed32Field(_ fieldNumber: Int, value: Int32) {
        writeTag(fieldNumber: fieldNumber, wireType: 5)
        appendFixed32(UInt32(bitPattern: value))
    }

    public mutating func writeFloatField(_ fieldNumber: Int, value: Float) {
        writeTag(fieldNumber: fieldNumber, wireType: 5)
        appendFixed32(value.bitPattern)
    }

    public mutating func writeFixed64Field(_ fieldNumber: Int, value: UInt64) {
        writeTag(fieldNumber: fieldNumber, wireType: 1)
        appendFixed64(value)
    }

    public mutating func writeSFixed64Field(_ fieldNumber: Int, value: Int64) {
        writeTag(fieldNumber: fieldNumber, wireType: 1)
        appendFixed64(UInt64(bitPattern: value))
    }

    public mutating func writeDoubleField(_ fieldNumber: Int, value: Double) {
        writeTag(fieldNumber: fieldNumber, wireType: 1)
        appendFixed64(value.bitPattern)
    }

    public mutating func writeBytesField(_ fieldNumber: Int, value: Data) {
        writeTag(fieldNumber: fieldNumber, wireType: 2)
        appendVarint(UInt64(value.count))
        data.append(value)
    }

    public mutating func writeStringField(_ fieldNumber: Int, value: String) {
        writeBytesField(fieldNumber, value: Data(value.utf8))
    }

    public mutating func writeMessageField(_ fieldNumber: Int, body: (inout ProtobufWriter) -> Void) {
        var nested = ProtobufWriter()
        body(&nested)
        writeBytesField(fieldNumber, value: nested.data)
    }

    public mutating func writePackedVarints(_ fieldNumber: Int, values: [UInt64]) {
        guard !values.isEmpty else { return }
        var packed = ProtobufWriter(capacity: values.count * 2)
        for v in values {
            packed.appendVarint(v)
        }
        writeBytesField(fieldNumber, value: packed.data)
    }

    public mutating func writePackedFixed64(_ fieldNumber: Int, values: [UInt64]) {
        guard !values.isEmpty else { return }
        var packed = ProtobufWriter(capacity: values.count * 8)
        for v in values {
            packed.appendFixed64(v)
        }
        writeBytesField(fieldNumber, value: packed.data)
    }

    public mutating func writePackedFixed32(_ fieldNumber: Int, values: [UInt32]) {
        guard !values.isEmpty else { return }
        var packed = ProtobufWriter(capacity: values.count * 4)
        for v in values {
            packed.appendFixed32(v)
        }
        writeBytesField(fieldNumber, value: packed.data)
    }
}

/// Zero-dependency binary protobuf decoder with strict bounds checking.
public struct ProtobufReader: Sendable {
    private let buffer: [UInt8]
    public private(set) var offset: Int = 0

    public var isAtEnd: Bool {
        offset >= buffer.count
    }

    public var remainingCount: Int {
        max(0, buffer.count - offset)
    }

    public init(data: Data) {
        self.buffer = [UInt8](data)
    }

    public init(bytes: [UInt8]) {
        self.buffer = bytes
    }

    public static func zigzagDecode32(_ value: UInt32) -> Int32 {
        Int32(bitPattern: (value >> 1) ^ (0 &- (value & 1)))
    }

    public static func zigzagDecode64(_ value: UInt64) -> Int64 {
        Int64(bitPattern: (value >> 1) ^ (0 &- (value & 1)))
    }

    public mutating func nextField() throws -> (fieldNumber: Int, wireType: UInt8)? {
        guard offset < buffer.count else { return nil }
        let tag = try readVarint()
        let wireType = UInt8(tag & 0x07)
        let fieldNumberU64 = tag >> 3
        guard fieldNumberU64 > 0, fieldNumberU64 <= UInt64(Int32.max) else {
            throw ProtobufWireError.invalidVarint
        }
        return (Int(fieldNumberU64), wireType)
    }

    public mutating func readVarint() throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        for _ in 0..<10 {
            guard offset < buffer.count else {
                throw ProtobufWireError.unexpectedEOF
            }
            let byte = buffer[offset]
            offset += 1
            if shift == 63 && byte > 0x01 {
                throw ProtobufWireError.invalidVarint
            }
            result |= UInt64(byte & 0x7F) << shift
            if (byte & 0x80) == 0 {
                return result
            }
            shift += 7
        }
        throw ProtobufWireError.invalidVarint
    }

    public mutating func readUInt32() throws -> UInt32 {
        UInt32(truncatingIfNeeded: try readVarint())
    }

    public mutating func readUInt64() throws -> UInt64 {
        try readVarint()
    }

    public mutating func readInt32() throws -> Int32 {
        Int32(truncatingIfNeeded: try readVarint())
    }

    public mutating func readInt64() throws -> Int64 {
        Int64(bitPattern: try readVarint())
    }

    public mutating func readSInt32() throws -> Int32 {
        Self.zigzagDecode32(UInt32(truncatingIfNeeded: try readVarint()))
    }

    public mutating func readSInt64() throws -> Int64 {
        Self.zigzagDecode64(try readVarint())
    }

    public mutating func readBool() throws -> Bool {
        try readVarint() != 0
    }

    public mutating func readFixed32() throws -> UInt32 {
        guard offset + 4 <= buffer.count else {
            throw ProtobufWireError.unexpectedEOF
        }
        let b0 = UInt32(buffer[offset])
        let b1 = UInt32(buffer[offset + 1]) << 8
        let b2 = UInt32(buffer[offset + 2]) << 16
        let b3 = UInt32(buffer[offset + 3]) << 24
        offset += 4
        return b0 | b1 | b2 | b3
    }

    public mutating func readSFixed32() throws -> Int32 {
        Int32(bitPattern: try readFixed32())
    }

    public mutating func readFloat() throws -> Float {
        Float(bitPattern: try readFixed32())
    }

    public mutating func readFixed64() throws -> UInt64 {
        guard offset + 8 <= buffer.count else {
            throw ProtobufWireError.unexpectedEOF
        }
        var value: UInt64 = 0
        for i in 0..<8 {
            value |= UInt64(buffer[offset + i]) << (UInt64(i) * 8)
        }
        offset += 8
        return value
    }

    public mutating func readSFixed64() throws -> Int64 {
        Int64(bitPattern: try readFixed64())
    }

    public mutating func readDouble() throws -> Double {
        Double(bitPattern: try readFixed64())
    }

    public mutating func readBytes() throws -> Data {
        let lenU64 = try readVarint()
        guard lenU64 <= UInt64(Int.max) else {
            throw ProtobufWireError.negativeLength(Int64.max)
        }
        let len = Int(lenU64)
        guard offset + len <= buffer.count else {
            throw ProtobufWireError.unexpectedEOF
        }
        let slice = buffer[offset..<(offset + len)]
        offset += len
        return Data(slice)
    }

    public mutating func readString() throws -> String {
        let raw = try readBytes()
        guard let str = String(data: raw, encoding: .utf8) else {
            throw ProtobufWireError.invalidUTF8
        }
        return str
    }

    public mutating func readPackedVarints(wireType: UInt8) throws -> [UInt64] {
        if wireType == 0 {
            return [try readVarint()]
        }
        guard wireType == 2 else {
            throw ProtobufWireError.invalidWireType(wireType)
        }
        let raw = try readBytes()
        var sub = ProtobufReader(data: raw)
        var values: [UInt64] = []
        while !sub.isAtEnd {
            values.append(try sub.readVarint())
        }
        return values
    }

    public mutating func readPackedFixed64(wireType: UInt8) throws -> [UInt64] {
        if wireType == 1 {
            return [try readFixed64()]
        }
        guard wireType == 2 else {
            throw ProtobufWireError.invalidWireType(wireType)
        }
        let raw = try readBytes()
        var sub = ProtobufReader(data: raw)
        var values: [UInt64] = []
        while !sub.isAtEnd {
            values.append(try sub.readFixed64())
        }
        return values
    }

    public mutating func readPackedFixed32(wireType: UInt8) throws -> [UInt32] {
        if wireType == 5 {
            return [try readFixed32()]
        }
        guard wireType == 2 else {
            throw ProtobufWireError.invalidWireType(wireType)
        }
        let raw = try readBytes()
        var sub = ProtobufReader(data: raw)
        var values: [UInt32] = []
        while !sub.isAtEnd {
            values.append(try sub.readFixed32())
        }
        return values
    }

    public mutating func skipField(wireType: UInt8) throws {
        switch wireType {
        case 0:
            _ = try readVarint()
        case 1:
            guard offset + 8 <= buffer.count else { throw ProtobufWireError.unexpectedEOF }
            offset += 8
        case 2:
            let lenU64 = try readVarint()
            guard lenU64 <= UInt64(buffer.count - offset) else { throw ProtobufWireError.unexpectedEOF }
            offset += Int(lenU64)
        case 5:
            guard offset + 4 <= buffer.count else { throw ProtobufWireError.unexpectedEOF }
            offset += 4
        default:
            throw ProtobufWireError.invalidWireType(wireType)
        }
    }
}
