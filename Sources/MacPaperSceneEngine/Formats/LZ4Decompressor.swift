import Foundation

public enum LZ4Error: Error, LocalizedError, Sendable {
    case emptyInput
    case unexpectedEndOfInput
    case invalidOffset
    case outputBufferOverflow
    case sizeMismatch(expected: Int, actual: Int)
    case invalidExpectedSize

    public var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "LZ4 compressed input is empty."
        case .unexpectedEndOfInput:
            return "Unexpected end of LZ4 compressed block."
        case .invalidOffset:
            return "Invalid match offset in LZ4 block."
        case .outputBufferOverflow:
            return "LZ4 decompressed output exceeded expected buffer size."
        case .sizeMismatch(let expected, let actual):
            return "LZ4 decompressed size mismatch (expected \(expected), got \(actual))."
        case .invalidExpectedSize:
            return "LZ4 expected decompressed size must be non-negative."
        }
    }
}

/// Pure-Swift, bounds-checked, spec-exact raw LZ4 block decompressor and compressor.
public enum LZ4Decompressor {
    private static let minMatch = 4
    private static let lastLiterals = 5
    private static let mfLimit = 12
    private static let maxDistance = 65_535
    private static let hashLog = 14
    private static let hashSize = 1 << hashLog

    /// Decompresses a raw LZ4 block into a buffer of exactly `expectedSize` bytes.
    public static func decompress(compressed: Data, expectedSize: Int) throws -> Data {
        guard expectedSize >= 0 else {
            throw LZ4Error.invalidExpectedSize
        }
        if expectedSize == 0 {
            return Data()
        }
        guard !compressed.isEmpty else {
            throw LZ4Error.emptyInput
        }

        var output = [UInt8](repeating: 0, count: expectedSize)
        var outIndex = 0

        try compressed.withUnsafeBytes { rawBuffer in
            guard let src = rawBuffer.bindMemory(to: UInt8.self).baseAddress else {
                throw LZ4Error.emptyInput
            }
            let srcCount = rawBuffer.count
            var srcIndex = 0

            while srcIndex < srcCount {
                let token = Int(src[srcIndex])
                srcIndex += 1

                // 1. Literal length
                var literalLength = token >> 4
                if literalLength == 15 {
                    while true {
                        guard srcIndex < srcCount else {
                            throw LZ4Error.unexpectedEndOfInput
                        }
                        let extra = Int(src[srcIndex])
                        srcIndex += 1
                        literalLength += extra
                        if extra != 255 {
                            break
                        }
                    }
                }

                // 2. Copy literals
                guard literalLength <= srcCount - srcIndex else {
                    throw LZ4Error.unexpectedEndOfInput
                }
                guard literalLength <= expectedSize - outIndex else {
                    throw LZ4Error.outputBufferOverflow
                }
                if literalLength > 0 {
                    output.withUnsafeMutableBytes { dstRaw in
                        guard let dstBase = dstRaw.baseAddress else { return }
                        memcpy(dstBase.advanced(by: outIndex), src.advanced(by: srcIndex), literalLength)
                    }
                    srcIndex += literalLength
                    outIndex += literalLength
                }

                // End of block check (last sequence has no offset/match)
                if srcIndex == srcCount {
                    break
                }

                // 3. Match offset (little-endian UInt16)
                guard srcCount - srcIndex >= 2 else {
                    throw LZ4Error.unexpectedEndOfInput
                }
                let offset = Int(src[srcIndex]) | (Int(src[srcIndex + 1]) << 8)
                srcIndex += 2

                guard offset > 0 && offset <= outIndex else {
                    throw LZ4Error.invalidOffset
                }

                // 4. Match length
                var matchLength = (token & 0x0F) + minMatch
                if (token & 0x0F) == 15 {
                    while true {
                        guard srcIndex < srcCount else {
                            throw LZ4Error.unexpectedEndOfInput
                        }
                        let extra = Int(src[srcIndex])
                        srcIndex += 1
                        matchLength += extra
                        if extra != 255 {
                            break
                        }
                    }
                }

                guard matchLength <= expectedSize - outIndex else {
                    throw LZ4Error.outputBufferOverflow
                }

                // 5. Copy match byte-by-byte to handle overlapping RLE matches accurately
                var matchIndex = outIndex - offset
                for _ in 0..<matchLength {
                    output[outIndex] = output[matchIndex]
                    outIndex += 1
                    matchIndex += 1
                }
            }
        }

        guard outIndex == expectedSize else {
            throw LZ4Error.sizeMismatch(expected: expectedSize, actual: outIndex)
        }
        return Data(output)
    }

