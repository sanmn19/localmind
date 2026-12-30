package pro.momin.localmind

import android.content.Context
import android.graphics.PixelFormat
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.DisplayMetrics
import android.util.Log
import android.view.Gravity
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.FrameLayout
import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.android.RenderMode
import io.flutter.embedding.android.TransparencyMode
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor

/**
 * Single floating "Ask Local" card host: mounts a FlutterView (backed by ONE
 * long-lived secondary engine running the `askLocalCardMain` entrypoint) in
 * the WindowManager as a TYPE_APPLICATION_OVERLAY window. The window is
 * deliberately dumb — mount/layout/close only; payload delivery and card
 * content live on the `localmind/ask_local` channel (Task 4's notifier) and
 * inside the card isolate itself.
 *
 * Engine caching reopens over the SAME engine (fast reopen, no re-hot-VM
 * spawn); the VIEW is rebuilt per open since WindowManager views are one
 * shot. Removals that did NOT come from a Dart close request fire
 * [NativeAskLocalSink.onCardClosed] so the app side can reap its state.
 */
object AskLocalOverlayWindow {

    private const val TAG = "LocalMindAskLocal"

    /** Card-isolate-only control channel: the card view self-sizes and
     *  self-closes through it (main-engine Dart never drives these). */
    const val CARD_CHANNEL = "localmind/ask_local_card"

    private const val ENTRYPOINT = "askLocalCardMain"
    private const val MAX_WIDTH_DP = 420f
    private const val MIN_WIDTH_DP = 240f
    private const val EDGE_DP = 8f
    private const val HEIGHT_FRACTION = 0.38f
    private const val INITIAL_HEIGHT_DP = 96f
    private const val RESIZE_FLOOR_DP = 64f

    private val mainHandler = Handler(Looper.getMainLooper())

    private var cardEngine: FlutterEngine? = null
    private var entrypointRan: Boolean = false
    private var flutterView: FlutterView? = null
    private var root: FrameLayout? = null
    private var windowManager: WindowManager? = null
    private var maxHeightPx: Int = 0
    private var isShownValue: Boolean = false

    /** The LATEST staged hand-off (Task 4): every show() updates it and the
     *  card re-reads it via getInitialPayload / a push re-delivery; a
     *  show() while the window is already up re-pushes this into the live
     *  card instead of resetting the window. */
    private var latestPayload: Map<String, Any?>? = null

    /** Whether THIS window's card acquired the foreground service. */
    private var cardOwnsFgs: Boolean = false

    /** The application context of the process hosting the card (kept for
     *  the FGS release path, which can run after the window context is
     *  gone). */
    private var appContext: Context? = null

    /** True while the overlay card actually sits on the WindowManager. */
    val isShown: Boolean
        get() = isShownValue

