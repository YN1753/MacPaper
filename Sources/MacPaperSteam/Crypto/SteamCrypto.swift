import CommonCrypto
import Foundation
import Security
import zlib

public enum SteamCryptoError: Error, LocalizedError, Sendable {
    case invalidHex(String)
    case invalidPublicKey(String)
    case rsaEncryptionFailed(String)
    case invalidKeyLength(Int)
    case invalidCiphertextLength(Int)
    case symmetricCryptoFailed(CCCryptorStatus)

    public var errorDescription: String? {
        switch self {
        case .invalidHex(let value):
            return "Invalid hexadecimal value: \(value.prefix(32))."
        case .invalidPublicKey(let detail):
            return "Failed to construct RSA public key: \(detail)."
        case .rsaEncryptionFailed(let detail):
            return "RSA password encryption failed: \(detail)."
        case .invalidKeyLength(let length):
            return "Invalid AES-256 key length: \(length) (expected 32 bytes)."
        case .invalidCiphertextLength(let length):
            return "Invalid Steam encrypted buffer length: \(length) (must be >= 32 and multiple of 16)."
        case .symmetricCryptoFailed(let status):
            return "CommonCrypto AES operation failed with status \(status)."
        }
    }
}

public enum SteamCrypto {
    // MARK: - RSA PKCS#1 v1.5 Password Encryption

    /// Builds ASN.1 DER `RSAPublicKey ::= SEQUENCE { INTEGER modulus, INTEGER publicExponent }`
    /// with leading `0x00` padding whenever an integer's MSB is >= 0x80.
    public static func buildRSAPublicKeyDER(modulus: Data, exponent: Data) -> Data {
        let modBytes = derInteger(modulus)
        let expBytes = derInteger(exponent)
        var body = Data(capacity: modBytes.count + expBytes.count)
        body.append(modBytes)
        body.append(expBytes)
        return derTLV(tag: 0x30, value: body)
    }

    public static func rsaEncryptPassword(
        password: String,
        modulusHex: String,
        exponentHex: String
    ) throws -> String {
        guard let modulus = dataFromHex(modulusHex), !modulus.isEmpty else {
            throw SteamCryptoError.invalidHex(modulusHex)
        }
        guard let exponent = dataFromHex(exponentHex), !exponent.isEmpty else {
            throw SteamCryptoError.invalidHex(exponentHex)
        }
        let der = buildRSAPublicKeyDER(modulus: modulus, exponent: exponent)
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPublic
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(der as CFData, attributes as CFDictionary, &error) else {
            let msg = error?.takeRetainedValue().localizedDescription ?? "Unknown SecKeyCreateWithData error"
            throw SteamCryptoError.invalidPublicKey(msg)
        }
        let plaintext = Data(password.utf8)
        guard let encrypted = SecKeyCreateEncryptedData(key, .rsaEncryptionPKCS1, plaintext as CFData, &error) as Data? else {
            let msg = error?.takeRetainedValue().localizedDescription ?? "Unknown SecKeyCreateEncryptedData error"
            throw SteamCryptoError.rsaEncryptionFailed(msg)
        }
        return encrypted.base64EncodedString()
    }

    /// Encrypts plaintext using a supplied `SecKey` RSA public key (useful for round-trip tests).
    public static func rsaEncrypt(data: Data, publicKeyDER: Data) throws -> Data {
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPublic
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(publicKeyDER as CFData, attributes as CFDictionary, &error) else {
            let msg = error?.takeRetainedValue().localizedDescription ?? "Invalid DER public key"
            throw SteamCryptoError.invalidPublicKey(msg)
        }
        guard let encrypted = SecKeyCreateEncryptedData(key, .rsaEncryptionPKCS1, data as CFData, &error) as Data? else {
            let msg = error?.takeRetainedValue().localizedDescription ?? "RSA encryption failed"
            throw SteamCryptoError.rsaEncryptionFailed(msg)
        }
        return encrypted
    }

    // MARK: - Steam AES-256 (ECB-encrypted IV + CBC PKCS#7 payload)

    /// Decrypts a Steam symmetric buffer:
    /// - First 16 bytes: AES-256-ECB decrypt (no padding) to recover the 16-byte IV.
    /// - Remaining bytes: AES-256-CBC decrypt (PKCS#7 padding) using that IV.
    public static func decryptBuffer(_ data: Data, key: Data) throws -> Data {
        guard key.count == kCCKeySizeAES256 else {
            throw SteamCryptoError.invalidKeyLength(key.count)
        }
        guard data.count >= 32, data.count % kCCBlockSizeAES128 == 0 else {
            throw SteamCryptoError.invalidCiphertextLength(data.count)
        }

        let encryptedIV = data.subdata(in: 0..<kCCBlockSizeAES128)
        let ciphertext = data.subdata(in: kCCBlockSizeAES128..<data.count)

        let iv = try aesECB(operation: CCOperation(kCCDecrypt), input: encryptedIV, key: key)
        return try aesCBC(operation: CCOperation(kCCDecrypt), input: ciphertext, key: key, iv: iv)
    }

    /// Encrypts plaintext using Steam's symmetric AES-256 format (ECB-wrapped IV + CBC PKCS#7 payload).
    public static func encryptBuffer(_ plaintext: Data, key: Data, iv: Data? = nil) throws -> Data {
        guard key.count == kCCKeySizeAES256 else {
            throw SteamCryptoError.invalidKeyLength(key.count)
        }
        let actualIV: Data
        if let iv, iv.count == kCCBlockSizeAES128 {
            actualIV = iv
        } else {
            var randomIV = [UInt8](repeating: 0, count: kCCBlockSizeAES128)
            _ = SecRandomCopyBytes(kSecRandomDefault, randomIV.count, &randomIV)
            actualIV = Data(randomIV)
        }

        let encryptedIV = try aesECB(operation: CCOperation(kCCEncrypt), input: actualIV, key: key)
        let ciphertext = try aesCBC(operation: CCOperation(kCCEncrypt), input: plaintext, key: key, iv: actualIV)

        var output = Data(capacity: encryptedIV.count + ciphertext.count)
        output.append(encryptedIV)
        output.append(ciphertext)
        return output
    }

