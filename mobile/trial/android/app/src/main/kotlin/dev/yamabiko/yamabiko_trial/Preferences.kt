package dev.yamabiko.yamabiko_trial

import android.os.Build
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import kotlin.math.roundToInt

@Composable
internal fun Settings(p: Panel, send: Send) {
    Stack {
        Sheet {
            Label("界面风格")
            Column(Modifier.selectableGroup()) {
                p.list("styleOrder").forEach { id ->
                    val name = p.map("styles")[id]
                    val active = p.text("style") == id
                    Row(
                        Modifier.fillMaxWidth()
                            .selectable(active, role = Role.RadioButton) {
                                send("style", id)
                            }
                            .heightIn(min = 58.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        StyleSample(id.toString())
                        Spacer(Modifier.width(12.dp))
                        Text(name.toString(), Modifier.weight(1f))
                        when (LocalSkin.current) {
                            Skin.ColorOS -> if (Build.VERSION.SDK_INT >= 31) ColorRadio(active)
                            Skin.Hyper -> top.yukonga.miuix.kmp.basic.RadioButton(active, null)
                            Skin.Mochi -> ui.feice.mochi.basic.MochiRadioButton(active, null)
                            else -> RadioButton(selected = active, onClick = null)
                        }
                    }
                }
            }
            if (Build.VERSION.SDK_INT < 31)
                Text(
                    "ColorOS 17 需要 Android 12 或以上版本。",
                    style = MaterialTheme.typography.bodySmall,
                )
            if (LocalSkin.current == Skin.Glass && !p.yes("glass")) {
                Text("设计参数中已关闭玻璃效果。", style = MaterialTheme.typography.bodySmall)
            }
        }
        Sheet {
            Label("外观与主题")
            Choices(mapOf("auto" to "系统", "light" to "浅色", "dark" to "深色"), p.text("theme")) {
                send("theme", it)
            }
            Row(Modifier.horizontalScroll(rememberScrollState()).selectableGroup()) {
                p.list("paletteOrder").forEach { id ->
                    val argb = p.map("palettes")[id]
                    val active = p.text("palette") == id
                    val color = Color((argb as Number).toInt())
                    Box(
                        Modifier.size(48.dp)
                            .clip(CircleShape)
                            .semantics { contentDescription = p.map("paletteNames")[id].toString() }
                            .selectable(active, role = Role.RadioButton) { send("palette", id) }
                            .padding(3.dp)
                            .then(
                                if (active) Modifier.border(2.dp, color, CircleShape) else Modifier
                            )
                            .padding(4.dp)
                            .background(color, CircleShape),
                        contentAlignment = Alignment.Center,
                    ) {
                        if (active) Icon(Icons.Default.Check, null, tint = Color.White)
                    }
                }
            }
            var tuning by rememberSaveable { mutableStateOf(false) }
            Entry(if (tuning) "收起设计参数" else "设计参数", "圆角 · 间距 · 字号 · 阴影") { tuning = !tuning }
            if (tuning) {
                Knob(p, send, "radius", "圆角", .6f..1.6f)
                Knob(p, send, "density", "卡片间距", .8f..1.2f)
                Knob(p, send, "typeSize", "字号", .9f..1.15f)
                Knob(p, send, "shadow", "阴影", 0f..1.5f)
                if (LocalSkin.current == Skin.Glass) {
                    Preference("玻璃效果", "Android 12 起支持模糊，13 起支持折射。", p.yes("glass")) {
                        send("design", mapOf("glass" to it))
                    }
                    if (p.yes("glass")) Knob(p, send, "blur", "底栏模糊", 0f..30f)
                }
                TextButton(onClick = { send("design", emptyMap<String, Any>()) }) {
                    Text("恢复默认设计参数")
                }
            }
        }
        Sheet {
            Label("分流与代理")
            Entry("分流规则", p.text("rules")) { send("page", "rules") }
            Entry("分应用代理", p.text("apps")) { send("page", "apps") }
            Entry("订阅管理", p.text("subscription")) { send("page", "sub") }
        }
        Sheet {
            Preference("省电模式", "单路径，关闭纠错、跳端口和归属查询。切换会重连。", p.yes("battery")) {
                send("battery", it)
            }
            Preference("IP 归属查询", "将没有域名的地址交给 ip-api.com 查询。", p.yes("lookup")) {
                send("lookup", it)
            }
        }
        Sheet {
            Entry("诊断日志") { send("page", "logs") }
            Entry("检查更新", p.text("update")) { send("update", null) }
            Text(
                "Marmot ${p.text("version")}  ·  ${p.text("core")}",
                style = MaterialTheme.typography.bodySmall,
            )
        }
    }
}

@Composable
private fun Preference(title: String, hint: String, value: Boolean, onChange: (Boolean) -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.titleMedium)
            Text(
                hint,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        Box(Modifier.semantics(mergeDescendants = true) { contentDescription = title }) {
            Toggle(value, onChange)
        }
    }
}

