package dev.yamabiko.yamabiko_trial

import android.annotation.TargetApi
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.VpnService
import android.os.Build
import android.os.Handler
import android.os.ParcelFileDescriptor
import android.os.PowerManager
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.system.StructPollfd
import android.util.Log
import dev.yamabiko.core.VpnSession
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.io.InterruptedIOException
import java.net.InetSocketAddress

/**
 * The system VPN, in the core's own adapter mode (yamabiko.RunTunnel).
 *
 * The system owns the adapter: what the applications send into it is read
 * here and handed to the Go core (`mobile.Mobile.inputPackets`), and every
 * packet the core gives back (`mobile.PacketFlow.writePacket`) is written
 * into the adapter. The tunnel, the names desk, the streams and the lanes
 * are all the core's — there is no tun2socks and no SOCKS hop in between.
 *
 * The core says once what the adapter is to have (address, prefix, MTU,
 * resolvers, IPv6): [mobile.Mobile.startPacketTunnel] returns it before the adapter
 * is raised. The configuration asks `route.split = "client"`, so every
 * packet comes in and the core sends the direct (mainland-China) ones out
 * itself through its own stack — the application is excluded from the VPN
 * (addDisallowedApplication), so its sockets leave on the ordinary network.
 */
class YamabikoVpnService : VpnService() {
    @Volatile private var tun: ParcelFileDescriptor? = null
    private var out: FileOutputStream? = null

    @Volatile private var running = false
    @Volatile private var starting = false
    @Volatile private var stopping = false

    /** Per-app routing: "" off, "allow" only [perApp], "block" all but [perApp]. */
    private var perAppMode: String = ""
    private var perApp: ArrayList<String> = arrayListOf()