    /**
     * Mounts the card after verifying the overlay permission. The full
     * staging envelope (Task 4): staging fields + optional `requestId`
     * (re-delivery dedupe) + optional `bootstrap` map (the snapshot the
     * card engine streams with: storeDir/settings/toolset/target).
     *
     * When the window is ALREADY up the payload is not lost: it replaces
     * [latestPayload] and is re-pushed into the live card
     * (`askLocalPayloadUpdate`) — "newest asks replace the active prompt".
     */
    fun show(
        context: Context,
        capturePath: String?,
        selectedText: String,
        requestId: String? = null,
        bootstrap: Map<String, Any?>? = null,
        forceReanchor: Boolean = false
    ): Boolean {
        Log.i(
            TAG,
            "show: entry canDrawOverlays=${Settings.canDrawOverlays(context)} alreadyShown=$isShownValue selLen=${selectedText.length} capture=${capturePath != null}"
        )
        if (!Settings.canDrawOverlays(context)) {
            Log.w(TAG, "Overlay show skipped: display-over-apps not granted")
            return false
        }
        if (Looper.myLooper() != Looper.getMainLooper()) {
            Log.w(TAG, "Overlay show asked off the main thread; parking on main")
            mainHandler.post { show(context, capturePath, selectedText, requestId, bootstrap) }
            return false
        }
        val payload = mutableMapOf<String, Any?>(
            "capturePath" to capturePath,
            "selectedText" to selectedText
        )
        if (requestId != null) payload["requestId"] = requestId
        if (bootstrap != null) payload["bootstrap"] = bootstrap
        latestPayload = payload
      if (isShownValue) {
            // Re-assert resumed (an external lifecycle change may have
            // silenced frame production; the re-anchored card must render).
            cardEngine?.lifecycleChannel?.appIsResumed()
            rePushPayloadToCard()
            return true
        }
        val app = context.applicationContext
        appContext = app
        val engine = ensureCardEngine(app) ?: return false
        try {
            attachWindow(app, engine)
        } catch (error: Exception) {
            Log.w(TAG, "Overlay attach failed: $error")
            return false
        }
        // The card engine is manually created and nothing reports activity
        // lifecycle to it: while the host app is backgrounded the engine
        // sits un-resumed and Flutter PAUSES frame production — the card
        // freezes (typed text lands in chunks, scrolling never repaints,
        // app switches kick it back to life). It must be RESUMED for its
        // whole window lifetime. The immediate call races the Dart-side
        // lifecycle handler installation (the isolate's binding binds AFTER
        // executeDartEntrypoint returns and drops early messages), so the
        // assert is ALSO re-fired after the isolate is observably alive.
        engine.lifecycleChannel.appIsResumed()
        mainHandler.postDelayed({ cardEngine?.lifecycleChannel?.appIsResumed() }, 500)
        mainHandler.postDelayed({ cardEngine?.lifecycleChannel?.appIsResumed() }, 1500)
        // Promote the process to foreground-service state while the card is
        // up: a backgrounded process otherwise gets its graphics throttled
        // (Samsung freeze/budget) — frames collapse to ~1fps until an app
        // switch changes the process state.
        if (!cardOwnsFgs) {
            try {
                ChatForegroundService.acquireForOverlay(app)
                cardOwnsFgs = true
            } catch (error: Exception) {
                Log.w(TAG, "Overlay FGS acquire failed: $error")
            }
        }
        // Run the entrypoint ONLY after the view is attached and the window
        // is on-screen: the group-created headless run binds runApp to a
        // non-existent implicit view, so frames never reach the display and
        // the card stays blank until some unrelated event re-renders.
        if (!entrypointRan) {
            try {
                val appBundlePath = FlutterInjector.instance()
                    .flutterLoader()
                    .findAppBundlePath()
                engine.dartExecutor.executeDartEntrypoint(
                    DartExecutor.DartEntrypoint(appBundlePath, ENTRYPOINT)
                )
                entrypointRan = true
            } catch (error: Throwable) {
                Log.w(TAG, "Ask Local card entrypoint failed to run: $error")
            }
        }
        registerCardControls(engine, forceReanchor)
        Log.i(TAG, "Ask Local card shown (entrypoint=$ENTRYPOINT)")
        return true
    }

    /** Bubble tap: remove the bubble and re-mount the card over the SAME
     *  engine — the isolate (and its live exchange state) survives the
     *  minimize; the payload re-push re-anchors the fresh window. */
    fun reopenFromBubble(context: Context): Boolean {
        Log.i(TAG, "reopenFromBubble: tap detected")
        AskLocalInputActivity.finishActive()
        AskLocalBubbleWindow.remove(context)
        val payload = latestPayload ?: run {
            releaseOverlayFgs()
            return false
        }
        return show(
            context,
            payload["capturePath"] as? String?,
            payload["selectedText"] as? String ?: "",
            payload["requestId"] as? String?,
            payload["bootstrap"] as? Map<String, Any?>?,
            forceReanchor = true,
        )
    }

    /** Full dismissal from the bubble's long-press: state + FGS released. */
    fun dismissAll(context: Context) {
        Log.i(TAG, "dismissAll: bin drop detected")
        AskLocalInputActivity.finishActive()
        AskLocalBubbleWindow.remove(context)
        releaseOverlayFgs()
        NativeAskLocalSink.onCardClosed?.invoke()
    }

