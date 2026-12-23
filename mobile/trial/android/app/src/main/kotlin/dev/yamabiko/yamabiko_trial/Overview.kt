package dev.yamabiko.yamabiko_trial

import android.os.Build
import androidx.compose.animation.core.*
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.KeyboardArrowRight
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.collections.immutable.toImmutableList

@Composable
internal fun Stack(content: @Composable ColumnScope.() -> Unit) {
    Column(
        Modifier.fillMaxSize()
            .navigationBarsPadding()
            .verticalScroll(rememberScrollState())
            .padding(bottom = 120.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
        content = content,
    )
}

@Composable
internal fun Label(text: String) {
    Text(text, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.Bold)
}

@Composable
internal fun Entry(title: String, subtitle: String = "", onClick: () -> Unit) {
    Row(
        Modifier.fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .clickable(role = Role.Button, onClick = onClick)
            .heightIn(min = 52.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.titleMedium)
            if (subtitle.isNotBlank())
                Text(
                    subtitle,
                    style = MaterialTheme.typography.bodySmall,
                    color = LocalContentColor.current.copy(alpha = .76f),
                    maxLines = 3,
                    overflow = TextOverflow.Ellipsis,
                )
        }
        Icon(Icons.Default.KeyboardArrowRight, contentDescription = null)
    }
}

@Composable
internal fun Choices(options: Map<String, String>, selected: String, choose: (String) -> Unit) {
    val keys = options.keys.toList()
    val labels = options.values.toList()
    val index = keys.indexOf(selected).coerceAtLeast(0)
    val pick: (Int) -> Unit = { if (it != index) choose(keys[it]) }
    when (LocalSkin.current) {
        Skin.ColorOS -> if (Build.VERSION.SDK_INT >= 31) ColorChoices(labels, index, pick)
        Skin.Hyper ->
            top.yukonga.miuix.kmp.basic.TabRow(
                labels,
                index,
                pick,
                modifier = Modifier.fillMaxWidth(),
                minWidth = 68.dp,
                height = 44.dp,
            )
        Skin.Mochi ->
            ui.feice.mochi.basic.MochiSegmentedControl(
                index,
                pick,
                labels.toImmutableList(),
                Modifier.fillMaxWidth(),
            )
        else ->
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                labels.forEachIndexed { i, label ->
                    val outer = 24.dp
                    val inner = if (i == index) 18.dp else 6.dp
                    val start = if (i == 0) outer else inner
                    val end = if (i == labels.lastIndex) outer else inner
                    Surface(
                        selected = i == index,
                        onClick = { pick(i) },
                        shape = RoundedCornerShape(start, end, end, start),
                        modifier = Modifier.weight(1f).heightIn(min = 48.dp),
                        color =
                            if (i == index) MaterialTheme.colorScheme.primary
                            else MaterialTheme.colorScheme.surfaceContainerHigh,
                    ) {
                        Box(contentAlignment = Alignment.Center) {
                            Text(label, style = MaterialTheme.typography.labelLarge)
                        }
                    }
                }
            }
    }
}

@Composable
private fun RowScope.Metric(
    label: String,
    value: String,
    color: Color = LocalContentColor.current,
) {
    Column(Modifier.weight(1f)) {
        Text(label, style = MaterialTheme.typography.labelMedium, color = color)
        Text(
            value,
            style = MaterialTheme.typography.titleLarge.copy(fontFeatureSettings = "tnum"),
            fontWeight = FontWeight.SemiBold,
        )
    }
}