    /// Convenience alias matching SteamKit naming.
    public static func symmetricDecrypt(_ data: Data, key: Data) throws -> Data {
        try decryptBuffer(data, key: key)
    }

    /// Convenience alias matching SteamKit naming.
    public static func symmetricEncrypt(_ plaintext: Data, key: Data, iv: Data? = nil) throws -> Data {
        try encryptBuffer(plaintext, key: key, iv: iv)
    }

    // MARK: - Checksums & Hashing

    /// Steam's Adler-32 uses initial seed **0** (`s1 = 0, s2 = 0`), unlike zlib's `s1 = 1`.
    public static func adler32(_ data: Data, seed: UInt32 = 0) -> UInt32 {
        let modAdler: UInt32 = 65_521
        var s1 = seed & 0xFFFF
        var s2 = (seed >> 16) & 0xFFFF

        data.withUnsafeBytes { raw in
            guard let ptr = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            let count = raw.count
            var i = 0
            while i < count {
                // Defer modulo to every 5552 bytes without overflowing UInt32.
                let end = min(i + 5_552, count)
                while i < end {
                    s1 &+= UInt32(ptr[i])
                    s2 &+= s1
                    i += 1
                }
                s1 %= modAdler
                s2 %= modAdler
            }
        }
        return (s2 << 16) | s1
    }

    /// Standard IEEE CRC-32 using system zlib.
    public static func crc32(_ data: Data) -> UInt32 {
        var crc = zlib.crc32(0, nil, 0)
        data.withUnsafeBytes { raw in
            if let ptr = raw.bindMemory(to: Bytef.self).baseAddress, !raw.isEmpty {
                crc = zlib.crc32(crc, ptr, uInt(raw.count))
            }
        }
        return UInt32(truncatingIfNeeded: crc)
    }

    /// SHA-1 digest (20 bytes) via CommonCrypto.
    public static func sha1(_ data: Data) -> Data {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        data.withUnsafeBytes { raw in
            _ = CC_SHA1(raw.baseAddress, CC_LONG(raw.count), &digest)
        }
        return Data(digest)
    }

    // MARK: - Helpers

    public static func dataFromHex(_ hex: String) -> Data? {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        let padded = cleaned.count % 2 == 0 ? cleaned : "0" + cleaned
        var bytes = [UInt8]()
        bytes.reserveCapacity(padded.count / 2)
        var idx = padded.startIndex
        while idx < padded.endIndex {
            let next = padded.index(idx, offsetBy: 2)
            guard let byte = UInt8(padded[idx..<next], radix: 16) else { return nil }
            bytes.append(byte)
            idx = next
        }
        return Data(bytes)
    }

    public static func hexString(from data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    private static func derInteger(_ raw: Data) -> Data {
        var bytes = [UInt8](raw)
        while bytes.count > 1 && bytes[0] == 0 {
            bytes.removeFirst()
        }
        if let first = bytes.first, first >= 0x80 {
            bytes.insert(0x00, at: 0)
        }
        return derTLV(tag: 0x02, value: Data(bytes))
    }

    private static func derTLV(tag: UInt8, value: Data) -> Data {
        var out = Data()
        out.append(tag)
        let len = value.count
        if len < 0x80 {
            out.append(UInt8(len))
        } else {
            var tmp = [UInt8]()
            var v = len
            while v > 0 {
                tmp.insert(UInt8(v & 0xFF), at: 0)
                v >>= 8
            }
            out.append(0x80 | UInt8(tmp.count))
            out.append(contentsOf: tmp)
        }
        out.append(value)
        return out
    }

    private static func aesECB(operation: CCOperation, input: Data, key: Data) throws -> Data {
        var output = Data(count: input.count)
        var moved: Int = 0
        let status: CCCryptorStatus = output.withUnsafeMutableBytes { outBuf in
            input.withUnsafeBytes { inBuf in
                key.withUnsafeBytes { keyBuf in
                    CCCrypt(
                        operation,
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionECBMode),
                        keyBuf.baseAddress, key.count,
                        nil,
                        inBuf.baseAddress, input.count,
                        outBuf.baseAddress, input.count,
                        &moved
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw SteamCryptoError.symmetricCryptoFailed(status)
        }
        output.count = moved
        return output
    }

    private static func aesCBC(operation: CCOperation, input: Data, key: Data, iv: Data) throws -> Data {
        let outCapacity = input.count + kCCBlockSizeAES128
        var output = Data(count: outCapacity)
        var moved: Int = 0
        let status: CCCryptorStatus = output.withUnsafeMutableBytes { outBuf in
            input.withUnsafeBytes { inBuf in
                key.withUnsafeBytes { keyBuf in
                    iv.withUnsafeBytes { ivBuf in
                        CCCrypt(
                            operation,
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyBuf.baseAddress, key.count,
                            ivBuf.baseAddress,
                            inBuf.baseAddress, input.count,
                            outBuf.baseAddress, outCapacity,
                            &moved
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else {
            throw SteamCryptoError.symmetricCryptoFailed(status)
        }
        output.count = moved
        return output
    }
}
