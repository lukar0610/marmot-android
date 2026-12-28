package dev.yamabiko.yamabiko_trial

import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

class PanelTest {
    @Test
    fun patchPreservesOutgoingTabAndReusesUnchangedRows() {
        val rows = listOf(mapOf("name" to "test"))
        val original = Panel(mapOf("tab" to 2, "nodes" to rows, "active" to 1))
        val updated = original.patch(mapOf("active" to 3, "conn" to "connected"))
        assertEquals(1, original.int("active"))
        assertEquals("", original.text("conn"))
        assertEquals(2, updated.int("tab"))
        assertEquals(3, updated.int("active"))
        assertTrue(updated.connected)
        assertSame(rows, updated.list("nodes"))
    }

    @Test
    fun latencyPatchPreservesOtherIdsAndClearsExpiredSamples() {
        val rows = listOf(mapOf("id" to 3), mapOf("id" to 1), mapOf("id" to 2))
        val before = Panel(mapOf("nodes" to rows, "latencies" to mapOf(1 to 7, 2 to 19)))
        val added = before.patch(mapOf("latencies" to mapOf(3 to 0)))
        val after = added.patch(mapOf("latencies" to mapOf(1 to null, 2 to 32)))
        assertEquals(mapOf(1 to 7, 2 to 19), before.map("latencies"))
        assertEquals(mapOf(1 to 7, 2 to 19, 3 to 0), added.map("latencies"))
        assertEquals(mapOf(2 to 32, 3 to 0), after.map("latencies"))
        assertSame(rows, after.list("nodes"))
    }

    @Test
    fun patchRemovesOldLedgerWithoutLosingZeroOrFalse() {
        val old = Panel(mapOf("days" to 1, "total" to "3 KB", "bars" to listOf(1)))
        val next = old.patch(mapOf("days" to 7, "total" to null, "bars" to null))
        assertEquals(Panel(mapOf("days" to 7)), next)
        assertEquals("3 KB", old.text("total"))
        val fields = mapOf("days" to 7, "count" to 0, "glass" to false)
        assertEquals(Panel(fields), next.patch(fields))
    }
}
