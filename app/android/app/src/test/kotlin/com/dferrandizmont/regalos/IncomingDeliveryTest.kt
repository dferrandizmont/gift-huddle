package com.dferrandizmont.regalos

import org.junit.Assert.assertEquals
import org.junit.Test

class IncomingDeliveryTest {
    @Test
    fun recreationAccountsForBothPendingReads() {
        lateinit var finish: (ByteArray?) -> Unit
        val delivery = IncomingDelivery<Int> { _, done -> finish = done }
        delivery.offer(1)
        delivery.offer(2)
        val saved = delivery.pauseForSave()
        assertEquals(2, saved)
        finish(byteArrayOf(1))
        delivery.close()

        val failures = mutableListOf<Int>()
        val recreated = IncomingDelivery<Int> { _, _ -> error("old input replayed") }
        recreated.restoreRejections(saved)
        repeat(2) {
            recreated.connect({ error("old input delivered") }, { failures.add(it) })
            recreated.disconnect()
        }
        assertEquals(listOf(2), failures)
    }

    @Test
    fun twoIntentsAreDeliveredInOrderOnceWhenFlutterConnects() {
        val reads = mutableListOf<Int>()
        lateinit var finish: (ByteArray?) -> Unit
        val delivery = IncomingDelivery<Int> { input, done ->
            reads.add(input)
            finish = done
        }
        delivery.offer(1)
        delivery.offer(2)
        assertEquals(listOf(1), reads)
        finish(byteArrayOf(1))

        val received = mutableListOf<Byte>()
        val failures = mutableListOf<Int>()
        delivery.connect({ received.add(it.single()) }, { failures.add(it) })
        assertEquals(listOf(1, 2), reads)
        finish(byteArrayOf(2))
        delivery.disconnect()
        delivery.connect({ received.add(it.single()) }, { failures.add(it) })
        assertEquals(listOf<Byte>(1, 2), received)
        assertEquals(emptyList<Int>(), failures)
    }

    @Test
    fun overflowAndReadFailureCanBeReportedAndTheRemainingFilesStillArrive() {
        lateinit var finish: (ByteArray?) -> Unit
        val delivery = IncomingDelivery<Int> { _, done -> finish = done }
        (1..6).forEach(delivery::offer)
        val received = mutableListOf<Byte>()
        val failures = mutableListOf<Int>()
        delivery.connect({ received.add(it.single()) }, { failures.add(it) })
        finish(null)
        (2..4).forEach { finish(byteArrayOf(it.toByte())) }
        assertEquals(listOf<Byte>(2, 3, 4), received)
        assertEquals(listOf(2, 1), failures)
    }
}
