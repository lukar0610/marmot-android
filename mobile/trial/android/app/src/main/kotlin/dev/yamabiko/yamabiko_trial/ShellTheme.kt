package dev.yamabiko.yamabiko_trial

import android.os.Build
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.graphics.ClipOp
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.addOutline
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.shadow.Shadow
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalGraphicsContext
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.dp
import com.materialkolor.PaletteStyle
import com.materialkolor.rememberDynamicColorScheme
import dev.liquiddroid.portable.RuneBackdrop
import dev.liquiddroid.portable.runeGlass
import top.yukonga.miuix.kmp.theme.MiuixTheme
import top.yukonga.miuix.kmp.theme.darkColorScheme as hyperDark
import top.yukonga.miuix.kmp.theme.lightColorScheme as hyperLight
import ui.feice.mochi.effect.elastic.mochiPressDeform

internal enum class Skin(val id: String, val radius: Int, val inset: Int) {
    Material("material", 26, 20),
    ColorOS("color", 24, 18),
    Hyper("hyper", 18, 16),
}

internal val LocalSkin = staticCompositionLocalOf { Skin.Material }
internal val LocalRadius = staticCompositionLocalOf { 1f }
internal val LocalSpacing = staticCompositionLocalOf { 1f }
internal val LocalDetail = staticCompositionLocalOf { false }
internal val LocalGlass = staticCompositionLocalOf { false }
internal val LocalCardBackdrop = staticCompositionLocalOf<RuneBackdrop?> { null }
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
        LocalDetail provides p.text("route").isNotEmpty(),
        LocalGlass provides p.yes("glass"),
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
                else -> content()
            }
        }
    }
}

@Composable
internal fun Action(label: String, enabled: Boolean = true, click: () -> Unit) {
    val mod =
        Modifier.fillMaxWidth()
            .heightIn(min = 52.dp)
            .then(if (enabled) Modifier.mochiPressDeform() else Modifier)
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
        else ->
            Button(
                onClick = click,
                enabled = enabled,
                modifier = mod,
                shape = RoundedCornerShape(28.dp),
            ) {
                Text(label, style = MaterialTheme.typography.titleMedium)
            }
    }
}

@Composable
internal fun Toggle(checked: Boolean, change: (Boolean) -> Unit) {
    Box(Modifier.mochiPressDeform()) {
        when (LocalSkin.current) {
            Skin.ColorOS -> if (Build.VERSION.SDK_INT >= 31) ColorToggle(checked, change)
            Skin.Hyper -> top.yukonga.miuix.kmp.basic.Switch(checked, change)
            else -> Switch(checked, change)
        }
    }
}

// Android elevation can show a rectangular cutout through translucent surfaces.
// Clip only the shadow, never the card background, content or touch targets.
@Composable
private fun Modifier.glassShadow(shape: Shape, strength: Float): Modifier {
    if (strength <= 0f) return this
    val shadows = LocalGraphicsContext.current.shadowContext
    return drawWithCache {
        val outline = shape.createOutline(size, layoutDirection, this)
        val interior = Path().apply { addOutline(outline) }
        val painter =
            shadows.createDropShadowPainter(
                shape,
                Shadow(radius = 5.dp, offset = DpOffset(0.dp, 2.dp), alpha = .10f * strength),
            )
        onDrawBehind {
            clipPath(interior, ClipOp.Difference) {
                with(painter) { draw(size) }
            }
        }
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
    val glass = LocalGlass.current
    val shadow = LocalShadow.current
    val card = modifier.fillMaxWidth()
    val bg =
        when {
            highlight -> scheme.primaryContainer
            glass || skin == Skin.Hyper || skin == Skin.ColorOS -> scheme.surface
            else -> scheme.surfaceContainer
        }
    val surface =
        if (glass) {
            card
                .glassShadow(shape, shadow)
                .runeGlass(
                    backdrop = LocalCardBackdrop.current,
                    shape = shape,
                    tint = bg.copy(alpha = if (highlight) .82f else .68f),
                    fallback = bg,
                    blur = 12.dp,
                )
        } else card
    Surface(
        modifier = surface,
        shape = shape,
        color = if (glass) Color.Transparent else bg,
        contentColor = if (highlight) scheme.onPrimaryContainer else scheme.onSurface,
        shadowElevation = if (glass) 0.dp else shadow.dp,
    ) {
        Column(
            Modifier.padding((skin.inset * LocalSpacing.current).dp),
            verticalArrangement = Arrangement.spacedBy((10 * LocalSpacing.current).dp),
            content = content,
        )
    }
}

@Composable
internal fun fieldShape() =
    RoundedCornerShape(
        (when (LocalSkin.current) {
                Skin.Hyper -> 10
                Skin.ColorOS -> 22
                Skin.Material -> 16
            } * LocalRadius.current)
            .dp
    )
