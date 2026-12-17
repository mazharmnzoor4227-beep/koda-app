package io.github.ccch1mneyyy.dsh_app.voice

import android.content.Context
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.TextView
import io.github.ccch1mneyyy.dsh_app.phone.PhoneControl
import io.github.ccch1mneyyy.dsh_app.phone.a11y.PhoneA11yService

/**
 * Slim floating Skydive live bar shown over any app while KODA is listening
 * after "Hi Koda" or actively controlling the phone. Includes a visible Stop button.
 */
object WakeOverlayBar {
    private val main = Handler(Looper.getMainLooper())
    private var wm: WindowManager? = null
    private var root: LinearLayout? = null
    private var statusView: TextView? = null
    private var detailView: TextView? = null
    private var dotView: View? = null
    private var onStopRequested: (() -> Unit)? = null

    fun setStopListener(listener: (() -> Unit)?) {
        onStopRequested = listener
    }

    fun show(context: Context, status: String, detail: String = "", controlling: Boolean = false) {
        val app = context.applicationContext
        main.post {
            val a11y = PhoneA11yService.instance
            val canA11yOverlay = a11y != null
            val canAppOverlay = Settings.canDrawOverlays(app)
            if (!canA11yOverlay && !canAppOverlay) return@post

            val existing = root
            if (existing != null) {
                updateText(status, detail, controlling)
                return@post
            }

            val hostCtx = if (canA11yOverlay) a11y!!.overlayWindowContext() else app
            val manager = (hostCtx.getSystemService(Context.WINDOW_SERVICE) as? WindowManager)
                ?: (app.getSystemService(Context.WINDOW_SERVICE) as WindowManager)
            wm = manager

            val dp = app.resources.displayMetrics.density
            val container = LinearLayout(hostCtx).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding((14 * dp).toInt(), (9 * dp).toInt(), (10 * dp).toInt(), (9 * dp).toInt())
                background = GradientDrawable().apply {
                    setColor(Color.parseColor("#EC11151E"))
                    cornerRadius = 999f * dp
                    setStroke((1 * dp).toInt(), Color.parseColor("#33FFFFFF"))
                }
                elevation = 10f * dp
            }

            val dot = View(hostCtx).apply {
                val sz = (10 * dp).toInt()
                layoutParams = LinearLayout.LayoutParams(sz, sz).apply {
                    marginEnd = (10 * dp).toInt()
                }
                background = GradientDrawable().apply {
                    shape = GradientDrawable.OVAL
                    setColor(Color.parseColor(if (controlling) "#22C55E" else "#60A5FA"))
                }
            }
            dotView = dot

            val textCol = LinearLayout(hostCtx).apply {
                orientation = LinearLayout.VERTICAL
                layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
            }
            val title = TextView(hostCtx).apply {
                setTextColor(Color.WHITE)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
                text = status
            }
            val sub = TextView(hostCtx).apply {
                setTextColor(Color.parseColor("#B3FFFFFF"))
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f)
                maxLines = 1
                ellipsize = TextUtils.TruncateAt.END
                text = detail
                visibility = if (detail.isBlank()) View.GONE else View.VISIBLE
            }
            statusView = title
            detailView = sub
            textCol.addView(title)
            textCol.addView(sub)

            val stopBtn = TextView(hostCtx).apply {
                text = "Stop"
                setTextColor(Color.WHITE)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
                setPadding((12 * dp).toInt(), (6 * dp).toInt(), (12 * dp).toInt(), (6 * dp).toInt())
                background = GradientDrawable().apply {
                    setColor(Color.parseColor("#DC2626"))
                    cornerRadius = 999f * dp
                }
                setOnClickListener {
                    runCatching { PhoneControl.peek()?.stopTask("user_stop_pill") }
                    onStopRequested?.invoke()
                    hide(app)
                }
            }

            container.addView(dot)
            container.addView(textCol)
            container.addView(stopBtn)

            val type = when {
                canA11yOverlay -> WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.O -> WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
                else -> @Suppress("DEPRECATION") WindowManager.LayoutParams.TYPE_PHONE
            }
            val params = WindowManager.LayoutParams(
                (app.resources.displayMetrics.widthPixels * 0.88f).toInt().coerceAtMost((380 * dp).toInt()),
                WindowManager.LayoutParams.WRAP_CONTENT,
                type,
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                    WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
                PixelFormat.TRANSLUCENT,
            ).apply {
                gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL
                y = (42 * dp).toInt()
            }

            runCatching {
                manager.addView(container, params)
                root = container
            }
        }
    }

    private fun updateText(status: String, detail: String, controlling: Boolean) {
        statusView?.text = status
        detailView?.apply {
            text = detail
            visibility = if (detail.isBlank()) View.GONE else View.VISIBLE
        }
        (dotView?.background as? GradientDrawable)?.setColor(
            Color.parseColor(if (controlling) "#22C55E" else "#60A5FA"),
        )
    }

    fun hide(context: Context? = null) {
        main.post {
            val view = root ?: return@post
            root = null
            statusView = null
            detailView = null
            dotView = null
            runCatching { wm?.removeViewImmediate(view) }
            wm = null
        }
    }
}
