package dev.yamabiko.core

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.net.VpnService
import android.os.Build
import android.os.Handler
import android.os.SystemClock
import android.os.Looper
import android.graphics.Bitmap
import android.provider.Settings
import androidx.core.content.FileProvider
import androidx.core.graphics.drawable.toBitmap
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry

/**
 * The MethodChannel bridge to the Go core bound with gomobile, plus the little
 * that starts and stops the system VPN on the phone side.
 *
 * The core (`mobile.Mobile`, lower-cased by the binder) is a SOCKS5/HTTP proxy;
 * [startVpn] raises the Android tunnel that feeds it, [stopVpn] lowers it.
 */
class YamabikoCorePlugin : FlutterPlugin, MethodChannel.MethodCallHandler, ActivityAware {
    private var channel: MethodChannel? = null
    private var appContext: Context? = null
    private var activity: Activity? = null
    private val main = Handler(Looper.getMainLooper())

    private var pendingVpn: MethodChannel.Result? = null
    private var pendingConfig: String = ""
    private var pendingPerAppMode: String = ""
    private var pendingPerApp: ArrayList<String> = arrayListOf()

    private val activityListener = PluginRegistry.ActivityResultListener { requestCode, resultCode, intent ->
        if (requestCode == REQ_VPN) {
            val res = pendingVpn
            pendingVpn = null
            if (res != null) {
                if (resultCode == Activity.RESULT_OK) {
                    // Raise the VPN, then answer once the tunnel is really
                    // up: the core starts inside the service and the adapter
                    // is established once it has come up (StartTunnel waits
                    // up to twenty seconds).
                    val config = pendingConfig
                    val mode = pendingPerAppMode
                    val apps = pendingPerApp
                    Thread {
                        launchVpnService(config, mode, apps)
                        val err = waitTunnelUp(25000)
                        main.post { if (err == null) res.success(true) else res.error("core", err, null) }
                    }.start()
                } else {
                    main.post { res.success(false) }
                }
            }
            true
        } else {
            false
        }
    }

    // ---- engine ----

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also { it.setMethodCallHandler(this) }
        try {
            appContext?.filesDir?.absolutePath?.let { mobile.Mobile.setDataDir(it) }
        } catch (_: Throwable) {
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        appContext = null
    }

