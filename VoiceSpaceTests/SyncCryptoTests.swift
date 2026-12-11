import Foundation
import Security
import XCTest
@testable import VoiceSpace

final class SyncCryptoTests: XCTestCase {
    func testEncryptsAndDecryptsWithDualRsa2048Keys() throws {
        let client = try SyncCrypto.generateKeyPair()
        let server = try SyncCrypto.generateKeyPair()

        let pem = try SyncCrypto.toPublicPem(server.publicKey)
        XCTAssertTrue(pem.hasPrefix("-----BEGIN PUBLIC KEY-----\n"))
        XCTAssertTrue(pem.hasSuffix("\n-----END PUBLIC KEY-----\n"))

        let parsedServer = try SyncCrypto.parsePublicPem(pem)
        XCTAssertEqual(try SyncCrypto.keyId(server.publicKey), try SyncCrypto.keyId(parsedServer))

        let plain = Data(#"{"id":"123","text":"Привет мир"}"#.utf8)
        let env = try SyncCrypto.encrypt(
            plaintext: plain,
            userId: "user-1",
            chatId: "chat-1",
            clientPublic: client.publicKey,
            serverPublic: parsedServer
        )

        XCTAssertFalse(env.ciphertext.contains("Привет"))
        XCTAssertEqual(
            try SyncCrypto.decrypt(envelope: env, userId: "user-1", chatId: "chat-1", clientPrivate: client.privateKey),
            plain
        )

        // Server key unwraps DEK only when bound userId matches (prevents confused-deputy oracle).
        let serverDek = try SyncCrypto.unwrapServerDek(
            wrappedServer: env.wrappedKeyServer,
            userId: "user-1",
            serverPrivate: server.privateKey
        )
        XCTAssertEqual(serverDek.count, 32)
        XCTAssertThrowsError(
            try SyncCrypto.unwrapServerDek(
                wrappedServer: env.wrappedKeyServer,
                userId: "attacker",
                serverPrivate: server.privateKey
            )
        )
    }

    func testRejectsTamperedAadOrWrongKey() throws {
        let client = try SyncCrypto.generateKeyPair()
        let attacker = try SyncCrypto.generateKeyPair()
        let server = try SyncCrypto.generateKeyPair()
        let plain = Data("secret".utf8)
        let env = try SyncCrypto.encrypt(
            plaintext: plain,
            userId: "alice",
            chatId: "chat-1",
            clientPublic: client.publicKey,
            serverPublic: server.publicKey
        )

        XCTAssertThrowsError(
            try SyncCrypto.decrypt(envelope: env, userId: "bob", chatId: "chat-1", clientPrivate: client.privateKey)
        )
        XCTAssertThrowsError(
            try SyncCrypto.decrypt(envelope: env, userId: "alice", chatId: "chat-2", clientPrivate: client.privateKey)
        )
        XCTAssertThrowsError(
            try SyncCrypto.decrypt(envelope: env, userId: "alice", chatId: "chat-1", clientPrivate: attacker.privateKey)
        )
    }

    func testRejectsWeakRsa1024Key() throws {
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 1024,
        ]
        var error: Unmanaged<CFError>?
        let weakPriv = try XCTUnwrap(SecKeyCreateRandomKey(attrs as CFDictionary, &error))
        let weakPub = try XCTUnwrap(SecKeyCopyPublicKey(weakPriv))
        let weakPem = try SyncCrypto.toPublicPem(weakPub)
        XCTAssertThrowsError(try SyncCrypto.parsePublicPem(weakPem))
    }

    func testPrivateDerRoundTrip() throws {
        let original = try SyncCrypto.generateKeyPair()
        let server = try SyncCrypto.generateKeyPair()
        let der = try SyncCrypto.exportPrivateDer(original.privateKey)
        let restored = try SyncCrypto.parsePrivateDer(der)
        XCTAssertEqual(try SyncCrypto.keyId(original.publicKey), try SyncCrypto.keyId(restored.publicKey))

        let plain = Data("round-trip".utf8)
        let env = try SyncCrypto.encrypt(
            plaintext: plain,
            userId: "u1",
            chatId: "c1",
            clientPublic: original.publicKey,
            serverPublic: server.publicKey
        )
        XCTAssertEqual(
            try SyncCrypto.decrypt(envelope: env, userId: "u1", chatId: "c1", clientPrivate: restored.privateKey),
            plain
        )
    }
}
