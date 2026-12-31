package dev.yamabiko.yamabiko_trial

import android.graphics.BitmapFactory
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Clear
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import ui.feice.mochi.effect.elastic.mochiPressDeform

@Composable
internal fun SettingsDetails(route: String, p: Panel, send: Send) {
    when (route) {
        "logs" -> DiagnosticLogs(p, send)
        "apps" -> PerAppProxy(p, send)
    }
}

@Composable
private fun DiagnosticLogs(p: Panel, send: Send) {
    val logs = p.text("logBuf")
    val revision = p.int("logRevision")
    var refreshing by remember(revision) { mutableStateOf(false) }
    val refresh = {
        refreshing = true
        send("settings.logs", null)
    }
    LaunchedEffect(Unit) { refresh() }
    val count = remember(logs) { if (logs.isBlank()) 0 else logs.lineSequence().count() }
    Column(Modifier.fillMaxSize()) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(
                "运行记录 · $count 行",
                Modifier.weight(1f),
                style = MaterialTheme.typography.titleMedium,
            )
            IconButton(onClick = refresh, enabled = !refreshing) {
                if (refreshing) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                else Icon(Icons.Default.Refresh, "刷新", tint = MaterialTheme.colorScheme.primary)
            }
        }
        Stack {
            if (count == 0) {
                Sheet {
                    Label(if (refreshing) "正在读取日志…" else "暂无诊断日志")
                    Text("连接隧道后将在此记录运行状态。点击刷新获取最新运行记录。", style = MaterialTheme.typography.bodySmall)
                }
            } else {
                Sheet {
                    // Keep a single selectable block so selections can span multiple lines.
                    SelectionContainer {
                        Text(
                            logs,
                            fontFamily = FontFamily.Monospace,
                            style = MaterialTheme.typography.bodySmall,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun PerAppProxy(p: Panel, send: Send) {
    val mode = p.text("perAppMode")
    val selected = p.list("perApp").toSet()
    val incoming = p.list("installedApps")
    val apps = remember(incoming) { incoming.filterIsInstance<Map<*, *>>().map(::Panel) }
    var query by rememberSaveable { mutableStateOf("") }
    var selectedOnly by rememberSaveable { mutableStateOf(false) }
    val list = rememberLazyListState()
    LaunchedEffect(Unit) { send("settings.apps", null) }
    LaunchedEffect(query, selectedOnly) { list.scrollToItem(0) }
    val visible =
        remember(apps, query, selectedOnly, selected) {
            val q = query.trim()
            apps.filter {
                val pkg = it.text("package")
                (!selectedOnly || pkg in selected) &&
                    (it.text("label").contains(q, ignoreCase = true) ||
                        pkg.contains(q, ignoreCase = true))
            }
        }
    Column(Modifier.fillMaxSize().navigationBarsPadding().imePadding()) {
        OutlinedTextField(
            shape = fieldShape(),
            value = query,
            onValueChange = { query = it },
            modifier = Modifier.fillMaxWidth(),
            singleLine = true,
            label = { Text("搜索应用名称或包名") },
            leadingIcon = { Icon(Icons.Default.Search, null) },
            trailingIcon = {
                if (query.isNotEmpty())
                    IconButton(onClick = { query = "" }) {
                        Icon(Icons.Default.Clear, "清空搜索")
                    }
            },
        )
        LazyColumn(
            state = list,
            modifier = Modifier.fillMaxSize(),
            contentPadding = PaddingValues(top = 10.dp, bottom = 24.dp),
        ) {
            item {
                Sheet {
                    Choices(mapOf("off" to "不启用", "allow" to "仅选中", "block" to "排除选中"), mode) {
                        send("settings.mode", it)
                    }
                    val hint =
                        when {
                            mode == "off" -> "不启用时全部应用走隧道（应用自身除外）。"
                            selected.isEmpty() && mode == "allow" -> "连接前请至少选择一个应用。"
                            selected.isEmpty() -> "勾选要绕开隧道的应用。"
                            mode == "allow" -> "只让 ${selected.size} 个应用走隧道，其余直连。"
                            else -> "${selected.size} 个应用不走隧道，其余全部走隧道。"
                        }
                    Text(
                        hint,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    if (p.connected)
                        Text(
                            "改动在重新连接后生效。",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.tertiary,
                        )
                }
                Row(
                    Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    FilterChip(
                        selected = selectedOnly,
                        onClick = { selectedOnly = !selectedOnly },
                        label = { Text("只看已选 · ${selected.size}") },
                    )
                    if (selected.isNotEmpty())
                        TextButton(
                            onClick = {
                                selectedOnly = false
                                send("settings.clear", null)
                            }
                        ) {
                            Text("清空选择")
                        }
                }
            }
            when {
                !p.yes("appsLoaded") ->
                    item {
                        Box(
                            Modifier.fillMaxWidth().padding(24.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            CircularProgressIndicator()
                        }
                    }
                apps.isEmpty() ->
                    item {
                        Sheet { Entry("暂无可用应用", "重新加载应用列表") { send("settings.apps", null) } }
                    }
                visible.isEmpty() -> item { Sheet { Label("没有匹配的应用") } }
                else ->
                    items(visible, key = { it.text("package") }) { app ->
                        val pkg = app.text("package")
                        AppRow(app, pkg in selected, mode != "off") { send("settings.toggle", pkg) }
                    }
            }
        }
    }
}

@Composable
private fun AppRow(app: Panel, checked: Boolean, enabled: Boolean, toggle: () -> Unit) {
    val pkg = app.text("package")
    val label = app.text("label").ifBlank { pkg }
    Row(
        Modifier.fillMaxWidth()
            .alpha(if (enabled) 1f else .45f)
            .clip(MaterialTheme.shapes.medium)
            .mochiPressDeform(scale = .98f)
            .toggleable(
                value = checked,
                enabled = enabled,
                role = Role.Checkbox,
                onValueChange = { toggle() },
            )
            .padding(horizontal = 8.dp, vertical = 10.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        AppIcon(app.text("icon"), label)
        Column(Modifier.weight(1f)) {
            Text(
                label,
                style = MaterialTheme.typography.titleMedium,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                pkg,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        Checkbox(checked = checked, onCheckedChange = null)
    }
}

@Composable
private fun AppIcon(path: String, label: String) {
    val icon by
        produceState<ImageBitmap?>(null, path) {
            value =
                if (path.isBlank()) null
                else
                    withContext(Dispatchers.IO) {
                        BitmapFactory.decodeFile(path)?.asImageBitmap()
                    }
        }
    val mod = Modifier.size(38.dp).clip(RoundedCornerShape(10.dp))
    val image = icon
    if (image != null) Image(image, contentDescription = null, modifier = mod)
    else
        Box(
            mod.background(MaterialTheme.colorScheme.surfaceVariant),
            contentAlignment = Alignment.Center,
        ) {
            Label(label.take(1))
        }
}