    /// Compresses raw bytes into a spec-valid LZ4 block suitable for `TEXB0002`..`TEXB0004` mipmaps and tests.
    public static func compress(_ input: Data) -> Data {
        let count = input.count
        if count == 0 {
            return Data()
        }

        var output = [UInt8]()
        output.reserveCapacity(count + count / 255 + 16)

        input.withUnsafeBytes { rawBuffer in
            guard let src = rawBuffer.bindMemory(to: UInt8.self).baseAddress else { return }

            if count < mfLimit + 1 {
                appendLiterals(src: src, start: 0, length: count, into: &output)
                return
            }

            var hashTable = [Int](repeating: -1, count: hashSize)
            var anchor = 0
            var pos = 0
            let matchLimit = count - lastLiterals
            let searchLimit = count - mfLimit

            while pos <= searchLimit {
                let seq = readUInt32(src, at: pos)
                let h = hashSequence(seq)
                let candidate = hashTable[h]
                hashTable[h] = pos

                if candidate >= 0 &&
                    (pos - candidate) <= maxDistance &&
                    (pos - candidate) > 0 &&
                    readUInt32(src, at: candidate) == seq {
                    // Extend match forward
                    var matchLen = minMatch
                    while pos + matchLen < matchLimit &&
                          src[candidate + matchLen] == src[pos + matchLen] {
                        matchLen += 1
                    }

                    let literalLen = pos - anchor
                    let offset = pos - candidate
                    let mlCode = matchLen - minMatch

                    let tokenHigh = min(literalLen, 15)
                    let tokenLow = min(mlCode, 15)
                    output.append(UInt8((tokenHigh << 4) | tokenLow))

                    if literalLen >= 15 {
                        var rem = literalLen - 15
                        while rem >= 255 {
                            output.append(255)
                            rem -= 255
                        }
                        output.append(UInt8(rem))
                    }

                    if literalLen > 0 {
                        output.append(contentsOf: UnsafeBufferPointer(start: src.advanced(by: anchor), count: literalLen))
                    }

                    // Offset little-endian UInt16
                    output.append(UInt8(offset & 0xFF))
                    output.append(UInt8((offset >> 8) & 0xFF))

                    if mlCode >= 15 {
                        var rem = mlCode - 15
                        while rem >= 255 {
                            output.append(255)
                            rem -= 255
                        }
                        output.append(UInt8(rem))
                    }

                    pos += matchLen
                    anchor = pos

                    if pos <= searchLimit {
                        let prevH = hashSequence(readUInt32(src, at: pos - 2))
                        hashTable[prevH] = pos - 2
                    }
                } else {
                    pos += 1
                }
            }

            // Emit remaining trailing literals
            if anchor < count {
                appendLiterals(src: src, start: anchor, length: count - anchor, into: &output)
            }
        }

        return Data(output)
    }

    private static func appendLiterals(src: UnsafePointer<UInt8>, start: Int, length: Int, into output: inout [UInt8]) {
        let tokenHigh = min(length, 15)
        output.append(UInt8(tokenHigh << 4))
        if length >= 15 {
            var rem = length - 15
            while rem >= 255 {
                output.append(255)
                rem -= 255
            }
            output.append(UInt8(rem))
        }
        if length > 0 {
            output.append(contentsOf: UnsafeBufferPointer(start: src.advanced(by: start), count: length))
        }
    }

    @inline(__always)
    private static func readUInt32(_ src: UnsafePointer<UInt8>, at index: Int) -> UInt32 {
        UInt32(src[index]) |
        (UInt32(src[index + 1]) << 8) |
        (UInt32(src[index + 2]) << 16) |
        (UInt32(src[index + 3]) << 24)
    }

    @inline(__always)
    private static func hashSequence(_ value: UInt32) -> Int {
        Int((value &* 2654435761) >> (32 - hashLog))
    }
}
