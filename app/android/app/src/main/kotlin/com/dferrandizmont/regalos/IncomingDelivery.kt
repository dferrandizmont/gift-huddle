package com.dferrandizmont.regalos

/** FIFO of incoming intents. Called only on the main thread. */
internal class IncomingDelivery<T>(
    private val read: (T, (ByteArray?) -> Unit) -> Unit,
) {
    private class ReadResult(val bytes: ByteArray?)

    private val waiting = ArrayDeque<T>()
    private var reading = false
    private var ready: ReadResult? = null
    private var receive: ((ByteArray) -> Unit)? = null
    private var receiveFailures: ((Int) -> Unit)? = null
    private var failures = 0
    private var closed = false
    private var paused = false

    fun offer(input: T) {
        if (closed) return
        if (occupied() >= CAPACITY) {
            reject()
            return
        }
        waiting.addLast(input)
        advance()
    }

    fun connect(onFile: (ByteArray) -> Unit, onFailures: (Int) -> Unit) {
        if (closed) return
        receive = onFile
        receiveFailures = onFailures
        reportFailures()
        advance()
    }

    fun disconnect() {
        receive = null
        receiveFailures = null
    }

    /** Save only the count. The old Activity owns the reads and URI grants. */
    fun pauseForSave(): Int {
        paused = true
        val pending = occupied()
        return failures.coerceAtMost(Int.MAX_VALUE - pending) + pending
    }

    fun resume() {
        if (closed) return
        paused = false
        reportFailures()
        advance()
    }

    fun restoreRejections(count: Int) {
        if (closed || count <= 0) return
        failures = failures.coerceAtMost(Int.MAX_VALUE - count) + count
        reportFailures()
    }

    private fun occupied() = waiting.size + if (reading || ready != null) 1 else 0

    fun close() {
        closed = true
        disconnect()
        waiting.clear()
        ready = null
        failures = 0
    }

    private fun advance() {
        if (paused) return
        val result = ready
        val receiver = receive
        if (result != null && receiver != null) {
            ready = null
            val bytes = result.bytes
            if (bytes == null) reject() else receiver(bytes)
        }
        // Before Flutter listens, keep at most one file's bytes in memory.
        if (reading || ready != null || waiting.isEmpty()) return
        reading = true
        read(waiting.removeFirst()) { bytes ->
            if (!closed) {
                reading = false
                ready = ReadResult(bytes)
                advance()
            }
        }
    }

    private fun reject() {
        if (failures < Int.MAX_VALUE) failures++
        reportFailures()
    }

    private fun reportFailures() {
        if (paused) return
        val receiver = receiveFailures ?: return
        if (failures == 0) return
        val count = failures
        failures = 0
        receiver(count)
    }

    companion object {
        private const val CAPACITY = 4
    }
}
