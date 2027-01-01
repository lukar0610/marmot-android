package dev.yamabiko.yamabiko_trial

import java.io.EOFException
import java.io.IOException
import java.io.InterruptedIOException
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class TunReaderTest {
    @Test
    fun interruptedPollAndReadReturnToPollingWithoutLosingBatch() {
        var polls = 0
        var reads = 0
        val batches = mutableListOf<ByteArray>()
        readTunPackets(
            active = { batches.size < 2 },
            poll = {
                if (++polls == 1) throw InterruptedIOException()
                check(polls <= 4)
                true
            },
            read = { buf ->
                when (++reads) {
                    1, 3 -> throw InterruptedIOException()
                    2, 4 -> buf.put(reads.toByte())
                    else -> error("unexpected read")
                }
                1
            },
            available = { reads < 4 },
            retryable = { it is InterruptedIOException },
            submit = { batches.add(it) },
        )
        assertEquals(4, polls)
        assertArrayEquals(byteArrayOf(0, 1, 2), batches[0])
        assertArrayEquals(byteArrayOf(0, 1, 4), batches[1])
    }

    @Test
    fun widePacketsKeepTheirLengthAndFlushInBoundedBatches() {
        val packet = ByteArray(65535) { it.toByte() }
        val framed = byteArrayOf(-1, -1) + packet
        val batches = mutableListOf<ByteArray>()
        var reads = 0
        readTunPackets(
            active = { batches.size < 2 },
            poll = { true },
            read = { buf ->
                check(++reads <= 4)
                buf.put(packet)
                packet.size
            },
            available = { reads < 4 },
            retryable = { false },
            submit = { batches.add(it) },
        )
        assertEquals(2, batches.size)
        assertArrayEquals(framed + framed + framed, batches[0])
        assertArrayEquals(framed, batches[1])
    }

    @Test
    fun closingOrReplacingAdapterWhilePollingDoesNotReadOrSubmit() {
        var current = true
        readTunPackets(
            active = { current },
            poll = { current = false; true },
            read = { error("read from stale adapter") },
            available = { false },
            retryable = { false },
            submit = { error("delivered stale batch") },
        )
    }

    @Test
    fun eofAndPersistentFailuresAreReportedNotRetried() {
        fun run(poll: () -> Boolean) = readTunPackets(
            active = { true },
            poll = poll,
            read = { -1 },
            available = { false },
            retryable = { false },
            submit = { error("submitted after failure") },
        )
        assertThrows(EOFException::class.java) { run { true } }
        assertThrows(IOException::class.java) { run { throw IOException("bad descriptor") } }
    }
}
