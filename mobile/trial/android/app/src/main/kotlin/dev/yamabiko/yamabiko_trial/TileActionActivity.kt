package dev.yamabiko.yamabiko_trial

import android.app.Activity
import android.content.Intent
import android.net.VpnService
import android.os.Build
import android.os.Bundle
import org.json.JSONException
import org.json.JSONObject

/**
 * Transparent entry point for the Quick Settings tile. Reads the last config saved by the Flutter
 * app and starts/stops the real VPN service.
 */
class TileActionActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (YamabikoVpnService.isUp) {
            val stop =
                Intent(this, YamabikoVpnService::class.java)
                    .setAction(YamabikoVpnService.ACTION_STOP)
                    .putExtra(YamabikoVpnService.EXTRA_STOP, true)
            try {
                startService(stop)
            } catch (_: Throwable) {}
            finish()
            return
        }

        val sp = getSharedPreferences("FlutterSharedPreferences", MODE_PRIVATE)
        val config: String
        val mode: String
        val apps = ArrayList<String>()
        try {
            val snapshot = JSONObject(sp.getString("flutter.tileConfig", "").orEmpty())
            config = snapshot.getString("toml")
            mode = snapshot.getString("mode")
            val arr = snapshot.getJSONArray("apps")
            for (i in 0 until arr.length()) apps.add(arr.getString(i))
        } catch (_: JSONException) {
            openApp()
            return
        }
        if (
            config.isBlank() ||
                !sp.getBoolean("flutter.tileAuthorized", false) ||
                mode !in setOf("", "allow", "block") ||
                (mode == "allow" && apps.isEmpty())
        ) {
            openApp()
            return
        }

        val prepare = VpnService.prepare(this)
        if (prepare != null) {
            // The system consent dialog is the only way to get permission;
            // after it returns the user can tap the tile again.
            startActivity(prepare)
            finish()
            return
        }

        val start =
            Intent(this, YamabikoVpnService::class.java)
                .putExtra(YamabikoVpnService.EXTRA_CONFIG, config)
                .putExtra(YamabikoVpnService.EXTRA_PERAPP_MODE, mode)
                .putStringArrayListExtra(YamabikoVpnService.EXTRA_PERAPP, apps)
        try {
            if (Build.VERSION.SDK_INT >= 26) startForegroundService(start) else startService(start)
        } catch (_: Throwable) {}
        finish()
    }

    private fun openApp() {
        startActivity(
            Intent(this, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        )
        finish()
    }
}
