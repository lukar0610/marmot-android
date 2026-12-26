package dev.yamabiko.yamabiko_trial

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Clear
import androidx.compose.material.icons.filled.KeyboardArrowLeft
import androidx.compose.material.icons.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import java.util.Locale
import kotlin.math.roundToInt

@Composable
internal fun TrafficDetails(route: String, p: Panel, send: Send) {
    key(route) {
        when {
            p.text("total").isEmpty() -> Sheet { Label("还没有流量数据") }
            route == "hours" || route == "savings" -> TrafficTimeline(p, route == "savings")
            else -> TrafficRanking(route, p, send)
        }
    }
}

private fun trafficSize(bytes: Long): String =
    when {
        bytes < 1024L -> "$bytes B"
        bytes < 1024L * 1024 -> "%.1f KB".format(Locale.ROOT, bytes / 1024.0)
        bytes < 1024L * 1024 * 1024 -> "%.1f MB".format(Locale.ROOT, bytes / 1048576.0)
        else -> "%.2f GB".format(Locale.ROOT, bytes / 1073741824.0)
    }

private data class RankRow(
    val name: String,
    val subtitle: String,
    val bytes: Long,
    val direct: Long,
    val pinned: Boolean,
    val target: String,
)

@Composable
private fun TrafficRanking(route: String, p: Panel, send: Send) {
    val apps = route == "trafficApps"
    val candidates = route == "candidates"
    val noun = if (apps) "应用" else if (candidates) "直连候选" else "目的地"
    val raw = p.list("trafficRanks")
    val rows =
        remember(raw) {
            raw.filterIsInstance<List<*>>().map {
                RankRow(
                    it[0].toString(),
                    it[1].toString(),
                    (it[2] as Number).toLong(),
                    (it[3] as Number).toLong(),
                    it.getOrNull(5) == true,
                    it.getOrNull(4)?.toString().orEmpty(),
                )
            }
        }
    val total = p.factor("trafficBytes")
    var query by rememberSaveable { mutableStateOf("") }
    val shown =
        remember(rows, query) {
            val term = query.trim()
            if (term.isEmpty()) rows
            else rows.filter { it.name.contains(term, true) || it.subtitle.contains(term, true) }
        }
    val state = rememberLazyListState()
    LaunchedEffect(query) { state.scrollToItem(0) }
    Column(Modifier.fillMaxSize().navigationBarsPadding().imePadding()) {
        if (rows.isNotEmpty()) {
            OutlinedTextField(
                shape = fieldShape(),
                value = query,
                onValueChange = { query = it },
                modifier = Modifier.fillMaxWidth(),
                singleLine = true,
                label = {
                    val hint = if (apps) "按应用名筛选" else "按域名或归属筛选"
                    Text("$hint（${rows.size} 个$noun）")
                },
                leadingIcon = { Icon(Icons.Default.Search, null) },
                trailingIcon = {
                    if (query.isNotEmpty())
                        IconButton(onClick = { query = "" }) { Icon(Icons.Default.Clear, "清空") }
                },
            )
        }
        LazyColumn(
            state = state,
            verticalArrangement = Arrangement.spacedBy(10.dp),
            contentPadding = PaddingValues(top = 12.dp, bottom = 24.dp),
        ) {
            if (candidates)
                item {
                    Sheet {
                        Text(
                            "显示有代理流量的目的地，国内段优先。仅选择本地可达的域名或 IPv4，保存后会重连。",
                            style = MaterialTheme.typography.bodySmall,
                        )
                    }
                }
            if (candidates) item { Action("手动添加或管理直连规则") { send("page", "rules") } }
            if (apps && rows.isNotEmpty())
                item {
                    Text("按系统归属统计各应用的流量，按流量从大到小排列。", style = MaterialTheme.typography.bodySmall)
                }
            if (shown.isEmpty())
                item {
                    Sheet {
                        Text(
                            when {
                                rows.isNotEmpty() -> "没有匹配的${noun}。"
                                candidates -> "当前时段暂无代理流量记录，可手动添加直连规则。"
                                else -> "所选时段还没有${noun}记录。"
                            }
                        )
                    }
                }
            items(shown, key = { "${it.name}\n${it.subtitle}" }) { row ->
                Sheet {
                    TrafficRankRow(row, total)
                    if (candidates) {
                        Action(if (row.pinned) "已设为直连" else "设为直连", enabled = !row.pinned) {
                            send("traffic.direct", row.target)
                        }
                    }
                }
            }
            if (route == "hosts" && rows.size >= 200)
                item {
                    Text("只列流量前 200 个目的地。", style = MaterialTheme.typography.bodySmall)
                }
        }
    }
}

