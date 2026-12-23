package dev.yamabiko.yamabiko_trial

import androidx.compose.animation.AnimatedContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.path
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.kyant.backdrop.backdrops.layerBackdrop
import com.kyant.backdrop.backdrops.rememberLayerBackdrop
import com.kyant.backdrop.drawBackdrop
import com.kyant.backdrop.effects.blur
import com.kyant.backdrop.effects.lens
import top.yukonga.miuix.kmp.basic.NavigationBar as HyperBar
import top.yukonga.miuix.kmp.basic.NavigationBarItem as HyperItem
import ui.feice.mochi.effect.elastic.mochiPressDeform

internal typealias Send = (String, Any?) -> Unit

internal data class Panel(private val fields: Map<*, *>) {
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

private val pages = listOf("仪表盘", "流量", "节点", "设置")

private val tabIcons by lazy {
    val chart =
        ImageVector.Builder("Traffic", 24.dp, 24.dp, 24f, 24f)
            .apply {
                path(fill = SolidColor(Color.Black)) {
                    listOf(12f, 5f, 9f, 2f).forEachIndexed { i, top ->
                        val x = 3f + i * 5f
                        moveTo(x, 21f)
                        lineTo(x, top)
                        lineTo(x + 3f, top)
                        lineTo(x + 3f, 21f)
                        close()
                    }
                }
            }
            .build()
    listOf(Icons.Default.Home, chart, Icons.Default.Place, Icons.Default.Settings)
}

@Composable
internal fun MarmotShell(p: Panel, send: Send) {
    // Keep navigation above the provider: switching a component library
    // replaces its composition, not the current tab, scroll or search state.
    var tab by remember { mutableIntStateOf(0) }
    val holder = rememberSaveableStateHolder()
    ShellTheme(p) {
        val skin = LocalSkin.current
        val colors = MaterialTheme.colorScheme
        val glass = LocalGlass.current
        val route = p.text("route")
        val backdrop = rememberLayerBackdrop()
        val pageBackground =
            when (skin) {
                Skin.Hyper,
                Skin.ColorOS -> colors.surfaceContainerLow
                else -> colors.surface
            }
        val brush =
            Brush.linearGradient(
                when {
                    glass ->
                        listOf(colors.primaryContainer, colors.surface, colors.tertiaryContainer)
                    else -> listOf(pageBackground, pageBackground)
                }
            )
        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.TopCenter) {
            Column(
                Modifier.fillMaxSize()
                    .then(if (glass) Modifier.layerBackdrop(backdrop) else Modifier)
                    .background(brush)
                    .statusBarsPadding()
                    .displayCutoutPadding(),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Column(Modifier.widthIn(max = 720.dp).fillMaxSize().padding(horizontal = 16.dp)) {
                    Row(
                        Modifier.fillMaxWidth().padding(vertical = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        if (route.isNotEmpty())
                            IconButton(
                                onClick = { send("back", null) },
                                modifier = Modifier.mochiPressDeform(),
                            ) {
                                Icon(Icons.Default.KeyboardArrowLeft, "返回", tint = colors.primary)
                            }
                        Text(
                            detailTitles[route] ?: pages[tab],
                            Modifier.weight(1f),
                            color = colors.onSurface,
                            style =
                                if (skin == Skin.Hyper) MaterialTheme.typography.headlineLarge
                                else MaterialTheme.typography.headlineMedium,
                            fontWeight =
                                if (skin == Skin.ColorOS) FontWeight.Medium else FontWeight.Bold,
                        )
                        if (route.isEmpty() && tab == 2) {
                            IconButton(
                                modifier = Modifier.mochiPressDeform(),
                                onClick = { send("probe", null) },
                            ) {
                                Icon(Icons.Default.Refresh, "测延迟", tint = colors.primary)
                            }
                            IconButton(
                                modifier = Modifier.mochiPressDeform(),
                                onClick = { send("page", "add") },
                            ) {
                                Icon(Icons.Default.Add, "新建节点", tint = colors.primary)
                            }
                        } else if (route.isEmpty()) {
                            TextButton(
                                onClick = {
                                    send(
                                        "theme",
                                        when (p.text("theme")) {
                                            "auto" -> "dark"
                                            "dark" -> "light"
                                            else -> "auto"
                                        },
                                    )
                                }
                            ) {
                                Text(
                                    when (p.text("theme")) {
                                        "dark" -> "深色"
                                        "light" -> "浅色"
                                        else -> "跟随系统"
                                    }
                                )
                            }
                        }
                    }
                    if (route.isNotEmpty())
                        key(route) {
                            Box(
                                Modifier.weight(1f)
                                    .fillMaxWidth()
                                    .navigationBarsPadding()
                                    .imePadding()
                            ) {
                                when (route) {
                                    "import",
                                    "add",
                                    "edit",
                                    "sub" -> NodeDetails(route, p, send)
                                    "hosts",
                                    "trafficApps",
                                    "hours",
                                    "savings",
                                    "candidates" -> TrafficDetails(route, p, send)
                                    "logs",
                                    "apps" -> SettingsDetails(route, p, send)
                                    "update" -> UpdateDetails(p, send)
                                    else -> RuleDetails(route, p, send)
                                }
                            }
                        }
                    else
                        AnimatedContent(tab, label = "page", modifier = Modifier.weight(1f)) { page
                            ->
                            holder.SaveableStateProvider(page) {
                                when (page) {
                                    0 -> Dashboard(p, send) { tab = 2 }
                                    1 -> Traffic(p, send)
                                    2 -> Nodes(p, send)
                                    else -> Settings(p, send)
                                }
                            }
                        }
                }
            }
            if (route.isEmpty()) {
                val shape = RoundedCornerShape(if (skin == Skin.Hyper) 20.dp else 36.dp)
                val tint = colors.surfaceContainerHigh.copy(alpha = .64f)
                val nav =
                    Modifier.align(Alignment.BottomCenter)
                        .navigationBarsPadding()
                        .padding(horizontal = 16.dp, vertical = 10.dp)
                        .widthIn(max = 520.dp)
                        .fillMaxWidth()
                val blurSize = p.factor("blur")
                val bar =
                    if (glass)
                        nav.drawBackdrop(
                            backdrop = backdrop,
                            shape = { shape },
                            effects = {
                                blur(blurSize.dp.toPx())
                                lens(14.dp.toPx(), 22.dp.toPx())
                            },
                            onDrawSurface = { drawRect(tint) },
                        )
                    else nav.clip(shape).background(colors.surfaceContainerHigh)
                val focus = LocalFocusManager.current
                val select: (Int) -> Unit = {
                    focus.clearFocus()
                    tab = it
                }
                if (glass) BottomTabs(tab, bar, select)
                else
                    when (skin) {
                        Skin.Hyper ->
                            HyperBar(modifier = Modifier.align(Alignment.BottomCenter)) {
                                pages.forEachIndexed { i, label ->
                                    HyperItem(
                                        tab == i,
                                        { select(i) },
                                        tabIcons[i],
                                        label,
                                        modifier = Modifier.mochiPressDeform(),
                                    )
                                }
                            }
                        Skin.Material ->
                            NavigationBar(modifier = Modifier.align(Alignment.BottomCenter)) {
                                pages.forEachIndexed { i, label ->
                                    NavigationBarItem(
                                        modifier = Modifier.mochiPressDeform(),
                                        selected = tab == i,
                                        onClick = { select(i) },
                                        icon = { Icon(tabIcons[i], null) },
                                        label = { Text(label) },
                                    )
                                }
                            }
                        else -> BottomTabs(tab, bar, select)
                    }
            }
        }
    }
}

@Composable
private fun BottomTabs(tab: Int, modifier: Modifier, select: (Int) -> Unit) {
    val haptic = LocalHapticFeedback.current
    val colors = MaterialTheme.colorScheme
    val skin = LocalSkin.current
    Row(modifier.padding(6.dp)) {
        pages.forEachIndexed { i, title ->
            val active = tab == i
            val fg = if (active) colors.onPrimaryContainer else colors.onSurfaceVariant
            val selection = RoundedCornerShape(if (skin == Skin.Hyper) 14.dp else 30.dp)
            Column(
                Modifier.weight(1f)
                    .mochiPressDeform()
                    .clip(selection)
                    .then(if (active) Modifier.background(colors.primaryContainer) else Modifier)
                    .selectable(active, role = Role.Tab) {
                        if (!active) {
                            haptic.performHapticFeedback(
                                androidx.compose.ui.hapticfeedback.HapticFeedbackType.TextHandleMove
                            )
                            select(i)
                        }
                    }
                    .padding(vertical = 6.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Icon(tabIcons[i], contentDescription = null, tint = fg)
                Text(title, color = fg, style = MaterialTheme.typography.labelMedium, maxLines = 1)
            }
        }
    }
}

private val detailTitles =
    mapOf(
        "import" to "导入链接",
        "sub" to "订阅管理",
        "add" to "新建节点",
        "edit" to "编辑节点",
        "hosts" to "目的地",
        "trafficApps" to "应用排行",
        "candidates" to "直连候选",
        "savings" to "直连节省",
        "hours" to "时段分布",
        "logs" to "诊断日志",
        "apps" to "分应用代理",
        "rules" to "分流规则",
        "sets" to "自定义规则集",
        "entries" to "规则条目",
        "update" to "应用更新",
    )

@Composable
private fun UpdateDetails(p: Panel, send: Send) {
    val busy = p.text("phase") == "downloading"
    Stack {
        Sheet {
            Label(p.text("update"))
            if (p.text("notes").isNotBlank()) Text(p.text("notes"))
            if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
            if (p.text("updateError").isNotEmpty())
                Text(p.text("updateError"), color = MaterialTheme.colorScheme.error)
            Action(
                when {
                    busy -> "后台下载"
                    p.text("phase") == "ready" -> "安装"
                    else -> "下载更新"
                }
            ) {
                send(if (busy) "back" else "download", null)
            }
        }
    }
}
