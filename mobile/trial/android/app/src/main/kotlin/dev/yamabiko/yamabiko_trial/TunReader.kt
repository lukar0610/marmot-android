package dev.yamabiko.yamabiko_trial

import java.io.ByteArrayOutputStream
import java.io.EOFException
import java.nio.ByteBuffer

/** Nonblocking adapter. Only the first packet of a batch waits in poll. */
internal inline fun readTunPackets(
    active: () -> Boolean,
    poll: () -> Boolean,
    read: (ByteBuffer) -> Int,
    available: () -> Boolean,
    retryable: (Exception) -> Boolean,
    submit: (ByteArray) -> Unit,
) {
    val buf = ByteBuffer.allocateDirect(65535)
    val packet = ByteArray(buf.capacity())
    // At the stream adapter's 65535-byte MTU, 128 packets could retain
    // over 8 MiB. Flush by bytes too, always finishing the last packet.
    val batchTarget = 128 * 1500
    val batch = ByteArrayOutputStream(batchTarget)
    while (active()) {
        val ready = try {
            poll()
        } catch (e: Exception) {
            if (!retryable(e)) throw e
            continue
        }
        if (!ready || !active()) continue
        batch.reset()
        var count = 0
        do {
            buf.clear()
            val n = try {
                read(buf)
            } catch (e: Exception) {
                if (!retryable(e)) throw e
                // Deliver earlier packets, then poll again instead of spinning on read.
                break
            }
            if (n < 0) throw EOFException("TUN EOF")
            if (n == 0) {
                if (count == 0) Thread.sleep(2)
                break
            }
            // The binding takes two length bytes followed by the packet.
            buf.flip()
            buf.get(packet, 0, n)
            batch.write(n ushr 8)
            batch.write(n and 0xff)
            batch.write(packet, 0, n)
            count++
        } while (count < 128 && batch.size() < batchTarget && active() && available())
        if (count != 0 && active()) submit(batch.toByteArray())
    }
}