@Composable
internal fun Dashboard(p: Panel, send: Send, nodes: () -> Unit) {
    Stack {
        val colors = MaterialTheme.colorScheme
        if (p.yes("available")) Sheet { Entry("发现新版本", p.text("update")) { send("update", null) } }
        Sheet(highlight = true) {
            val state =
                when {
                    p.text("switching").isNotEmpty() -> "正在切换至 ${p.text("switching")}"
                    p.busy -> "正在连接…"
                    p.connected -> "已连接  ·  ${p.text("uptime")}"
                    p.text("conn") == "error" -> "连接失败"
                    else -> "未连接"
                }
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Box(
                    Modifier.size(10.dp)
                        .background(
                            if (p.connected) colors.primary else colors.outline,
                            CircleShape,
                        )
                )
                Label(state)
            }
            if (LocalSkin.current == Skin.Record) Record(p.connected)
            if (p.int("active") == -1) {
                Text("添加第一个节点", style = MaterialTheme.typography.headlineSmall)
                Text("导入 tsubasa:// 链接，或在节点页手动填写服务器信息。")
                Action("导入节点") { send("page", "import") }
                if (p.connected) Action("断开连接") { send("toggle", null) }
            } else {
                Entry(
                    p.text("node").ifBlank { p.text("server") },
                    listOf(p.text("server"), p.text("tags"))
                        .filter(String::isNotBlank)
                        .joinToString("\n"),
                    nodes,
                )
                Action(
                    when {
                        p.busy -> "连接中…"
                        p.connected -> "断开连接"
                        else -> "连接"
                    },
                    !p.busy,
                ) {
                    send("toggle", null)
                }
            }
            if (p.busy) LinearProgressIndicator(Modifier.fillMaxWidth())
        }
        if (p.text("error").isNotBlank())
            Sheet {
                Text(p.text("error"), color = colors.error)
                Entry("查看诊断日志") { send("page", "logs") }
            }
        Sheet {
            Label("实时速率")
            Row {
                Metric("↓ 下载", p.text("down"), colors.primary)
                Metric("↑ 上传", p.text("up"), colors.tertiary)
            }
            Speeds(p.list("history"))
            Row {
                Metric("往返延迟", p.text("rtt"))
                Metric("丢包率", p.text("loss"))
            }
            if (p.connected)
                OutlinedButton(
                    onClick = { send("speed", null) },
                    modifier = Modifier.fillMaxWidth(),
                    enabled = !p.yes("testing"),
                ) {
                    Text(p.text("speed"))
                }
        }
        Sheet {
            Label("出站模式")
            Choices(mapOf("rule" to "规则模式", "global" to "全局模式"), p.text("split")) {
                send("split", it)
            }
        }
        if (p.connected)
            Sheet {
                var expanded by rememberSaveable { mutableStateOf(false) }
                Entry(if (expanded) "收起链路详情" else "链路详情", p.text("channel")) {
                    expanded = !expanded
                }
                if (expanded) {
                    Row {
                        Metric("最低延迟", p.text("minRtt"))
                        Metric("探测带宽", p.text("bandwidth"))
                    }
                    Row {
                        Metric("交付包数", p.text("delivered"))
                        Metric("纠错恢复", p.text("recovered"))
                    }
                    p.list("tracks").filterIsInstance<Map<*, *>>().forEach { track ->
                        Row(
                            Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                        ) {
                            Text("线路 ${track["id"]} · ${track["state"]}")
                            Text("${track["rtt"]}  /  ${track["loss"]}")
                        }
                    }
                }
            }
    }
}

// A record sleeve inspired by music players; no copied artwork or assets.
@Composable
private fun Record(playing: Boolean) {
    val colors = MaterialTheme.colorScheme
    // InfiniteTransition respects disabled system animations; avoid a busy
    // animateTo loop on devices with animator_duration_scale set to zero.
    val rotation =
        if (playing) {
            rememberInfiniteTransition(label = "disc")
                .animateFloat(
                    0f,
                    360f,
                    infiniteRepeatable(tween(16000, easing = LinearEasing)),
                    label = "angle",
                )
        } else null
    Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
        Canvas(Modifier.size(148.dp).graphicsLayer { rotationZ = rotation?.value ?: 0f }) {
            drawCircle(
                Brush.sweepGradient(
                    listOf(
                        colors.onPrimaryContainer,
                        colors.primary,
                        colors.onPrimaryContainer,
                        colors.onPrimaryContainer,
                        colors.tertiary,
                        colors.onPrimaryContainer,
                    )
                )
            )
            repeat(12) {
                drawCircle(
                    colors.primaryContainer.copy(alpha = .22f),
                    size.minDimension * (.22f + it * .022f),
                    style = Stroke(1.dp.toPx()),
                )
            }
            drawCircle(colors.tertiaryContainer, size.minDimension * .2f)
            drawCircle(colors.onTertiaryContainer, 4.dp.toPx())
        }
    }
}

