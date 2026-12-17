package io.github.ccch1mneyyy.dsh_app.voice

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.util.Log
import androidx.core.content.ContextCompat
import io.github.ccch1mneyyy.dsh_app.DshFlutterEngine
import io.github.ccch1mneyyy.dsh_app.MainActivity
import io.github.ccch1mneyyy.dsh_app.R
import io.github.ccch1mneyyy.dsh_app.diagnostics.CrashLog
import io.github.ccch1mneyyy.dsh_app.phone.PhoneControl
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Always-on offline "Hi Koda" wake-word listener foreground service.
 * Keeps running when KODA is closed, switched away from, or swiped from Recents
 * (`android:stopWithTask="false"`). Captures 16 kHz mono PCM16 frames locally and
 * emits them to the Dart sherpa-onnx KeywordSpotter isolate; no audio leaves the
 * device prior to wake detection.
 */
class WakeWordService : Service() {
    private var recorder: AudioRecord? = null
    private var worker: Thread? = null
    private val capturing = AtomicBoolean(false)
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        CrashLog.install(this)
        super.onCreate()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        return try {
            when (intent?.action) {
                ACTION_STOP_ALL -> {
                    runCatching { PhoneControl.peek()?.stopTask("wake_notification_stop") }
                    WakeOverlayBar.hide(this)
                    WakeWordPlugin.emitControl("stopAll")
                    setExpectedEnabled(this, false)
                    stopCapture()
                    stopForegroundCompat()
                    stopSelf()
                    START_NOT_STICKY
                }
                ACTION_PAUSE_CAPTURE -> {
                    stopCapture()
                    refreshNotification("KODA · Active voice session")
                    START_STICKY
                }
                ACTION_RESUME_CAPTURE -> {
                    if (!promoteForegroundSafe()) {
                        WakeWordPlugin.emitError("Foreground microphone service failed to resume.")
                        stopSelf()
                        return START_NOT_STICKY
                    }
                    startCapture()
                    refreshNotification("Listening for \"Hi Koda\"")
                    START_STICKY
                }
                else -> {
                    if (!hasMicPermission(this)) {
                        WakeWordPlugin.emitError("Microphone permission is required for Hi Koda wake word.")
                        stopSelf()
                        return START_NOT_STICKY
                    }
                    if (!promoteForegroundSafe()) {
                        setExpectedEnabled(this, false)
                        WakeWordPlugin.emitError("Could not start foreground microphone service. Check notifications & battery permissions.")
                        stopSelf()
                        return START_NOT_STICKY
                    }
                    running = this
                    setExpectedEnabled(this, true)
                    acquireWakeLock()
                    // Ensure the shared Dart engine is alive even when the UI Activity is closed.
                    runCatching { DshFlutterEngine.getOrCreate(applicationContext) }
                        .onFailure { CrashLog.record(this, "WakeWordService", "DshFlutterEngine.getOrCreate failed", it) }
                    startCapture()
                    WakeWordPlugin.emitStatus()
                    START_STICKY
                }
            }
        } catch (t: Throwable) {
            CrashLog.record(this, "WakeWordService", "Unhandled exception in onStartCommand", t)
            setExpectedEnabled(this, false)
            WakeWordPlugin.emitError("Wake word service error: ${t.message ?: t.javaClass.simpleName}")
            runCatching { stopCapture() }
            runCatching { stopSelf() }
            START_NOT_STICKY
        }
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        // Deliberately keep listening when KODA is swiped from Recents.
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        stopCapture()
        releaseWakeLock()
        if (running === this) running = null
        WakeWordPlugin.emitStatus()
        super.onDestroy()
    }

    private fun promoteForegroundSafe(): Boolean {
        val notification = runCatching { buildNotification("Listening for \"Hi Koda\"") }.getOrElse {
            CrashLog.record(this, "WakeWordService", "buildNotification failed", it)
            return false
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
                return true
            } catch (t: Throwable) {
                CrashLog.record(this, "WakeWordService", "startForeground(MICROPHONE) failed; trying fallback", t)
            }
        }
        return try {
            startForeground(NOTIFICATION_ID, notification)
            true
        } catch (t: Throwable) {
            CrashLog.record(this, "WakeWordService", "startForeground fallback failed", t)
            false
        }
    }

    private fun startCapture() {
        if (capturing.get()) return
        if (!hasMicPermission(this)) return
        val minBuf = runCatching {
            AudioRecord.getMinBufferSize(
                SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
            )
        }.getOrDefault(-1)
        if (minBuf <= 0) {
            CrashLog.record(this, "WakeWordService", "AudioRecord.getMinBufferSize returned $minBuf", null)
            WakeWordPlugin.emitError("Audio input unavailable on this device (buffer size $minBuf).")
            return
        }
        val bufBytes = maxOf(minBuf, FRAME_BYTES * 8)
        val sources = listOf(MediaRecorder.AudioSource.VOICE_RECOGNITION, MediaRecorder.AudioSource.MIC)
        var rec: AudioRecord? = null
        for (src in sources) {
            val candidate = runCatching {
                AudioRecord(src, SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, bufBytes)
            }.getOrNull()
            if (candidate != null && candidate.state == AudioRecord.STATE_INITIALIZED) {
                rec = candidate
                break
            }
            runCatching { candidate?.release() }
        }
        if (rec == null) {
            Log.w(TAG, "AudioRecord could not initialize for wake word")
            CrashLog.record(this, "WakeWordService", "AudioRecord initialization failed for VOICE_RECOGNITION and MIC", null)
            WakeWordPlugin.emitError("Could not open microphone for wake word (mic may be busy).")
            return
        }
        recorder = rec
        capturing.set(true)
        worker = Thread({
            try {
                android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_AUDIO)
                val frame = ByteArray(FRAME_BYTES)
                runCatching { rec.startRecording() }.onFailure { err ->
                    CrashLog.record(this, "WakeWordService", "AudioRecord.startRecording failed", err)
                    WakeWordPlugin.emitError("Microphone start failed: ${err.message ?: err.javaClass.simpleName}")
                    capturing.set(false)
                    return@Thread
                }
                while (capturing.get() && running === this) {
                    var offset = 0
                    while (offset < FRAME_BYTES && capturing.get()) {
                        val read = runCatching { rec.read(frame, offset, FRAME_BYTES - offset) }.getOrDefault(-1)
                        if (read <= 0) break
                        offset += read
                    }
                    if (offset == FRAME_BYTES) {
                        val copy = frame.copyOf()
                        appendPreRoll(copy)
                        WakeWordPlugin.emitPcm(copy)
                    }
                }
            } catch (t: Throwable) {
                CrashLog.record(this, "WakeWordService", "Wake PCM worker crashed", t)
                capturing.set(false)
                WakeWordPlugin.emitError("Wake audio stream failed: ${t.message ?: t.javaClass.simpleName}")
            }
        }, "koda-wake-pcm").apply {
            isDaemon = true
            start()
        }
    }

    private fun stopCapture() {
        capturing.set(false)
        val rec = recorder
        recorder = null
        if (rec != null) {
            runCatching { rec.stop() }
            runCatching { rec.release() }
        }
        worker = null
    }

    private fun acquireWakeLock() {
        if (wakeLock?.isHeld == true) return
        runCatching {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "$packageName:wake-word").apply {
                setReferenceCounted(false)
                acquire()
            }
        }
    }

    private fun releaseWakeLock() {
        wakeLock?.let { if (it.isHeld) runCatching { it.release() } }
        wakeLock = null
    }

    private fun stopForegroundCompat() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) stopForeground(STOP_FOREGROUND_REMOVE)
        else @Suppress("DEPRECATION") stopForeground(true)
    }

    private fun refreshNotification(status: String) {
        runCatching {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.notify(NOTIFICATION_ID, buildNotification(status))
        }
    }

    private fun buildNotification(status: String): Notification {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            nm.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID,
                    "Hi Koda Wake Word",
                    NotificationManager.IMPORTANCE_LOW,
                ).apply {
                    description = "On-device offline wake-word listening for Hi Koda"
                    setShowBadge(false)
                },
            )
        }
        val open = PendingIntent.getActivity(
            this,
            NOTIFICATION_ID,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val stopIntent = PendingIntent.getService(
            this,
            NOTIFICATION_ID + 1,
            Intent(this, WakeWordService::class.java).setAction(ACTION_STOP_ALL),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION") Notification.Builder(this)
        }
        return builder
            .setSmallIcon(R.drawable.ic_stat_dsh)
            .setContentTitle("KODA Voice Assistant")
            .setContentText(status)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(open)
            .addAction(Notification.Action.Builder(null, "Stop", stopIntent).build())
            .build()
    }

    /** Restarts wake-word listening after package update or boot when enabled. */
    class BootReceiver : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val flutterPrefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            if (flutterPrefs.getBoolean("flutter.koda_wake_auto_disabled", false) ||
                flutterPrefs.getBoolean("flutter.koda_wake_starting_guard", false)) {
                setExpectedEnabled(context, false)
                return
            }
            if (!isExpectedEnabled(context) || !hasMicPermission(context)) return
            runCatching { start(context) }
        }
    }

    companion object {
        private const val TAG = "KodaWakeWord"
        private const val CHANNEL_ID = "koda-wake-word"
        private const val NOTIFICATION_ID = 3190
        private const val SAMPLE_RATE = 16000
        private const val FRAME_BYTES = 640 // 20ms @ 16kHz mono PCM16
        private const val PRE_ROLL_MAX_FRAMES = 125 // 2.5 seconds
        private const val PREFS = "koda_wake_prefs"
        private const val KEY_EXPECTED = "wake_expected_enabled"

        const val ACTION_START = "com.koda.agent.WAKE_START"
        const val ACTION_STOP_ALL = "com.koda.agent.WAKE_STOP_ALL"
        const val ACTION_PAUSE_CAPTURE = "com.koda.agent.WAKE_PAUSE"
        const val ACTION_RESUME_CAPTURE = "com.koda.agent.WAKE_RESUME"

        @Volatile var running: WakeWordService? = null
            private set

        val isRunning: Boolean get() = running != null

        private val preRollLock = Any()
        private val preRoll = ArrayDeque<ByteArray>(PRE_ROLL_MAX_FRAMES)

        private fun appendPreRoll(frame: ByteArray) {
            synchronized(preRollLock) {
                if (preRoll.size >= PRE_ROLL_MAX_FRAMES) preRoll.removeFirst()
                preRoll.addLast(frame)
            }
        }

        fun consumePreRoll(): ByteArray {
            synchronized(preRollLock) {
                if (preRoll.isEmpty()) return ByteArray(0)
                val total = preRoll.sumOf { it.size }
                val out = ByteArray(total)
                var pos = 0
                for (f in preRoll) {
                    System.arraycopy(f, 0, out, pos, f.size)
                    pos += f.size
                }
                preRoll.clear()
                return out
            }
        }

        fun hasMicPermission(context: Context): Boolean =
            ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

        fun isExpectedEnabled(context: Context): Boolean =
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(KEY_EXPECTED, false)

        fun setExpectedEnabled(context: Context, enabled: Boolean) {
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean(KEY_EXPECTED, enabled).apply()
        }

        fun start(context: Context): Boolean {
            val app = context.applicationContext
            if (!hasMicPermission(app)) return false
            val intent = Intent(app, WakeWordService::class.java).setAction(ACTION_START)
            val started = runCatching {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !MainActivity.inForeground) {
                    app.startForegroundService(intent)
                } else {
                    app.startService(intent)
                }
                true
            }.getOrElse { err ->
                CrashLog.record(app, "WakeWordService", "WakeWordService.start failed", err)
                false
            }
            if (started) setExpectedEnabled(app, true)
            return started
        }

        fun stop(context: Context) {
            val app = context.applicationContext
            setExpectedEnabled(app, false)
            WakeOverlayBar.hide(app)
            runCatching { app.stopService(Intent(app, WakeWordService::class.java)) }
        }

        fun pauseCapture(context: Context) {
            if (!isRunning) return
            val app = context.applicationContext
            runCatching { app.startService(Intent(app, WakeWordService::class.java).setAction(ACTION_PAUSE_CAPTURE)) }
        }

        fun resumeCapture(context: Context) {
            if (!isExpectedEnabled(context) || !hasMicPermission(context)) return
            val app = context.applicationContext
            runCatching {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !MainActivity.inForeground) {
                    app.startForegroundService(Intent(app, WakeWordService::class.java).setAction(ACTION_RESUME_CAPTURE))
                } else {
                    app.startService(Intent(app, WakeWordService::class.java).setAction(ACTION_RESUME_CAPTURE))
                }
            }
        }
    }
}
