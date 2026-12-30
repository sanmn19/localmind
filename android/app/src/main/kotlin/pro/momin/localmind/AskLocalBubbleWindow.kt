package pro.momin.localmind

import android.content.Context
import android.graphics.Color
import android.graphics.Outline
import android.graphics.PixelFormat
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.ViewOutlineProvider
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.ImageView
import kotlin.math.abs

/**
 * The minimized form of the Ask Local card: a small app-icon bubble that
 * floats over everything. Tap = reopen the card (same engine, same live
 * exchange). Drag = move — and dragging reveals a bin target at the bottom
 * of the screen; dropping the bubble on the bin fully dismisses it (bubble
 * gone, foreground-service promotion released). Dropping anywhere else
 * parks the bubble at that spot.
 */
object AskLocalBubbleWindow {

    private const val TAG = "LocalMindAskLocal"
    private const val BUBBLE_DP = 52f
    private const val BIN_DP = 72f
    private const val EDGE_DP = 8f
    private const val TAP_SLOP_PX = 12f

    private val mainHandler = Handler(Looper.getMainLooper())
    private var windowManager: WindowManager? = null
    private var bubbleView: View? = null
    private var isShownValue = false

    private var binView: View? = null
    private var binShown = false
    private var binHovered = false

    val isShown: Boolean get() = isShownValue

    fun show(context: Context) {
        if (!android.provider.Settings.canDrawOverlays(context)) return
        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post { show(context) }
            return
        }
        if (isShownValue) return
        val app = context.applicationContext
        val wm = app.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        val density = app.resources.displayMetrics.density
        val size = (BUBBLE_DP * density).toInt()
        val edge = (EDGE_DP * density).toInt()

        val foreground = app.resources.getIdentifier(
            "ic_launcher_foreground", "mipmap", app.packageName
        )
        val icon = ImageView(app).apply {
            setImageResource(
                if (foreground != 0) foreground
                else app.resources.getIdentifier("ic_launcher", "mipmap", app.packageName)
            )
            scaleType = ImageView.ScaleType.FIT_CENTER
        }
        val view = FrameLayout(app).apply {
            clipToOutline = true
            background = android.graphics.drawable.GradientDrawable().apply {
                shape = android.graphics.drawable.GradientDrawable.OVAL
                setColor(Color.argb(235, 18, 18, 18))
            }
            outlineProvider = object : ViewOutlineProvider() {
                override fun getOutline(view: View, outline: Outline) {
                    outline.setOval(0, 0, view.width, view.height)
                }
            }
            addView(icon, FrameLayout.LayoutParams(
                size * 68 / 100, size * 68 / 100, Gravity.CENTER
            ))
        }

        val params = WindowManager.LayoutParams(
            size,
            size,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL
                or WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH
                or WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.END
            x = edge
            y = (BUBBLE_DP * density / 2).toInt()
        }

        var lastRawX = 0f
        var lastRawY = 0f
        var moved = false

