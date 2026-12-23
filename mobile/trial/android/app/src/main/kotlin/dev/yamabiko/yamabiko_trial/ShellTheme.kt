package dev.yamabiko.yamabiko_trial

import android.os.Build
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import com.materialkolor.PaletteStyle
import com.materialkolor.rememberDynamicColorScheme
import top.yukonga.miuix.kmp.theme.MiuixTheme
import top.yukonga.miuix.kmp.theme.darkColorScheme as hyperDark
import top.yukonga.miuix.kmp.theme.lightColorScheme as hyperLight
import ui.feice.mochi.basic.MochiButton
import ui.feice.mochi.basic.MochiSwitch
import ui.feice.mochi.theme.MochiTheme
import ui.feice.mochi.theme.darkColorScheme as mochiDark
import ui.feice.mochi.theme.lightColorScheme as mochiLight

internal enum class Skin(val id: String, val radius: Int, val inset: Int) {
    Material("material", 26, 20),
    ColorOS("color", 24, 18),
    Hyper("hyper", 18, 16),
    Mochi("mochi", 32, 22),
    Glass("glass", 30, 18),
    Record("gramophone", 14, 18),
}

internal val LocalSkin = staticCompositionLocalOf { Skin.Material }
internal val LocalRadius = staticCompositionLocalOf { 1f }
internal val LocalSpacing = staticCompositionLocalOf { 1f }
internal val LocalGlass = staticCompositionLocalOf { false }
internal val LocalShadow = staticCompositionLocalOf { 1f }

@Composable
internal fun ShellTheme(p: Panel, content: @Composable () -> Unit) {
    val skin =
        Skin.entries.firstOrNull {
            it.id == p.text("style") && (it != Skin.ColorOS || Build.VERSION.SDK_INT >= 31)
        } ?: Skin.Material
    val dark =
        when (p.text("theme")) {
            "light" -> false
            "dark" -> true
            else -> isSystemInDarkTheme()
        }
    val seed =
        Color((p.map("palettes")[p.text("palette")] as? Number)?.toInt() ?: 0xFF007AFF.toInt())
    val colors =
        rememberDynamicColorScheme(
            seedColor = seed,
            isDark = dark,
            style =
                when (skin) {
                    Skin.Material -> PaletteStyle.Expressive
                    Skin.Record -> PaletteStyle.Vibrant
                    else -> PaletteStyle.TonalSpot
                },
        )
    val density = LocalDensity.current
    CompositionLocalProvider(
        LocalSkin provides skin,
        LocalContentColor provides colors.onSurface,
        LocalDensity provides Density(density.density, density.fontScale * p.factor("typeSize")),
        LocalRadius provides p.factor("radius"),
        LocalSpacing provides p.factor("density"),
        LocalGlass provides (skin == Skin.Glass && p.yes("glass")),
        LocalShadow provides p.factor("shadow"),
    ) {
        MaterialExpressiveTheme(colorScheme = colors) {
            when {
                skin == Skin.ColorOS && Build.VERSION.SDK_INT >= 31 -> ColorOs(dark, seed, content)
                skin == Skin.Hyper ->
                    MiuixTheme(
                        colors =
                            remember(dark, colors) {
                                if (dark)
                                    hyperDark(
                                        primary = colors.primary,
                                        onPrimary = colors.onPrimary,
                                    )
                                else
                                    hyperLight(
                                        primary = colors.primary,
                                        onPrimary = colors.onPrimary,
                                    )
                            },
                        content = content,
                    )
                skin == Skin.Mochi ->
                    MochiTheme(
                        colors =
                            remember(dark, seed) {
                                if (dark) mochiDark(seed) else mochiLight(seed)
                            },
                        systemBarAppearance = false,
                        content = content,
                    )
                else -> content()
            }
        }
    }
}

@Composable
internal fun Action(label: String, enabled: Boolean = true, click: () -> Unit) {
    val mod = Modifier.fillMaxWidth().heightIn(min = 52.dp)
    when (LocalSkin.current) {
        Skin.ColorOS -> if (Build.VERSION.SDK_INT >= 31) ColorAction(label, mod, enabled, click)
        Skin.Hyper ->
            top.yukonga.miuix.kmp.basic.TextButton(
                text = label,
                modifier = mod,
                enabled = enabled,
                onClick = click,
                colors = top.yukonga.miuix.kmp.basic.ButtonDefaults.textButtonColorsPrimary(),
            )
        Skin.Mochi ->
            MochiButton(onClick = click, modifier = mod, enabled = enabled) {
                Text(label, color = MochiTheme.colorScheme.onPrimary)
            }
        else ->
            Button(
                onClick = click,
                enabled = enabled,
                modifier = mod,
                shape = RoundedCornerShape(if (LocalSkin.current == Skin.Record) 12.dp else 28.dp),
            ) {
                Text(label, style = MaterialTheme.typography.titleMedium)
            }
    }
}

@Composable
internal fun Toggle(checked: Boolean, change: (Boolean) -> Unit) {
    when (LocalSkin.current) {
        Skin.ColorOS -> if (Build.VERSION.SDK_INT >= 31) ColorToggle(checked, change)
        Skin.Hyper -> top.yukonga.miuix.kmp.basic.Switch(checked, change)
        Skin.Mochi -> MochiSwitch(checked, change)
        else -> Switch(checked, change)
    }
}

@Composable
internal fun Sheet(
    modifier: Modifier = Modifier,
    highlight: Boolean = false,
    content: @Composable ColumnScope.() -> Unit,
) {
    val skin = LocalSkin.current
    val scheme = MaterialTheme.colorScheme
    val shape = RoundedCornerShape((skin.radius * LocalRadius.current).dp)
    val bg =
        when {
            highlight -> scheme.primaryContainer
            LocalGlass.current -> scheme.surface.copy(alpha = 0.75f)
            skin == Skin.Mochi -> scheme.surfaceContainerLowest
            skin == Skin.Hyper || skin == Skin.ColorOS -> scheme.surface
            else -> scheme.surfaceContainer
        }
    Surface(
        modifier.fillMaxWidth(),
        shape = shape,
        color = bg,
        contentColor = if (highlight) scheme.onPrimaryContainer else scheme.onSurface,
        shadowElevation = ((if (skin == Skin.Mochi) 3f else 1f) * LocalShadow.current).dp,
        border =
            if (LocalGlass.current)
                androidx.compose.foundation.BorderStroke(
                    1.dp,
                    Color.White.copy(alpha = .38f),
                )
            else null,
    ) {
        Column(
            Modifier.padding((skin.inset * LocalSpacing.current).dp),
            verticalArrangement = Arrangement.spacedBy((10 * LocalSpacing.current).dp),
            content = content,
        )
    }
}
