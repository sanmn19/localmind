package pro.momin.localmind

import android.accessibilityservice.AccessibilityServiceInfo
import android.content.ComponentName
import android.view.accessibility.AccessibilityManager
import androidx.annotation.NonNull
import android.app.Activity
import android.app.ActivityManager
import android.app.role.RoleManager
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import android.content.pm.PackageManager
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class MainActivity : AudioServiceActivity() {
    private val CHANNEL = "localmind/chat_background"
    private val MEMORY_CHANNEL = "localmind/device_memory"
    private val ASSISTANT_CHANNEL = "localmind/android_assistant"
    private val SHARE_CHANNEL = "localmind/share_receive"
    private val ASK_LOCAL_CHANNEL = "localmind/ask_local"
    private val ASK_LOCAL_EVENTS_CHANNEL = "localmind/ask_local/events"
    private val DEVICE_TOOLS_CHANNEL = "localmind/device_tools"
    private val NOTIFICATIONS_CHANNEL = "localmind/notifications"
    private val MCP_HUB_CHANNEL = "pro.momin.localmind/mcp_hub"
    private val SCREEN_CHANNEL = "localmind/screen"

    private var assistantChannel: MethodChannel? = null
    private var pendingAssistantInvocation = false
    private var pendingRoleRequest: MethodChannel.Result? = null
    private var shareChannel: MethodChannel? = null
    private var pendingSharePayload: Map<String, Any?>? = null
    private var askLocalChannel: MethodChannel? = null
    private var askLocalClosedSink: EventChannel.EventSink? = null
    private var hubMcpClient: HubMcpClient? = null
    private var voiceAudioBridge: VoiceAudioBridge? = null
    private val shareIoExecutor = java.util.concurrent.Executors.newSingleThreadExecutor()
    private val shareMainHandler = Handler(Looper.getMainLooper())

    // Assistant screen-capture staging: the capture is requested on the
    // invocation itself so it reflects the screen the assistant was fired
    // from, and the Dart side is told about it once the bitmap is on disk.
    private var assistantScreenshotPath: String? = null
    private var assistantScreenshotAwaited = false
    private var assistantScreenshotTimeout: Runnable? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        captureAssistantInvocation(intent)
        captureSharePayload(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        captureAssistantInvocation(intent)
        deliverAssistantInvocation()
        captureSharePayload(intent)
        deliverSharePayload()
    }

    override fun onDestroy() {
        hubMcpClient?.dispose()
        hubMcpClient = null
        voiceAudioBridge?.dispose()
        voiceAudioBridge = null
        super.onDestroy()
    }

    override fun configureFlutterEngine(@NonNull flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "startForeground" -> {
                    ChatForegroundService.startService(this)
                    result.success(null)
                }
                "stopForeground" -> {
                    ChatForegroundService.stopService(this)
                    result.success(null)
                }
                "startForegroundMic" -> {
                    try {
                        ChatForegroundService.startService(this, "microphone")
                        result.success(null)
                    } catch (error: SecurityException) {
                        result.error(
                            "microphone_permission_required",
                            error.message ?: "Microphone permission is required.",
                            null
                        )
                    } catch (error: IllegalStateException) {
                        result.error(
                            "microphone_service_unavailable",
                            error.message ?: "The microphone service could not start.",
                            null
                        )
                    }
                }
                "stopForegroundMic" -> {
                    ChatForegroundService.stopService(this)
                    result.success(null)
                }
                else -> {
                    result.notImplemented()
                }
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, MEMORY_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "getMemoryInfo" -> {
                    val activityManager = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
                    val memoryInfo = ActivityManager.MemoryInfo()
                    activityManager.getMemoryInfo(memoryInfo)
                    result.success(
                        mapOf(
                            "totalMemoryMb" to (memoryInfo.totalMem / (1024 * 1024)),
                            "availableMemoryMb" to (memoryInfo.availMem / (1024 * 1024))
                        )
                    )
                }
                else -> result.notImplemented()
            }
        }

        assistantChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            ASSISTANT_CHANNEL
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "consumePendingInvocation" -> {
                        val wasPending = pendingAssistantInvocation
                        pendingAssistantInvocation = false
                        if (wasPending && assistantScreenshotAwaited) {
                            // A screenshot capture is still resolving; Dart
                            // waits and the invocation arrives via a later
                            // assistantInvoked push.
                            result.success(mapOf("pending" to true, "screenshotPending" to true))
                        } else {
                            result.success(
                                mapOf(
                                    "pending" to wasPending,
                                    "screenshotPath" to if (wasPending) assistantScreenshotPath else null
                                )
                            )
                        }
                    }
                    "getAssistantStatus" -> result.success(getAssistantStatus())
                    "requestAssistantRole" -> requestAssistantRole(result)
                    "openAssistantSettings" -> {
                        if (openAssistantSettings()) {
                            result.success(null)
                        } else {
                            result.error(
                                "assistant_settings_unavailable",
                                "Android assistant settings are unavailable.",
                                null
                            )
                        }
                    }
                    "isScreenshotCaptureEnabled" ->
                        result.success(isAssistantScreenCaptureEnabled())
                    "openScreenCaptureSettings" -> {
                        try {
                            startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
                            result.success(null)
                        } catch (error: ActivityNotFoundException) {
                            result.error(
                                "accessibility_settings_unavailable",
                                "Accessibility settings are unavailable.",
                                null
                            )
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, NOTIFICATIONS_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "isListenerEnabled" ->
                    result.success(NotificationsListenerService.instance != null)
                "fetchRecent" -> result.success(notificationsSnapshot())
                "ringSize" ->
                    result.success(NotificationsListenerService.instance?.snapshot()?.size ?: 0)
                "openNotificationAccessSettings" -> {
                    try {
                        startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                        result.success(null)
                    } catch (error: ActivityNotFoundException) {
                        result.error(
                            "notification_settings_unavailable",
                            "Notification access settings are unavailable.",
                            null
                        )
                    }
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SCREEN_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "readText" -> readScreenText(result)
                "startSampling" -> {
                    val args = call.arguments as? Map<*, *>
                    val interval = (args?.get("intervalMs") as? Number)?.toLong() ?: 500L
                    val eventDriven = args?.get("eventDriven") as? Boolean ?: true
                    ScreenCaptureAccessibilityService.requestSampling(interval, eventDriven)
                    result.success(null)
                }
                "stopSampling" -> {
                    ScreenCaptureAccessibilityService.requestStopSampling()
                    result.success(null)
                }
                "drainSamples" ->
                    result.success(ScreenCaptureAccessibilityService.instance?.drainSamples() ?: emptyList<Map<String, Any>>())
                "pendingSampleCount" ->
                    result.success(ScreenCaptureAccessibilityService.instance?.pendingSampleCount() ?: 0)
                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, DEVICE_TOOLS_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "composeEmail" -> composeDeviceEmail(call, result)
                "openApp" -> openDeviceApp(call, result)
                "listInstalledApps" -> listInstalledDeviceApps(result)
                "screenshot" -> screenshotDeviceTools(call, result)
                else -> result.notImplemented()
            }
        }

        hubMcpClient = HubMcpClient(this).also { client ->
            MethodChannel(
                flutterEngine.dartExecutor.binaryMessenger,
                MCP_HUB_CHANNEL
            ).setMethodCallHandler { call, result ->
                client.handle(call, result)
            }
        }

        shareChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            SHARE_CHANNEL
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "consumePendingShare" -> {
                        val payload = pendingSharePayload
                        pendingSharePayload = null
                        result.success(
                            if (payload != null) mapOf(
                                "pending" to true,
                                "payload" to payload
                            ) else mapOf("pending" to false)
                        )
                    }
                    else -> result.notImplemented()
                }
            }
        }

        // Ask Local ("Ask LocalMind" PROCESS_TEXT staging). Dart listens for
        // `askLocalRequestArrived` pushes and pulls any request that landed
        // while no engine was attached via `consumePendingAskLocal`.
        askLocalChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            ASK_LOCAL_CHANNEL
        ).also { channel ->
            NativeAskLocalSink.onRequest = ::pushAskLocalRequest
            NativeAskLocalSink.mainDartBridge = channel
            NativeAskLocalSink.captureNowHook = ::askLocalCaptureNow
            deliverPendingAskLocal()
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "consumePendingAskLocal" -> {
                        val payload = NativeAskLocalSink.consumePending()
                        result.success(
                            if (payload != null) mapOf(
                                "pending" to true,
                                "payload" to payload
                            ) else mapOf("pending" to false)
                        )
                    }
                    "isCaptureAvailable" -> result.success(isAssistantScreenCaptureEnabled())
                    "captureNow" -> askLocalCaptureNow(result)
                    "openOverlayNow" -> {
                        if (!Settings.canDrawOverlays(this)) {
                            result.error(
                                OVERLAY_PERMISSION_MISSING_CODE,
                                "Display over other apps permission is not granted.",
                                null
                            )
                            return@setMethodCallHandler
                        }
                        val delivered = NativeAskLocalSink.onOpenOverlay?.invoke(
                            call.argument<String?>("capturePath"),
                            call.argument<String>("selectedText") ?: "",
                            call.argument<String?>("requestId"),
                            call.argument<Map<String, Any?>>("bootstrap")
                        )
                        if (delivered == true) {
                            result.success(true)
                        } else {
                            Log.w("LocalMindAskLocal", "openOverlayNow: no overlay host attached")
                            result.success(false)
                        }
                    }
                    "isOverlayPermitted" -> result.success(Settings.canDrawOverlays(this))
                    "openOverlaySettings" -> {
                        try {
                            startActivity(
                                Intent(
                                    Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                                    Uri.parse("package:$packageName")
                                )
                            )
                            result.success(null)
                        } catch (error: ActivityNotFoundException) {
                            result.error(
                                "overlay_settings_unavailable",
                                "Display-over-apps settings are unavailable.",
                                null
                            )
                        }
                    }
                    "closeCard" -> result.success(AskLocalOverlayWindow.close(closedByRequest = true))
                    "isCardShown" -> result.success(AskLocalOverlayWindow.isShown)
                    else -> result.notImplemented()
                }
            }
        }

        // Overlay-card lifecycle function-backs (Task 3): show/close hooks
        // for the window host + an events channel so Dart reaps state when
        // the window goes away without a Dart close (permission revoked,
        // token teardown).
        NativeAskLocalSink.onOpenOverlay =
            { capturePath, selectedText, requestId, bootstrap ->
                AskLocalOverlayWindow.show(
                    this,
                    capturePath,
                    selectedText,
                    requestId,
                    bootstrap
                )
            }
        NativeAskLocalSink.onCardClosed = ::notifyAskLocalCardClosed
        EventChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            ASK_LOCAL_EVENTS_CHANNEL
        ).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                askLocalClosedSink = events
            }

            override fun onCancel(arguments: Any?) {
                askLocalClosedSink = null
            }
        })

        // Voice-mode microphone capture: `localmind/voice_audio` (start/stop)
        // plus `localmind/voice_audio_frames` (20 ms PCM16 frames).
        voiceAudioBridge = VoiceAudioBridge(
            this,
            flutterEngine.dartExecutor.binaryMessenger
        )
    }



    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != ASSISTANT_ROLE_REQUEST_CODE) return

        val result = pendingRoleRequest ?: return
        pendingRoleRequest = null
        result.success(
            resultCode == Activity.RESULT_OK || getAssistantStatus() == "active"
        )
    }

    private fun captureAssistantInvocation(intent: Intent?) {
        if (intent?.action != Intent.ACTION_ASSIST) return
        pendingAssistantInvocation = true
        assistantScreenshotPath = null
        assistantScreenshotAwaited = false
        assistantScreenshotTimeout?.let { mainHandler.removeCallbacks(it) }
        assistantScreenshotTimeout = null

        val service = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            ScreenCaptureAccessibilityService.instance
        } else {
            null
        }
        Log.i("LocalMindAssist", "Screen capture requested; service bound: ${service != null}")
        if (service != null) {
            assistantScreenshotAwaited = true
            service.captureCurrentScreen { path ->
                onAssistantScreenshotResolved(path)
            }
            assistantScreenshotTimeout = Runnable {
                if (assistantScreenshotAwaited) {
                    Log.w("LocalMindAssist", "Assistant screen capture timed out")
                    onAssistantScreenshotResolved(null)
                }
            }.also { mainHandler.postDelayed(it, SCREENSHOT_TIMEOUT_MS) }
            return
        }
        // No capture service (disabled or unsupported): deliver without a
        // screenshot path right away.
        deliverAssistantInvocation()
    }

    private fun onAssistantScreenshotResolved(path: String?) {
        assistantScreenshotPath = path
        assistantScreenshotAwaited = false
        assistantScreenshotTimeout?.let { mainHandler.removeCallbacks(it) }
        assistantScreenshotTimeout = null
        deliverAssistantInvocation()
    }

    private fun deliverAssistantInvocation() {
        if (!pendingAssistantInvocation || assistantScreenshotAwaited) return
        val channel = assistantChannel ?: return

        channel.invokeMethod(
            "assistantInvoked",
            mapOf("screenshotPath" to assistantScreenshotPath),
            object : MethodChannel.Result {
                override fun success(result: Any?) {
                    // The Dart handler echoes a truthy ack. A null reply means
                    // no Dart handler was attached yet; keep the invocation
                    // pending so the app-start `consumePendingInvocation`
                    // pull can still deliver it.
                    if (result != null) {
                        pendingAssistantInvocation = false
                    }
                }

                override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) = Unit

                override fun notImplemented() = Unit
            }
        )
    }

    private fun isAssistantScreenCaptureEnabled(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return false
        val manager = getSystemService(Context.ACCESSIBILITY_SERVICE) as? AccessibilityManager
        if (manager == null) return false
        // AccessibilityServiceInfo.id is reported in short form on some
        // Android builds ("pkg/.Service") and full form on others
        // ("pkg/pkg.Service"). Compare the parsed components, not strings.
        val expected = ComponentName(this, ScreenCaptureAccessibilityService::class.java)
        return manager.getEnabledAccessibilityServiceList(AccessibilityServiceInfo.FEEDBACK_ALL_MASK)
            .any { info ->
                val actual = ComponentName.unflattenFromString(info.id) ?: return@any false
                actual.packageName == expected.packageName &&
                    actual.className == expected.className
            }
    }

    private fun getAssistantStatus(): String {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return "manual"

        val roleManager = getSystemService(RoleManager::class.java)
        if (!roleManager.isRoleAvailable(RoleManager.ROLE_ASSISTANT)) {
            return "unsupported"
        }
        return if (roleManager.isRoleHeld(RoleManager.ROLE_ASSISTANT)) {
            "active"
        } else {
            "available"
        }
    }

    private fun requestAssistantRole(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            if (openAssistantSettings()) {
                result.success(false)
            } else {
                result.error(
                    "assistant_settings_unavailable",
                    "Android assistant settings are unavailable.",
                    null
                )
            }
            return
        }

        val roleManager = getSystemService(RoleManager::class.java)
        if (!roleManager.isRoleAvailable(RoleManager.ROLE_ASSISTANT)) {
            result.success(false)
            return
        }
        if (roleManager.isRoleHeld(RoleManager.ROLE_ASSISTANT)) {
            result.success(true)
            return
        }
        if (pendingRoleRequest != null) {
            result.error(
                "assistant_role_request_active",
                "An assistant role request is already active.",
                null
            )
            return
        }

        pendingRoleRequest = result
        startActivityForResult(
            roleManager.createRequestRoleIntent(RoleManager.ROLE_ASSISTANT),
            ASSISTANT_ROLE_REQUEST_CODE
        )
    }

    private fun openAssistantSettings(): Boolean {
        val candidates = listOf(
            Intent(Settings.ACTION_VOICE_INPUT_SETTINGS),
            Intent(Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS),
            Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.parse("package:$packageName")
            )
        )

        for (candidate in candidates) {
            try {
                startActivity(candidate)
                return true
            } catch (_: ActivityNotFoundException) {
                // Try the next settings destination.
            }
        }
        return false
    }

    /** Builds the same mailto: intent [composeEmailIntent] does on the Dart
     *  side and hands it to the OS mail app. `to` stays verbatim in the
     *  opaque part; subject/body/cc values are percent-encoded per part with
     *  Dart's Uri.encodeComponent leave-set, and the cc list is comma-joined
     *  with literal separators. */
    private fun composeDeviceEmail(call: MethodCall, result: MethodChannel.Result) {
        val to = call.argument<String>("to") ?: ""
        val subject = call.argument<String>("subject") ?: ""
        val body = call.argument<String>("body") ?: ""
        val cc = call.argument<List<String>>("cc") ?: emptyList()

        val segments = mutableListOf(
            "subject=" + Uri.encode(subject, URI_COMPONENT_LEAVE_CHARS),
            "body=" + Uri.encode(body, URI_COMPONENT_LEAVE_CHARS)
        )
        if (cc.isNotEmpty()) {
            segments.add(
                "cc=" + cc.map { Uri.encode(it.trim(), URI_COMPONENT_LEAVE_CHARS) }
                    .joinToString(",")
            )
        }
        val intent = Intent(
            Intent.ACTION_SENDTO,
            Uri.parse("mailto:$to?${segments.joinToString("&")}")
        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

        try {
            startActivity(intent)
            result.success(true)
        } catch (error: ActivityNotFoundException) {
            result.error("no_mail_app", "No mail app available on this device", null)
        } catch (error: SecurityException) {
            result.error(
                "security_exception",
                error.message ?: "Launching the mail app was not allowed.",
                null
            )
        }
    }

    /** Package names go through the app launcher; anything else that carries
     *  a scheme is treated as a deep link. Unresolvable targets and missing
     *  handlers surface `app_not_installed` in both cases. */
    private fun openDeviceApp(call: MethodCall, result: MethodChannel.Result) {
        val target = call.argument<String>("target") ?: ""
        val launch = resolveOpenIntent(target)

        if (launch == null) {
            result.error(
                "app_not_installed",
                "No app installed for this target: $target",
                null
            )
            return
        }

        try {
            startActivity(launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            result.success(true)
        } catch (error: ActivityNotFoundException) {
            result.error(
                "app_not_installed",
                "No app installed to handle this target: $target",
                null
            )
        } catch (error: SecurityException) {
            result.error(
                "security_exception",
                error.message ?: "Opening this app was not allowed.",
                null
            )
        }
    }

    /** Launch-intent carrier shared by [openDeviceApp] and the
     *  `apps.screenshot` package pre-launch: packages resolve through the
     *  launcher, scheme-carrying targets through an action-view intent. */
    private fun resolveOpenIntent(target: String): Intent? {
        return if (target.matches(PACKAGE_NAME_PATTERN.toRegex())) {
            packageManager.getLaunchIntentForPackage(target)
        } else {
            val link = Uri.parse(target)
            if (link.scheme.isNullOrBlank()) {
                null
            } else {
                Intent(Intent.ACTION_VIEW, link)
            }
        }
    }

    /** `apps.screenshot` host. Optionally launches [package] first and lets
     *  it settle, then captures through the accessibility service — one
     *  frame, or a scroll-and-stitch tall capture when `scroll` is true.
     *  The accessibility instance is an in-process singleton, so the
     *  capture callback completes the pending Flutter method call directly.
     *  Error codes: `screen_capture_service_off`, `app_not_installed`,
     *  `security_exception`, `screenshot_failed`. */
    private fun screenshotDeviceTools(call: MethodCall, result: MethodChannel.Result) {
        val packageArg = call.argument<String>("package")?.trim()
        val scroll = call.argument<Boolean>("scroll") ?: false
        var settled = false

        fun replySuccess(path: String, frames: Int) {
            if (settled) return
            settled = true
            result.success(mapOf("path" to path, "frames" to frames))
        }

        fun replyCaptureFailed() {
            if (settled) return
            settled = true
            result.error(
                SCREENSHOT_FAILED_CODE,
                "Screen capture failed on this device.",
                null
            )
        }

        fun performCapture() {
            val service = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                ScreenCaptureAccessibilityService.instance
            } else {
                null
            }
            if (service == null) {
                if (settled) return
                settled = true
                result.error(
                    SCREEN_CAPTURE_OFF_CODE,
                    "LocalMind's Screen Capture accessibility service is not enabled.",
                    null
                )
                return
            }
            if (scroll) {
                service.captureScrollingScreens { path, frames ->
                    if (path == null) replyCaptureFailed() else replySuccess(path, frames)
                }
            } else {
                service.captureScreenTo(
                    ScreenCaptureAccessibilityService.TOOL_SCREENSHOTS_DIR,
                    "tool"
                ) { path ->
                    if (path == null) replyCaptureFailed() else replySuccess(path, 1)
                }
            }
        }

        if (packageArg.isNullOrEmpty()) {
            performCapture()
            return
        }

        val launch = resolveOpenIntent(packageArg)
        if (launch == null) {
            if (settled) return
            settled = true
            result.error(
                "app_not_installed",
                "No app installed for this target: $packageArg",
                null
            )
            return
        }
        try {
            startActivity(launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        } catch (error: ActivityNotFoundException) {
            if (settled) return
            settled = true
            result.error(
                "app_not_installed",
                "No app installed to handle this target: $packageArg",
                null
            )
            return
        } catch (error: SecurityException) {
            if (settled) return
            settled = true
            result.error(
                "security_exception",
                error.message ?: "Opening this app was not allowed.",
                null
            )
            return
        }
        // Let the app render before the screen is captured.
        mainHandler.postDelayed(::performCapture, SCREENSHOT_LAUNCH_SETTLE_MS)
    }

    /** Whole ring, newest-first, as JSON-ready rows. Filtering/formatting
     *  stays Dart-side; a disconnected listener yields an empty list. */
    private fun notificationsSnapshot(): List<Map<String, Any?>> {
        val service = NotificationsListenerService.instance ?: return emptyList()
        return try {
            service.snapshot().map {
                mapOf(
                    "packageName" to it.packageName,
                    "title" to it.title,
                    "text" to it.text,
                    "postedAtMillis" to it.postedAtMillis
                )
            }
        } catch (error: Exception) {
            Log.w("LocalMindNotif", "Ring snapshot read failed: $error")
            emptyList()
        }
    }

    /** [label, package] rows for the model, ordered alphabetically by label.
     *  Rows without usable metadata (hidden/stripped system components) are
     *  skipped rather than listed with blank names. */
    private fun listInstalledDeviceApps(result: MethodChannel.Result) {
        try {
            val rows = packageManager.getInstalledPackages(0)
                .mapNotNull { info ->
                    val appInfo = info.applicationInfo ?: return@mapNotNull null
                    val label = runCatching {
                        packageManager.getApplicationLabel(appInfo).toString()
                    }.getOrNull() ?: return@mapNotNull null
                    mapOf("label" to label, "package" to info.packageName)
                }
                .sortedBy { (it["label"] ?: "").toString().lowercase() }
            result.success(rows)
        } catch (error: SecurityException) {
            result.error(
                "security_exception",
                error.message ?: "Listing installed apps was not allowed.",
                null
            )
        }
    }


    /** Receive a share-sheet payload from another app; files get copied into
     *  the app cache so the sender can be released, delivery waits for Dart. */
    private fun captureSharePayload(intent: Intent?) {
        val action = intent?.action
        val payloadMap: MutableMap<String, Any?> = mutableMapOf()
        when (action) {
            Intent.ACTION_SEND -> {
                val text: CharSequence? = intent.getStringExtra(Intent.EXTRA_TEXT)
                val stream: Uri? = if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION") intent.getParcelableExtra(Intent.EXTRA_STREAM)
                }
                when {
                    stream != null -> {
                        val type = intent.type ?: "application/octet-stream"
                        val path = copyStreamToShareCache(stream, type) ?: return
                        payloadMap["kind"] = "file"
                        payloadMap["path"] = path
                        payloadMap["mimeType"] = type
                    }
                    text != null && text.isNotBlank() -> {
                        payloadMap["kind"] = "text"
                        payloadMap["text"] = text.toString()
                    }
                    else -> return
                }
            }
            Intent.ACTION_SEND_MULTIPLE -> {
                val streams: ArrayList<Uri>? = if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION") intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM)
                }
                val uris = streams ?: return
                val copied = mutableListOf<String>()
                val types = mutableListOf<String>()
                for (uri in uris) {
                    val type = contentResolver.getType(uri) ?: "application/octet-stream"
                    val path = copyStreamToShareCache(uri, type) ?: continue
                    copied.add(path)
                    types.add(type)
                }
                if (copied.isEmpty()) return
                payloadMap["kind"] = "files"
                payloadMap["paths"] = copied
                payloadMap["mimeTypes"] = types
            }
            else -> return
        }

        // Newest share wins: a superseded stash (text or copied files) is
        // released before being replaced.
        pendingSharePayload?.let { releaseSharePayload(it) }
        pendingSharePayload = payloadMap
    }

    private fun copyStreamToShareCache(source: Uri, mimeType: String): String? {
        return try {
            shareIoExecutor.submit<String?> {
                val dir = java.io.File(cacheDir, "share")
                if (!dir.exists()) dir.mkdirs()
                val extension = when {
                    mimeType.endsWith("jpeg") || mimeType.endsWith("jpg") -> ".jpg"
                    mimeType.endsWith("png") -> ".png"
                    mimeType.endsWith("gif") -> ".gif"
                    mimeType.endsWith("webp") -> ".webp"
                    mimeType.endsWith("pdf") -> ".pdf"
                    mimeType.endsWith("text") -> ".txt"
                    else -> ""
                }
                val target = java.io.File(dir, "shared_${System.currentTimeMillis()}$extension")
                contentResolver.openInputStream(source)?.use { input ->
                    target.outputStream().use { output -> input.copyTo(output) }
                } ?: return@submit null
                target.absolutePath
            }.get()
        } catch (error: Exception) {
            Log.w("LocalMindShare", "Share copy failed: $error")
            null
        }
    }

    private fun releaseSharePayload(payload: Map<String, Any?>) {
        val paths = mutableListOf<String>()
        (payload["path"] as? String)?.let(paths::add)
        (payload["paths"] as? List<*>)?.forEach { (it as? String)?.let(paths::add) }
        for (path in paths) {
            try {
                java.io.File(path).delete()
            } catch (_: Exception) {
            }
        }
    }

    private fun deliverSharePayload() {
        val payload = pendingSharePayload ?: return
        val channel = shareChannel ?: return

        channel.invokeMethod(
            "shareReceived",
            mapOf("payload" to payload),
            object : MethodChannel.Result {
                override fun success(result: Any?) {
                    if (result != null) {
                        pendingSharePayload = null
                    }
                }

                override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) = Unit

                override fun notImplemented() = Unit
            }
        )
    }

    /** Deliver-or-stash for [NativeAskLocalSink.submit] (AskLocalTextActivity
     *  hand-offs): the payload pushes to Dart as `askLocalRequestArrived` and
     *  is cleared only via the truthy ack; a missing/unready engine (or a
     *  null reply = no Dart handler) keeps it stashed for the
     *  `consumePendingAskLocal` pull. Newest request wins. */
    private fun pushAskLocalRequest(payload: Map<String, Any?>) {
        val channel = askLocalChannel
        if (channel == null) {
            Log.w("LocalMindAskLocal", "Ask Local request arrived with no engine; stashed")
            NativeAskLocalSink.pending = payload
            return
        }
        NativeAskLocalSink.pending = payload
        Log.i(
            "LocalMindAskLocal",
            "pushAskLocalRequest: invoking Dart (selLen=${payload["selectedText"]?.toString()?.length}, capture=${payload["capturePath"]})"
        )
        channel.invokeMethod(
            "askLocalRequestArrived",
            payload,
            object : MethodChannel.Result {
                override fun success(result: Any?) {
                    Log.i("LocalMindAskLocal", "pushAskLocalRequest: Dart acked result=$result")
                    if (result != null) {
                        NativeAskLocalSink.pending = null
                    }
                }

                override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                    Log.w("LocalMindAskLocal", "pushAskLocalRequest: Dart errored $errorCode: $errorMessage")
                }

                override fun notImplemented() {
                    Log.w("LocalMindAskLocal", "pushAskLocalRequest: Dart handler NOT INSTALLED")
                }
            }
        )
    }

    /** Re-push a request that landed while no Dart handler was attached;
     *  the stash survives until the push is acked (same dance as
     *  [pushAskLocalRequest]). */
    private fun deliverPendingAskLocal() {
        NativeAskLocalSink.pending?.let(::pushAskLocalRequest)
    }

    /** Ask-local card window torn down without a Dart close request;
     *  pushes the closed event so Dart can clear "card shown" state. */
    private fun notifyAskLocalCardClosed() {
        mainHandler.post {
            try {
                askLocalClosedSink?.success(true)
            } catch (error: Exception) {
                Log.w("LocalMindAskLocal", "Card-closed event dropped: $error")
            }
        }
    }

    /** `localmind/screen` "readText": one on-demand foreground-app text
     *  read through the accessibility service. A missing service (or the screen
     *  off/locked) answers success(null) so Dart just skips the tick. */
    private fun readScreenText(result: MethodChannel.Result) {
        val service = ScreenCaptureAccessibilityService.instance
        if (service == null) {
            result.success(null)
            return
        }
        service.readScreenText { screen ->
            result.success(
                if (screen != null) mapOf(
                    "packageName" to screen.packageName,
                    "text" to screen.text,
                    "isInteractive" to screen.isInteractive,
                    "windowId" to screen.windowId
                ) else null
            )
        }
    }

    /** Single-frame capture for an already-open card (device_tools
     *  "screenshot" minus the app-launch staging). Null path resolves as a
     *  success(null) so the card opens without a thumbnail instead of an
     *  error dialog. */
    private fun askLocalCaptureNow(result: MethodChannel.Result) {
        val service = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            ScreenCaptureAccessibilityService.instance
        } else {
            null
        }
        if (service == null) {
            result.error(
                SCREEN_CAPTURE_OFF_CODE,
                "LocalMind's Screen Capture accessibility service is not enabled.",
                null
            )
            return
        }
        service.captureScreenTo(AskLocalTextActivity.ASK_LOCAL_SCREENSHOTS_DIR, "ask_local") { path ->
            result.success(path)
        }
    }

    companion object {
        private const val ASSISTANT_ROLE_REQUEST_CODE = 4101
        private const val SCREENSHOT_TIMEOUT_MS = 2000L
        private const val SCREENSHOT_LAUNCH_SETTLE_MS = 1200L
        private const val SCREEN_CAPTURE_OFF_CODE = "screen_capture_service_off"
        private const val SCREENSHOT_FAILED_CODE = "screenshot_failed"
        private const val OVERLAY_PERMISSION_MISSING_CODE = "overlay_permission_missing"
        private const val PACKAGE_NAME_PATTERN = "^[a-z][a-z0-9_]*(\\.[a-z0-9_]+)+\$"
        private const val URI_COMPONENT_LEAVE_CHARS = "-_.!~*'()"
    }
}

