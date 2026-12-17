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

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP_ALL -> {
                runCatching { PhoneControl.peek()?.stopTask("wake_notification_stop") }
                WakeOverlayBar.hide(this)
                WakeWordPlugin.emitControl("stopAll")
                setExpectedEnabled(this, false)
                stopCapture()
                stopForegroundCompat()
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_PAUSE_CAPTURE -> {
                stopCapture()
                refreshNotification("KODA · Active voice session")
                return START_STICKY
            }
            ACTION_RESUME_CAPTURE -> {
                promoteForegroundSafe()
                startCapture()
                refreshNotification("Listening for \"Hi Koda\"")
                return START_STICKY
            }
            else -> {
                if (!hasMicPermission(this)) {
                    stopSelf()
                    return START_NOT_STICKY
                }
                if (!promoteForegroundSafe()) {
                    stopSelf()
                    return START_NOT_STICKY
                }
                running = this
                setExpectedEnabled(this, true)
                acquireWakeLock()
                // Ensure the shared Dart engine is alive even when the UI Activity is closed.
                runCatching { DshFlutterEngine.getOrCreate(applicationContext) }
                startCapture()
                WakeWordPlugin.emitStatus()
                return START_STICKY
            }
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

    private fun promoteForegroundSafe(): Boolean = try {
        val notification = buildNotification("Listening for \"Hi Koda\"")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        true
    } catch (e: RuntimeException) {
        Log.w(TAG, "Failed to promote WakeWordService to foreground", e)
        false
    }

    private fun startCapture() {
        if (capturing.get()) return
        if (!hasMicPermission(this)) return
        val minBuf = AudioRecord.getMinBufferSize(
            SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
        )
        if (minBuf <= 0) return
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
            candidate?.release()
        }
        if (rec == null) {
            Log.w(TAG, "AudioRecord could not initialize for wake word")
            return
        }
        recorder = rec
        capturing.set(true)
        worker = Thread({
            android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_AUDIO)
            val frame = ByteArray(FRAME_BYTES)
            runCatching { rec.startRecording() }.onFailure {
                capturing.set(false)
                return@Thread
            }
            while (capturing.get() && running === this) {
                var offset = 0
                while (offset < FRAME_BYTES && capturing.get()) {
                    val read = rec.read(frame, offset, FRAME_BYTES - offset)
                    if (read <= 0) break
                    offset += read
                }
                if (offset == FRAME_BYTES) {
                    val copy = frame.copyOf()
                    appendPreRoll(copy)
                    WakeWordPlugin.emitPcm(copy)
                }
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
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.notify(NOTIFICATION_ID, buildNotification(status))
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
            setExpectedEnabled(app, true)
            val intent = Intent(app, WakeWordService::class.java).setAction(ACTION_START)
            return runCatching {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) app.startForegroundService(intent)
                else app.startService(intent)
                true
            }.getOrDefault(false)
        }

        fun stop(context: Context) {
            val app = context.applicationContext
            setExpectedEnabled(app, false)
            WakeOverlayBar.hide(app)
            app.stopService(Intent(app, WakeWordService::class.java))
        }

        fun pauseCapture(context: Context) {
            if (!isRunning) return
            val app = context.applicationContext
            app.startService(Intent(app, WakeWordService::class.java).setAction(ACTION_PAUSE_CAPTURE))
        }

        fun resumeCapture(context: Context) {
            if (!isExpectedEnabled(context) || !hasMicPermission(context)) return
            val app = context.applicationContext
            runCatching {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    app.startForegroundService(Intent(app, WakeWordService::class.java).setAction(ACTION_RESUME_CAPTURE))
                } else {
                    app.startService(Intent(app, WakeWordService::class.java).setAction(ACTION_RESUME_CAPTURE))
                }
            }
        }
    }
}
