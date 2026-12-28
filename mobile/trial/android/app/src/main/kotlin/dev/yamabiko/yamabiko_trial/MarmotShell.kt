package dev.yamabiko.yamabiko_trial

import androidx.compose.animation.AnimatedContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.path
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import dev.liquiddroid.portable.RuneBackdrop
import dev.liquiddroid.portable.rememberRuneBackdrop
import dev.liquiddroid.portable.runeGlass
import dev.liquiddroid.portable.runeSource
import kotlinx.collections.immutable.toImmutableList
import ui.feice.mochi.basic.MochiTabBar
import ui.feice.mochi.basic.MochiTabBarDefaults
import ui.feice.mochi.basic.MochiTabItem
import ui.feice.mochi.effect.elastic.mochiPressDeform
import ui.feice.mochi.theme.MochiHostTheme
import ui.feice.mochi.theme.MochiTheme
import ui.feice.mochi.theme.darkColorScheme as mochiDark
import ui.feice.mochi.theme.lightColorScheme as mochiLight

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
        val tabBackdrop = if (glass && route.isEmpty()) rememberRuneBackdrop() else null
        Box(Modifier.fillMaxSize(), contentAlignment = Alignment.TopCenter) {
            PageLayer(tabBackdrop) {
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
                val focus = LocalFocusManager.current
                Box(
                    Modifier.align(Alignment.BottomCenter)
                        .navigationBarsPadding()
                        .displayCutoutPadding()
                        .padding(horizontal = 16.dp, vertical = 10.dp)
                        .widthIn(max = 520.dp)
                        .fillMaxWidth()
                ) {
                    // Keep the glass behind the moving indicator; clipping the bar itself
                    // would cut off the elastic overshoot at the ends of a drag.
                    if (glass) {
                        Spacer(
                            Modifier.matchParentSize()
                                .runeGlass(
                                    backdrop = tabBackdrop,
                                    shape = RoundedCornerShape(50),
                                    tint = colors.surfaceContainerHigh.copy(alpha = .64f),
                                    fallback = colors.surfaceContainerHigh,
                                    blur = p.factor("blur").dp,
                                )
                        )
                    }
                    BottomTabs(tab) { target ->
                        focus.clearFocus()
                        tab = target
                    }
                }
            }
        }
    }
}

// Cards sample only the gradient. The floating tabs sample the whole scrolling page,
// including the cards. Each lens stays outside the source it reads, even during transitions.
@Composable
private fun PageLayer(tabBackdrop: RuneBackdrop?, content: @Composable ColumnScope.() -> Unit) {
    val colors = MaterialTheme.colorScheme
    val glass = LocalGlass.current
    val cardBackdrop = if (glass) rememberRuneBackdrop() else null
    val page = Modifier.fillMaxSize()
    Box(if (tabBackdrop != null) page.runeSource(tabBackdrop) else page) {
        val background = Modifier.matchParentSize()
        if (cardBackdrop != null) {
            val gradient =
                Brush.linearGradient(
                    listOf(colors.primaryContainer, colors.surface, colors.tertiaryContainer)
                )
            Spacer(background.runeSource(cardBackdrop).background(gradient))
        } else {
            val color =
                when (LocalSkin.current) {
                    Skin.Hyper,
                    Skin.ColorOS -> colors.surfaceContainerLow
                    Skin.Material -> colors.surface
                }
            Spacer(background.background(color))
        }
        CompositionLocalProvider(LocalCardBackdrop provides cardBackdrop) {
            Column(
                page.statusBarsPadding().displayCutoutPadding(),
                horizontalAlignment = Alignment.CenterHorizontally,
                content = content,
            )
        }
    }
}

@Composable
private fun BottomTabs(tab: Int, select: (Int) -> Unit) {
    val colors = MaterialTheme.colorScheme
    val dark = colors.surface.luminance() < .5f
    val glass = LocalGlass.current
    val skin = LocalSkin.current
    val items = remember {
        pages.mapIndexed { i, label -> MochiTabItem(label, tabIcons[i]) }.toImmutableList()
    }
    val palette =
        remember(dark, colors.primary) {
            if (dark) mochiDark(colors.primary) else mochiLight(colors.primary)
        }
    MochiHostTheme(
        colors = palette,
        textStyles = MochiTheme.textStyles,
        shapes = MochiTheme.shapes,
        shadows = MochiTheme.shadows,
    ) {
        // Mochi handles tap, horizontal scrubbing, haptics and release as one gesture.
        // The outer box owns system insets and the LiquidDroid glass layer.
        MochiTabBar(
            selectedIndex = tab,
            onSelect = select,
            items = items,
            windowInsets = WindowInsets(0, 0, 0, 0),
            material = null,
            behavior =
                MochiTabBarDefaults.behavior(
                    height =
                        when (skin) {
                            Skin.Material -> 72.dp
                            Skin.ColorOS -> 68.dp
                            Skin.Hyper -> 64.dp
                        },
                    itemWidth = 130.dp,
                ),
            colors =
                MochiTabBarDefaults.colors(
                    container = if (glass) Color.Transparent else colors.surfaceContainerHigh,
                    indicator =
                        if (skin == Skin.Material) colors.secondaryContainer
                        else colors.primaryContainer,
                    selectedContent =
                        if (skin == Skin.Material) colors.onSecondaryContainer
                        else colors.onPrimaryContainer,
                    content = colors.onSurfaceVariant,
                    shadow = if (glass) Color.Transparent else colors.scrim,
                ),
        )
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
            if (busy) LinearProgressIndicator(progress = { p.factor("progress") }, modifier = Modifier.fillMaxWidth())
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
            if (p.text("phase").isEmpty()) {
                Action("优先 GH-Proxy") { send("download", "proxy") }
                Text("下载停滞会自动切换线路，安装前校验 GitHub 官方 SHA-256。", style = MaterialTheme.typography.bodySmall)
            }
        }
    }
}