    // ---- activity (for the VPN permission prompt) ----

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        binding.addActivityResultListener(activityListener)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
        binding.addActivityResultListener(activityListener)
    }

    override fun onDetachedFromActivity() {
        activity = null
    }

    // ---- method dispatch ----

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "tunnelControl" -> {
                // args: {method, target, body} -> {"status":N,"body":"..."}
                val args = call.arguments as? Map<*, *>
                val method = args?.get("method") as? String ?: "GET"
                val target = args?.get("target") as? String ?: "/status"
                val body = args?.get("body") as? String ?: ""
                Thread {
                    val out = try {
                        mobile.Mobile.tunnelControlJSON(method, target, body)
                    } catch (t: Throwable) {
                        ""
                    }
                    main.post { result.success(out) }
                }.start()
            }
            "tunnelRunning" -> result.success(mobile.Mobile.tunnelRunning())
            "start" -> {
                val config = call.arguments as? String ?: ""
                VpnSession.serviceError = null
                // start() blocks until the tunnel is up (<= ~20s): run it off the
                // platform thread and answer on the main thread.
                Thread {
                    val err = try {
                        mobile.Mobile.start(config)
                        null
                    } catch (t: Throwable) {
                        t.message ?: t.toString()
                    }
                    post(result, err)
                }.start()
            }
            "stop" -> background(result) { mobile.Mobile.stop() }
            "running" -> result.success(mobile.Mobile.tunnelRunning() || mobile.Mobile.running())
            "listening" -> result.success(mobile.Mobile.listening())
            "lastError" -> run {
                // An adapter failure stops the core normally, so its error may be empty.
                result.success(
                    VpnSession.serviceError ?: mobile.Mobile.tunnelLastError().ifEmpty { mobile.Mobile.lastError() },
                )
            }
            "logs" -> result.success(mobile.Mobile.logs())
            "version" -> result.success(mobile.Mobile.version())
            "startVpn" -> startVpn(call, result)
            "stopVpn" -> {
                // Off the platform thread: this waits the interface out.
                Thread {
                    stopVpnService()
                    main.post { result.success(true) }
                }.start()
            }
            "vpnActive" -> result.success(vpnUp())
            "takeUserStop" -> {
                // The tunnel was lowered by the stop action (notification
                // button): read and clear, so the app shows "stopped" once.
                val was = System.getProperty(PROP_USER_STOP) == "1"
                if (was) System.setProperty(PROP_USER_STOP, "0")
                result.success(was)
            }
            "chnrouteInfo" -> result.success(mobile.Mobile.chnrouteInfo())
            "updateChnroute" -> background(result) { mobile.Mobile.updateChnroute() }
            "checkPattern" -> result.success(mobile.Mobile.checkPattern(call.arguments as? String ?: ""))
            "downloadRelease" -> {
                val args = call.arguments as? Map<*, *>
                val url = args?.get("url") as? String ?: ""
                val size = (args?.get("size") as? Number)?.toLong() ?: 0L
                val target = File(args?.get("path") as? String ?: "")
                val cache = appContext?.cacheDir
                if (cache == null || target.parentFile != File(cache, "updates") || !target.name.endsWith(".apk.part")) {
                    result.error("path", "Invalid update path", null)
                } else {
                    background(result) { mobile.Mobile.downloadRelease(url, target.path, size) }
                }
            }
            "abi" -> result.success(Build.SUPPORTED_ABIS.firstOrNull() ?: "")
            "cacheDir" -> result.success(appContext?.cacheDir?.absolutePath ?: "")
            "filesDir" -> result.success(appContext?.filesDir?.absolutePath ?: "")
            "canInstall" -> result.success(canInstall())
            "openInstallSettings" -> {
                openInstallSettings()
                result.success(null)
            }
            "installApk" -> installApk(call.arguments as? String ?: "", result)
            "listApps" -> {
                Thread {
                    val out = listApps()
                    main.post { result.success(out) }
                }.start()
            }
            else -> result.notImplemented()
        }
    }

    private fun startVpn(call: MethodCall, result: MethodChannel.Result) {
        // arg: the tunnel-mode configuration (yamabiko's TOML with tun-addr
        // and no socks-listen). The service starts the core in its adapter
        // mode and raises the system VPN on what the core says it needs.
        val args = call.arguments
        val config: String
        val perAppMode: String
        val perApp: ArrayList<String>
        if (args is Map<*, *>) {
            config = args["config"] as? String ?: ""
            perAppMode = args["perAppMode"] as? String ?: ""
            perApp = (args["perApp"] as? List<*>)?.map { it.toString() }?.toCollection(ArrayList()) ?: arrayListOf()
        } else {
            config = args as? String ?: ""
            perAppMode = ""
            perApp = arrayListOf()
        }
        pendingConfig = config
        pendingPerAppMode = perAppMode
        pendingPerApp = perApp
        val ctx = appContext
        if (ctx == null) {
            result.error("core", "no application context", null)
            return
        }
        val prepare = try {
            VpnService.prepare(ctx)
        } catch (t: Throwable) {
            result.error("core", t.message ?: t.toString(), null)
            return
        }
        if (prepare == null) {
            // already granted
            Thread {
                launchVpnService(config, perAppMode, perApp)
                val err = waitTunnelUp(25000)
                main.post { if (err == null) result.success(true) else result.error("core", err, null) }
            }.start()
            return
        }
        val act = activity
        if (act == null) {
            result.error("core", "no activity to ask for the VPN permission", null)
            return
        }
        pendingVpn = result
        act.startActivityForResult(prepare, REQ_VPN)
    }

    private fun launchVpnService(
        config: String,
        perAppMode: String = "",
        perApp: List<String> = emptyList(),
    ) {
        val ctx = appContext ?: return
        // A previous attempt's error must not be taken for this one's: the
        // wait for the tunnel to come up reads TunnelLastError before the
        // service has entered StartTunnel, and would stop the new attempt.
        try {
            mobile.Mobile.clearTunnelError()
        } catch (_: Throwable) {
        }
        val i = Intent().setClassName(ctx.packageName, "${ctx.packageName}.YamabikoVpnService")
        i.putExtra("config", config)
        if (perAppMode.isNotEmpty()) i.putExtra("perAppMode", perAppMode)
        if (perApp.isNotEmpty()) i.putStringArrayListExtra("perApp", ArrayList(perApp))
        VpnSession.serviceError = null
        VpnSession.pending = true
        try {
            ctx.startService(i)
        } catch (e: RuntimeException) {
            VpnSession.pending = false
            VpnSession.serviceError = e.message ?: e.toString()
        }
    }

    /**
     * The apps that can be sent through (or kept out of) the tunnel: the
     * launchable ones, minus this app. JSON: [{package, label, icon}], where
     * icon is a PNG in the cache dir ("" when it could not be rendered).
     */
    private fun listApps(): String {
        val ctx = appContext ?: return "[]"
        val pm = ctx.packageManager
        val items = ArrayList<JSONObject>()
        try {
            val intent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
            val acts = pm.queryIntentActivities(intent, 0)
            val dir = File(ctx.cacheDir, "appicons")
            dir.mkdirs()
            for (ri in acts) {
                val pkg = ri.activityInfo?.packageName ?: continue
                if (pkg == ctx.packageName) continue
                val label = try {
                    ri.loadLabel(pm).toString()
                } catch (_: Throwable) {
                    pkg
                }
                var icon = ""
                try {
                    val f = File(dir, pkg.replace(Regex("[^A-Za-z0-9_.-]"), "_") + ".png")
                    if (!f.exists()) {
                        val bmp = ri.loadIcon(pm).toBitmap()
                        FileOutputStream(f).use { bmp.compress(Bitmap.CompressFormat.PNG, 90, it) }
                    }
                    icon = f.absolutePath
                } catch (_: Throwable) {
                }
                items.add(JSONObject().put("package", pkg).put("label", label).put("icon", icon))
            }
        } catch (_: Throwable) {
        }
        items.sortBy { it.optString("label").lowercase() }
        return JSONArray(items).toString()
    }

    /**
     * Waits for the tunnel to come up (the service starts the core and raises
     * the adapter once it has): null when it is up, else why it is not.
     */
    private fun waitTunnelUp(ms: Long): String? {
        val deadline = SystemClock.elapsedRealtime() + ms
        while (SystemClock.elapsedRealtime() < deadline) {
            if (vpnUp()) return null
            VpnSession.serviceError?.let { return it }
            val te = mobile.Mobile.tunnelLastError()
            if (te.isNotEmpty()) return te
            try {
                Thread.sleep(30)
            } catch (_: InterruptedException) {
                break
            }
        }
        return "the tunnel did not come up in " + (ms / 1000) + "s"
    }

    private fun stopVpnService() {
        val ctx = appContext ?: return
        // Flutter calls stop before every connect, even on a cold launch. Do
        // not create an idle service just to stop it: its delayed onDestroy
        // could otherwise cancel the next session's Go tunnel.
        if (!VpnSession.pending && !VpnSession.active) return
        ctx.startService(
            Intent()
                .setClassName(ctx.packageName, "${ctx.packageName}.YamabikoVpnService")
                .putExtra("stop", true),
        )
        // Wait for the service to consume the request, not for some other
        // app's VPN to disappear. The service serializes native shutdown.
        val deadline = SystemClock.elapsedRealtime() + 4000
        while ((VpnSession.pending || VpnSession.active) && SystemClock.elapsedRealtime() < deadline) {
            try {
                Thread.sleep(30)
            } catch (_: InterruptedException) {
                break
            }
        }
    }

    // This app is excluded from the VPN. Its default network (or the set of
    // networks visible to this UID) is not evidence that our TUN is up.
    private fun vpnUp(): Boolean = VpnSession.established && mobile.Mobile.tunnelRunning()

    // ---- self-update ----

    /** Whether Android lets this app install a package ("install unknown apps"). */
    private fun canInstall(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return true
        val ctx = appContext ?: return false
        return ctx.packageManager.canRequestPackageInstalls()
    }

    /** Opens the system switch that lets this app install packages. */
    private fun openInstallSettings() {
        val ctx = appContext ?: return
        val i = Intent(
            Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
            Uri.parse("package:${ctx.packageName}"),
        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        try {
            ctx.startActivity(i)
        } catch (_: Throwable) {
        }
    }

    /**
     * Hands [path] (an APK this app downloaded into its own cache) to the
     * system installer. The download is private to this app, so it is handed
     * over as a FileProvider content URI, not a file path.
     */
    private fun installApk(path: String, result: MethodChannel.Result) {
        val ctx = appContext
        if (ctx == null) {
            result.error("update", "no application context", null)
            return
        }
        val f = java.io.File(path)
        if (!f.isFile) {
            result.error("update", "the package is not there: $path", null)
            return
        }
        try {
            val uri = FileProvider.getUriForFile(ctx, "${ctx.packageName}.updates", f)
            val i = Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, "application/vnd.android.package-archive")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            ctx.startActivity(i)
            result.success(true)
        } catch (t: Throwable) {
            result.error("update", t.message ?: t.toString(), null)
        }
    }

    // ---- helpers ----

    private fun post(result: MethodChannel.Result, err: String?) {
        main.post {
            if (err == null) result.success(null) else result.error("core", err, null)
        }
    }

    private inline fun background(result: MethodChannel.Result, crossinline body: () -> Unit) {
        Thread {
            val err = try {
                body()
                null
            } catch (t: Throwable) {
                t.message ?: t.toString()
            }
            post(result, err)
        }.start()
    }

    companion object {
        private const val CHANNEL = "yamabiko_core"
        private const val REQ_VPN = 0x7011

        /** Set by YamabikoVpnService when the stop action lowered the tunnel. */
        const val PROP_USER_STOP = "yamabiko.vpn.userstop"
    }
}

/** Shared by the plugin and the in-process VPN service, including tile starts. */
object VpnSession {
    @Volatile var pending = false // start requested, service not yet entered
    @Volatile var active = false // service owns an attempt or an established tunnel
    @Volatile var established = false // Builder.establish returned a descriptor
    @Volatile var serviceError: String? = null
}
