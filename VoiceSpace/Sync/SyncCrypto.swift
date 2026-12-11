import CryptoKit
import Foundation
import Security

struct SyncCryptoError: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct SyncKeyPair: @unchecked Sendable {
    let publicKey: SecKey
    let privateKey: SecKey
}

/// RSA-2048-OAEP-SHA256 + AES-256-GCM dual-key envelope encryption.
/// Wire-compatible with Android SyncCrypto.java (X.509 SPKI PEM/keyId, PKCS#1 internal SecKey).
enum SyncCrypto {
    struct Envelope: Equatable, Sendable {
        let iv: String
        let ciphertext: String
        let wrappedKeyClient: String
        let wrappedKeyServer: String
    }

    // ASN.1 AlgorithmIdentifier for rsaEncryption (1.2.840.113549.1.1.1) + NULL parameters.
    private static let rsaAlgorithmIdentifier = Data([
        0x30, 0x0D,
        0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01,
        0x05, 0x00,
    ])

    static func generateKeyPair() throws -> SyncKeyPair {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
        ]
        var error: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            throw error?.takeRetainedValue() ?? SyncCryptoError("Failed to generate RSA-2048 key pair")
        }
        guard let publicKey = SecKeyCopyPublicKey(privateKey) else {
            throw SyncCryptoError("Failed to derive RSA public key")
        }
        return SyncKeyPair(publicKey: publicKey, privateKey: privateKey)
    }

    static func exportPrivateDer(_ key: SecKey) throws -> Data {
        var error: Unmanaged<CFError>?
        guard let der = SecKeyCopyExternalRepresentation(key, &error) as Data? else {
            throw error?.takeRetainedValue() ?? SyncCryptoError("Failed to export RSA private key")
        }
        return der
    }

    static func parsePrivateDer(_ der: Data) throws -> SyncKeyPair {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits as String: 2048,
        ]
        var error: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateWithData(der as CFData, attributes as CFDictionary, &error) else {
            throw error?.takeRetainedValue() ?? SyncCryptoError("Invalid RSA private key")
        }
        guard let keyAttrs = SecKeyCopyAttributes(privateKey) as? [String: Any],
              (keyAttrs[kSecAttrKeySizeInBits as String] as? Int) == 2048 else {
            throw SyncCryptoError("RSA-2048 private key required")
        }
        guard let publicKey = SecKeyCopyPublicKey(privateKey) else {
            throw SyncCryptoError("Failed to derive RSA public key")
        }
        return SyncKeyPair(publicKey: publicKey, privateKey: privateKey)
    }

    static func spkiDER(from publicKey: SecKey) throws -> Data {
        var error: Unmanaged<CFError>?
        guard let pkcs1 = SecKeyCopyExternalRepresentation(publicKey, &error) as Data? else {
            throw error?.takeRetainedValue() ?? SyncCryptoError("Failed to export RSA public key")
        }
        var bitString = Data([0x03])
        bitString.append(derLength(1 + pkcs1.count))
        bitString.append(0x00)
        bitString.append(pkcs1)

        var spki = Data([0x30])
        spki.append(derLength(rsaAlgorithmIdentifier.count + bitString.count))
        spki.append(rsaAlgorithmIdentifier)
        spki.append(bitString)
        return spki
    }

    static func toPublicPem(_ key: SecKey) throws -> String {
        let spki = try spkiDER(from: key)
        let raw = spki.base64EncodedString()
        var lines: [Substring] = []
        var index = raw.startIndex
        while index < raw.endIndex {
            let next = raw.index(index, offsetBy: 64, limitedBy: raw.endIndex) ?? raw.endIndex
            lines.append(raw[index..<next])
            index = next
        }
        return "-----BEGIN PUBLIC KEY-----\n" + lines.joined(separator: "\n") + "\n-----END PUBLIC KEY-----\n"
    }

    static func parsePublicPem(_ pem: String) throws -> SecKey {
        let trimmed = pem.trimmingCharacters(in: .whitespacesAndNewlines)
        let header = "-----BEGIN PUBLIC KEY-----"
        let footer = "-----END PUBLIC KEY-----"
        guard trimmed.hasPrefix(header), trimmed.hasSuffix(footer),
              trimmed.count >= header.count + footer.count else {
            throw SyncCryptoError("Invalid public key PEM")
        }
        let body = trimmed.dropFirst(header.count).dropLast(footer.count)
            .components(separatedBy: .whitespacesAndNewlines).joined()
        guard !body.isEmpty, let spki = Data(base64Encoded: body) else {
            throw SyncCryptoError("Invalid public key PEM")
        }

        // Parse X.509 SubjectPublicKeyInfo: SEQUENCE { AlgorithmIdentifier, BIT STRING }
        var outer = DERReader(spki)
        let spkiContent = try outer.readTag(0x30)
        guard outer.isAtEnd else { throw SyncCryptoError("Trailing bytes in SPKI") }

        var inner = DERReader(spkiContent)
        guard inner.consumePrefix(rsaAlgorithmIdentifier) else {
            throw SyncCryptoError("RSA public key algorithm required")
        }
        let bitString = try inner.readTag(0x03)
        guard inner.isAtEnd else { throw SyncCryptoError("Trailing bytes in SPKI sequence") }
        guard bitString.count >= 2, bitString[bitString.startIndex] == 0x00 else {
            throw SyncCryptoError("Invalid SPKI BIT STRING")
        }
        let pkcs1 = Data(bitString.dropFirst())

        // Validate PKCS#1 RSAPublicKey: SEQUENCE { modulus INTEGER, publicExponent INTEGER }
        var rsaOuter = DERReader(pkcs1)
        let rsaSeq = try rsaOuter.readTag(0x30)
        guard rsaOuter.isAtEnd else { throw SyncCryptoError("Trailing bytes in RSAPublicKey") }

        var rsaFields = DERReader(rsaSeq)
        let modulus = try rsaFields.readTag(0x02)
        _ = try rsaFields.readTag(0x02)
        guard rsaFields.isAtEnd else { throw SyncCryptoError("Trailing fields in RSAPublicKey") }

        guard try positiveIntegerBitLength(modulus) == 2048 else {
            throw SyncCryptoError("RSA-2048 public key required")
        }

        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
            kSecAttrKeySizeInBits as String: 2048,
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(pkcs1 as CFData, attributes as CFDictionary, &error) else {
            throw error?.takeRetainedValue() ?? SyncCryptoError("Invalid RSA public key")
        }
        guard let keyAttrs = SecKeyCopyAttributes(key) as? [String: Any],
              (keyAttrs[kSecAttrKeySizeInBits as String] as? Int) == 2048 else {
            throw SyncCryptoError("RSA-2048 public key required")
        }
        return key
    }

    static func keyId(_ key: SecKey) throws -> String {
        let spki = try spkiDER(from: key)
        return AuthClient.base64url(Data(SHA256.hash(data: spki)))
    }

    static func encrypt(
        plaintext: Data,
        userId: String,
        chatId: String,
        clientPublic: SecKey,
        serverPublic: SecKey
    ) throws -> Envelope {
        var dek = try randomBytes(count: 32)
        let iv = try randomBytes(count: 12)
        var serverPayload = Data(capacity: 64)
        defer {
            zero(&dek)
            zero(&serverPayload)
        }

        let aad = Data("\(userId):\(chatId)".utf8)
        let nonce = try AES.GCM.Nonce(data: iv)
        let sealed = try AES.GCM.seal(plaintext, using: SymmetricKey(data: dek), nonce: nonce, authenticating: aad)
        var ciphertext = Data(capacity: sealed.ciphertext.count + sealed.tag.count)
        ciphertext.append(sealed.ciphertext)
        ciphertext.append(sealed.tag)

        let wrappedClient = try wrap(dek, with: clientPublic)
        let userHash = Data(SHA256.hash(data: Data(userId.utf8)))
        serverPayload.append(dek)
        serverPayload.append(userHash)
        let wrappedServer = try wrap(serverPayload, with: serverPublic)

        return Envelope(
            iv: iv.base64EncodedString(),
            ciphertext: ciphertext.base64EncodedString(),
            wrappedKeyClient: wrappedClient.base64EncodedString(),
            wrappedKeyServer: wrappedServer.base64EncodedString()
        )
    }

    static func decrypt(
        envelope: Envelope,
        userId: String,
        chatId: String,
        clientPrivate: SecKey
    ) throws -> Data {
        guard let wrappedClient = Data(base64Encoded: envelope.wrappedKeyClient) else {
            throw SyncCryptoError("Invalid wrappedKeyClient base64")
        }
        var dek = try unwrap(wrappedClient, with: clientPrivate)
        defer { zero(&dek) }

        guard let iv = Data(base64Encoded: envelope.iv), iv.count == 12 else {
            throw SyncCryptoError("Invalid IV length")
        }
        guard let combined = Data(base64Encoded: envelope.ciphertext), combined.count >= 16 else {
            throw SyncCryptoError("Invalid ciphertext")
        }
        let ct = combined.dropLast(16)
        let tag = combined.suffix(16)
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: iv), ciphertext: ct, tag: tag)
        let aad = Data("\(userId):\(chatId)".utf8)
        return try AES.GCM.open(box, using: SymmetricKey(data: dek), authenticating: aad)
    }

    static func unwrapServerDek(
        wrappedServer: String,
        userId: String,
        serverPrivate: SecKey
    ) throws -> Data {
        guard let wrapped = Data(base64Encoded: wrappedServer) else {
            throw SyncCryptoError("Invalid wrappedKeyServer base64")
        }
        var error: Unmanaged<CFError>?
        guard var payload = SecKeyCreateDecryptedData(
            serverPrivate,
            .rsaEncryptionOAEPSHA256,
            wrapped as CFData,
            &error
        ) as Data? else {
            throw error?.takeRetainedValue() ?? SyncCryptoError("RSA decryption failed")
        }
        defer { zero(&payload) }

        guard payload.count == 64 else {
            throw SyncCryptoError("Invalid server payload")
        }
        let expected = Data(SHA256.hash(data: Data(userId.utf8)))
        var diff: UInt8 = 0
        for i in 0..<32 {
            diff |= payload[payload.startIndex + 32 + i] ^ expected[expected.startIndex + i]
        }
        guard diff == 0 else {
            throw SyncCryptoError("User mismatch")
        }
        return Data(payload.prefix(32))
    }

    private static func wrap(_ data: Data, with publicKey: SecKey) throws -> Data {
        var error: Unmanaged<CFError>?
        guard let encrypted = SecKeyCreateEncryptedData(
            publicKey,
            .rsaEncryptionOAEPSHA256,
            data as CFData,
            &error
        ) as Data? else {
            throw error?.takeRetainedValue() ?? SyncCryptoError("RSA encryption failed")
        }
        return encrypted
    }

    private static func unwrap(_ wrapped: Data, with privateKey: SecKey) throws -> Data {
        var error: Unmanaged<CFError>?
        guard var dek = SecKeyCreateDecryptedData(
            privateKey,
            .rsaEncryptionOAEPSHA256,
            wrapped as CFData,
            &error
        ) as Data? else {
            throw error?.takeRetainedValue() ?? SyncCryptoError("RSA decryption failed")
        }
        guard dek.count == 32 else {
            zero(&dek)
            throw SyncCryptoError("Invalid DEK length")
        }
        return dek
    }

    private static func randomBytes(count: Int) throws -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { buffer -> OSStatus in
            guard let base = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, count, base)
        }
        guard status == errSecSuccess else {
            throw SyncCryptoError("Secure random generation failed")
        }
        return data
    }

    private static func zero(_ data: inout Data) {
        guard !data.isEmpty else { return }
        data.resetBytes(in: data.startIndex..<data.endIndex)
    }

    private static func derLength(_ length: Int) -> Data {
        if length < 0x80 {
            return Data([UInt8(length)])
        }
        var value = length
        var bytes: [UInt8] = []
        while value > 0 {
            bytes.append(UInt8(value & 0xFF))
            value >>= 8
        }
        bytes.reverse()
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }

    private static func positiveIntegerBitLength(_ integer: Data) throws -> Int {
        guard !integer.isEmpty else { throw SyncCryptoError("Empty DER INTEGER") }
        let first = integer[integer.startIndex]
        guard (first & 0x80) == 0 else { throw SyncCryptoError("Negative DER INTEGER") }
        let magnitude: Data.SubSequence
        if first == 0x00 {
            guard integer.count > 1, (integer[integer.index(after: integer.startIndex)] & 0x80) != 0 else {
                throw SyncCryptoError("Non-canonical DER INTEGER")
            }
            magnitude = integer.dropFirst()
        } else {
            magnitude = integer[...]
        }
        guard let msb = magnitude.first, msb != 0 else {
            throw SyncCryptoError("Zero DER INTEGER")
        }
        return (magnitude.count - 1) * 8 + (8 - msb.leadingZeroBitCount)
    }

    private struct DERReader {
        private let data: Data
        private var offset: Int

        init(_ data: Data) {
            self.data = data
            self.offset = data.startIndex
        }

        var isAtEnd: Bool { offset == data.endIndex }

        mutating func consumePrefix(_ expected: Data) -> Bool {
            guard data.endIndex - offset >= expected.count else { return false }
            let slice = data[offset..<(offset + expected.count)]
            guard slice == expected else { return false }
            offset += expected.count
            return true
        }

        mutating func readTag(_ expectedTag: UInt8) throws -> Data {
            guard offset < data.endIndex else { throw SyncCryptoError("Unexpected end of DER") }
            guard data[offset] == expectedTag else { throw SyncCryptoError("Unexpected DER tag") }
            offset += 1
            guard offset < data.endIndex else { throw SyncCryptoError("Truncated DER length") }
            let first = data[offset]
            offset += 1
            let length: Int
            if first < 0x80 {
                length = Int(first)
            } else {
                let count = Int(first & 0x7F)
                guard count > 0, count <= 4, data.endIndex - offset >= count else {
                    throw SyncCryptoError("Invalid DER length")
                }
                guard data[offset] != 0x00 else {
                    throw SyncCryptoError("Non-canonical DER length")
                }
                var value = 0
                for _ in 0..<count {
                    value = (value << 8) | Int(data[offset])
                    offset += 1
                }
                guard value >= 0x80 else { throw SyncCryptoError("Non-canonical DER length") }
                length = value
            }
            guard data.endIndex - offset >= length else {
                throw SyncCryptoError("Truncated DER content")
            }
            let content = Data(data[offset..<(offset + length)])
            offset += length
            return content
        }
    }
}
