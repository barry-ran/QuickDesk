package com.quickcoder.quickdesk_android

import android.content.Context
import android.content.Intent
import android.hardware.display.DisplayManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.provider.Settings
import android.text.TextUtils
import android.util.Log
import android.view.Display
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.webrtc.PeerConnectionFactory
import rikka.shizuku.Shizuku

/**
 * 注册平台通道：
 *   quickdesk/host_network   —— 默认网络恢复后提示被控端提前重试
 *   quickdesk/screen_capture —— 屏幕采集前台服务的启停
 *   quickdesk/host_identity  —— Chromium SPAKE2 Host 证书（见 HostIdentity）
 *   quickdesk/input          —— 被控端输入注入（见 InputRouter）+ 权限引导
 *   quickdesk/webrtc_config  —— 注入 WebRTC field trials（被控端 playout-delay）
 */
class MainActivity : FlutterActivity() {
    private var transfer: TransferBridge? = null

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (transfer?.folderResult(requestCode, resultCode, data) != true) {
            super.onActivityResult(requestCode, resultCode, data)
        }
    }

    private var inputChannel: MethodChannel? = null
    private var screenChannel: MethodChannel? = null
    private var displayManager: DisplayManager? = null
    private var captureId: String? = null
    private var captureDisplay: Int? = null
    private var networkChannel: MethodChannel? = null
    private var connectivityManager: ConnectivityManager? = null
    private val networkCallback = object : ConnectivityManager.NetworkCallback() {
        private var validated: Network? = null

        override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
            if (!capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)) {
                if (validated == network) validated = null
                return
            }
            if (validated == network) return
            validated = network
            runOnUiThread {
                networkChannel?.invokeMethod("available", null)
            }
        }

        override fun onLost(network: Network) {
            if (validated == network) validated = null
        }
    }

    private fun captureEnded(displayId: Int) {
        if (displayId != captureDisplay) return
        val id = captureId ?: return
        captureId = null
        captureDisplay = null
        screenChannel?.invokeMethod("captureEnded", id)
    }

    // 屏幕旋转/分辨率变化 → 通知 Dart 重发 VideoLayout（被控端坐标系随之更新）
    private val displayListener = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) {
            // flutter_webrtc 1.8.0 未转发 MediaProjection.onStop，仅跟踪
            // 本次授权后由 OrientationAwareScreenCapturer 创建的虚拟屏。
            if (captureId == null || captureDisplay != null) return
            val display = displayManager?.getDisplay(displayId) ?: return
            if (display.name == "WebRTC_ScreenCapture" &&
                display.flags and Display.FLAG_PRESENTATION != 0
            ) {
                captureDisplay = displayId
            }
        }

        override fun onDisplayRemoved(displayId: Int) {
            captureEnded(displayId)
        }

        override fun onDisplayChanged(displayId: Int) {
            if (displayId == captureDisplay &&
                displayManager?.getDisplay(displayId)?.state == Display.STATE_OFF
            ) {
                captureEnded(displayId)
            }
            if (displayId != Display.DEFAULT_DISPLAY) return
            val (w, h) = realScreenSize()
            screenChannel?.invokeMethod("displayChanged", mapOf("width" to w, "height" to h))
        }
    }

    private val permissionListener =
        Shizuku.OnRequestPermissionResultListener { _, grantResult ->
            if (grantResult == android.content.pm.PackageManager.PERMISSION_GRANTED) {
                ShizukuInputInjector.bind()
            }
            inputChannel?.invokeMethod("shizukuPermissionResult", grantResult == 0)
        }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        transfer = TransferBridge(this, messenger)
        networkChannel = MethodChannel(messenger, CHANNEL_NETWORK)
        try {
            val manager = getSystemService(ConnectivityManager::class.java)
            manager?.registerDefaultNetworkCallback(networkCallback)
            connectivityManager = manager
        } catch (error: RuntimeException) {
            // 注册失败时仍使用 Dart 定时退避。
            Log.w("QuickDesk", "Network callback unavailable", error)
        }

        ShizukuInputInjector.init(applicationContext)
        try {
            Shizuku.addRequestPermissionResultListener(permissionListener)
        } catch (_: Throwable) {
        }

        val screenCh = MethodChannel(messenger, CHANNEL_SCREEN)
        screenChannel = screenCh
        displayManager = getSystemService(Context.DISPLAY_SERVICE) as? DisplayManager
        displayManager?.registerDisplayListener(displayListener, null)
        screenCh.setMethodCallHandler { call, result ->
            when (call.method) {
                "startService" -> {
                    ScreenCaptureService.start(applicationContext) { errorMessage ->
                        if (errorMessage == null) {
                            captureId = call.arguments as? String
                            captureDisplay = null
                            result.success(true)
                        } else {
                            result.error(
                                "SCREEN_CAPTURE_SERVICE_START_FAILED",
                                errorMessage,
                                null,
                            )
                        }
                    }
                }
                "stopService" -> {
                    captureId = null
                    captureDisplay = null
                    ScreenCaptureService.stop(applicationContext)
                    result.success(true)
                }
                "getScreenSize" -> {
                    val (w, h) = realScreenSize()
                    result.success(mapOf("width" to w, "height" to h))
                }
                else -> result.notImplemented()
            }
        }

        val webrtcConfigCh = MethodChannel(messenger, CHANNEL_WEBRTC_CONFIG)
        webrtcConfigCh.setMethodCallHandler { call, result ->
            when (call.method) {
                "applyFieldTrials" -> {
                    try {
                        // 前置条件：flutter_webrtc 已完成 PeerConnectionFactory.initialize
                        // （由 Dart 侧 WebRTC.initialize() 保证，它同时加载了 native 库，
                        // 但会把 field trials 重置为空串）。这里重新注入，且必须发生在
                        // 首个视频发送流创建（媒体协商）之前。
                        PeerConnectionFactory.initializeFieldTrials(WEBRTC_FIELD_TRIALS)
                        result.success(true)
                    } catch (error: Throwable) {
                        result.error(
                            "FIELD_TRIALS_FAILED",
                            error.message ?: error.javaClass.simpleName,
                            null,
                        )
                    }
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(messenger, "quickdesk/lan_keys").setMethodCallHandler { call, result ->
            val handle = call.argument<String>("handle")
            if (handle == null || !setOf("open", "agree", "close").contains(call.method)) {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val peer = call.argument<ByteArray>("peer")
            Thread({
                try {
                    val data: ByteArray? = when (call.method) {
                        "open" -> LanKeyExchange.open(handle)
                        "agree" -> LanKeyExchange.agree(handle, peer)
                        else -> { LanKeyExchange.close(handle); null }
                    }
                    runOnUiThread { result.success(data) }
                } catch (_: Exception) {
                    runOnUiThread { result.error("KEY_EXCHANGE_FAILED", "LAN key exchange failed", null) }
                }
            }, "quickdesk-lan-keys").start()
        }

        val identityCh = MethodChannel(messenger, CHANNEL_HOST_IDENTITY)
        identityCh.setMethodCallHandler { call, result ->
            when (call.method) {
                "getCertificate" -> {
                    Thread({
                        try {
                            val certificate = HostIdentity.getOrCreateCertificate()
                            runOnUiThread { result.success(certificate) }
                        } catch (error: Throwable) {
                            runOnUiThread {
                                result.error(
                                    "HOST_IDENTITY_UNAVAILABLE",
                                    error.message ?: error.javaClass.simpleName,
                                    null,
                                )
                            }
                        }
                    }, "quickdesk-host-identity").start()
                }
                else -> result.notImplemented()
            }
        }

        val inputCh = MethodChannel(messenger, CHANNEL_INPUT)
        inputChannel = inputCh
        inputCh.setMethodCallHandler { call, result ->
            when (call.method) {
                // ---- 无障碍 ----
                "isAccessibilityEnabled" -> result.success(isAccessibilityEnabled())
                "openAccessibilitySettings" -> {
                    startActivity(
                        Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                    )
                    result.success(true)
                }
                // ---- Shizuku ----
                "isShizukuRunning" -> result.success(ShizukuInputInjector.isShizukuRunning())
                "hasShizukuPermission" -> result.success(ShizukuInputInjector.hasPermission())
                "isShizukuAvailable" -> result.success(ShizukuInputInjector.isAvailable())
                "requestShizukuPermission" -> {
                    ShizukuInputInjector.requestPermission()
                    result.success(true)
                }
                "bindShizuku" -> {
                    ShizukuInputInjector.bind()
                    result.success(true)
                }
                // ---- 注入（自动选后端）----
                "injectMouse" -> {
                    InputRouter.routeMouse(
                        call.argument<Int>("x") ?: 0,
                        call.argument<Int>("y") ?: 0,
                        call.argument<Int>("button") ?: 0,
                        call.argument<Int>("buttonDown") ?: -1,
                        (call.argument<Double>("wheelDeltaY") ?: 0.0).toFloat(),
                        result,
                    )
                }
                "injectKey" -> {
                    InputRouter.routeKey(
                        call.argument<Int>("usbKeycode") ?: 0,
                        call.argument<Boolean>("pressed") ?: false,
                        result,
                    )
                }
                "injectText" -> {
                    InputRouter.routeText(call.argument<String>("text") ?: "", result)
                }
                "globalAction" -> {
                    val svc = InputAccessibilityService.instance
                    if (svc == null) {
                        result.error("NO_A11Y", "Accessibility service not running", null)
                    } else {
                        when (call.argument<String>("action")) {
                            "back" -> svc.performBack()
                            "home" -> svc.performHome()
                            "recents" -> svc.performRecents()
                        }
                        result.success(true)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    /** 真实屏幕像素尺寸（含旋转），供 flutter_webrtc 采集尺寸缺失时兜底。 */
    private fun realScreenSize(): Pair<Int, Int> {
        return try {
            if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.R) {
                val bounds = windowManager.currentWindowMetrics.bounds
                Pair(bounds.width(), bounds.height())
            } else {
                val metrics = android.util.DisplayMetrics()
                @Suppress("DEPRECATION")
                windowManager.defaultDisplay.getRealMetrics(metrics)
                Pair(metrics.widthPixels, metrics.heightPixels)
            }
        } catch (_: Throwable) {
            Pair(0, 0)
        }
    }

    /** 检查本应用的无障碍服务是否已被用户启用。 */
    private fun isAccessibilityEnabled(): Boolean {
        val expected = "$packageName/$packageName.InputAccessibilityService"
        val enabled = try {
            Settings.Secure.getInt(contentResolver, Settings.Secure.ACCESSIBILITY_ENABLED)
        } catch (e: Settings.SettingNotFoundException) {
            0
        }
        if (enabled != 1) return false
        val services = Settings.Secure.getString(
            contentResolver,
            Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES,
        ) ?: return false
        val splitter = TextUtils.SimpleStringSplitter(':')
        splitter.setString(services)
        for (component in splitter) {
            if (component.equals(expected, ignoreCase = true)) return true
        }
        return false
    }

    override fun onDestroy() {
        networkChannel = null
        connectivityManager?.unregisterNetworkCallback(networkCallback)
        connectivityManager = null
        transfer?.dispose()
        transfer = null
        try {
            Shizuku.removeRequestPermissionResultListener(permissionListener)
        } catch (_: Throwable) {
        }
        try {
            displayManager?.unregisterDisplayListener(displayListener)
        } catch (_: Throwable) {
        }
        super.onDestroy()
    }

    companion object {
        private const val CHANNEL_NETWORK = "quickdesk/host_network"
        private const val CHANNEL_SCREEN = "quickdesk/screen_capture"
        private const val CHANNEL_HOST_IDENTITY = "quickdesk/host_identity"
        private const val CHANNEL_INPUT = "quickdesk/input"
        private const val CHANNEL_WEBRTC_CONFIG = "quickdesk/webrtc_config"

        /**
         * 强制视频发送端把 playout-delay RTP 扩展写为 {0,0}，对齐 Chromium
         * remoting host（webrtc_video_encoder_wrapper.cc 中
         * SetPlayoutDelay(VideoPlayoutDelay::Minimal())）。桌面 quickdesk_client
         * 的 WebrtcVideoRendererAdapter::OnFrame 断言帧渲染时间不得晚于当前
         * 时刻（致命 NOTREACHED）；不带该扩展时对端 jitter buffer 会排出
         * "未来"的渲染时间，首帧后客户端进程即崩溃断线。
         */
        private const val WEBRTC_FIELD_TRIALS =
            "WebRTC-ForceSendPlayoutDelay/min_ms:0,max_ms:0/"
    }
}
