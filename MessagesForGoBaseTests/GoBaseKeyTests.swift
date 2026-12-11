import CryptoKit
import XCTest

/// Sealing with a key made only for these tests (never a real GoBase key), opened the way GoBase does.
final class GoBaseKeyTests: XCTestCase {
    private let gobase = Curve25519.KeyAgreement.PrivateKey()
    private let shared = SymmetricKey(size: .bits256)

    /// "gobase-key-1:" + base64url(GoBase's public key, the shared bytes, the card id), as GoBase makes it.
    private func testKey(id: String = "messages") -> String {
        var raw = gobase.publicKey.rawRepresentation
        raw += shared.withUnsafeBytes { Data($0) }
        raw += Data(id.utf8)
        let b64 = raw.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return GoBaseKey.prefix + b64
    }

    func testModuleIDInKey() {
        XCTAssertEqual(GoBaseKey.moduleID(in: testKey()), "messages")
        XCTAssertEqual(GoBaseKey.moduleID(in: testKey(id: "other")), "other")
        XCTAssertNil(GoBaseKey.moduleID(in: "not-a-key"))
        XCTAssertNil(GoBaseKey.moduleID(in: GoBaseKey.prefix + "c2hvcnQ"), "too short")
    }

    func testSealedCardOpensWithGoBasesKey() throws {
        let card = try JSONSerialization.data(withJSONObject: MessagesModule.empty(), options: [.sortedKeys])
        let sealed = try GoBaseKey.seal(card, pastedKey: testKey())

        let envelope = try XCTUnwrap(try JSONSerialization.jsonObject(with: sealed) as? [String: Any])
        XCTAssertEqual(envelope["schema"] as? Int, 2)
        XCTAssertEqual(envelope["id"] as? String, "messages")
        XCTAssertEqual(Set(envelope.keys), ["schema", "id", "encrypted"], "nothing readable outside the seal")
        let box = try XCTUnwrap(envelope["encrypted"] as? [String: Any])
        XCTAssertEqual(box["v"] as? Int, 1)
        let enc = try XCTUnwrap(Data(base64Encoded: box["enc"] as? String ?? ""))
        let ct = try XCTUnwrap(Data(base64Encoded: box["ct"] as? String ?? ""))

        var recipient = try HPKE.Recipient(privateKey: gobase, ciphersuite: .Curve25519_SHA256_ChachaPoly,
                                           info: Data("GoBase module v1".utf8), encapsulatedKey: enc,
                                           presharedKey: shared, presharedKeyIdentifier: Data("messages".utf8))
        XCTAssertEqual(try recipient.open(ct, authenticating: Data("messages".utf8)), card)
    }

    func testSealingNeedsAKey() {
        XCTAssertThrowsError(try GoBaseKey.seal(Data("{}".utf8), pastedKey: "not-a-key"))
    }

    func testOpensGoBasesStatusFileAndRejectsOthers() throws {
        let answer = Data(#"{"accepted":true}"#.utf8)
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: shared, info: Data("GoBase status v1".utf8), outputByteCount: 32)
        let box = try ChaChaPoly.seal(answer, using: key, authenticating: Data("messages".utf8)).combined
        let status = try JSONSerialization.data(withJSONObject: ["encrypted": ["box": box.base64EncodedString()]])

        XCTAssertEqual(try GoBaseKey.openStatus(status, pastedKey: testKey()), answer)
        let otherKey = GoBaseKeyTests().testKey()
        XCTAssertThrowsError(try GoBaseKey.openStatus(status, pastedKey: otherKey), "a different key can't open it")
        XCTAssertThrowsError(try GoBaseKey.openStatus(Data(#"{"accepted":true}"#.utf8), pastedKey: testKey()),
                             "a plain status file is never taken as GoBase's answer")
    }
}
