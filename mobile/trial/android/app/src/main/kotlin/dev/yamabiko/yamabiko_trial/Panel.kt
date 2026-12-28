package dev.yamabiko.yamabiko_trial

internal data class Panel(private val fields: Map<*, *>) {
    // Never mutate a panel: AnimatedContent still displays the outgoing tab.
    fun patch(changes: Map<*, *>): Panel {
        val next = merge(fields, changes)
        // Unlike other fields, latency changes are keyed by stable node ID.
        val probes = changes["latencies"] as? Map<*, *>
        if (probes != null) next["latencies"] = merge(map("latencies"), probes)
        return Panel(next)
    }

    private fun merge(base: Map<*, *>, changes: Map<*, *>): MutableMap<Any?, Any?> {
        val next = LinkedHashMap<Any?, Any?>(base)
        for ((key, value) in changes) {
            if (value == null) next.remove(key) else next[key] = value
        }
        return next
    }

    fun text(k: String) = fields[k]?.toString().orEmpty()

    fun yes(k: String) = fields[k] == true

    fun factor(k: String) = (fields[k] as? Number)?.toFloat() ?: 1f

    fun map(k: String) = fields[k] as? Map<*, *> ?: emptyMap<String, Any>()

    fun list(k: String) = fields[k] as? List<*> ?: emptyList<Any>()

    fun int(k: String) = (fields[k] as? Number)?.toInt() ?: -1

    val connected
        get() = text("conn") == "connected"

    val busy
        get() = text("conn") == "starting"
}