    /** Best-effort re-push into the live card isolate (same card channel
     *  name; the card's handler tolerates a missing registration). */
    private fun rePushPayloadToCard(forceReanchor: Boolean = false) {
        val engine = cardEngine ?: return
        val payload = latestPayload ?: return
        val wire: MutableMap<String, Any?> = HashMap(payload)
        if (forceReanchor) wire["forceReanchor"] = true
        Log.i(TAG, "rePush: force=$forceReanchor")
        try {
            io.flutter.plugin.common.MethodChannel(
                engine.dartExecutor.binaryMessenger,
                CARD_CHANNEL
            ).invokeMethod("askLocalPayloadUpdate", wire)
        } catch (error: Exception) {
            Log.w(TAG, "Payload re-push into the card failed: $error")
        }
    }

    /** Best-effort closed-event push into the card isolate (the card
     *  subscribes EARLY at boot; engine-lived state reaps itself). */
    private fun notifyCardEngineClosed() {
        val engine = cardEngine ?: return
        try {
            io.flutter.plugin.common.MethodChannel(
                engine.dartExecutor.binaryMessenger,
                CARD_CHANNEL
            ).invokeMethod("askLocalCardClosed", null)
        } catch (error: Exception) {
            Log.w(TAG, "Card-closed push into the card failed: $error")
        }
    }

