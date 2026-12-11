// SPDX-License-Identifier: MPL-2.0

import CryptoKit
import XCTest
@testable import OpenRung

final class InstallationKeyTests: XCTestCase {
    private func softwareKey() throws -> (InstallationKey, P256.Signing.PrivateKey) {
        let key = P256.Signing.PrivateKey()
        let secKey = try XCTUnwrap(SecKeyCreateWithData(
            key.x963Representation as CFData,
            [
                kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
                kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            ] as CFDictionary,
            nil
        ))
        return (InstallationKey(source: { secKey }), key)
    }

    /// The public key is the DER SubjectPublicKeyInfo another implementation produces for it.
    func testThePublicKeyIsADERSubjectPublicKeyInfo() throws {
        let (installation, key) = try softwareKey()
        let spki = try installation.publicKey()
        XCTAssertEqual(spki.count, 91)
        XCTAssertEqual(spki, key.publicKey.derRepresentation)
    }

    /// Signatures are raw r‖s over the digest as given, and another implementation verifies them.
    func testSignaturesAreRawAndVerify() throws {
        let (installation, key) = try softwareKey()
        for round in 0..<200 {
            let message = Data("message \(round)".utf8)
            let signature = try installation.sign(Data(SHA256.hash(data: message)))
            XCTAssertEqual(signature.count, 64)
            XCTAssertTrue(key.publicKey.isValidSignature(
                try P256.Signing.ECDSASignature(rawRepresentation: signature), for: message
            ))
        }
    }

    func testADigestOfTheWrongLengthIsRefused() throws {
        let (installation, _) = try softwareKey()
        XCTAssertThrowsError(try installation.sign(Data(count: 31)))
        XCTAssertThrowsError(try installation.sign(Data(count: 33)))
        XCTAssertThrowsError(try installation.sign(Data()))
    }

    func testTheKeyIsLoadedOnceAndAFailureIsNotRemembered() throws {
        let (_, key) = try softwareKey()
        let secKey = try XCTUnwrap(SecKeyCreateWithData(
            key.x963Representation as CFData,
            [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClass: kSecAttrKeyClassPrivate] as CFDictionary,
            nil
        ))
        var calls = 0
        let installation = InstallationKey(source: {
            calls += 1
            if calls == 1 { throw InstallationKeyError("locked") }
            return secKey
        })
        XCTAssertThrowsError(try installation.publicKey())
        XCTAssertNoThrow(try installation.publicKey())
        XCTAssertNoThrow(try installation.sign(Data(count: 32)))
        XCTAssertEqual(calls, 2)
    }

    func testRawSignatureConversion() throws {
        // r and s short, exact and with a sign byte.
        let short = Data([0x30, 0x06, 0x02, 0x01, 0x01, 0x02, 0x01, 0x02])
        var want = Data(count: 64)
        want[31] = 1
        want[63] = 2
        XCTAssertEqual(try EcdsaP256.rawSignature(der: short), want)

        let high = [UInt8](repeating: 0xff, count: 32)
        let padded = Data([0x30, 0x46, 0x02, 0x21, 0x00] + high + [0x02, 0x21, 0x00] + high)
        XCTAssertEqual(try EcdsaP256.rawSignature(der: padded), Data(high + high))
    }

    func testMalformedSignaturesAreRefused() {
        let high = [UInt8](repeating: 0xff, count: 32)
        let malformed: [[UInt8]] = [
            [],
            [0x30],
            [0x31, 0x06, 0x02, 0x01, 0x01, 0x02, 0x01, 0x02], // not a sequence
            [0x30, 0x05, 0x02, 0x01, 0x01, 0x02, 0x01, 0x02], // length too short
            [0x30, 0x07, 0x02, 0x01, 0x01, 0x02, 0x01, 0x02], // length too long
            [0x30, 0x06, 0x02, 0x01, 0x01, 0x03, 0x01, 0x02], // s is not an integer
            [0x30, 0x06, 0x02, 0x01, 0x81, 0x02, 0x01, 0x02], // negative r
            [0x30, 0x06, 0x02, 0x01, 0x00, 0x02, 0x01, 0x02], // zero r
            [0x30, 0x05, 0x02, 0x00, 0x02, 0x01, 0x02], // empty r
            [0x30, 0x07, 0x02, 0x01, 0x01, 0x02, 0x01, 0x02, 0x00], // trailing byte inside
            [0x30, 0x06, 0x02, 0x01, 0x01, 0x02, 0x01, 0x02, 0x00], // trailing byte outside
            [0x30, 0x47, 0x02, 0x22, 0x00, 0x01] + high + [0x02, 0x21, 0x00] + high, // r too long
            [0x30, 0x81, 0x06, 0x02, 0x01, 0x01, 0x02, 0x01, 0x02], // long-form length
        ]
        for der in malformed {
            XCTAssertThrowsError(try EcdsaP256.rawSignature(der: Data(der)), "\(der)")
        }
    }

    func testOnlyAnUncompressedP256PointIsAccepted() {
        XCTAssertThrowsError(try EcdsaP256.subjectPublicKeyInfo(x963Point: Data(count: 65)))
        XCTAssertThrowsError(try EcdsaP256.subjectPublicKeyInfo(x963Point: Data([0x04] + [UInt8](repeating: 1, count: 63))))
        XCTAssertThrowsError(try EcdsaP256.subjectPublicKeyInfo(x963Point: Data([0x02] + [UInt8](repeating: 1, count: 32))))
        XCTAssertNoThrow(try EcdsaP256.subjectPublicKeyInfo(x963Point: Data([0x04] + [UInt8](repeating: 1, count: 64))))
    }
}
