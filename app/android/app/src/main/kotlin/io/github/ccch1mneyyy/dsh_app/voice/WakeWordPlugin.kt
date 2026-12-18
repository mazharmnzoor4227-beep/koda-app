package io.github.ccch1mneyyy.dsh_app.voice

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.github.ccch1mneyyy.dsh_app.phone.PhoneControl
import io.github.ccch1mneyyy.dsh_app.phone.a11y.PhoneA11yService
import rikka.shizuku.Shizuku

/**
 * Bridge for the offline "Hi Koda" wake-word service
 * and live phone-control readiness checks (never hardcoded or faked).
 */
class WakeWordPlugin : FlutterPlugin, MethodChannel.MethodCallHandler, EventChannel.StreamHandler {
    private lateinit var appContext: Context
    private lateinit var methods: MethodChannel
    private lateinit var events: EventChannel

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        instance = this
        methods = MethodChannel(binding.binaryMessenger, "dsh/wake_word").also { it.setMethodCallHandler(this) }
        events = EventChannel(binding.binaryMessenger, "dsh/wake_word/events").also { it.setStreamHandler(this) }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        if (instance === this) instance = null
        methods.setMethodCallHandler(null)
        events.setStreamHandler(null)
        sink = null
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        sink = events
        emitStatus()
    }

    override fun onCancel(arguments: Any?) {
        sink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "status" -> result.success(currentStatus())
            "startService" -> {
                val ok = WakeWordService.start(appContext)
                result.success(mapOf("ok" to ok, "status" to currentStatus()))
            }
            "stopService" -> {
                WakeWordService.stop(appContext)
                result.success(currentStatus())
            }
            "pauseCapture" -> {
                WakeWordService.pauseCapture(appContext)
                result.success(true)
            }
            "resumeCapture" -> {
                WakeWordService.resumeCapture(appContext)
                result.success(true)
            }
            "consumePreRoll" -> result.success(WakeWordService.consumePreRoll())
            "openAccessibilitySettings" -> result.success(openAccessibilitySettings())
            "openOverlaySettings" -> result.success(openOverlaySettings())
            "requestBatteryOptimization" -> result.success(requestBatteryOptimization())
            "openAutostartSettings" -> result.success(openAutostartSettings())
            "openSettingsAppTest" -> result.success(openSettingsApp())
            else -> result.notImplemented()
        }
    }

    private fun currentStatus(): Map<String, Any?> {
        val pm = appContext.getSystemService(Context.POWER_SERVICE) as? PowerManager
        val batteryExempt = runCatching { pm?.isIgnoringBatteryOptimizations(appContext.packageName) == true }.getOrDefault(false)
        val overlayGranted = runCatching { Settings.canDrawOverlays(appContext) }.getOrDefault(false)
        val shizukuGranted = runCatching {
            Shizuku.pingBinder() && Shizuku.checkSelfPermission() == android.content.pm.PackageManager.PERMISSION_GRANTED
        }.getOrDefault(false)
        return mapOf(
            "running" to WakeWordService.isRunning,
            "expectedEnabled" to WakeWordService.isExpectedEnabled(appContext),
            "micPermission" to WakeWordService.hasMicPermission(appContext),
            "phoneControlEnabled" to (PhoneControl.peek()?.isEnabled() == true),
            "accessibilityEnabled" to PhoneA11yService.isEnabled(appContext),
            "accessibilityConnected" to PhoneA11yService.isConnected(),
            "overlayPermission" to overlayGranted,
            "shizukuGranted" to shizukuGranted,
            "batteryExempt" to batteryExempt,
            "manufacturer" to (Build.MANUFACTURER ?: ""),
            "brand" to (Build.BRAND ?: ""),
            "model" to (Build.MODEL ?: ""),
        )
    }

    private fun openAccessibilitySettings(): Boolean {
        val control = PhoneControl.peek()
        if (control != null) {
            if (runCatching { appContext.startActivity(control.accessibilitySettingsIntent()); true }.getOrDefault(false)) {
                return true
            }
        }
        val fallback = Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return runCatching { appContext.startActivity(fallback); true }.getOrDefault(false)
    }

    private fun openOverlaySettings(): Boolean {
        val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:${appContext.packageName}"))
        } else {
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${appContext.packageName}"))
        }.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return runCatching { appContext.startActivity(intent); true }.getOrDefault(false)
    }

    private fun requestBatteryOptimization(): Boolean {
        val intent = Intent(
            Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
            Uri.parse("package:${appContext.packageName}"),
        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (runCatching { appContext.startActivity(intent); true }.getOrDefault(false)) return true
        val fallback = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return runCatching { appContext.startActivity(fallback); true }.getOrDefault(false)
    }

    private fun openAutostartSettings(): Boolean {
        val candidates = listOf(
            // Infinix / Tecno / Itel (Transsion XOS / HiOS)
            ComponentName("com.transsion.phonemaster", "com.cyin.himgr.autostart.AutoStartActivity"),
            ComponentName("com.transsion.phonemaster", "com.transsion.phonemaster.autostart.AutoStartActivity"),
            // Xiaomi / Redmi / POCO
            ComponentName("com.miui.securitycenter", "com.miui.permcenter.autostart.AutoStartManagementActivity"),
            // ColorOS / Realme / OPPO
            ComponentName("com.coloros.safecenter", "com.coloros.safecenter.permission.startup.StartupAppListActivity"),
            ComponentName("com.oplus.safecenter", "com.oplus.safecenter.permission.startup.StartupAppListActivity"),
            // Vivo
            ComponentName("com.iqoo.secure", "com.iqoo.secure.ui.phoneoptimize.BgStartUpManager"),
        )
        for (c in candidates) {
            val intent = Intent().setComponent(c).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            if (runCatching { appContext.startActivity(intent); true }.getOrDefault(false)) return true
        }
        val appDetails = Intent(
            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
            Uri.parse("package:${appContext.packageName}"),
        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return runCatching { appContext.startActivity(appDetails); true }.getOrDefault(false)
    }

    private fun openSettingsApp(): Boolean {
        val intent = Intent(Settings.ACTION_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return runCatching { appContext.startActivity(intent); true }.getOrDefault(false)
    }

    companion object {
        private val main = Handler(Looper.getMainLooper())
        @Volatile private var instance: WakeWordPlugin? = null
        @Volatile private var sink: EventChannel.EventSink? = null

        fun emitPcm(bytes: ByteArray) {
            val target = sink ?: return
            main.post {
                runCatching {
                    target.success(mapOf("type" to "pcm", "bytes" to bytes))
                }
            }
        }

        fun emitControl(action: String) {
            val target = sink ?: return
            main.post {
                runCatching {
                    target.success(mapOf("type" to "control", "action" to action))
                }
            }
        }

        fun emitError(message: String) {
            val target = sink ?: return
            main.post {
                runCatching {
                    target.success(mapOf("type" to "error", "message" to message))
                }
            }
        }

        fun emitStatus() {
            val plugin = instance ?: return
            val target = sink ?: return
            val status = plugin.currentStatus()
            main.post {
                runCatching {
                    target.success(mapOf("type" to "status", "status" to status))
                }
            }
        }
    }
}
