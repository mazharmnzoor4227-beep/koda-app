package io.github.ccch1mneyyy.dsh_app.diagnostics

import android.content.Context
import android.content.Intent
import android.os.Build
import android.util.Log
import io.github.ccch1mneyyy.dsh_app.runtime.CrashClassifier
import io.github.ccch1mneyyy.dsh_app.voice.WakeWordService
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Persistent crash & fatal-error log (`filesDir/koda_crash.log`) with a
 * wake-word crash-loop circuit breaker. Never throws during crash capture.
 */
object CrashLog {
    private const val FILE_NAME = "koda_crash.log"
    private const val MAX_BYTES = 192 * 1024L
    private const val KEEP_BYTES = 128 * 1024
    private const val FLUTTER_PREFS = "FlutterSharedPreferences"
    private const val WAKE_PREFS = "koda_wake_prefs"
    private const val KEY_EXPECTED = "wake_expected_enabled"
    private const val KEY_FLUTTER_WAKE_ENABLED = "flutter.koda_wake_word_enabled"
    private const val KEY_FLUTTER_WAKE_GUARD = "flutter.koda_wake_starting_guard"
    private const val KEY_FLUTTER_WAKE_AUTO_DISABLED = "flutter.koda_wake_auto_disabled"

    private val installed = AtomicBoolean(false)
    private val fileLock = Any()

    fun install(context: Context) {
        val app = context.applicationContext ?: context
        if (!installed.compareAndSet(false, true)) return
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, throwable ->
            runCatching {
                val stack = runCatching { Log.getStackTraceString(throwable) }.getOrDefault(throwable.toString())
                record(app, "UNCAUGHT[${thread.name}]", "${throwable.javaClass.simpleName}: ${throwable.message ?: ""}", stack)
                guardWakeWordOnCrash(app, stack)
            }
            if (previous != null) {
                previous.uncaughtException(thread, throwable)
            } else {
                android.os.Process.killProcess(android.os.Process.myPid())
            }
        }
    }

    private fun guardWakeWordOnCrash(app: Context, stack: String) {
        runCatching {
            val flutterPrefs = app.getSharedPreferences(FLUTTER_PREFS, Context.MODE_PRIVATE)
            val startingGuard = flutterPrefs.getBoolean(KEY_FLUTTER_WAKE_GUARD, false)
            val wakeServiceActive = WakeWordService.isRunning
            val wakeRelated = startingGuard || wakeServiceActive ||
                stack.contains("WakeWord", ignoreCase = true) ||
                stack.contains("sherpa", ignoreCase = true) ||
                stack.contains("AudioRecord", ignoreCase = true) ||
                stack.contains("FOREGROUND_SERVICE_TYPE_MICROPHONE", ignoreCase = true)
            if (wakeRelated) {
                flutterPrefs.edit()
                    .putBoolean(KEY_FLUTTER_WAKE_ENABLED, false)
                    .putBoolean(KEY_FLUTTER_WAKE_GUARD, false)
                    .putBoolean(KEY_FLUTTER_WAKE_AUTO_DISABLED, true)
                    .commit()
                app.getSharedPreferences(WAKE_PREFS, Context.MODE_PRIVATE)
                    .edit()
                    .putBoolean(KEY_EXPECTED, false)
                    .commit()
                record(app, "WAKE_GUARD", "Auto-disabled Hi Koda wake word to prevent crash loop.", null)
            }
        }
    }

    fun record(context: Context, tag: String, summary: String, stackOrThrow: Any? = null) {
        val app = context.applicationContext ?: context
        val ts = SimpleDateFormat("yyyy-MM-dd HH:mm:ss.SSS", Locale.US).format(Date())
        val rawDetail = when (stackOrThrow) {
            is Throwable -> Log.getStackTraceString(stackOrThrow)
            is String -> stackOrThrow
            null -> ""
            else -> stackOrThrow.toString()
        }
        val entry = buildString {
            append("=== ").append(ts).append(" [").append(tag).append("] ===\n")
            append("Device: ").append(Build.MANUFACTURER).append(' ').append(Build.MODEL)
                .append(" · Android ").append(Build.VERSION.RELEASE).append(" (SDK ").append(Build.VERSION.SDK_INT).append(")\n")
            append("Summary: ").append(redact(summary)).append('\n')
            if (rawDetail.isNotBlank()) {
                append(redact(rawDetail).trimEnd()).append('\n')
            }
            append('\n')
        }
        synchronized(fileLock) {
            runCatching {
                val file = File(app.filesDir, FILE_NAME)
                if (file.exists() && file.length() > MAX_BYTES) {
                    val bytes = file.readBytes()
                    val tail = if (bytes.size > KEEP_BYTES) bytes.copyOfRange(bytes.size - KEEP_BYTES, bytes.size) else bytes
                    file.writeBytes(tail)
                }
                file.appendText(entry, Charsets.UTF_8)
            }
        }
    }

    fun read(context: Context, maxChars: Int = 64_000): String {
        val app = context.applicationContext ?: context
        synchronized(fileLock) {
            val file = File(app.filesDir, FILE_NAME)
            if (!file.isFile) return ""
            val text = runCatching { file.readText(Charsets.UTF_8) }.getOrDefault("")
            if (text.length <= maxChars) return text
            return "... (earlier entries truncated)\n" + text.takeLast(maxChars)
        }
    }

    fun clear(context: Context): Boolean {
        val app = context.applicationContext ?: context
        synchronized(fileLock) {
            val file = File(app.filesDir, FILE_NAME)
            return !file.exists() || runCatching { file.delete() }.getOrDefault(false)
        }
    }

    fun shareText(context: Context, title: String, text: String): Boolean = runCatching {
        val sendIntent = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_SUBJECT, title)
            putExtra(Intent.EXTRA_TEXT, text.take(200_000))
        }
        val chooser = Intent.createChooser(sendIntent, title).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        context.startActivity(chooser)
        true
    }.getOrDefault(false)

    private fun redact(input: String): String {
        var s = CrashClassifier.redact(input)
        s = s.replace(Regex("AIza[0-9A-Za-z_-]{16,}"), "AIza<redacted>")
        s = s.replace(Regex("sk-[0-9A-Za-z_-]{12,}"), "sk-<redacted>")
        s = s.replace(Regex("gsk_[0-9A-Za-z_-]{12,}"), "gsk_<redacted>")
        return s
    }
}
