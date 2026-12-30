package com.github.pacalini.pica_comic

import android.app.Activity
import android.app.NotificationManager
import android.content.ActivityNotFoundException
import android.os.Build
import android.os.Bundle
import android.util.Log
import android.view.Display
import android.view.KeyEvent
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.GeneratedPluginRegistrant
import com.github.pacalini.pica_comic.animated.AnimatedTextureManager
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Environment
import android.Manifest
import android.provider.DocumentsContract
import android.provider.Settings
import androidx.core.content.ContextCompat
import androidx.glance.appwidget.GlanceAppWidgetManager
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.CancellationException
import kotlin.math.abs

class MainActivity: FlutterFragmentActivity() {
    var volumeListen = VolumeListen()
    var listening = false
    private var pendingDirectoryResult: MethodChannel.Result? = null
    private var pendingStorageAccessResult: MethodChannel.Result? = null
    private val widgetScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val widgetUpdates = Mutex()
    private var widgetChannel: MethodChannel? = null
    private var pendingWidgetAction: String? = null
    private var migrationChannel: MethodChannel? = null
    private var pendingIncomingBackupPath: String? = null
    private var animatedTextureManager: AnimatedTextureManager? = null
    // 当前屏幕刷新率策略："auto"（同分辨率下取最高刷新率）或 "60"（锁定最接近 60Hz 的模式）
    private var refreshRatePolicy: String = REFRESH_POLICY_AUTO
    // 最近一次已写入窗口的刷新率目标，用于跳过无意义的重复设置
    private var refreshRateApplied = false
    private var appliedDisplayModeId = -1
    private var appliedRefreshRate = 0f


    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        GeneratedPluginRegistrant.registerWith(flutterEngine)

