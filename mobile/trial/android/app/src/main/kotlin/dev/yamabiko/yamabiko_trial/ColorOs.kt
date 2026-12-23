package dev.yamabiko.yamabiko_trial

import androidx.annotation.RequiresApi
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import com.itos.coui.button.CouiButtonDefaults
import com.itos.coui.button.CouiButtonStyle
import com.itos.coui.switch.CouiSwitchDefaults
import com.itos.coui.theme.CouiTheme

// No COUI types in the shell's public signatures on Android 7–11.
@RequiresApi(31)
@Composable
internal fun ColorOs(dark: Boolean, seed: Color, content: @Composable () -> Unit) {
    CouiTheme(darkTheme = dark, materialTint = seed, content = content)
}

@RequiresApi(31)
@Composable
internal fun ColorAction(text: String, modifier: Modifier, enabled: Boolean, click: () -> Unit) {
    val scheme = MaterialTheme.colorScheme
    com.itos.coui.button.Button(
        modifier = modifier,
        onClick = click,
        enabled = enabled,
        style = CouiButtonStyle.Primary,
        colors = CouiButtonDefaults.primaryColors(scheme.primary),
    ) {
        Text(text, color = scheme.onPrimary)
    }
}

@RequiresApi(31)
@Composable
internal fun ColorToggle(value: Boolean, change: (Boolean) -> Unit) {
    com.itos.coui.switch.Switch(
        checked = value,
        onCheckedChange = change,
        colors = CouiSwitchDefaults.colors(MaterialTheme.colorScheme.primary, CouiTheme.isDark),
    )
}

@RequiresApi(31)
@Composable
internal fun ColorChoices(labels: List<String>, index: Int, change: (Int) -> Unit) {
    com.itos.coui.segmentbutton.SegmentedControl(
        modifier = Modifier.fillMaxWidth(),
        labels = labels,
        selectedIndex = index,
        onSelected = change,
        commitOnRelease = true,
    )
}

@RequiresApi(31)
@Composable
internal fun ColorRadio(selected: Boolean) {
    com.itos.coui.radiobutton.RadioButton(selected = selected)
}

@RequiresApi(31)
@Composable
internal fun ColorSlider(
    value: Float,
    range: ClosedFloatingPointRange<Float>,
    change: (Float) -> Unit,
    finish: () -> Unit,
) {
    com.itos.coui.slider.Slider(
        modifier = Modifier.fillMaxWidth(),
        value = value,
        valueRange = range,
        onValueChange = change,
        onValueChangeFinished = finish,
    )
}
