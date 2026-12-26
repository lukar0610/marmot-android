package dev.yamabiko.yamabiko_trial

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp

private val verdicts = mapOf("direct" to "直连", "proxy" to "隧道", "block" to "拦截")
private val kinds = mapOf("suffix" to "后缀", "domain" to "精确", "keyword" to "关键词", "cidr" to "IPv4 / CIDR", "regex" to "域名正则", "ip-regex" to "IPv4 正则")

private fun Panel.rows(key: String) = list(key).filterIsInstance<Map<*, *>>().map(::Panel)

@Composable
internal fun RuleDetails(route: String, p: Panel, send: Send) {
    when (route) {
        "sets" -> Sets(p, send)
        "entries" -> Entries(p, send)
        "rules" -> {
            var tab by rememberSaveable { mutableStateOf("names") }
            LaunchedEffect(tab) { send("rule.watch", tab == "flows") }
            Column(
                Modifier.fillMaxSize().imePadding(),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Choices(mapOf("names" to "规则", "lanes" to "通道", "flows" to "连接"), tab) {
                    tab = it
                }
                when (tab) {
                    "names" -> Names(p, send)
                    "lanes" -> Lanes(p, send)
                    else -> Flows(p)
                }
            }
        }
    }
}

@Composable
private fun Note(text: String) {
    Text(
        text,
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
    )
}

@Composable
private fun Field(label: String, value: String, change: (String) -> Unit) {
    OutlinedTextField(
        value,
        change,
        Modifier.fillMaxWidth(),
        label = { Text(label) },
        singleLine = true,
        shape = fieldShape(),
    )
}

@Composable
private fun Removable(
    title: String,
    detail: String,
    open: () -> Unit,
    remove: () -> Unit,
    toggle: @Composable () -> Unit = {},
) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.weight(1f)) { Entry(title, detail, open) }
        toggle()
        IconButton(onClick = remove) { Icon(Icons.Default.Delete, "删除 $title") }
    }
}

@Composable
private fun Editor(
    title: String,
    dismiss: () -> Unit,
    save: () -> Unit,
    enabled: Boolean,
    fields: @Composable ColumnScope.() -> Unit,
) {
    AlertDialog(
        onDismissRequest = dismiss,
        title = { Text(title) },
        text = {
            Column(
                Modifier.verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(10.dp),
                content = fields,
            )
        },
        confirmButton = { TextButton(onClick = save, enabled = enabled) { Text("确定") } },
        dismissButton = { TextButton(onClick = dismiss) { Text("取消") } },
    )
}

@Composable
private fun Pick(
    label: String,
    options: Map<String, String>,
    value: String,
    change: (String) -> Unit,
) {
    var open by remember { mutableStateOf(false) }
    Box {
        Entry(label, options[value].orEmpty()) { open = true }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            options.forEach { (key, text) ->
                DropdownMenuItem(
                    text = { Text(text) },
                    onClick = {
                        change(key)
                        open = false
                    },
                )
            }
        }
    }
}