@Composable
private fun Speeds(samples: List<*>) {
    val colors = MaterialTheme.colorScheme
    val points = samples.filterIsInstance<List<*>>()
    Canvas(Modifier.fillMaxWidth().height(88.dp)) {
        repeat(4) { i ->
            val y = i * size.height / 3
            drawLine(colors.outlineVariant, Offset(0f, y), Offset(size.width, y))
        }
        if (points.size < 2) return@Canvas
        val peak =
            points.maxOf { pair -> pair.maxOf { (it as Number).toFloat() } }.coerceAtLeast(1f)
        listOf(colors.primary, colors.tertiary).forEachIndexed { line, color ->
            val path = Path()
            points.forEachIndexed { i, row ->
                val x = i * size.width / (points.size - 1)
                val y = size.height * (1 - (row[line] as Number).toFloat() / peak)
                if (i == 0) path.moveTo(x, y) else path.lineTo(x, y)
            }
            drawPath(path, color, style = Stroke(2.dp.toPx(), cap = StrokeCap.Round))
        }
    }
}

@Composable
internal fun Traffic(p: Panel, send: Send) {
    val colors = MaterialTheme.colorScheme
    Stack {
        Choices(mapOf("1" to "今日", "7" to "近 7 天", "30" to "近 30 天"), p.text("days")) {
            send("days", it.toInt())
        }
        if (p.text("total").isBlank()) {
            Sheet {
                Label("还没有流量数据")
                Text("连接后可查看按时间、应用和目的地统计的流量。")
            }
        } else {
            Sheet(highlight = true) {
                Label("累计流量")
                Text(
                    p.text("total"),
                    style = MaterialTheme.typography.displaySmall,
                    fontWeight = FontWeight.Bold,
                )
                Text("↓ ${p.text("rangeDown")}     ↑ ${p.text("rangeUp")}")
            }
            Sheet {
                Label(if (p.int("days") == 1) "每小时流量" else "每日流量")
                TrafficBars(p.list("bars"))
                Row {
                    Metric("隧道 · ${p.int("proxyShare")}%", p.text("proxy"), colors.primary)
                    Metric("直连", p.text("direct"), colors.tertiary)
                }
            }
            Sheet {
                Entry("目的地", "${p.text("hosts")} 个目的地") { send("page", "hosts") }
                Entry("应用排行", "${p.text("trafficApps")} 个应用") { send("page", "trafficApps") }
                Entry("时段分布") { send("page", "hours") }
                Entry("直连节省") { send("page", "savings") }
                Entry("直连候选") { send("page", "candidates") }
            }
        }
        Sheet {
            Label("本次会话")
            Row {
                Metric("下载", p.text("received"))
                Metric("上传", p.text("sent"))
            }
        }
    }
}

@Composable
private fun TrafficBars(raw: List<*>) {
    val bars = raw.filterIsInstance<List<*>>()
    if (bars.isEmpty()) return
    val colors = MaterialTheme.colorScheme
    fun total(row: List<*>) = (row[1] as Number).toFloat()
    val busiest = bars.maxBy(::total)
    val peak = total(busiest)
    if (peak <= 0f) {
        Text("暂无流量", style = MaterialTheme.typography.bodySmall)
        return
    }
    Canvas(
        Modifier.fillMaxWidth().height(116.dp).semantics {
            contentDescription = "流量峰值出现在 ${busiest[0]}"
        }
    ) {
        val step = size.width / bars.size
        val width = minOf(step * .65f, 32.dp.toPx())
        repeat(3) { i ->
            val y = size.height * i / 2
            drawLine(colors.outlineVariant, Offset(0f, y), Offset(size.width, y))
        }
        bars.forEachIndexed { i, row ->
            val height = size.height * (total(row) / peak)
            val direct = (size.height * ((row[2] as Number).toFloat() / peak)).coerceIn(0f, height)
            val left = (i + .5f) * step - width / 2
            val top = size.height - height
            drawRect(colors.tertiary, Offset(left, top), Size(width, direct))
            drawRect(colors.primary, Offset(left, top + direct), Size(width, height - direct))
        }
    }
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
        val stride = (bars.size + 3) / 4
        bars.indices.step(stride).forEach { i ->
            val count = minOf(stride, bars.size - i)
            val label = bars[i + count / 2][0].toString()
            Box(Modifier.weight(count.toFloat()), contentAlignment = Alignment.Center) {
                Text(label, fontSize = 11.sp, maxLines = 1)
            }
        }
    }
}