// Keep the drag local. Persist once at release rather than sending a complete
// tunnel snapshot and writing shared preferences on every pointer event.
@Composable
private fun Knob(
    p: Panel,
    send: Send,
    key: String,
    label: String,
    range: ClosedFloatingPointRange<Float>,
) {
    var value by remember(p.factor(key)) { mutableFloatStateOf(p.factor(key).coerceIn(range)) }
    val update: (Float) -> Unit = { value = it }
    val finish: () -> Unit = { send("design", mapOf(key to value.toDouble())) }
    val unit = if (key == "blur") "${value.roundToInt()} dp" else "${(100*value).roundToInt()}%"
    Text("$label · $unit", style = MaterialTheme.typography.labelLarge)
    when (LocalSkin.current) {
        Skin.ColorOS -> if (Build.VERSION.SDK_INT >= 31) ColorSlider(value, range, update, finish)
        Skin.Hyper ->
            top.yukonga.miuix.kmp.basic.Slider(
                value,
                update,
                valueRange = range,
                onValueChangeFinished = finish,
            )
        Skin.Mochi ->
            ui.feice.mochi.basic.MochiSlider(
                value,
                update,
                valueRange = range,
                onValueChangeFinished = finish,
            )
        else -> Slider(value, update, valueRange = range, onValueChangeFinished = finish)
    }
}

// Tiny previews use the current seed, so changing the palette also updates
// the picker. Each motif is decorative; the row owns the selection semantics.
@Composable
private fun StyleSample(id: String) {
    val c = MaterialTheme.colorScheme
    Canvas(Modifier.size(38.dp)) {
        val d = size.minDimension
        fun dot(x: Float, y: Float, r: Float, color: Color) {
            drawCircle(color, r * d, Offset(x * d, y * d))
        }
        fun pill(x: Float, y: Float, w: Float, h: Float, color: Color) {
            drawRoundRect(color, Offset(x * d, y * d), Size(w * d, h * d), CornerRadius(h * d / 2))
        }
        when (id) {
            "material" -> {
                repeat(6) { i ->
                    val angle = Math.PI * i / 3
                    dot(
                        .5f + .26f * kotlin.math.cos(angle).toFloat(),
                        .5f + .26f * kotlin.math.sin(angle).toFloat(),
                        .21f,
                        c.primary,
                    )
                }
                dot(.5f, .5f, .18f, c.tertiaryContainer)
            }
            "color" -> {
                pill(.03f, .21f, .94f, .58f, c.primary)
                dot(.68f, .5f, .22f, c.onPrimary)
            }
            "hyper" -> {
                for (x in listOf(.06f, .54f)) for (y in listOf(.06f, .54f)) {
                    drawRoundRect(
                        if (x == y) c.primary else c.secondary,
                        Offset(d * x, d * y),
                        Size(.4f * d, .4f * d),
                        CornerRadius(.12f * d),
                    )
                }
            }
            "mochi" -> {
                dot(.34f, .36f, .3f, c.tertiaryContainer)
                dot(.65f, .58f, .32f, c.tertiary)
                dot(.44f, .8f, .12f, c.primary)
            }
            "glass" -> {
                dot(.36f, .36f, .34f, c.primary)
                dot(.63f, .63f, .34f, c.tertiary.copy(alpha = .6f))
                pill(.1f, .36f, .8f, .28f, Color.White.copy(alpha = .6f))
            }
            "gramophone" -> {
                dot(.5f, .5f, .46f, c.onSurface)
                dot(.5f, .5f, .21f, c.tertiaryContainer)
                dot(.5f, .5f, .06f, c.onSurface)
            }
            else -> {
                pill(.04f, .18f, .92f, .26f, c.primary)
                pill(.04f, .56f, .55f, .26f, c.secondary)
            }
        }
    }
}
