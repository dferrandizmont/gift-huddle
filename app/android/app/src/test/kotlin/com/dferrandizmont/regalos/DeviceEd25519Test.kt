package com.dferrandizmont.regalos

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class DeviceEd25519Test {
    @Test
    fun matchesRfc8032RawSeedAndSignature() {
        // RFC 8032 §7.1, TEST 2. Dart 1.0.10 and WebCrypto use the same encoding.
        val seed = bytes("4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb")
        val publicKey = bytes("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c")
        val signature = bytes(
            "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da" +
                "085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00",
        )
        val message = bytes("72")

        assertArrayEquals(publicKey, DeviceEd25519.publicKey(seed))
        assertArrayEquals(signature, DeviceEd25519.sign(seed, message))
        assertTrue(DeviceEd25519.verify(publicKey, message, signature))
        assertFalse(DeviceEd25519.verify(publicKey, bytes("73"), signature))
        assertFalse(DeviceEd25519.verify(publicKey, message, ByteArray(64)))
    }

    @Test
    fun rejectsWycheproofEncodingCases() {
        val publicKey = bytes("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c")
        val r = bytes("92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da")
        val s = bytes("085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00")
        val message = bytes("72")

        // RFC 8032 TEST 2 with the point and scalar mutations tested by Wycheproof eddsa.
        val points = listOf(
            bytes("ed" + "ff".repeat(30) + "7f"),
            bytes("01" + "00".repeat(30) + "80"),
            bytes("ec" + "ff".repeat(31)),
        )
        for (point in points) {
            assertFalse(DeviceEd25519.verify(point, message, r + s))
            assertFalse(DeviceEd25519.verify(publicKey, message, point + s))
        }
        val sPlusL = bytes("f52db7415978abc61b2c2eb6aeebfca0387b2eaeb4302aeeb00d291612bb0c10")
        assertFalse(DeviceEd25519.verify(publicKey, message, r + sPlusL))
    }

    @Test
    fun clearsDecodedSeedOnSuccessAndFailure() {
        val seed = ByteArray(32) { 1 }
        assertTrue(DeviceEd25519.withErasedSeed(seed) {
            DeviceEd25519.publicKey(seed).size == 32
        })
        assertArrayEquals(ByteArray(32), seed)

        seed.fill(2)
        assertThrows(IllegalStateException::class.java) {
            DeviceEd25519.withErasedSeed(seed) { error("native failure") }
        }
        assertArrayEquals(ByteArray(32), seed)
    }

    private fun bytes(hex: String): ByteArray =
        hex.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
}