    private var starter: Thread? = null
    private var reader: Thread? = null
    private val writeLock = Any()
    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.getBooleanExtra(EXTRA_STOP, false) == true) {
            Log.i(TAG, "stop requested")
            // Told apart from the tunnel ending by itself: the app reads this
            // back (takeUserStop) and shows "stopped", not an error.
            System.setProperty(PROP_USER_STOP, "1")
            stopping = true
            tearDown()
            try {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } catch (_: Throwable) {
            }
            stopSelf()
            return START_NOT_STICKY
        }
        if (running || starting) {
            VpnSession.pending = false
            return START_STICKY
        }
        val config = intent?.getStringExtra(EXTRA_CONFIG) ?: ""
        perAppMode = intent?.getStringExtra(EXTRA_PERAPP_MODE) ?: ""
        perApp = intent?.getStringArrayListExtra(EXTRA_PERAPP) ?: arrayListOf()
        if (config.isEmpty()) {
            VpnSession.pending = false
            stopSelf()
            return START_NOT_STICKY
        }
        starting = true
        stopping = false
        VpnSession.serviceError = null
        VpnSession.active = true
        VpnSession.pending = false
        System.setProperty(PROP_USER_STOP, "0")
        // Android 8+ shuts a VPN app down once it leaves the foreground
        // unless the service promotes itself to a foreground service (from
        // Android 14 with a declared type: specialUse, subtype vpn).
        goForeground()
        // Join off the main thread. Never start a new Go session while the
        // previous service can still call stopTunnel on the process-wide core.
        val previous = teardown
        starter = Thread({
            previous?.join()
            if (!stopping) startTunnel(config)
        }, "yamabiko-tunnel").also { it.start() }
        return START_STICKY
    }

    /** Runs on the "yamabiko-tunnel" thread: start the core, then raise the adapter. */
    private fun startTunnel(config: String) {
        val state = File(filesDir, "yamabiko-state").apply { mkdirs() }
        val flow = object : mobile.PacketFlow {
            // Android always uses a selected exit and route.split = "client".
            // Keep the full adapter even during an outage; mesh-only routes
            // must not let other applications bypass the VPN on disconnect.
            override fun changeSettings(settings: String) = Unit

            // Android exposes no per-VPN native memory allowance. The Java
            // heap limit is not a Go memory budget; use the core's fallback.
            override fun memoryLeft(): Long = 0L

            override fun writePacket(packet: ByteArray) {
                val o = out ?: return
                synchronized(writeLock) {
                    try {
                        o.write(packet)
                    } catch (_: Throwable) {
                    }
                }
            }
        }
        val settingsJson = try {
            // A cold Quick Settings launch does not attach the Flutter plugin.
            mobile.Mobile.setDataDir(filesDir.absolutePath)
            mobile.Mobile.startPacketTunnel(config, state.path, flow)
        } catch (t: Throwable) {
            Log.w(TAG, "startTunnel failed", t)
            if (!stopping) failTunnel(t.message ?: t.toString())
            return
        }
        if (stopping) {
            try {
                mobile.Mobile.stopTunnel()
            } catch (_: Throwable) {
            }
            return
        }
        val settings = try {
            JSONObject(settingsJson)
        } catch (t: Throwable) {
            failTunnel("Invalid VPN adapter settings: ${t.message}")
            return
        }
        // What the core says the adapter is to be given.
        val pfd = try {
            val b = Builder()
                .setSession("Marmot")
                .setMtu(settings.optInt("mtu", 1380))
                .addAddress(settings.getString("address"), settings.getInt("prefix"))
                .addRoute("0.0.0.0", 0)
            if (settings.optBoolean("ipv6", false)) {
                // IPv6 comes into the adapter too, where the core refuses it,
                // so that nothing goes beside the tunnel and applications
                // fall back to IPv4.
                b.addAddress(V6_ADDR, 64)
                b.addRoute("::", 0)
            }
            settings.optJSONArray("dns")?.let { a ->
                for (i in 0 until a.length()) b.addDnsServer(a.getString(i))
            }
            // Per-app routing. In "allow" mode only the listed packages enter
            // the tunnel (this app is not one of them, so it stays direct);
            // in "block" (and the default) everything but this app and the
            // listed packages does.
            if (perAppMode == "allow") {
                // An empty Builder allow-list captures *all* apps. A saved
                // selection can also disappear when packages are uninstalled.
                var allowed = false
                for (p in perApp) {
                    if (p == packageName || p.isBlank()) continue
                    try {
                        b.addAllowedApplication(p)
                        allowed = true
                    } catch (_: PackageManager.NameNotFoundException) {
                        // Other selected apps may still be installed.
                    }
                }
                require(allowed) { "请在分应用代理中至少选择一个已安装的应用" }
            } else {
                b.addDisallowedApplication(packageName)
                if (perAppMode == "block") {
                    for (p in perApp) {
                        try {
                            b.addDisallowedApplication(p)
                        } catch (_: Throwable) {
                        }
                    }
                }
            }
            b.establish()
        } catch (t: Throwable) {
            failTunnel("VPN establish failed: ${t.javaClass.simpleName}: ${t.message}")
            return
        }
        if (pfd == null) {
            failTunnel("VPN establish returned no adapter; check VPN permission")
            return
        }
        val input = FileInputStream(pfd.fileDescriptor)
        synchronized(this) {
            if (stopping) {
                pfd.close()
                return
            }
            tun = pfd
            out = FileOutputStream(pfd.fileDescriptor)
            running = true
            starting = false
            VpnSession.established = true
            if (Build.VERSION.SDK_INT >= 24) watchNetwork(pfd)
        }
        // Refresh on the actual transition, not when a start was requested.
        if (Build.VERSION.SDK_INT >= 24) VpnTileService.refresh()
        Log.i(TAG, "tunnel up: $settingsJson")

        val r = Thread({ readLoop(pfd, input) }, "yamabiko-tun-read")
        reader = r
        r.start()
        // Name the application behind the flows the core cannot name itself.
        Thread({ ownerLoop() }, "yamabiko-owners").start()
        // The core can end by itself (the last path gone): take the VPN down
        // with it, so the phone is not left with a dead adapter.
        Thread({
            while (running && !stopping) {
                try {
                    // 1.5 s on screen; 30 s with the screen off (battery).
                    Thread.sleep(if (interactive()) 1500 else 30000)
                } catch (_: InterruptedException) {
                    break
                }
                if (running && !mobile.Mobile.tunnelRunning()) {
                    Log.w(TAG, "the core ended: ${mobile.Mobile.tunnelLastError()}")
                    if (!stopping) {
                        System.setProperty(PROP_USER_STOP, "0")
                        tearDown()
                        try {
                            stopForeground(STOP_FOREGROUND_REMOVE)
                        } catch (_: Throwable) {
                        }
                        stopSelf()
                    }
                    break
                }
            }
        }, "yamabiko-tun-watch").start()
    }

    // Android notifies the service rather than the native network stack.
    // Register and unregister under the same lock as the adapter itself.
    @TargetApi(24)
    private fun watchNetwork(pfd: ParcelFileDescriptor) {
        val cm = getSystemService(ConnectivityManager::class.java) ?: return
        val callback = object : ConnectivityManager.NetworkCallback() {
            private fun changed() {
                if (running && !stopping && tun === pfd) mobile.Mobile.networkChanged()
            }

            override fun onAvailable(network: Network) = changed()
            override fun onLost(network: Network) = changed()
            override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) = changed()
        }
        try {
            cm.registerDefaultNetworkCallback(callback)
            networkCallback = callback
        } catch (e: RuntimeException) {
            Log.w(TAG, "Could not monitor network changes", e)
        }
    }

    /** True while the screen is on; the loops back off when it is not. */
    private fun interactive(): Boolean {
        val pm = getSystemService(PowerManager::class.java) ?: return true
        return pm.isInteractive
    }

    /**
     * Asks the system whose each unnamed flow is: the core lists the flows it
     * has bytes for but no application, this asks
     * ConnectivityManager.getConnectionOwnerUid (Android 10+) for every one of
     * them and hands the application's name back to the core's ledger. The
     * system answers only the active VPN's own queries, which this service is.
     */
    private fun ownerLoop() {
        if (Build.VERSION.SDK_INT < 29) return
        val cm = getSystemService(ConnectivityManager::class.java) ?: return
        val pm = packageManager
        val names = HashMap<Int, String>()
        while (running && !stopping) {
            try {
                // Every 2.5 s is enough to name the flows: asking every second
                // kept the process awake the whole time the tunnel was up.
                // 30 s while the screen is off; naming keeps running.
                Thread.sleep(if (interactive()) 2500 else 60000)
            } catch (_: InterruptedException) {
                break
            }
            if (!running || stopping) break
            val answer = try {
                JSONObject(mobile.Mobile.tunnelControlJSON("GET", "/traffic/owners", ""))
            } catch (_: Throwable) {
                continue
            }
            if (answer.optInt("status", 0) != 200) continue
            val pending = try {
                JSONArray(answer.optString("body", ""))
            } catch (_: Throwable) {
                continue
            }
            if (pending.length() == 0) continue
            val out = JSONArray()
            for (i in 0 until pending.length()) {
                val f = pending.optJSONObject(i) ?: continue
                val proto = f.optString("proto")
                val local = f.optString("local")
                val remote = f.optString("remote")
                val uid = try {
                    ownerUid(cm, proto, local, remote)
                } catch (_: Throwable) {
                    -1
                }
                var app = ""
                if (uid >= 0) {
                    app = names.getOrPut(uid) { appLabel(uid, pm) }
                }
                out.put(
                    JSONObject()
                        .put("proto", proto)
                        .put("local", local)
                        .put("remote", remote)
                        .put("app", app),
                )
            }
            try {
                mobile.Mobile.tunnelControlJSON("POST", "/traffic/owners", out.toString())
            } catch (_: Throwable) {
            }
        }
    }

    /** One question to the system: the UID that owns this connection, or -1. */
    @TargetApi(Build.VERSION_CODES.Q)
    private fun ownerUid(cm: ConnectivityManager, proto: String, local: String, remote: String): Int {
        val l = hostPort(local)
        val r = hostPort(remote)
        return cm.getConnectionOwnerUid(
            if (proto == "udp") 17 else 6,
            InetSocketAddress(l.first, l.second),
            InetSocketAddress(r.first, r.second),
        )
    }

    private fun hostPort(s: String): Pair<String, Int> {
        val i = s.lastIndexOf(':')
        if (i <= 0) return Pair(s, 0)
        val host = s.substring(0, i).trim('[', ']')
        return Pair(host, s.substring(i + 1).toIntOrNull() ?: 0)
    }

    /** The name a person knows an application by; the package as a fallback. */
    private fun appLabel(uid: Int, pm: PackageManager): String {
        val pkg = try {
            pm.getPackagesForUid(uid)?.firstOrNull()
        } catch (_: Throwable) {
            null
        } ?: return ""
        return try {
            pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0)).toString()
        } catch (_: Throwable) {
            pkg
        }
    }

    /** An interrupted poll/read is not EOF. Never leave the VPN up without its reader. */
    private fun readLoop(pfd: ParcelFileDescriptor, input: FileInputStream) {
        try {
            val ch = input.channel
            val pollFd = StructPollfd().apply {
                fd = pfd.fileDescriptor
                events = OsConstants.POLLIN.toShort()
            }
            val fds = arrayOf(pollFd)
            val errors = OsConstants.POLLERR or OsConstants.POLLHUP or OsConstants.POLLNVAL
            readTunPackets(
                active = { running && !stopping && tun === pfd },
                poll = {
                    // A cross-thread close need not wake poll. The timeout only
                    // rechecks ownership; an idle tunnel is perfectly healthy.
                    val ready = Os.poll(fds, 30_000)
                    val events = pollFd.revents.toInt()
                    if (ready > 0 && events and errors != 0) throw IOException("TUN poll: $events")
                    ready > 0 && events and OsConstants.POLLIN != 0
                },
                read = { ch.read(it) },
                available = {
                    try {
                        input.available() > 0
                    } catch (_: IOException) {
                        false // batching is optional; return to poll
                    }
                },
                retryable = { e ->
                    // Os.poll throws ErrnoException directly, FileChannel can wrap it.
                    val errno = (e as? ErrnoException ?: e.cause as? ErrnoException)?.errno
                    errno == OsConstants.EINTR || errno == OsConstants.EAGAIN || e is InterruptedIOException
                },
                submit = { mobile.Mobile.inputPackets(it) },
            )
        } catch (e: Exception) {
            // Serialize with start/stop. Closing the old descriptor during a
            // restart must never take down its replacement or report a fault.
            Handler(mainLooper).post {
                if (running && !stopping && tun === pfd) {
                    failTunnel("VPN 读取中断：${e.message ?: e.javaClass.simpleName}")
                }
            }
        }
    }

    /** A startup or adapter failure: take what is left down and drop the service. */
    private fun failTunnel(reason: String) {
        if (stopping) return
        Log.w(TAG, reason)
        VpnSession.serviceError = reason
        tearDown()
        try {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } catch (_: Throwable) {
        }
        stopSelf()
    }

    override fun onRevoke() {
        stopping = true
        System.setProperty(PROP_USER_STOP, "0")
        tearDown()
        try {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } catch (_: Throwable) {
        }
        stopSelf()
        super.onRevoke()
    }

    override fun onDestroy() {
        Log.i(TAG, "onDestroy")
        stopping = true
        tearDown()
        super.onDestroy()
    }

    /** Takes the adapter and the tunnel down once; safe to call from anywhere but the main thread's callers that wait. */
    @Synchronized
    private fun tearDown() {
        // stop, revoke and onDestroy can all run for a single service. Only
        // the owner may schedule a native stop, and only once.
        if (!starting && !running) return
        stopping = true
        running = false
        starting = false
        networkCallback?.let { callback ->
            networkCallback = null
            try {
                getSystemService(ConnectivityManager::class.java)?.unregisterNetworkCallback(callback)
            } catch (e: RuntimeException) {
                Log.w(TAG, "Could not stop network monitor", e)
            }
        }
        VpnSession.established = false
        if (Build.VERSION.SDK_INT >= 24) VpnTileService.refresh()
        val worker = starter
        starter = null
        out = null
        reader?.interrupt()
        reader = null
        val dead = tun
        tun = null
        val previous = teardown
        val t = Thread({
            previous?.join()
            try {
                dead?.close()
            } catch (_: Throwable) {
            }
            try {
                mobile.Mobile.stopTunnel()
            } catch (_: Throwable) {
            }
            worker?.join()
        }, "yamabiko-tun-teardown")
        teardown = t
        t.start()
        VpnSession.active = false
    }

    /** Promotes the service so the tunnel survives the app being put away. */
    private fun goForeground() {
        try {
            val builder = if (Build.VERSION.SDK_INT >= 26) {
                val nm = getSystemService(NotificationManager::class.java)
                if (nm.getNotificationChannel(CHANNEL) == null) {
                    nm.createNotificationChannel(
                        NotificationChannel(
                            CHANNEL,
                            "Marmot",
                            NotificationManager.IMPORTANCE_LOW,
                        ),
                    )
                }
                Notification.Builder(this, CHANNEL)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(this)
            }
            val open = PendingIntent.getActivity(
                this,
                0,
                Intent(this, MainActivity::class.java),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            // The drop-down card carries its own way out, so the tunnel can be
            // lowered without opening the app.
            val stop = PendingIntent.getService(
                this,
                1,
                Intent(this, YamabikoVpnService::class.java)
                    .setAction(ACTION_STOP)
                    .putExtra(EXTRA_STOP, true),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            val n = builder
                .setSmallIcon(android.R.drawable.ic_lock_lock)
                .setContentTitle("Marmot")
                .setContentText("隧道运行中")
                .setContentIntent(open)
                .addAction(android.R.drawable.ic_menu_close_clear_cancel, "断开", stop)
                .setOngoing(true)
                .build()
            if (Build.VERSION.SDK_INT >= 34) {
                startForeground(NOTIF_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
            } else {
                startForeground(NOTIF_ID, n)
            }
        } catch (_: Throwable) {
        }
    }

    companion object {
        private const val TAG = "YamabikoVpn"
        private const val CHANNEL = "yamabiko_vpn"
        private const val NOTIF_ID = 31980
        const val EXTRA_CONFIG = "config"
        const val EXTRA_STOP = "stop"
        const val ACTION_STOP = "dev.yamabiko.yamabiko_trial.action.STOP"
        const val EXTRA_PERAPP_MODE = "perAppMode"
        const val EXTRA_PERAPP = "perApp"
        private const val V6_ADDR = "fd79:616d:6162::2"

        val isUp: Boolean get() = VpnSession.established

        /** "1" while the tunnel was lowered by the stop action (notification). */
        const val PROP_USER_STOP = "yamabiko.vpn.userstop"

        /** The last teardown's native stop; a new start waits it out (shared across instances). */
        @Volatile private var teardown: Thread? = null
    }
}