        view.setOnTouchListener(object : View.OnTouchListener {
            override fun onTouch(v: View, event: MotionEvent): Boolean = when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    lastRawX = event.rawX
                    lastRawY = event.rawY
                    moved = false
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = event.rawX - lastRawX
                    val dy = event.rawY - lastRawY
                    lastRawX = event.rawX
                    lastRawY = event.rawY
                    if (!moved && abs(dx) + abs(dy) > TAP_SLOP_PX * 0.9) {
                        moved = true
                        Log.i(TAG, "bubble drag started; bin shown")
                        showBin(app)
                    }
                    if (moved) {
                        // END gravity: x grows leftward from the right
                        // edge — a rightward drag DECREASES x. Clamp both.
                        val metrics = app.resources.displayMetrics
                        params.x = (params.x - dx).toInt()
                            .coerceIn(0, (metrics.widthPixels - size).coerceAtLeast(0))
                        params.y = (params.y + dy).toInt()
                            .coerceIn(0, (metrics.heightPixels - size).coerceAtLeast(0))
                        try {
                            wm.updateViewLayout(view, params)
                        } catch (error: Exception) {
                            Log.w(TAG, "Bubble move failed: $error")
                        }
                        val cx = metrics.widthPixels - params.x - size / 2f
                        val cy = params.y + size / 2f
                        setBinHover(isOverBin(app, cx, cy))
                    }
                    true
                }
                MotionEvent.ACTION_UP -> {
                    val metrics = app.resources.displayMetrics
                    if (moved) {
                        val cx = metrics.widthPixels - params.x - size / 2f
                        val cy = params.y + size / 2f
                        // Hit-test BEFORE hideBin(): isOverBin() is false once
                        // the bin is hidden, so hiding first made every drop
                        // miss the delete target.
                        val overBin = isOverBin(app, cx, cy)
                        hideBin()
                        Log.i(
                            TAG,
                            "bubble drop: centre=($cx,$cy) binHover=$overBin"
                        )
                        if (overBin) {
                            v.performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
                            AskLocalOverlayWindow.dismissAll(app)
                        }
                    } else {
                        // Tap = reopen the card (same live engine).
                        AskLocalOverlayWindow.reopenFromBubble(app)
                    }
                    true
                }
                MotionEvent.ACTION_CANCEL -> {
                    hideBin()
                    true
                }
                else -> false
            }
        })

        try {
            wm.addView(view, params)
            windowManager = wm
            bubbleView = view
            isShownValue = true
            Log.i(TAG, "Ask Local bubble shown")
        } catch (error: Exception) {
            Log.w(TAG, "Bubble show failed: $error")
        }
    }

    /** The bin's GLOBAL center (gravity BOTTOM|CENTER, fixed y offset). */
    private fun binCenter(app: Context, binSize: Int): Pair<Float, Float> {
        val metrics = app.resources.displayMetrics
        val cx = metrics.widthPixels / 2f
        val cy = metrics.heightPixels - (BUBBLE_DP * metrics.density * 3f).toInt() -
            binSize / 2f
        return Pair(cx, cy)
    }

    private fun isOverBin(app: Context, bx: Float, by: Float): Boolean {
        if (!binShown) return false
        val binSize = (BIN_DP * app.resources.displayMetrics.density).toInt()
        val (cx, cy) = binCenter(app, binSize)
        val radius = binSize / 2f + (BUBBLE_DP * app.resources.displayMetrics.density) / 2f
        val ddx = bx - cx
        val ddy = by - cy
        return ddx * ddx + ddy * ddy <= radius * radius
    }

    private fun showBin(app: Context) {
        if (binShown) return
        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post { showBin(app) }
            return
        }
        val wm = app.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        val density = app.resources.displayMetrics.density
        val binSize = (BIN_DP * density).toInt()
        val (cx, cy) = binCenter(app, binSize)

        val binViewLocal = FrameLayout(app).apply {
            clipToOutline = true
            background = android.graphics.drawable.GradientDrawable().apply {
                shape = android.graphics.drawable.GradientDrawable.OVAL
                setColor(Color.argb(200, 60, 12, 12))
            }
            outlineProvider = object : ViewOutlineProvider() {
                override fun getOutline(view: View, outline: Outline) {
                    outline.setOval(0, 0, view.width, view.height)
                }
            }
            addView(ImageView(app).apply {
                setImageResource(android.R.drawable.ic_menu_delete)
                scaleType = ImageView.ScaleType.FIT_CENTER
                setColorFilter(Color.argb(255, 255, 219, 232))
            }, FrameLayout.LayoutParams(
                binSize * 50 / 100, binSize * 50 / 100, Gravity.CENTER
            ))
        }

        val params = WindowManager.LayoutParams(
            binSize,
            binSize,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            // Visual-only target: no focus, no touches — the finger hit-test
            // happens in the bubble's own handler.
            WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL
                or WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
                or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            x = (cx - binSize / 2f).toInt()
            y = (cy - binSize / 2f).toInt()
        }

        try {
            wm.addView(binViewLocal, params)
            binView = binViewLocal
            binShown = true
            binHovered = false
        } catch (error: Exception) {
            Log.w(TAG, "Bin show failed: $error")
        }
    }

    private fun setBinHover(hovered: Boolean) {
        if (hovered == binHovered) return
        binHovered = hovered
        val view = binView ?: return
        if (hovered) {
            view.animate().scaleX(1.25f).scaleY(1.25f).alpha(1f).setDuration(90).start()
        } else {
            view.animate().scaleX(1f).scaleY(1f).alpha(0.85f).setDuration(120).start()
        }
    }

    private fun hideBin() {
        if (!binShown) return
        binHovered = false
        val view = binView
        binView = null
        binShown = false
        try {
            windowManager?.removeView(view)
        } catch (error: Exception) {
            Log.w(TAG, "Bin hide failed: $error")
        }
    }

    fun remove(context: Context?) {
        hideBin()
        if (!isShownValue) return
        val detach = Runnable {
            try {
                windowManager?.removeView(bubbleView)
            } catch (error: Exception) {
                Log.w(TAG, "Bubble remove failed: $error")
            }
            bubbleView = null
            windowManager = null
            isShownValue = false
        }
        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post(detach)
            return
        }
        detach.run()
    }
}
