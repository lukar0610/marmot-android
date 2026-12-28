package dev.yamabiko.yamabiko_trial

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.scale
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import sh.calvin.reorderable.ReorderableItem
import sh.calvin.reorderable.rememberReorderableLazyListState
import ui.feice.mochi.effect.elastic.mochiPressDeform

@Composable
internal fun Nodes(p: Panel, send: Send) {
    val incoming = p.list("nodes")
    val latencies = p.map("latencies")
    val rows = remember(incoming) { incoming.filterIsInstance<Map<*, *>>().map(::Panel) }
    var query by rememberSaveable { mutableStateOf("") }
    var deleting by remember { mutableStateOf<Panel?>(null) }
    var copied by remember { mutableIntStateOf(-1) }
    // Reorderable needs an immediate list change, not a platform-channel
    // round trip. Keep only the preview local and commit once on release.
    // A probe can update latency without invalidating a drag.
    val original = remember(rows) { rows.map { it.int("id") } }
    var ids by remember(original) { mutableStateOf(original) }
    val byId = remember(rows) { rows.associateBy { it.int("id") } }
    val finishDrag: (Int) -> Unit = { id ->
        val to = ids.indexOf(id)
        if (to >= 0 && original[to] != id) send("move", listOf(id, original[to]))
    }
    val list = rememberLazyListState()
    val reorder =
        rememberReorderableLazyListState(list) { from, to ->
            val key = from.key
            val target = to.key
            if (key is Int && target is Int && key != target && query.isBlank()) {
                val start = ids.indexOf(key)
                val end = ids.indexOf(target)
                if (start >= 0 && end >= 0) {
                    ids = ids.toMutableList().apply { add(end, removeAt(start)) }
                }
            }
        }
    LaunchedEffect(Unit) { send("probe", null) }
    LaunchedEffect(query) { if (query.isNotEmpty()) list.scrollToItem(0) }
    LaunchedEffect(copied) {
        if (copied >= 0) {
            kotlinx.coroutines.delay(2000)
            copied = -1
        }
    }
    val visible =
        remember(rows, ids, query) {
            val q = query.trim()
            ids.mapNotNull { byId[it] }
                .filter { it.text("name").contains(q, true) || it.text("server").contains(q, true) }
        }
    Column(Modifier.fillMaxSize().navigationBarsPadding().imePadding()) {
        OutlinedTextField(
            shape = fieldShape(),
            value = query,
            onValueChange = { query = it },
            singleLine = true,
            modifier = Modifier.fillMaxWidth(),
            label = { Text("搜索名称或服务器") },
            leadingIcon = { Icon(Icons.Default.Search, null) },
            trailingIcon = {
                if (query.isNotEmpty())
                    IconButton(onClick = { query = "" }) { Icon(Icons.Default.Clear, "清空") }
            },
        )
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            TextButton(
                modifier = Modifier.mochiPressDeform(),
                onClick = { send("page", "import") },
            ) {
                Text("导入链接")
            }
            TextButton(modifier = Modifier.mochiPressDeform(), onClick = { send("page", "sub") }) {
                Text("订阅管理")
            }
            TextButton(modifier = Modifier.mochiPressDeform(), onClick = { send("page", "add") }) {
                Text("手动添加")
            }
        }
        if (visible.isEmpty()) {
            Sheet { Label(if (rows.isEmpty()) "还没有节点" else "没有匹配的节点") }
        }
        LazyColumn(
            state = list,
            verticalArrangement = Arrangement.spacedBy(10.dp),
            contentPadding = PaddingValues(bottom = 120.dp),
        ) {
            items(visible, key = { it.int("id") }) { node ->
                val id = node.int("id")
                val selected = id == p.int("active")
                val movable = query.isBlank() && rows.size > 1
                ReorderableItem(reorder, key = id, enabled = movable) { dragging ->
                    Sheet(Modifier.scale(if (dragging) .97f else 1f), highlight = selected) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            if (movable) {
                                val pos = ids.indexOf(id)
                                Box(
                                    Modifier.size(48.dp)
                                        .draggableHandle(onDragStopped = { finishDrag(id) })
                                        .semantics {
                                            customActions =
                                                listOfNotNull(
                                                    if (pos > 0)
                                                        CustomAccessibilityAction("上移") {
                                                            send("move", listOf(id, ids[pos - 1]))
                                                            true
                                                        }
                                                    else null,
                                                    if (pos < ids.lastIndex)
                                                        CustomAccessibilityAction("下移") {
                                                            send("move", listOf(id, ids[pos + 1]))
                                                            true
                                                        }
                                                    else null,
                                                )
                                        },
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Icon(Icons.Default.Menu, "拖动排序")
                                }
                            }
                            Column(
                                Modifier.weight(1f).mochiPressDeform(scale = .98f).clickable(
                                    enabled = !p.busy
                                ) {
                                    send("select", id)
                                }
                            ) {
                                Text(
                                    node.text("name").ifBlank { node.text("server") },
                                    style = MaterialTheme.typography.titleMedium,
                                    maxLines = 2,
                                    overflow = TextOverflow.Ellipsis,
                                )
                                Text(
                                    node.text("server"),
                                    style = MaterialTheme.typography.bodySmall,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                                val ms = (latencies[id] as? Number)?.toInt() ?: -1
                                Text(
                                    "${node.text("transport")} · ${if (ms < 0) "—" else "$ms ms"}",
                                    style = MaterialTheme.typography.labelMedium,
                                )
                            }
                            if (selected) Icon(Icons.Default.Check, "当前节点")
                            var menu by remember { mutableStateOf(false) }
                            Box {
                                IconButton(onClick = { menu = true }) {
                                    Icon(Icons.Default.MoreVert, "节点操作")
                                }
                                DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                                    DropdownMenuItem(
                                        text = { Text("编辑") },
                                        onClick = {
                                            menu = false
                                            send("edit", id)
                                        },
                                    )
                                    DropdownMenuItem(
                                        text = { Text("复制链接（含密钥）") },
                                        onClick = {
                                            menu = false
                                            send("copy", id)
                                            copied = id
                                        },
                                    )
                                    DropdownMenuItem(
                                        text = { Text("删除") },
                                        enabled = !selected || !(p.busy || p.connected),
                                        onClick = {
                                            menu = false
                                            deleting = node
                                        },
                                    )
                                }
                            }
                        }
                        if (copied == id) Text("已复制节点链接")
                    }
                }
            }
        }
    }
    deleting?.let { node ->
        AlertDialog(
            onDismissRequest = { deleting = null },
            title = { Text("删除节点？") },
            text = { Text(node.text("name").ifEmpty { node.text("server") }) },
            confirmButton = {
                TextButton(
                    onClick = {
                        send("remove", node.int("id"))
                        deleting = null
                    }
                ) {
                    Text("删除")
                }
            },
            dismissButton = { TextButton(onClick = { deleting = null }) { Text("取消") } },
        )
    }
}