@Composable
private fun Names(p: Panel, send: Send) {
    var query by rememberSaveable { mutableStateOf("") }
    var pack by rememberSaveable { mutableStateOf(false) }
    var recent by rememberSaveable { mutableStateOf(false) }
    var editing by remember { mutableStateOf<Panel?>(null) }
    val manual = p.rows("manualRules")
    var mode by rememberSaveable { mutableStateOf("auto") }
    var target by rememberSaveable { mutableStateOf("") }
    Stack {
        Sheet {
            Label("添加直连")
            Choices(mapOf("auto" to "域名 / IP", "regex" to "域名正则", "ip-regex" to "IP 正则"),mode){mode=it}
            Field(if(mode=="auto") "输入域名、IPv4 或网段" else "正则表达式（RE2）",target){target=it}
            Note(when(mode){
                "regex" -> "例如 ^cdn[0-9]+\\.example\\.com$"
                "ip-regex" -> "例如 ^192\\.0\\.2\\."
                else -> "域名默认精确匹配。*.example.com 包含根域名和子域；网段示例：192.0.2.0/24。"
            })
            Action(if(p.connected) "保存直连并重连" else "保存直连",enabled=target.isNotBlank()){
                send("rule.save", listOf(-1,mode,target,"direct"))
            }
        }
        Sheet {
            if (p.text("ruleStats").isNotEmpty()) Note(p.text("ruleStats"))
            Field("输入域名，如 chatgpt.com", query) { query = it }
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.weight(1f)) {
                    Note(p.text("ruleResult").ifEmpty { "查看域名走向和原因（不动网络）" })
                }
                TextButton(onClick = { send("rule.try", query) }, enabled = query.isNotBlank()) {
                    Text("查一下")
                }
            }
        }
        Sheet {
            val busy = p.yes("packBusy")
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.weight(1f)) { Label("常驻规则") }
                TextButton(onClick = { send("rule.update", null) }, enabled = !busy) {
                    Text(if (busy) "更新中…" else "立即更新")
                }
            }
            Entry("自定义规则集", p.text("setSummary")) { send("page", "sets") }
            val lists = p.list("packLists")
            Entry("规则包（${lists.size} 个列表）", p.text("packSummary")) { pack = !pack }
            if (pack) lists.forEach { Note(it.toString()) }
            Note("国内网段 · ${p.text("ruleBook")}")
        }
        Sheet {
            Label("手动规则（${manual.size}）")
            if (manual.isEmpty()) Note("未命中规则包时由探测决定（国内直连 / 国外走隧道）。添加规则可固定域名走向。")
            manual.forEach { rule ->
                val v = rule.text("verdict")
                Removable(
                    rule.text("value"),
                    "${kinds[rule.text("kind")]} · ${verdicts[v] ?: "通道 $v"}",
                    { editing = rule },
                    { send("rule.delete", listOf(rule.int("id"))) },
                )
            }
            Action("添加规则") { editing = Panel(emptyMap<String, Any>()) }
        }
        Sheet {
            val count = p.int("recentCount")
            Entry(
                "最近判定",
                when (count) {
                    -1 -> "连接后显示"
                    0 -> "暂无"
                    else -> "$count 条"
                },
            ) {
                recent = !recent
            }
            if (recent)
                p.rows("recentRules").forEach {
                    Text(it.text("name"))
                    Note(it.text("detail"))
                }
        }
    }
    editing?.let { rule ->
        val id = rule.int("id")
        val options =
            verdicts + p.rows("ruleLanes").associate { it.text("name") to "通道 ${it.text("name")}" }
        var kind by remember { mutableStateOf(rule.text("kind").ifEmpty { "suffix" }) }
        var value by remember { mutableStateOf(rule.text("value")) }
        var verdict by remember {
            mutableStateOf(rule.text("verdict").takeIf { it in options } ?: "proxy")
        }
        val valid = value.isNotBlank()
        Editor(
            if (id < 0) "添加规则" else "编辑规则",
            { editing = null },
            {
                send("rule.save", listOf(id, kind, value, verdict))
                editing = null
            },
            valid,
        ) {
            Pick("匹配方式", kinds, kind) {
                kind = it
                if(kind == "cidr" || kind == "ip-regex") verdict="direct"
            }
            Field(kinds[kind].orEmpty(), value) { value = it }
            if(kind == "cidr" || kind == "ip-regex") Note("IPv4 规则仅支持直连")
            else Pick("走向", options, verdict) { verdict = it }
        }
    }
}

@Composable
private fun Lanes(p: Panel, send: Send) {
    val nodes =
        p.rows("nodes").associate { it.text("name") to "${it.text("name")} · ${it.text("server")}" }
    val lanes = p.rows("ruleLanes")
    var editing by remember { mutableStateOf<String?>(null) }
    Stack {
        Sheet {
            Label("通道（${lanes.size}）")
            Note("为部分域名指定单独出口，其余流量照旧走当前节点。启用通道时不启用端口跳跃。")
            lanes.forEach { lane ->
                val name = lane.text("name")
                Removable(
                    "$name → ${lane.text("node")}",
                    lane.text("status"),
                    { editing = name },
                    { send("rule.removeLane", name) },
                )
            }
            Action(if (nodes.isEmpty()) "请先添加节点" else "新建通道", nodes.isNotEmpty()) { editing = "" }
        }
    }
    editing?.let { original ->
        val existing = original.isNotEmpty()
        var name by remember { mutableStateOf(original) }
        var node by remember {
            mutableStateOf(
                lanes.find { it.text("name") == original }?.text("node")
                    ?: nodes.keys.firstOrNull().orEmpty()
            )
        }
        Editor(
            if (existing) "切换通道 $name" else "新建通道",
            { editing = null },
            {
                send("rule.lane", listOf(name, node, existing))
                editing = null
            },
            node in nodes && (existing || name.trim().matches(Regex("[a-zA-Z0-9_-]{1,32}"))),
        ) {
            if (!existing) Field("通道名（1–32 位字母、数字、-、_）", name) { name = it }
            Pick("节点", nodes, node) { node = it }
        }
    }
}

