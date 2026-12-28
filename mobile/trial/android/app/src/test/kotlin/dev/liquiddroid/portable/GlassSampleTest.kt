package dev.liquiddroid.portable

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.unit.IntSize
import kotlin.math.ceil
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class GlassSampleTest {
    @Test fun clearAndLightBlurKeepFullResolution() {
        val clear = GlassSample(313f, 49f, 0f)
        assertEquals(IntSize(313, 49), clear.size)
        assertEquals(1f, GlassSample(313f, 49f, 7.99f).step, 0f)
        assertEquals(2f, GlassSample(313f, 49f, 8f).step, 0f)
        assertEquals(3f, GlassSample(313f, 49f, 24f).step, 0f)
    }

    @Test fun oddSizesPreserveBlurRadiusCenterAndCoverage() {
        for (radius in listOf(0f, 7f, 8f, 11.1f, 23.9f, 24f, 39.5f, 144f)) {
            for (side in listOf(1f, 44f, 47.5f, 99f, 433f, 1009f)) {
                val grid = GlassSample(side, 47f, radius)
                assertEquals(radius, grid.blur * grid.step, .001f)
                assertEquals(side, grid.extent.width * grid.step, .001f)
                assertEquals(47f, grid.extent.height * grid.step, .001f)
                assertTrue(grid.pad * grid.step >= ceil(radius * 1.5f))
                val covered = (grid.size.width - 2 * grid.pad) * grid.step
                assertTrue(covered >= side && covered - side < grid.step)
            }
        }
    }

    @Test fun defaultFrostAtThreeTimesDensityUsesOneNinthOfTheSampleArea() {
        val grid = GlassSample(1080f, 144f, 54f)
        assertEquals(IntSize(414, 102), grid.size)
        assertEquals(1242 * 306, grid.size.width * grid.size.height * 9)
    }

    @Test fun fixedPanelReusesDisplayListUntilMovedOrDetached() {
        val grid = GlassSample(1080f, 144f, 54f)
        var count = 0
        repeat(120) { grid.recordAt(Offset.Zero) { count++ } }
        assertEquals(1, count)
        repeat(120) { grid.recordAt(Offset(-.25f, 342.5f)) { count++ } }
        assertEquals(2, count)
        grid.invalidate()
        grid.recordAt(Offset(-.25f, 342.5f)) { count++ }
        assertEquals(3, count)
    }

    @Test fun relativePositionSurvivesSamplingAcrossKeyboardMotion() {
        for (radius in listOf(0f, 18f, 54f)) {
            val grid = GlassSample(1001f, 155f, radius)
            val source = Offset(15f, 83.5f)
            for (i in 0..120) {
                val panel = Offset(33.75f, 1980f - 6.375f * i)
                val expected = source - panel
                val start = grid.sourcePosition(expected)
                assertEquals(expected.x, (start.x - grid.pad) * grid.step, .001f)
                assertEquals(expected.y, (start.y - grid.pad) * grid.step, .001f)
            }
        }
    }

    @Test fun failedRecordingIsRetried() {
        val grid = GlassSample(100f, 200f, 18f)
        val result = runCatching { grid.recordAt(Offset.Zero) { error("interrupted") } }
        assertTrue(result.isFailure)
        var retried = false
        grid.recordAt(Offset.Zero) { retried = true }
        assertTrue(retried)
    }
}