    /** Content-height resize requested by the card view itself; clamped to
     *  the 38%-of-display ceiling the mount guarantees. */
    fun resizeByContent(heightDp: Float): Boolean {
        if (!isShownValue) return false
        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post { resizeByContent(heightDp) }
            return true
        }
        val view = root ?: return false
        val density = view.resources.displayMetrics.density
        val wanted = (heightDp * density).toInt()
            .coerceAtLeast((RESIZE_FLOOR_DP * density).toInt())
            .coerceAtMost(maxHeightPx)
        val wm = windowManager ?: return false
        val params = view.layoutParams as? WindowManager.LayoutParams ?: return false
        if (params.height == wanted) return true
        params.height = wanted
        return try {
            wm.updateViewLayout(view, params)
            true
        } catch (error: Exception) {
            Log.w(TAG, "Overlay resize failed: $error")
            false
        }
    }

    /** Opens the transparent input activity (the IME binds to focused
     *  activity windows only — a non-focusable overlay can never host it
     *  without stealing OS-wide focus). Typed text returns via
     *  [deliverCardInput] on the card channel. */
    fun openCardInput() {
        val engine = cardEngine ?: return
        val context = root?.context ?: return
        AskLocalInputActivity.finishActive()
        val intent = android.content.Intent(context, AskLocalInputActivity::class.java)
            .addFlags(
                android.content.Intent.FLAG_ACTIVITY_NEW_TASK or
                    android.content.Intent.FLAG_ACTIVITY_NO_ANIMATION or
                    android.content.Intent.FLAG_ACTIVITY_EXCLUDE_FROM_RECENTS
            )
        try {
            context.startActivity(intent)
        } catch (error: Exception) {
            Log.w(TAG, "Card input activity failed to open: $error")
        }
    }

    /** Typed text from the input activity, pushed into the live card
     *  isolate (`askLocalCardInput`); best-effort — no engine, no delivery. */
    fun deliverCardInput(text: String) {
        val engine = cardEngine ?: return
        try {
            io.flutter.plugin.common.MethodChannel(
                engine.dartExecutor.binaryMessenger,
                CARD_CHANNEL
            ).invokeMethod("askLocalCardInput", mapOf("text" to text))
        } catch (error: Exception) {
            Log.w(TAG, "Card input delivery failed: $error")
        }
    }

    /** Drag-to-move deltas from the header's pan gesture (dp units).
     *  Gravity is TOP|END, so x grows LEFTWARD from the right edge: a
     *  rightward user drag DECREASES x. Both axes clamp on-screen. */
    private var moveDxPx: Float = 0f
    private var moveDyPx: Float = 0f
    private var moveScheduled = false

    /** Pan deltas (dp) coalesce into ONE window relayout per main-loop pass
     *  — per-event updateViewLayout mid-gesture jitters the window (each
     *  relayout re-anchors Flutter's frame scheduling). */
    fun moveBy(dx: Float, dy: Float): Boolean {
        if (!isShownValue) return false
        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post { moveBy(dx, dy) }
            return true
        }
        val view = root ?: return false
        val density = view.resources.displayMetrics.density
        moveDxPx += dx * density
        moveDyPx += dy * density
        if (!moveScheduled) {
            moveScheduled = true
            mainHandler.post { applyQueuedMove() }
        }
        return true
    }

    private fun applyQueuedMove() {
        moveScheduled = false
        val view = root ?: return
        val dx = moveDxPx; val dy = moveDyPx
        Log.i(TAG, "moveBy apply: dx=${dx}px dy=${dy}px")
        moveDxPx = 0f; moveDyPx = 0f
        if (dx == 0f && dy == 0f) return
        val params = view.layoutParams as? WindowManager.LayoutParams ?: return
        val metrics = displayMetrics(view.context)
        if (view.width <= 0 || view.height <= 0) return
        params.x = (params.x - dx).toInt()
            .coerceIn(0, (metrics.widthPixels - view.width).coerceAtLeast(0))
        params.y = (params.y + dy).toInt()
            .coerceIn(0, (metrics.heightPixels - view.height).coerceAtLeast(0))
        try {
            windowManager?.updateViewLayout(view, params)
        } catch (error: Exception) {
            Log.w(TAG, "Overlay move failed: $error")
        }
    }

    /** Flips the overlay between input-gated (NOT_FOCUSABLE) and keyboard
     *  modes. The card calls this with true when its text field gains
     *  focus (so the IME can attach to the overlay) and false when it
     *  loses focus / the card closes — restoring the foreground app's
     *  focus and its keyboard. */
    fun setWindowFocusable(focusable: Boolean): Boolean {
        if (!isShownValue) return false
        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post { setWindowFocusable(focusable) }
            return true
        }
        val view = root ?: return false
        val params = view.layoutParams as? WindowManager.LayoutParams ?: return false
        val hasFlag = (params.flags and WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE) != 0
        if (focusable == !hasFlag) return true
        if (focusable) {
            params.flags = params.flags and WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE.inv()
        } else {
            params.flags = params.flags or WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
        }
        return try {
            windowManager?.updateViewLayout(view, params)
            if (focusable) {
                view.requestFocus()
                flutterView?.requestFocus()
            }
            true
        } catch (error: Exception) {
            Log.w(TAG, "Overlay focus flip failed: $error")
            false
        }
    }

    /**
     * Removes the card. [closedByRequest] marks closes the Dart side itself
     * initiated (main-channel `closeCard` or the card's own X) — those do
     * NOT echo the closed event back; system-forced teardown (permission
     * revoke, window token gone) does, so Dart can reap its state.
     */
    fun close(closedByRequest: Boolean): Boolean {
        // Closing/minimizing the card must also take down its transient
        // input activity — otherwise that transparent window stays over the
        // app underneath and swallows every touch.
        AskLocalInputActivity.finishActive()
        if (!isShownValue) return false
        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post { close(closedByRequest) }
            return true
        }
        isShownValue = false
        detachWindow()
        Log.i(TAG, "Ask Local card closed (byRequest=$closedByRequest)")
        notifyCardEngineClosed()
        if (!closedByRequest) {
            // System-forced teardown: no bubble (the overlay grant itself is
            // gone or the token died), release the foreground promotion.
            releaseOverlayFgs()
            NativeAskLocalSink.onCardClosed?.invoke()
            return true
        }
        // User close = MINIMIZE: the card collapses into a draggable bubble
        // (tap reopens the same engine + exchange; long-press dismisses).
        val bubbleContext = appContext
        if (bubbleContext != null && Settings.canDrawOverlays(bubbleContext)) {
            AskLocalBubbleWindow.show(bubbleContext)
        } else {
            releaseOverlayFgs()
        }
        NativeAskLocalSink.onCardClosed?.invoke()
        return true
    }

    /** Secondary engine: created once, reused across open/close cycles.
     *  Standalone (NOT group-spawned) and deliberately NOT run here — the
     *  entrypoint executes only after the FlutterView + window attach (see
     *  [show]), so the card isolate boots with a live implicit view and its
     *  first frame reaches the screen. Plugin registration: standalone
     *  engines register plugins only via GeneratedPluginRegistrant, which
     *  this host never calls — the card stays plugin-free by construction
     *  (shared single-instanced plugins must not double-register against
     *  the main engine). */
    private fun ensureCardEngine(context: Context): FlutterEngine? {
        cardEngine?.let { return it }
        return try {
            FlutterEngine(context).also {
                cardEngine = it
                Log.i(TAG, "Ask Local card engine created (pre-run)")
            }
        } catch (error: Throwable) {
            Log.w(TAG, "Ask Local card engine failed to create: $error")
            null
        }
    }

    @Suppress("DEPRECATION")
    private fun attachWindow(context: Context, engine: FlutterEngine) {
        val metrics = displayMetrics(context)
        val density = metrics.density
        val edgePx = (EDGE_DP * density).toInt()
        maxHeightPx = (metrics.heightPixels * HEIGHT_FRACTION).toInt()
        val widthPx = (MAX_WIDTH_DP * density).toInt()
            .coerceAtLeast((MIN_WIDTH_DP * density).toInt())
            .coerceAtMost((metrics.widthPixels - edgePx * 2).coerceAtLeast((MIN_WIDTH_DP * density).toInt()))
        val heightPx = (INITIAL_HEIGHT_DP * density).toInt().coerceAtMost(maxHeightPx)

        val card = FlutterView(context, RenderMode.surface, TransparencyMode.transparent)
            .also { it.attachToFlutterEngine(engine) }
        val container = object : FrameLayout(context) {
            override fun onDetachedFromWindow() {
                // System-initiated teardown (permission revoke / token gone):
                // reap as an externally-closed card.
                if (isShownValue) {
                    isShownValue = false
                    flutterView?.detachFromFlutterEngine()
                    flutterView = null
                    root = null
                    notifyCardEngineClosed()
                    NativeAskLocalSink.onCardClosed?.invoke()
                    releaseOverlayFgs()
                }
                super.onDetachedFromWindow()
            }
        }.apply {
            addView(card, ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT
            ))
        }

        val params = WindowManager.LayoutParams(
            widthPx,
            heightPx,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            // NOT_FOCUSABLE is mandatory: a focusable TYPE_APPLICATION_OVERLAY
            // steals system window focus and the IME attaches to this window
            // instead of the foreground app — keyboards die OS-wide.
            // ALT_FOCUSABLE_IM is the purpose-built complement: the window
            // stays non-focusable (never steals focus, never cancels touch
            // streams mid-gesture) but CAN host the IME, so the card's text
            // field works. Flipping focus flags during a gesture cancels the
            // whole touch stream — hence NO dynamic flipping at all.
            WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_ALT_FOCUSABLE_IM or
                WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.END
            x = edgePx
            y = edgePx
        }
        val wm = context.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        wm.addView(container, params)
        windowManager = wm
        root = container
        flutterView = card
        isShownValue = true
    }

    private fun releaseOverlayFgs() {
        if (!cardOwnsFgs) return
        cardOwnsFgs = false
        val context = appContext ?: return
        try {
            ChatForegroundService.releaseForOverlay(context)
        } catch (error: Exception) {
            Log.w(TAG, "Overlay FGS release failed: $error")
        }
    }

    private fun detachWindow() {
        val view = root
        flutterView?.detachFromFlutterEngine()
        flutterView = null
        root = null
        view?.let {
            try {
                windowManager?.removeView(it)
            } catch (error: Exception) {
                Log.w(TAG, "Overlay remove failed: $error")
            }
        }
    }

    /** Card-isolate control channel: resize to the measured content height,
     *  the card's own close, the opening hand-off (the LATEST payload —
     *  re-delivery tolerant), the in-card re-capture, and the approval-chip
     *  tool forward into the main engine's registry. */
    private fun registerCardControls(engine: FlutterEngine, forceReanchor: Boolean) {
        io.flutter.plugin.common.MethodChannel(
            engine.dartExecutor.binaryMessenger,
            CARD_CHANNEL
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "resizeFloatingCard" -> {
                    val height = (call.argument<Any?>("height") as? Number)?.toFloat() ?: 0f
                    result.success(resizeByContent(height))
                }
                "closeCard" -> result.success(close(closedByRequest = true))
                "moveFloatingCard" -> {
                    val dx = (call.argument<Any?>("dx") as? Number)?.toFloat() ?: 0f
                    val dy = (call.argument<Any?>("dy") as? Number)?.toFloat() ?: 0f
                    result.success(moveBy(dx, dy))
                }
                "openCardInput" -> {
                    openCardInput()
                    result.success(true)
                }
                "setWindowFocusable" -> {
                    val focusable = call.argument<Boolean>("focusable") ?: false
                    result.success(setWindowFocusable(focusable))
                }
                "getInitialPayload" -> result.success(latestPayload)
                "captureNow" -> {
                    val hook = NativeAskLocalSink.captureNowHook
                    if (hook != null) hook(result) else result.success(null)
                }
                "askLocalExecuteTool" -> {
                    val tool = call.argument<String?>("toolName") ?: ""
                    val arguments = call.argument<Map<String, Any?>>("arguments")
                    forwardCardToolExecution(tool, arguments ?: emptyMap(), result)
                }
                else -> result.notImplemented()
            }
        }
        // Every re-mount re-pushes the LATEST payload first so a fresh card
        // view (or a hot-restarted isolate) re-anchors immediately. The push
        // is DOUBLED (immediate + 400ms) — if the Dart manage() handler is
        // still installing when the first push fires, the platform channel
        // drops it silently; the card's requestId dedupe makes the second
        // push an idempotent no-op when the first landed.
        cardEngine?.lifecycleChannel?.appIsResumed()
        rePushPayloadToCard(forceReanchor)
        mainHandler.postDelayed({ rePushPayloadToCard() }, 400)
    }

    /** Approval chips approved in the card execute through the MAIN
     *  engine's registry: the result (or the error) is bridged verbatim
     *  back to the card's awaiting tool round. */
    private fun forwardCardToolExecution(
        toolName: String,
        arguments: Map<String, Any?>,
        reply: io.flutter.plugin.common.MethodChannel.Result
    ) {
        val bridge = NativeAskLocalSink.mainDartBridge
        if (bridge == null) {
            reply.error(
                "ask_local_main_unavailable",
                "The main engine's Dart is not attached.",
                null
            )
            return
        }
        bridge.invokeMethod(
            "askLocalExecuteTool",
            mapOf("toolName" to toolName, "arguments" to arguments),
            object : io.flutter.plugin.common.MethodChannel.Result {
                override fun success(result: Any?) {
                    reply.success(result)
                }

                override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                    reply.error(errorCode, errorMessage, errorDetails)
                }

                override fun notImplemented() {
                    reply.error(
                        "ask_local_execute_unwired",
                        "The main engine has no askLocalExecuteTool handler yet.",
                        null
                    )
                }
            }
        )
    }

    private fun displayMetrics(context: Context): DisplayMetrics {
        val base = context.resources.displayMetrics
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val wm = context.getSystemService(Context.WINDOW_SERVICE) as WindowManager
            val bounds = wm.maximumWindowMetrics.bounds
            DisplayMetrics().apply {
                density = base.density
                densityDpi = base.densityDpi
                widthPixels = bounds.width()
                heightPixels = bounds.height()
            }
        } else {
            DisplayMetrics().also { metrics ->
                val wm = context.getSystemService(Context.WINDOW_SERVICE) as WindowManager
                wm.defaultDisplay.getRealMetrics(metrics)
            }
        }
    }
}
