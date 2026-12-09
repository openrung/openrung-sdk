// SPDX-License-Identifier: MPL-2.0

package org.openrung.sdk.internal

import java.math.BigInteger
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.Signature
import java.security.spec.ECGenParameterSpec
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/** The encodings, checked against the JVM's own P-256 implementation. The Keystore itself is covered on a device. */
class InstallationKeyTest {
    private fun ecKeyPair(curve: String): KeyPair =
        KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec(curve)) }.generateKeyPair()

    private fun derSignature(raw: ByteArray): ByteArray {
        fun integer(half: ByteArray): ByteArray {
            val value = BigInteger(1, half).toByteArray()
            return byteArrayOf(0x02, value.size.toByte()) + value
        }
        val body = integer(raw.copyOfRange(0, 32)) + integer(raw.copyOfRange(32, 64))
        return byteArrayOf(0x30, body.size.toByte()) + body
    }

    @Test
    fun signaturesAreRawAndVerifyAgainstThePublicKey() {
        val pair = ecKeyPair("secp256r1")
        val key = InstallationKey { pair }
        assertEquals(91, key.publicKey().size)
        assertArrayEquals(pair.public.encoded, key.publicKey())

        // Enough rounds to meet signatures whose halves are shorter than 32 bytes or carry a
        // sign byte in DER.
        repeat(300) { round ->
            val digest = MessageDigest.getInstance("SHA-256").digest("message $round".toByteArray())
            val raw = key.sign(digest)
            assertEquals(64, raw.size)
            val verifier = Signature.getInstance("NONEwithECDSA").apply {
                initVerify(pair.public)
                update(digest)
            }
            assertTrue("round $round", verifier.verify(derSignature(raw)))
        }
    }

    @Test
    fun theKeyIsLoadedOnce() {
        var loads = 0
        val pair = ecKeyPair("secp256r1")
        val key = InstallationKey { loads++; pair }
        key.publicKey()
        key.sign(ByteArray(32))
        key.publicKey()
        assertEquals(1, loads)
    }

    @Test
    fun aDigestOfTheWrongSizeIsRefused() {
        val key = InstallationKey { ecKeyPair("secp256r1") }
        assertThrows(IllegalArgumentException::class.java) { key.sign(ByteArray(31)) }
        assertThrows(IllegalArgumentException::class.java) { key.sign(ByteArray(64)) }
    }

    @Test
    fun aKeyThatIsNotP256IsRefused() {
        assertThrows(IllegalStateException::class.java) { InstallationKey { ecKeyPair("secp384r1") }.publicKey() }
        val rsa = KeyPairGenerator.getInstance("RSA").apply { initialize(2048) }.generateKeyPair()
        assertThrows(IllegalStateException::class.java) { InstallationKey { rsa }.publicKey() }
    }

    @Test
    fun shortHalvesArePaddedAndSignBytesDropped() {
        // r = 1, s = 0x80 followed by 31 zero bytes (which DER writes with a leading zero).
        val s = ByteArray(32).also { it[0] = 0x80.toByte() }
        val der = byteArrayOf(0x30, 0x26, 0x02, 0x01, 0x01, 0x02, 0x21, 0x00) + s
        val expected = ByteArray(31) + byteArrayOf(0x01) + s
        assertArrayEquals(expected, EcdsaP256.rawSignature(der))
    }

    @Test
    fun malformedSignaturesAreRefused() {
        val good = byteArrayOf(0x30, 0x06, 0x02, 0x01, 0x01, 0x02, 0x01, 0x02)
        assertEquals(64, EcdsaP256.rawSignature(good).size)
        val bad = mapOf(
            "empty" to byteArrayOf(),
            "not a sequence" to byteArrayOf(0x31, 0x06, 0x02, 0x01, 0x01, 0x02, 0x01, 0x02),
            "trailing byte" to good + byteArrayOf(0x00),
            "sequence shorter than the input" to byteArrayOf(0x30, 0x05, 0x02, 0x01, 0x01, 0x02, 0x01, 0x02),
            "one integer" to byteArrayOf(0x30, 0x03, 0x02, 0x01, 0x01),
            "three integers" to byteArrayOf(0x30, 0x09, 0x02, 0x01, 0x01, 0x02, 0x01, 0x02, 0x02, 0x01, 0x03),
            "negative integer" to byteArrayOf(0x30, 0x06, 0x02, 0x01, 0x81.toByte(), 0x02, 0x01, 0x02),
            "zero" to byteArrayOf(0x30, 0x06, 0x02, 0x01, 0x00, 0x02, 0x01, 0x02),
            "empty integer" to byteArrayOf(0x30, 0x05, 0x02, 0x00, 0x02, 0x01, 0x02),
            "integer past the end" to byteArrayOf(0x30, 0x06, 0x02, 0x01, 0x01, 0x02, 0x05, 0x02),
            "long-form length" to byteArrayOf(0x30, 0x81.toByte(), 0x06, 0x02, 0x01, 0x01, 0x02, 0x01, 0x02),
            "33 significant bytes" to byteArrayOf(0x30, 0x26, 0x02, 0x21) + ByteArray(33) { 0x01 } + byteArrayOf(0x02, 0x01, 0x02),
        )
        for ((name, der) in bad) {
            try {
                EcdsaP256.rawSignature(der)
                throw AssertionError("$name: accepted")
            } catch (_: IllegalArgumentException) {
                // refused, as it should be
            }
        }
    }
}