@Composable
private fun Flows(p: Panel) {
    if (!p.connected) {
        Sheet { Note("连接后显示实时连接、应用、地址、走向和用量。") }
        return
    }
    var query by rememberSaveable { mutableStateOf("") }
    val flows = p.rows("ruleFlows")
    val q = query.trim()
    val shown =
        if (q.isEmpty()) flows
        else
            flows.filter { f ->
                f.text("name").contains(q, true) ||
                    f.text("detail").contains(q, true) ||
                    f.text("addresses").contains(q, true)
            }
    Field("按应用或地址筛选（${flows.size} 条连接）", query) { query = it }
    if (shown.isEmpty()) Note(if (flows.isEmpty()) "还没有可见的连接" else "没有匹配的连接")
    LazyColumn(
        Modifier.navigationBarsPadding(),
        verticalArrangement = Arrangement.spacedBy(8.dp),
        contentPadding = PaddingValues(bottom = 24.dp),
    ) {
        items(shown) { flow ->
            Sheet {
                Text(flow.text("name"))
                Note(flow.text("detail"))
            }
        }
    }
}

@Composable
private fun Sets(p: Panel, send: Send) {
    var adding by remember { mutableStateOf(false) }
    val busy = p.yes("setBusy")
    Stack {
        Sheet {
            Label("新规则集的默认出口")
            Choices(verdicts, p.text("setDefault")) { send("rule.default", it) }
            Action("添加自定义规则集", !busy) { adding = true }
            TextButton(onClick = { send("rule.refresh", null) }, enabled = !busy) {
                Text(if (busy) "正在更新…" else "重新下载全部")
            }
            if (p.text("setError").isNotEmpty()) Note("上次更新：${p.text("setError")}")
        }
        if (p.list("ruleSets").isEmpty()) Note("还没有自定义规则集。")
        p.rows("ruleSets").forEach { set ->
            val id = set.int("id")
            Sheet {
                Removable(
                    set.text("name"),
                    set.text("detail"),
                    { send("rule.open", listOf(id)) },
                    { send("rule.removeSet", listOf(id)) },
                ) {
                    Toggle(set.yes("enabled")) { send("rule.enable", listOf(id, it)) }
                }
            }
        }
    }
    if (adding) {
        var url by remember { mutableStateOf("") }
        var name by remember { mutableStateOf("") }
        var behavior by remember { mutableStateOf("domain") }
        var verdict by remember { mutableStateOf(p.text("setDefault")) }
        val valid =
            remember(url) {
                val uri = android.net.Uri.parse(url.trim())
                uri.scheme.orEmpty().lowercase() in setOf("http", "https") &&
                    !uri.host.isNullOrBlank()
            }
        Editor(
            "添加并下载规则集",
            { adding = false },
            {
                send("rule.addSet", listOf(url, name, behavior, verdict))
                adding = false
            },
            !busy && valid,
        ) {
            Field("规则集地址（http / https）", url) { url = it }
            if (url.isNotBlank() && !valid) Note("请填写完整的 http / https 地址")
            Field("名称（可留空）", name) { name = it }
            Choices(mapOf("domain" to "域名", "ipcidr" to "IP 网段"), behavior) { behavior = it }
            Choices(verdicts, verdict) { verdict = it }
            Note("支持 YAML payload、Clash DOMAIN-/IP-CIDR 文本和纯域名列表，不支持 MRS 二进制。")
        }
    }
}

@Composable
private fun Entries(p: Panel, send: Send) {
    var query by remember { mutableStateOf("") }
    val page = p.int("entryPage")
    val pages = p.int("entryPages")
    val disabled = p.list("disabledKeys").toSet()
    Column(
        Modifier.fillMaxSize().navigationBarsPadding().imePadding(),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Label(p.text("entryTitle"))
        Field("搜索域名 / IP", query) {
            query = it
            send("rule.filter", it)
        }
        if (pages > 1)
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                TextButton(onClick = { send("rule.page", page - 1) }, enabled = page > 0) {
                    Text("上一页")
                }
                Text("${page + 1} / $pages")
                TextButton(onClick = { send("rule.page", page + 1) }, enabled = page + 1 < pages) {
                    Text("下一页")
                }
            }
        if (pages == 0) Note("暂无匹配条目")
        key(page, query) {
            LazyColumn(contentPadding = PaddingValues(bottom = 24.dp)) {
                items(p.list("entryKeys").filterIsInstance<String>()) { entry ->
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier.padding(vertical = 6.dp),
                    ) {
                        Column(Modifier.weight(1f)) {
                            Text(entry.substringAfter('|'))
                            Note(entry.substringBefore('|'))
                        }
                        Toggle(entry !in disabled) { send("rule.entry", listOf(entry, it)) }
                    }
                }
            }
        }
    }
}