/** Simple callback holder between the process-local ask-local entry points
 *  ([AskLocalTextActivity] now, [AskLocalOverlayWindow] since Task 3) and
 *  MainActivity's `localmind/ask_local` channel. [onRequest] routes capture
 *  hand-offs into the Dart main engine; [pending] keeps the latest request
 *  when no host is attached yet (newest wins, cleared by the consume pull or
 *  an ack); [onOpenOverlay] is the window-show hook (Task 3 installs it);
 *  [onCardClosed] fires when the overlay window dies without a Dart close
 *  request so Dart can reap "card shown" state. */
object NativeAskLocalSink {
    @Volatile var onRequest: ((Map<String, Any?>) -> Unit)? = null

    @Volatile var onOpenOverlay: ((capturePath: String?, selectedText: String, requestId: String?, bootstrap: Map<String, Any?>?) -> Boolean)? = null

    @Volatile var onCardClosed: (() -> Unit)? = null

    /** The main engine's `localmind/ask_local` channel: the card window's
     *  execute-tool forward + capture-now hook bridge into the MAIN Dart
     *  (Task 4 channels). */
    @Volatile var mainDartBridge: MethodChannel? = null

    @Volatile var captureNowHook: ((MethodChannel.Result) -> Unit)? = null

    @Volatile var pending: Map<String, Any?>? = null

    fun submit(payload: Map<String, Any?>) {
        val handler = onRequest
        if (handler == null) {
            Log.w("LocalMindAskLocal", "Ask Local request arrived with no host; stashed")
            pending = payload
            return
        }
        handler(payload)
    }

    fun consumePending(): Map<String, Any?>? {
        val stash = pending
        pending = null
        return stash
    }
}
