package com.dferrandizmont.regalos

import com.google.crypto.tink.subtle.Ed25519Sign
import com.google.crypto.tink.subtle.Ed25519Verify
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.security.GeneralSecurityException

internal object DeviceEd25519 {
    fun register(messenger: BinaryMessenger): MethodChannel {
        val channel = MethodChannel(
            messenger,
            "com.dferrandizmont.regalos/ed25519",
            StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue(),
        )
        channel.setMethodCallHandler { call, result ->
            val seed = call.argument<ByteArray>("seed")
            withErasedSeed(seed) {
                try {
                    val message = call.argument<ByteArray>("message")
                    val key = call.argument<ByteArray>("publicKey")
                    val signature = call.argument<ByteArray>("signature")
                    when (call.method) {
                        "publicKey" -> if (seed?.size == 32) {
                            result.success(publicKey(seed))
                        } else {
                            result.error("bad_args", null, null)
                        }
                        "sign" -> if (seed?.size == 32 && message != null) {
                            result.success(sign(seed, message))
                        } else {
                            result.error("bad_args", null, null)
                        }
                        "verify" -> result.success(
                            key?.size == 32 && signature?.size == 64 && message != null &&
                                verify(key, message, signature),
                        )
                        else -> result.notImplemented()
                    }
                } catch (_: GeneralSecurityException) {
                    result.error("ed25519_failed", null, null)
                } catch (_: IllegalStateException) {
                    result.error("ed25519_failed", null, null)
                }
            }
        }
        return channel
    }

    fun publicKey(seed: ByteArray): ByteArray =
        Ed25519Sign.KeyPair.newKeyPairFromSeed(seed).publicKey

    fun sign(seed: ByteArray, message: ByteArray): ByteArray =
        Ed25519Sign(seed).sign(message)

    fun verify(publicKey: ByteArray, message: ByteArray, signature: ByteArray): Boolean {
        if (publicKey.size != 32 || signature.size != 64 ||
            !canonicalPoint(publicKey) || !canonicalPoint(signature) ||
            compare(signature, 32, order) >= 0
        ) return false
        return try {
            Ed25519Verify(publicKey).verify(signature, message)
            true
        } catch (_: GeneralSecurityException) {
            false
        }
    }

    internal inline fun <T> withErasedSeed(seed: ByteArray?, use: () -> T): T =
        try {
            use()
        } finally {
            seed?.fill(0)
        }

    // RFC 8032 §5.1.3 and §5.1.7. Compressed points carry x's sign above y.
    private val field = IntArray(32) { 0xff }.apply {
        this[0] = 0xed
        this[31] = 0x7f
    }
    private val one = IntArray(32).apply { this[0] = 1 }
    private val minusOne = field.copyOf().apply { this[0] = 0xec }
    private val order = intArrayOf(
        0xed, 0xd3, 0xf5, 0x5c, 0x1a, 0x63, 0x12, 0x58,
        0xd6, 0x9c, 0xf7, 0xa2, 0xde, 0xf9, 0xde, 0x14,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x10,
    )

    private fun canonicalPoint(bytes: ByteArray): Boolean {
        if (compare(bytes, 0, field, point = true) >= 0) return false
        return bytes[31] >= 0 ||
            (compare(bytes, 0, one, point = true) != 0 &&
                compare(bytes, 0, minusOne, point = true) != 0)
    }

    private fun compare(bytes: ByteArray, start: Int, bound: IntArray, point: Boolean = false): Int {
        for (i in 31 downTo 0) {
            val mask = if (point && i == 31) 0x7f else 0xff
            val byte = bytes[start + i].toInt() and mask
            if (byte != bound[i]) return byte - bound[i]
        }
        return 0
    }
}