        val channel = EventChannel(flutterEngine.dartExecutor.binaryMessenger, "com.github.pacalini.pica_comic/volume")
        channel.setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    listening = true
                    volumeListen.whenUp = {
                        events.success(1)
                    }
                    volumeListen.whenDown = {
                        events.success(2)
                    }
                }
                override fun onCancel(arguments: Any?) {
                    listening = false
                    volumeListen = VolumeListen()
                }
        })
        //拦截或解除屏幕截图（支持热切换，无需重启 App）
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger,"com.github.pacalini.pica_comic/screenshot").setMethodCallHandler{
                call, res ->
            if (call.method == "allowScreenshot") {
                window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
            } else {
                window.setFlags(WindowManager.LayoutParams.FLAG_SECURE, WindowManager.LayoutParams.FLAG_SECURE)
            }
            res.success(null)
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger,"com.github.pacalini.pica_comic/secure").setMethodCallHandler{
                _, _ ->
            window.setFlags(WindowManager.LayoutParams.FLAG_SECURE, WindowManager.LayoutParams.FLAG_SECURE)
        }
        //获取cpu架构
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger,"com.github.pacalini.pica_comic/device").setMethodCallHandler{
                _, res ->
            res.success(getDeviceInfo())
        }
        //获取http代理
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger,"com.github.pacalini.pica_comic/proxy").setMethodCallHandler{
                _, res ->
            res.success(getProxy())
        }
        //保持屏幕常亮
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger,"com.github.pacalini.pica_comic/keepScreenOn").setMethodCallHandler{
                call, _ ->
            if(call.method == "set")
                window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            else
                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }

        //屏幕刷新率策略通道：仅使用 Android 标准 API，不支持或老机型自动降级
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            DISPLAY_CHANNEL,
        ).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "setRefreshRateMode" -> {
                        val mode = normalizeRefreshPolicy(call.argument<String>("mode"))
                        val changed = mode != refreshRatePolicy
                        refreshRatePolicy = mode
                        val applied = applyRefreshRatePolicy(force = changed)
                        result.success(applied)
                    }
                    "getRefreshRateInfo" -> result.success(collectRefreshRateInfo())
                    else -> result.notImplemented()
                }
            } catch (error: Throwable) {
                Log.w(TAG, "display channel failed: ${call.method}", error)
                // 任何异常都静默降级，避免影响 Dart 侧业务
                if (call.method == "getRefreshRateInfo") {
                    result.success(collectRefreshRateInfo())
                } else {
                    result.success(false)
                }
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            DOWNLOAD_SERVICE_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    val intent = Intent(applicationContext, DownloadForegroundService::class.java).apply {
                        putExtra(
                            DownloadForegroundService.EXTRA_TITLE,
                            call.argument<String>("title") ?: "下载中",
                        )
                        putExtra(
                            DownloadForegroundService.EXTRA_CONTENT,
                            call.argument<String>("content") ?: "",
                        )
                    }
                    try {
                        DownloadForegroundService.stopRequested = false
                        ContextCompat.startForegroundService(applicationContext, intent)
                        result.success(true)
                    } catch (error: Exception) {
                        result.error("start_failed", error.message, null)
                    }
                }
                "stop" -> {
                    val intent = Intent(applicationContext, DownloadForegroundService::class.java)
                    DownloadForegroundService.stopRequested = true
                    val stopped = if (DownloadForegroundService.isRunning) {
                        applicationContext.stopService(intent)
                    } else {
                        true
                    }
                    applicationContext.getSystemService(NotificationManager::class.java)
                        .cancel(DownloadForegroundService.NOTIFICATION_ID)
                    result.success(stopped)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger,"pica_comic/settings").setMethodCallHandler{
                call, res ->
            if (call.method == "downloadFreeBytes") {
                val path = call.arguments as? String
                res.success(path?.let { java.io.File(it).usableSpace })
                return@setMethodCallHandler
            }
            if (call.method == "backupFreeBytes") {
                res.success(cacheDir.usableSpace)
                return@setMethodCallHandler
            }
            if(call.method == "link") {
                val primary = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    Intent(
                        android.provider.Settings.ACTION_APP_OPEN_BY_DEFAULT_SETTINGS,
                        Uri.parse("package:$packageName"),
                    )
                } else {
                    Intent(
                        android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                        Uri.parse("package:$packageName"),
                    )
                }
                try {
                    startActivity(primary)
                } catch (_: android.content.ActivityNotFoundException) {
                    try {
                        startActivity(
                            Intent(
                                android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                Uri.parse("package:$packageName"),
                            ),
                        )
                    } catch (_: Exception) {
                        // 精简 ROM 无应用详情页时静默降级，避免主线程闪退
                    }
                }
                res.success(null)
            } else if(call.method == "files") {
                val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    Intent(android.provider.Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION)
                } else {
                    Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                }
                intent.data = Uri.parse("package:$packageName")
                try {
                    startActivity(intent)
                } catch (_: android.content.ActivityNotFoundException) {
                    try {
                        startActivity(
                            Intent(
                                android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                Uri.parse("package:$packageName"),
                            ),
                        )
                    } catch (_: Exception) {
                        // 精简 ROM 缺失权限设置页时避免闪退
                    }
                }
                res.success(null)
            } else if(call.method == "files_check") {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    res.success(Environment.isExternalStorageManager())
                } else {
                    res.success(
                        ContextCompat.checkSelfPermission(this, Manifest.permission.READ_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED
                            && ContextCompat.checkSelfPermission(this, Manifest.permission.WRITE_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED)
                }
            }

        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, DIRECTORY_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "ensureStorageAccess" -> ensureStorageAccess(result)
                    "pickDirectory" -> pickDirectory(result)
                    "openDirectory" -> {
                        val path = call.arguments as? String
                        result.success(path != null && openDirectory(path))
                    }
                    else -> result.notImplemented()
                }
            }

        widgetChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            ANDROID_WIDGET_CHANNEL,
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "updateHistorySnapshot" -> {
                        val snapshot = call.argument<String>("snapshot")
                        if (snapshot == null) {
                            result.success(null)
                        } else {
                            widgetScope.launch {
                                try {
                                    // Serialize saves in arrival order without blocking the UI.
                                    widgetUpdates.withLock {
                                        withContext(Dispatchers.IO) {
                                            WidgetDataStore.saveSnapshot(applicationContext, snapshot)
                                            refreshWidget()
                                        }
                                    }
                                    result.success(null)
                                } catch (cancel: CancellationException) {
                                    throw cancel
                                } catch (error: Exception) {
                                    result.error("widget_refresh", "桌面书架刷新失败", null)
                                }
                            }
                        }
                    }
                    "getInitialWidgetAction" -> {
                        val action = pendingWidgetAction
                        pendingWidgetAction = null
                        result.success(if (action.isNullOrEmpty()) null else action)
                    }
                    else -> result.notImplemented()
                }
            }
        }

        migrationChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            MIGRATION_CHANNEL,
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "detectInstalledOldApps" -> result.success(detectInstalledOldApps())
                    "launchApp" -> {
                        val pkg = call.argument<String>("packageName")
                        result.success(!pkg.isNullOrEmpty() && launchInstalledApp(pkg))
                    }
                    "getPendingIncomingBackup" -> {
                        val path = pendingIncomingBackupPath
                        pendingIncomingBackupPath = null
                        result.success(path)
                    }
                    else -> result.notImplemented()
                }
            }
        }

        //动图纹理管理器：先清理旧实例，再为新引擎注册通道
        animatedTextureManager?.disposeAll()
        animatedTextureManager = AnimatedTextureManager(flutterEngine)
    }

    override fun onDestroy() {
        listening = false
        volumeListen = VolumeListen()
        widgetScope.cancel()
        widgetChannel?.setMethodCallHandler(null)
        migrationChannel?.setMethodCallHandler(null)
        pendingDirectoryResult?.success(null)
        pendingDirectoryResult = null
        pendingStorageAccessResult?.success(false)
        pendingStorageAccessResult = null
        animatedTextureManager?.disposeAll()
        animatedTextureManager = null
        super.onDestroy()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleWidgetIntent(intent)
        handleBackupIntent(intent)
    }

    override fun onResume() {
        super.onResume()
        // 回到前台时重新同步当前刷新率策略（部分 ROM 会在切后台后重置窗口属性）
        applyRefreshRatePolicy()
    }

    override fun onPause() {
        // 进入后台后窗口属性可能被系统重置，回前台时必须重新核对并恢复
        refreshRateApplied = false
        super.onPause()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        // 仅在有焦点时同步，避免焦点丢失期间反复修改窗口属性
        if (hasFocus) {
            applyRefreshRatePolicy()
        }
    }

    /** 归一化刷新率策略："60"/"lock60" -> "60"，其余 -> "auto"。 */
    private fun normalizeRefreshPolicy(raw: String?): String {
        val value = raw?.trim()?.lowercase() ?: ""
        return when (value) {
            "60", "lock60", "lock_60", "60hz" -> REFRESH_POLICY_60
            else -> REFRESH_POLICY_AUTO
        }
    }

    /** 获取当前 Activity 所在的 Display（API 30+ 使用 display 属性，低版本回退 defaultDisplay）。 */
    private fun currentDisplay(): Display? {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                display
            } else {
                @Suppress("DEPRECATION")
                windowManager.defaultDisplay
            }
        } catch (error: Throwable) {
            Log.w(TAG, "currentDisplay failed", error)
            null
        }
    }

    /**
     * 应用当前刷新率策略：
     * - 只在与当前模式物理分辨率相同的模式中挑选，绝不切换分辨率；
     * - "auto" 取同分辨率下刷新率最高的模式；
     * - "60" 取同分辨率下最接近 60Hz 的模式，并写入 preferredRefreshRate = 60f。
     * - 目标与窗口现有设置一致时直接跳过，避免 onResume/焦点/设置同步重复改窗口属性。
     */
    private fun applyRefreshRatePolicy(force: Boolean = false): Boolean {
        return try {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return false
            val display = currentDisplay() ?: return false
            val modes = display.supportedModes
            if (modes == null || modes.isEmpty()) return false
            val currentMode = display.mode ?: return false
            val width = currentMode.physicalWidth
            val height = currentMode.physicalHeight
            // 仅在同一物理分辨率下选择模式
            val sameResolution = modes.filter {
                it.physicalWidth == width && it.physicalHeight == height
            }
            if (sameResolution.isEmpty()) return false
            val locking60 = refreshRatePolicy == REFRESH_POLICY_60
            val target = if (locking60) {
                // 优先 58~62Hz（兼容 59.94Hz 等 NTSC 档位），无 60Hz 档再取最接近值
                sameResolution
                    .filter { it.refreshRate in 58f..62f }
                    .minByOrNull { abs(it.refreshRate - 60f) }
                    ?: sameResolution.minByOrNull { abs(it.refreshRate - 60f) }
            } else {
                sameResolution.maxByOrNull { it.refreshRate }
            } ?: return false
            val targetRate = if (locking60 && target.refreshRate in 58f..62f) {
                60f
            } else {
                target.refreshRate
            }
            // 仅 60Hz 的老设备/场景下 auto 保持系统默认，不做无意义改写
            if (!locking60 && target.refreshRate <= 60.01f) {
                refreshRateApplied = true
                appliedDisplayModeId = target.modeId
                appliedRefreshRate = targetRate
                return true
            }
            val attrs = window.attributes
            val samePreference =
                attrs.preferredDisplayModeId == target.modeId &&
                    abs(attrs.preferredRefreshRate - targetRate) < 0.01f
            if (
                !force &&
                refreshRateApplied &&
                samePreference &&
                appliedDisplayModeId == target.modeId &&
                abs(appliedRefreshRate - targetRate) < 0.01f
            ) {
                return true
            }
            attrs.preferredDisplayModeId = target.modeId
            attrs.preferredRefreshRate = targetRate
            window.attributes = attrs
            refreshRateApplied = true
            appliedDisplayModeId = target.modeId
            appliedRefreshRate = targetRate
            true
        } catch (error: Throwable) {
            Log.w(TAG, "applyRefreshRatePolicy failed", error)
            false
        }
    }

    /** 汇总刷新率信息，供 Dart 侧调试与展示；任何字段获取失败都不抛异常。 */
    private fun collectRefreshRateInfo(): Map<String, Any?> {
        val info = mutableMapOf<String, Any?>(
            "policy" to refreshRatePolicy,
            "supported" to false,
        )
        try {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return info
            val display = currentDisplay() ?: return info
            val modes = display.supportedModes
            val currentMode = display.mode
            val supported = modes != null && modes.isNotEmpty()
            info["supported"] = supported
            if (currentMode != null) {
                info["width"] = currentMode.physicalWidth
                info["height"] = currentMode.physicalHeight
                info["refreshRate"] = currentMode.refreshRate.toDouble()
                info["modeId"] = currentMode.modeId
            }
            if (modes != null) {
                info["modeCount"] = modes.size
                info["refreshRates"] = modes
                    .map { Math.round(it.refreshRate * 100.0) / 100.0 }
                    .distinct()
                    .sorted()
                if (currentMode != null) {
                    // 与当前分辨率一致的模式列表（便于 Dart 侧判断可用刷新率）
                    info["sameResolutionRefreshRates"] = modes
                        .filter {
                            it.physicalWidth == currentMode.physicalWidth &&
                                it.physicalHeight == currentMode.physicalHeight
                        }
                        .map { Math.round(it.refreshRate * 100.0) / 100.0 }
                        .distinct()
                        .sorted()
                }
            }
            val attrs = window.attributes
            info["preferredRefreshRate"] = attrs.preferredRefreshRate.toDouble()
            info["preferredDisplayModeId"] = attrs.preferredDisplayModeId
        } catch (error: Throwable) {
            Log.w(TAG, "collectRefreshRateInfo failed", error)
        }
        return info
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleWidgetIntent(intent)
        handleBackupIntent(intent)
    }

    /** 检测手机上已安装的旧版 PicaComic（自动排除本应用自身包名）。 */
    private fun detectInstalledOldApps(): List<Map<String, String>> {
        val candidates = listOf(
            "com.github.pacalini.pica_comic" to "PicaComic (ccbkv / Pacalini)",
            "com.github.wgh136.pica_comic" to "PicaComic (原版 wgh136)",
            "com.example.pica_comic" to "PicaComic (衍生版)",
            "com.apple.pica_comic" to "PicaComic (衍生版)",
        )
        val found = mutableListOf<Map<String, String>>()
        for ((pkg, defaultLabel) in candidates) {
            if (pkg == packageName) continue
            try {
                val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    packageManager.getPackageInfo(pkg, PackageManager.PackageInfoFlags.of(0))
                } else {
                    @Suppress("DEPRECATION")
                    packageManager.getPackageInfo(pkg, 0)
                }
                val label = info.applicationInfo?.let {
                    packageManager.getApplicationLabel(it)?.toString()
                }?.takeIf { it.isNotBlank() } ?: defaultLabel
                found.add(
                    mapOf(
                        "packageName" to pkg,
                        "appName" to label,
                        "versionName" to (info.versionName ?: ""),
                    )
                )
            } catch (_: PackageManager.NameNotFoundException) {
                // 未安装该包名，静默跳过
            } catch (_: Throwable) {
                // 忽略个别 ROM 权限异常
            }
        }
        return found
    }

    /** 一键拉起已安装的旧版 PicaComic，方便用户导出备份。 */
    private fun launchInstalledApp(targetPackage: String): Boolean {
        return try {
            val launchIntent = packageManager.getLaunchIntentForPackage(targetPackage)
                ?: return false
            launchIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(launchIntent)
            true
        } catch (_: Throwable) {
            false
        }
    }

    /** 接收通过“用其他应用打开 / 分享给 Pica Comic”传入的 .picadata 备份文件。 */
    private fun handleBackupIntent(intent: Intent?) {
        if (intent == null) return
        val uri: Uri? = when (intent.action) {
            Intent.ACTION_VIEW -> {
                val data = intent.data
                if (data != null && data.scheme != "http" && data.scheme != "https") data else null
            }
            Intent.ACTION_SEND -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra(Intent.EXTRA_STREAM)
                }
            }
            else -> null
        }
        if (uri == null) return

        CoroutineScope(Dispatchers.IO).launch {
            val cachedPath = copyIncomingBackupToCache(uri) ?: return@launch
            runOnUiThread {
                val channel = migrationChannel
                if (channel != null) {
                    channel.invokeMethod("onIncomingBackup", cachedPath)
                } else {
                    pendingIncomingBackupPath = cachedPath
                }
            }
        }
    }

    private fun copyIncomingBackupToCache(uri: Uri): String? {
        return try {
            val stream = contentResolver.openInputStream(uri) ?: return null
            stream.use { input ->
                val header = ByteArray(2)
                val readHeader = input.read(header)
                // 仅接收有效 ZIP / .picadata 魔数（PK），防止误把无关文件当作备份弹窗
                if (readHeader < 2 || header[0] != 0x50.toByte() || header[1] != 0x4B.toByte()) {
                    return null
                }
                val outFile = java.io.File(
                    cacheDir,
                    "incoming_backup_${System.currentTimeMillis()}.picadata",
                )
                outFile.outputStream().use { output ->
                    output.write(header, 0, readHeader)
                    input.copyTo(output)
                }
                outFile.absolutePath
            }
        } catch (_: Throwable) {
            null
        }
    }

    private fun handleWidgetIntent(intent: Intent?) {
        val payload = intent?.getStringExtra(WIDGET_ACTION_EXTRA) ?: return
        intent.removeExtra(WIDGET_ACTION_EXTRA)
        val channel = widgetChannel
        if (channel != null) {
            channel.invokeMethod("onWidgetAction", payload, null)
        } else {
            pendingWidgetAction = payload
        }
    }

    private suspend fun refreshWidget() {
        val manager = GlanceAppWidgetManager(applicationContext)
        val widget = HistoryWidget()
        manager.getGlanceIds(HistoryWidget::class.java).forEach { glanceId ->
            widget.update(applicationContext, glanceId)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == DIRECTORY_REQUEST_CODE) {
            val result = pendingDirectoryResult
            pendingDirectoryResult = null
            if (result == null) {
                super.onActivityResult(requestCode, resultCode, data)
                return
            }

            if (resultCode != Activity.RESULT_OK) {
                result.success(null)
                return
            }

            val uri = data?.data
            if (uri == null) {
                result.success(null)
                return
            }

            val flags = data.flags and
                (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            try {
                contentResolver.takePersistableUriPermission(uri, flags)
            } catch (_: SecurityException) {
            }

            val path = treeUriToPath(uri)
            if (path == null) {
                result.error(
                    "unsupported_directory",
                    "Only primary shared-storage folders can be used as a download directory.",
                    uri.toString(),
                )
            } else {
                result.success(path)
            }
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        if (requestCode == STORAGE_PERMISSION_REQUEST_CODE) {
            val result = pendingStorageAccessResult
            pendingStorageAccessResult = null
            result?.success(hasStorageAccess())
            return
        }
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if(listening){
            when (keyCode) {
                KeyEvent.KEYCODE_VOLUME_DOWN -> {
                    volumeListen.down()
                    return true
                }
                KeyEvent.KEYCODE_VOLUME_UP -> {
                    volumeListen.up()
                    return true
                }
            }
        }
        return super.onKeyDown(keyCode, event)
    }

    private fun getDeviceInfo(): String{
        //获取cpu架构从而找到应当下载的app版本
        return Build.SUPPORTED_ABIS[0]
    }

    private fun getProxy(): String{
        val host = System.getProperty("http.proxyHost")
        val port = System.getProperty("http.proxyPort")
        return if(host!=null&&port!=null){
            "$host:$port"
        }else{
            "No Proxy"
        }
    }

    private fun pickDirectory(result: MethodChannel.Result) {
        if (pendingDirectoryResult != null) {
            result.error("busy", "A directory picker is already open.", null)
            return
        }
        pendingDirectoryResult = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
            addFlags(Intent.FLAG_GRANT_PREFIX_URI_PERMISSION)
        }
        try {
            startActivityForResult(intent, DIRECTORY_REQUEST_CODE)
        } catch (error: ActivityNotFoundException) {
            pendingDirectoryResult = null
            result.error("picker_unavailable", error.message, null)
        }
    }

    private fun ensureStorageAccess(result: MethodChannel.Result) {
        if (hasStorageAccess()) {
            result.success(true)
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                startActivity(
                    Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION).apply {
                        data = Uri.parse("package:$packageName")
                    },
                )
            } catch (_: ActivityNotFoundException) {
                startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
            }
            result.success(false)
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            if (pendingStorageAccessResult != null) {
                result.error("busy", "A storage permission request is already open.", null)
                return
            }
            pendingStorageAccessResult = result
            val permissions = if (Build.VERSION.SDK_INT <= Build.VERSION_CODES.P) {
                arrayOf(
                    Manifest.permission.READ_EXTERNAL_STORAGE,
                    Manifest.permission.WRITE_EXTERNAL_STORAGE,
                )
            } else {
                arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
            }
            requestPermissions(permissions, STORAGE_PERMISSION_REQUEST_CODE)
            return
        }
        result.success(true)
    }

    private fun hasStorageAccess(): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            return Environment.isExternalStorageManager()
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val hasRead = checkSelfPermission(Manifest.permission.READ_EXTERNAL_STORAGE) ==
                PackageManager.PERMISSION_GRANTED
            if (!hasRead) {
                return false
            }
            if (Build.VERSION.SDK_INT <= Build.VERSION_CODES.P) {
                return checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) ==
                    PackageManager.PERMISSION_GRANTED
            }
            return true
        }
        return true
    }

    private fun openDirectory(path: String): Boolean {
        val documentUri = pathToPrimaryDocumentUri(path) ?: return false
        val documentId = DocumentsContract.getDocumentId(documentUri)
        val treeUri = DocumentsContract.buildTreeDocumentUri(
            "com.android.externalstorage.documents",
            documentId,
        )
        val treeDocumentUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, documentId)

        val candidates = buildList {
            // 1. 不带 MIME type：部分设备的 DocumentsUI 只注册了纯 content URI 的 VIEW 处理
            add(Intent(Intent.ACTION_VIEW).apply {
                setData(documentUri)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            })
            // 2. 带目录 MIME type 的普通 document URI
            add(Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(documentUri, DocumentsContract.Document.MIME_TYPE_DIR)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            })
            // 3. tree 型 document URI（与 SAF 持久化授权同源，便于授权通过）
            add(Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(treeDocumentUri, DocumentsContract.Document.MIME_TYPE_DIR)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            })
            // 4. 兜底：至少打开系统文件管理器根目录，避免直接提示失败
            add(Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(
                    Uri.parse("content://com.android.externalstorage.documents/root/primary"),
                    "vnd.android.document/root",
                )
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            })
        }
        for (intent in candidates) {
            try {
                startActivity(intent)
                return true
            } catch (_: ActivityNotFoundException) {
            } catch (_: SecurityException) {
            }
        }
        return false
    }

    private fun pathToPrimaryDocumentUri(path: String): Uri? {
        val root = Environment.getExternalStorageDirectory().absolutePath
        if (path != root && !path.startsWith("$root/")) {
            return null
        }
        val relative = path.removePrefix(root).trimStart('/')
        val documentId = if (relative.isEmpty()) "primary:" else "primary:$relative"
        return DocumentsContract.buildDocumentUri(
            "com.android.externalstorage.documents",
            documentId,
        )
    }

    private fun treeUriToPath(uri: Uri): String? {
        if (!DocumentsContract.isTreeUri(uri)) {
            return null
        }
        val treeDocumentId = DocumentsContract.getTreeDocumentId(uri)
        return documentIdToPath(treeDocumentId)
    }

    private fun documentIdToPath(documentId: String): String? {
        val decoded = Uri.decode(documentId)
        if (decoded.startsWith("/")) {
            return decoded
        }

        val separator = decoded.indexOf(':')
        if (separator < 0) {
            return null
        }

        val volume = decoded.substring(0, separator)
        val remainder = decoded.substring(separator + 1)
        val root = Environment.getExternalStorageDirectory().absolutePath

        return when (volume) {
            "primary", "home" -> {
                if (remainder.isEmpty()) root else "$root/$remainder"
            }
            "raw" -> {
                when {
                    remainder.startsWith("/") -> remainder
                    remainder.startsWith("storage/") -> "/$remainder"
                    remainder.isEmpty() -> null
                    else -> "/$remainder"
                }
            }
            else -> {
                val candidate = if (remainder.isEmpty()) {
                    java.io.File("/storage/$volume")
                } else {
                    java.io.File("/storage/$volume/$remainder")
                }
                if (candidate.exists()) candidate.absolutePath else null
            }
        }
    }

    companion object {
        private const val TAG = "PicaDisplayRefresh"
        private const val DISPLAY_CHANNEL = "com.ikura.picacomic/display"
        private const val REFRESH_POLICY_AUTO = "auto"
        private const val REFRESH_POLICY_60 = "60"
        private const val DIRECTORY_CHANNEL = "ezvenera/directory"
        private const val MIGRATION_CHANNEL = "pica_comic/migration"
        private const val DOWNLOAD_SERVICE_CHANNEL =
            "com.github.pacalini.pica_comic/download_service"
        private const val DIRECTORY_REQUEST_CODE = 14021
        private const val STORAGE_PERMISSION_REQUEST_CODE = 14022
    }
}

class VolumeListen{
    var whenUp = fun() {}
    var whenDown = fun() {}
    fun up(){
        whenUp()
    }
    fun down(){
        whenDown()
    }
}