@Composable
private fun TrafficRankRow(row: RankRow, total: Float) {
    val share = if (total > 0f) (row.bytes / total).coerceIn(0f, 1f) else 0f
    val direct = row.direct > row.bytes / 2
    val colors = MaterialTheme.colorScheme
    val accent = if (direct) colors.tertiary else colors.primary
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Column(Modifier.weight(1f)) {
            Text(
                row.name,
                style = MaterialTheme.typography.titleSmall,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            if (row.subtitle.isNotBlank())
                Text(
                    row.subtitle,
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.onSurfaceVariant,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            Text(
                if (direct) "直连" else "代理",
                color = accent,
                style = MaterialTheme.typography.labelSmall,
            )
        }
        Column(horizontalAlignment = Alignment.End) {
            Text(trafficSize(row.bytes), style = MaterialTheme.typography.titleSmall)
            Text(
                "%.1f%%".format(Locale.ROOT, share * 100),
                style = MaterialTheme.typography.bodySmall,
                color = colors.onSurfaceVariant,
            )
        }
    }
    Box(
        Modifier.fillMaxWidth()
            .height(4.dp)
            .clip(RoundedCornerShape(2.dp))
            .background(colors.surfaceContainerHighest)
    ) {
        Box(Modifier.fillMaxWidth(share).fillMaxHeight().background(accent))
    }
}

private data class TrafficBucket(val label: String, val total: Long, val direct: Long)

@Composable
private fun TrafficTimeline(p: Panel, savings: Boolean) {
    val span = p.text("trafficSpan")
    val raw =
        p.list(
            when {
                savings -> "trafficDaily"
                p.int("days") == 1 -> "bars"
                else -> "trafficHourly"
            }
        )
    val bars =
        remember(raw) {
            raw.filterIsInstance<List<*>>().map {
                val total = (it[1] as Number).toLong()
                TrafficBucket(
                    it[0].toString(),
                    total,
                    (it.getOrNull(2) as? Number)?.toLong() ?: total,
                )
            }
        }
    Stack {
        if (savings)
            Sheet(highlight = true) {
                Label("直连节省（账本 ${bars.size} 天）")
                Text(
                    p.text("trafficSaved"),
                    style = MaterialTheme.typography.displaySmall,
                    fontWeight = FontWeight.Bold,
                )
                Text(
                    "${span}已省 ${p.text("direct")} · 直连流量不经代理，等量省下",
                    style = MaterialTheme.typography.bodySmall,
                )
            }
        Sheet {
            Label(if (savings) "按天 · 直连节省" else "$span · 按小时")
            val peak = bars.maxByOrNull { it.total }
            if (peak == null || peak.total == 0L) {
                Text(if (savings) "还没有直连流量" else "还没有时段流量")
            } else {
                TimelineChart(bars, peak, savings)
            }
        }
    }
}

@Composable
private fun TimelineChart(bars: List<TrafficBucket>, peak: TrafficBucket, savings: Boolean) {
    val colors = MaterialTheme.colorScheme
    var selected by rememberSaveable { mutableStateOf<String?>(null) }
    val index = bars.indexOfFirst { it.label == selected }.takeIf { it >= 0 } ?: bars.indexOf(peak)
    val current = bars[index]
    Canvas(
        Modifier.fillMaxWidth()
            .height(156.dp)
            .semantics {
                contentDescription = "峰值 ${peak.label}，${trafficSize(peak.total)}"
            }
            .pointerInput(bars) {
                detectTapGestures { point ->
                    val i = (point.x / size.width * bars.size).toInt().coerceIn(bars.indices)
                    selected = bars[i].label
                }
            }
    ) {
        val step = size.width / bars.size
        val width = minOf(step * .68f, 36.dp.toPx())
        repeat(3) { i ->
            val y = size.height * i / 2
            drawLine(colors.outlineVariant, Offset(0f, y), Offset(size.width, y))
        }
        bars.forEachIndexed { i, bar ->
            val x = step * (i + .5f)
            if (i == index)
                drawRect(
                    colors.primary.copy(alpha = .12f),
                    Offset(x - step / 2, 0f),
                    Size(step, size.height),
                )
            val full = size.height * (bar.total.toFloat() / peak.total)
            val direct = (size.height * (bar.direct.toFloat() / peak.total)).coerceIn(0f, full)
            val left = x - width / 2
            drawRect(colors.tertiary, Offset(left, size.height - full), Size(width, direct))
            drawRect(
                colors.primary,
                Offset(left, size.height - full + direct),
                Size(width, full - direct),
            )
        }
    }
    Row(
        Modifier.fillMaxWidth(),
        horizontalArrangement =
            if (bars.size == 1) Arrangement.Center else Arrangement.SpaceBetween,
    ) {
        val ticks = minOf(bars.size, if (savings) 4 else 5)
        repeat(ticks) { i ->
            val label =
                bars[(i * bars.lastIndex.toFloat() / maxOf(1, ticks - 1)).roundToInt()].label
            Text(
                if (savings) label.takeLast(5) else label.substringBefore(':'),
                style = MaterialTheme.typography.labelSmall,
            )
        }
    }
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        IconButton(onClick = { selected = bars[index - 1].label }, enabled = index > 0) {
            Icon(Icons.Default.KeyboardArrowLeft, "上一个时段")
        }
        Column(Modifier.weight(1f), horizontalAlignment = Alignment.CenterHorizontally) {
            Text(
                current.label + if (current == peak) " · 峰值" else "",
                style = MaterialTheme.typography.labelMedium,
            )
            Text(trafficSize(current.total), style = MaterialTheme.typography.titleLarge)
        }
        IconButton(
            onClick = { selected = bars[index + 1].label },
            enabled = index < bars.lastIndex,
        ) {
            Icon(Icons.Default.KeyboardArrowRight, "下一个时段")
        }
    }
    if (!savings)
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
            Text(
                "代理 ${trafficSize(current.total - current.direct)}",
                color = colors.primary,
                style = MaterialTheme.typography.labelMedium,
            )
            Text(
                "直连 ${trafficSize(current.direct)}",
                color = colors.tertiary,
                style = MaterialTheme.typography.labelMedium,
            )
        }
}
