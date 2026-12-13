package app.nearwire.nearwire

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel

internal object NearwireRuntime {
    private var flutterEngine: FlutterEngine? = null
    var attached = false
    var visible = false

    fun engine(context: Context): FlutterEngine = flutterEngine ?: FlutterEngine(context.applicationContext).also {
        flutterEngine = it
        it.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
    }

    fun bindDetached(context: Context, engine: FlutterEngine) {
        val messenger = engine.dartExecutor.binaryMessenger
        MethodChannel(messenger, "nearwire/storage").setMethodCallHandler { call, result ->
            when (call.method) {
                "deviceName" -> result.success(Build.MODEL)
                "keepAwake" -> result.success(null)
                "receiveFolder", "receiveTarget", "receiveChildren", "receiveSubfolder", "receiveFile" ->
                    AndroidReceiveFolder.handle(context, call, result)
                "openRead", "read", "closeRead" -> NativeFileStreams.work(result) {
                    NativeFileStreams.read(context, call)
                }
                else -> result.error("foreground", "Open Nearwire to choose files or folders.", null)
            }
        }
        MethodChannel(messenger, "nearwire/runtime").setMethodCallHandler { call, result ->
            when (call.method) {
                "background" -> result.success(ReceiveService.active)
                "notify" -> {
                    (call.arguments as? String)?.let { ReceiveService.notifyRequest(context, it) }
                    result.success(null)
                }
                "discovery" -> {
                    ReceiveService.setDiscovery(call.arguments == true)
                    result.success(null)
                }
                "busy" -> {
                    ReceiveService.setBusy(call.arguments == true)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun backgroundStopped() {
        flutterEngine?.let {
            MethodChannel(it.dartExecutor.binaryMessenger, "nearwire/runtime")
                .invokeMethod("backgroundStopped", null)
        }
    }

    fun releaseIfIdle() {
        if (attached || ReceiveService.active) return
        flutterEngine?.let {
            flutterEngine = null
            it.destroy()
            NativeFileStreams.clear()
        }
    }
}

class ReceiveService : Service() {
    private var discoveryLock: WifiManager.MulticastLock? = null
    private var cpuLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == STOP) {
            stopSelf()
            return START_NOT_STICKY
        }
        registerChannels(this)
        val download = notification(this, RECEIVE_CHANNEL, "Nearwire is running", "Tap to open file sharing.")
            .addAction(R.mipmap.ic_launcher, "Stop", PendingIntent.getService(
                this, 31, Intent(this, ReceiveService::class.java).setAction(STOP),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            ))
            .setOngoing(true)
            .build()
        if (Build.VERSION.SDK_INT >= 29) {
            startForeground(SERVICE_ID, download, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
        } else {
            startForeground(SERVICE_ID, download)
        }
        instance = this
        active = true
        updateDiscovery()
        updateBusy()
        return START_NOT_STICKY
    }

    private fun updateDiscovery() {
        if (discovery && discoveryLock == null) {
            val wifi = applicationContext.getSystemService(WifiManager::class.java)
            discoveryLock = wifi?.createMulticastLock("nearwire:discovery")?.apply {
                setReferenceCounted(false)
                acquire()
            }
        } else if (!discovery) {
            discoveryLock?.release()
            discoveryLock = null
        }
    }

    private fun updateBusy() {
        if (busy && cpuLock?.isHeld != true) {
            cpuLock = getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "nearwire:transfer").apply {
                    setReferenceCounted(false)
                    acquire(10 * 60 * 1000L)
                }
        } else if (!busy) {
            cpuLock?.takeIf { it.isHeld }?.release()
            cpuLock = null
        }
    }

    override fun onDestroy() {
        discoveryLock?.release()
        cpuLock?.takeIf { it.isHeld }?.release()
        discoveryLock = null
        cpuLock = null
        active = false
        instance = null
        NearwireRuntime.backgroundStopped()
        getSystemService(NotificationManager::class.java).cancel(REQUEST_ID)
        NearwireRuntime.releaseIfIdle()
        super.onDestroy()
    }

    companion object {
        private const val STOP = "app.nearwire.STOP"
        private const val SERVICE_ID = 4721
        private const val REQUEST_ID = 4722
        private const val RECEIVE_CHANNEL = "nearwire-background"
        private const val REQUEST_CHANNEL = "nearwire-requests"
        private var instance: ReceiveService? = null
        private var discovery = false
        private var busy = false
        var active = false
            private set

        fun setDiscovery(enabled: Boolean) {
            discovery = enabled
            instance?.updateDiscovery()
        }

        fun setBusy(value: Boolean) {
            busy = value
            instance?.updateBusy()
        }

        fun clearRequest(context: Context) {
            context.getSystemService(NotificationManager::class.java).cancel(REQUEST_ID)
        }

        fun notifyRequest(context: Context, message: String) {
            if (!active || NearwireRuntime.visible) return
            registerChannels(context)
            val request = notification(context, REQUEST_CHANNEL, "Nearwire request", message)
                .setAutoCancel(true)
                .build()
            context.getSystemService(NotificationManager::class.java).notify(REQUEST_ID, request)
        }

        private fun registerChannels(context: Context) {
            if (Build.VERSION.SDK_INT < 26) return
            val manager = context.getSystemService(NotificationManager::class.java)
            manager.createNotificationChannel(
                NotificationChannel(RECEIVE_CHANNEL, "Background sharing", NotificationManager.IMPORTANCE_LOW)
            )
            manager.createNotificationChannel(
                NotificationChannel(REQUEST_CHANNEL, "Pairing and file requests", NotificationManager.IMPORTANCE_DEFAULT)
            )
        }

        private fun notification(context: Context, channel: String, title: String, body: String): Notification.Builder {
            val open = PendingIntent.getActivity(
                context, 30, Intent(context, MainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            @Suppress("DEPRECATION")
            val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(context, channel)
                else Notification.Builder(context)
            return builder.setSmallIcon(android.R.drawable.stat_sys_download)
                .setContentTitle(title).setContentText(body).setContentIntent(open)
        }
    }
}
