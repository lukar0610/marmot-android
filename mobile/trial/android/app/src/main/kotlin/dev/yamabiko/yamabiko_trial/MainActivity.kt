package dev.yamabiko.yamabiko_trial

import android.os.Build
import android.view.View
import android.view.ViewGroup
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.platform.ComposeView
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// Flutter owns navigation, VPN permissions and the single AppState. Mount the
// native shell as a sibling, not a second activity with its own tunnel state.
class MainActivity : FlutterFragmentActivity() {
    private var channel: MethodChannel? = null
    private var shell: ComposeView? = null
    private val model = mutableStateOf(Panel(emptyMap<String, Any>()))
    private var originalAccessibility = 0
    private val content
        get() = checkNotNull(findViewById<ViewGroup>(android.R.id.content))

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val bridge = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "marmot/shell")
        channel = bridge
        bridge.setMethodCallHandler { call, result ->
            when (call.method) {
                "sdk" -> result.success(Build.VERSION.SDK_INT)
                "notice" -> {
                    android.widget.Toast.makeText(
                            this,
                            call.arguments.toString(),
                            android.widget.Toast.LENGTH_SHORT,
                        )
                        .show()
                    result.success(null)
                }
                "patch" -> {
                    // A new activity needs the full panel before it can apply deltas.
                    if (shell != null) model.value = model.value.patch(call.arguments as Map<*, *>)
                    result.success(shell != null)
                }
                "render" -> {
                    model.value = Panel(call.arguments as Map<*, *>)
                    if (shell == null) {
                        val view = ComposeView(this)
                        view.setContent {
                            MarmotShell(model.value) { action, value ->
                                bridge.invokeMethod(action, value)
                            }
                        }
                        shell = view
                        originalAccessibility =
                            checkNotNull(content.getChildAt(0)).importantForAccessibility
                        content.addView(view, -1, -1)
                    }
                    content.getChildAt(0)?.importantForAccessibility =
                        View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
                    shell?.visibility = View.VISIBLE
                    result.success(null)
                }
                "dispose" -> {
                    disposeShell()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        // A retained engine can have a stable, idle panel and no further
        // notifications. Ask for a baseline instead of waiting for a delta.
        if (flutterEngine.dartExecutor.isExecutingDart) bridge.invokeMethod("sync", null)
    }

    private fun disposeShell() {
        val view = shell ?: return
        view.clearFocus()
        view.visibility = View.GONE
        content.getChildAt(0)?.importantForAccessibility = originalAccessibility
        content.removeView(view)
        shell = null
        model.value = Panel(emptyMap<String, Any>())
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        channel?.setMethodCallHandler(null)
        channel = null
        disposeShell()
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
