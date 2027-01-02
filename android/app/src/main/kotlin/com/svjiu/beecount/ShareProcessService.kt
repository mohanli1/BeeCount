package com.svjiu.beecount

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.ArrayDeque
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/**
 * v0.9.1/v0.9.2/v0.9.3 图片后台识别服务：
 *  - 前台服务升级为 dataSync 类型（上传/识别数据），并持有 partial wake lock +
 *    wifi lock，避免无头后台引擎的 HTTPS 请求被系统/ROM 限制或挂起；本服务内部
 *    仍有独立 watchdog 线程的 90 秒超时兜底（不依赖主线程）；
 *  - 低优先级进度通知（bg_share_progress，无声音/震动；正文显示当前阶段）；
 *  - 按需创建无头 FlutterEngine，**用默认入口 main + 参数 `--background-share`**
 *    启动（v0.9.2 修复：V0.9.1 误用 DartEntrypoint 2 参构造，把库 URI 当成
 *    pathToBundle、library=null，引擎在默认 main 库中找不到 backgroundMain，
 *    入口未执行；默认 main 入口始终存在）；
 *  - MethodChannel 握手：Dart main 先询问 isBackgroundEngine → backgroundMain
 *    输出日志 → ready → 原生 process(path) → Dart 返回是否入账成功；
 *  - 串行处理队列，每个任务处理完立即 destroy engine；结束/超时清理进度通知、
 *    移除服务；
 *  - 所有入口 catch Throwable；失败/超时若 Dart 未发结果，由原生发高优先级
 *    兜底失败通知（bg_share_result），绝不永远停在“正在识别截图…”；
 *  - 每一步同步写 filesDir/bg_share.log（+ Logcat tag BgShare）。
 *
 * 不启动任何 Activity（进度通知点击由用户触发 PendingIntent 才打开 MainActivity）。
 */
class ShareProcessService : Service() {
    companion object {
        private const val TAG = "BgShare"
        const val EXTRA_IMAGE_PATH = "image_path"

        /** v46 支付链路：来源 App 包名（快记账增强等调用方通过该 extra 传入；可缺省）。 */
        const val EXTRA_SOURCE_PACKAGE = "beecount_source_package"
        const val ARG_BACKGROUND = "--background-share"

        private const val CHANNEL_ID = "bg_share_progress"
        private const val RESULT_CHANNEL_ID = "bg_share_result"
        private const val NOTIFICATION_ID = 1902
        private const val RESULT_NOTIFICATION_ID = 1903
        // Dart AutoBillingService 的安静进度通知 id（screenshot=1001, text=1002）。
        // 原生兜底时必须一并取消，否则 Dart 卡死/引擎被销毁后可能残留“正在识别”。
        private const val DART_PROGRESS_ID_SCREENSHOT = 1001
        private const val DART_PROGRESS_ID_TEXT = 1002
        private const val METHOD_CHANNEL = "com.svjiu.beecount/bg_share"
        private const val TIMEOUT_MS = 90_000L
        // v0.9.46：看门狗超时后先给 Dart 一个收尾窗口再销毁引擎。
        // 实测进程被系统冻结解冻时，Dart 的 45s 超时与 90s 看门狗几乎同时触发；
        // 立即 cleanupEngine 会把 Dart 正在发起的失败通知（含具体原因）掐掉。
        private const val TIMEOUT_GRACE_MS = 3_000L
        // Dart 已交结果但 process 回调还没回来时的二次清理窗口。
        private const val TIMEOUT_POST_RESULT_MS = 2_000L
        // 识别成功后让 Live Update 停留一会儿再撤掉前台服务，避免“识别成功”一闪而过。
        private const val RESULT_HOLD_MS = 5_000L
        // 发出 Live Update 后等待系统处理完再检查 promoted 标志。
        private const val LIVE_UPDATE_PROMOTION_CHECK_MS = 450L
    }

    private data class ShareTask(val path: String, val sourcePackage: String?)

    private val mainHandler = Handler(Looper.getMainLooper())
    private val pendingTasks = ArrayDeque<ShareTask>()

    @Volatile
    private var currentPath: String? = null

    @Volatile
    private var currentSourcePackage: String? = null
    private var engine: FlutterEngine? = null
    private var channel: MethodChannel? = null
    private var timeoutFuture: ScheduledFuture<*>? = null
    private var heartbeatRunnable: Runnable? = null
    @Volatile
    private var generation = 0
    private var foregroundStarted = false
    @Volatile
    private var serviceDestroyed = false
    private var notificationManager: NotificationManager? = null
    @Volatile
    private var dartResultHandled = false
    private val fallbackNotificationShown = AtomicBoolean(false)
    // v0.9.6：本次任务是否已成功展示“识别成功”Live Update；仅在成功时延迟停止服务。
    @Volatile
    private var liveUpdateResultShown = false
    private var stopDelayRunnable: Runnable? = null

    // v0.9.3：独立 watchdog 线程，不依赖主线程 Looper；即使主线程被 FlutterEngine
    // 启动/销毁或 Dart 卡住，90 秒时也能先发兜底失败通知并取消进度通知。
    private val watchdog = Executors.newSingleThreadScheduledExecutor { r ->
        Thread(r, "BgShareWatchdog").apply { isDaemon = true }
    }
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        try {
            BgShareLog.log(this, "service.onCreate", "ShareProcessService created")
            notificationManager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            createChannels()
            BgShareLog.log(this, "service.channelsReady", "progress+result channels ensured")
            acquireLocks()
        } catch (t: Throwable) {
            BgShareLog.log(this, "error.serviceOnCreate", "${t.javaClass.name}: ${t.message}\n${Log.getStackTraceString(t)}")
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            if (serviceDestroyed) {
                BgShareLog.log(this, "service.onStartCommand", "serviceDestroyed=true, ignore startId=$startId")
                return START_NOT_STICKY
            }
            val path = intent?.getStringExtra(EXTRA_IMAGE_PATH)?.trim()
            val sourcePackage = intent?.getStringExtra(EXTRA_SOURCE_PACKAGE)?.trim()
            cancelScheduledStop()
            BgShareLog.log(
                this,
                "service.onStartCommand",
                "startId=$startId action=${intent?.action} path=${path ?: "null"} " +
                    "sourcePackage=${sourcePackage?.takeIf { it.isNotEmpty() } ?: "-"}",
            )
            ensureForeground()
            if (!foregroundStarted) {
                BgShareLog.log(this, "error.foreground", "foreground not started; show fallback and stop")
                showFallbackResultNotification(
                    timeout = false,
                    reason = getString(R.string.bg_share_foreground_failed_body),
                )
                stopEverything()
                return START_NOT_STICKY
            }
            if (!path.isNullOrEmpty()) {
                if (path != currentPath && pendingTasks.none { it.path == path }) {
                    pendingTasks.addLast(
                        ShareTask(path, sourcePackage?.takeIf { it.isNotEmpty() }),
                    )
                }
                if (currentPath == null) {
                    startNext()
                } else {
                    BgShareLog.log(
                        this,
                        "service.queued",
                        "current=$currentPath pending=${pendingTasks.size} new=$path",
                    )
                }
            } else if (currentPath == null && pendingTasks.isEmpty()) {
                BgShareLog.log(this, "service.emptyStart", "no path and no pending tasks; stop")
                stopEverything()
            }
        } catch (t: Throwable) {
            BgShareLog.log(this, "error.onStartCommand", "${t.javaClass.name}: ${t.message}\n${Log.getStackTraceString(t)}")
            try {
                showFallbackResultNotification(timeout = false)
            } catch (_: Throwable) {
            }
            try {
                stopEverything()
            } catch (_: Throwable) {
            }
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        try {
            BgShareLog.log(this, "service.onDestroy", "ShareProcessService destroying")
            serviceDestroyed = true
            cancelScheduledStop()
            pendingTasks.clear()
            currentPath = null
            cleanupEngine()
            try {
                watchdog.shutdownNow()
            } catch (_: Throwable) {
            }
            releaseLocks()
            try {
                if (foregroundStarted) {
                    stopForegroundCompat()
                    foregroundStarted = false
                }
                notificationManager?.cancel(NOTIFICATION_ID)
            } catch (_: Throwable) {
            }
            BgShareLog.log(this, "service.destroyed", "engine/notification cleanup done")
        } catch (t: Throwable) {
            BgShareLog.log(this, "error.onDestroy", "${t.javaClass.name}: ${t.message}")
        }
        super.onDestroy()
    }

    private fun createChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        ScreenshotLiveUpdate.ensureChannel(this)
        val nm = notificationManager ?: return
        try {
            if (nm.getNotificationChannel(CHANNEL_ID) == null) {
                val channel = NotificationChannel(
                    CHANNEL_ID,
                    getString(R.string.bg_share_channel_name),
                    NotificationManager.IMPORTANCE_LOW,
                ).apply {
                    description = getString(R.string.bg_share_channel_desc)
                    setShowBadge(false)
                    enableVibration(false)
                    setSound(null, null)
                }
                nm.createNotificationChannel(channel)
            }
        } catch (t: Throwable) {
            BgShareLog.log(this, "error.progressChannel", "${t.javaClass.name}: ${t.message}")
        }
        try {
            if (nm.getNotificationChannel(RESULT_CHANNEL_ID) == null) {
                val channel = NotificationChannel(
                    RESULT_CHANNEL_ID,
                    getString(R.string.bg_share_result_channel_name),
                    NotificationManager.IMPORTANCE_HIGH,
                ).apply {
                    description = getString(R.string.bg_share_result_channel_desc)
                    setShowBadge(true)
                }
                nm.createNotificationChannel(channel)
            }
        } catch (t: Throwable) {
            BgShareLog.log(this, "error.resultChannel", "${t.javaClass.name}: ${t.message}")
        }
    }

    private fun buildLaunchPendingIntent(): PendingIntent {
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP
            )
        }
        return PendingIntent.getActivity(
            this,
            0,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    private fun buildProgressNotification(text: String? = null): Notification {
        // v0.9.7：FGS 基础通知始终用旧样式，保证任何系统上都有可见通知；
        // Dart 请求识别中/成功时再单独尝试 Live Update，系统未提升则立刻恢复旧样式。
        return buildLegacyNotification(
            getString(R.string.bg_share_notification_title),
            text ?: getString(R.string.bg_share_notification_text),
        )
    }

    private fun buildLegacyNotification(title: String, text: String): Notification {
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(title)
            .setContentText(text)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setSilent(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)
            .setContentIntent(buildLaunchPendingIntent())
            .build()
    }

    private fun ensureForeground() {
        if (foregroundStarted) return
        try {
            val notification = buildProgressNotification()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
            foregroundStarted = true
            BgShareLog.log(
                this,
                "service.startForeground",
                "startForeground ok type=dataSync id=$NOTIFICATION_ID",
            )
        } catch (t: Throwable) {
            foregroundStarted = false
            BgShareLog.log(this, "error.startForeground", "${t.javaClass.name}: ${t.message}\n${Log.getStackTraceString(t)}")
        }
    }

    private fun updateProgressNotification(text: String) {
        if (!foregroundStarted) return
        try {
            BgShareLog.log(this, "service.stage", text)
            notificationManager?.notify(NOTIFICATION_ID, buildProgressNotification(text))
        } catch (t: Throwable) {
            BgShareLog.log(this, "error.updateProgress", "${t.javaClass.name}: ${t.message}")
        }
    }

    private fun startNext() {
        if (serviceDestroyed || currentPath != null || pendingTasks.isEmpty()) return
        val next = pendingTasks.removeFirst()
        currentPath = next.path
        currentSourcePackage = next.sourcePackage
        startProcessing(next.path)
    }

    private fun startProcessing(path: String) {
        val gen = ++generation
        dartResultHandled = false
        liveUpdateResultShown = false
        fallbackNotificationShown.set(false)
        BgShareLog.log(this, "service.taskStart", "gen=$gen path=$path pending=${pendingTasks.size}")
        updateProgressNotification(getString(R.string.bg_share_stage_starting))

        // v0.9.3：独立 watchdog 线程的 90s 兜底。v0.9.46：触发后先给 Dart
        // 3s 收尾窗口（见 onWatchdogTimeout），不再立刻销毁引擎。
        val future = watchdog.schedule({
            onWatchdogTimeout(path, gen)
        }, TIMEOUT_MS, TimeUnit.MILLISECONDS)
        timeoutFuture = future
        scheduleHeartbeat(gen, path)

        try {
            BgShareLog.log(this, "engine.createStart", "FlutterEngine(applicationContext)")
            val flutterEngine = FlutterEngine(applicationContext)
            engine = flutterEngine
            BgShareLog.log(this, "engine.created", "FlutterEngine created")

            // 先注册通道再执行入口：main() 会先调用 isBackgroundEngine，且 Dart
            // 的 log/ready 也可能很快到来。
            val methodChannel = MethodChannel(
                flutterEngine.dartExecutor.binaryMessenger,
                METHOD_CHANNEL,
            )
            channel = methodChannel
            methodChannel.setMethodCallHandler { call, result ->
                handleDartCall(call, result, path, gen)
            }
            BgShareLog.log(this, "engine.handlerRegistered", "bg_share handler registered before execute")

            // v0.9.2：不用自定义 DartEntrypoint（V0.9.1 误用 2 参构造
            // (pathToBundle, functionName) → library=null → 在默认 main 库
            // 找不到 backgroundMain），改用默认入口 main + 参数；main() 里
            // 根据参数/通道标志转 backgroundMain。
            BgShareLog.log(this, "engine.executeStart", "default entrypoint main + args=[$ARG_BACKGROUND]")
            flutterEngine.dartExecutor.executeDartEntrypoint(
                DartExecutor.DartEntrypoint.createDefault(),
                listOf(ARG_BACKGROUND),
            )
            BgShareLog.log(this, "engine.executeCalled", "executeDartEntrypoint returned; waiting for Dart")
            updateProgressNotification(getString(R.string.bg_share_stage_waiting))
        } catch (t: Throwable) {
            BgShareLog.log(
                this,
                "error.engineStart",
                "${t.javaClass.name}: ${t.message}\n${Log.getStackTraceString(t)}",
            )
            showFallbackResultNotification(
                timeout = false,
                reason = getString(R.string.bg_share_engine_failed_body),
            )
            cleanupEngine()
            currentPath = null
            currentSourcePackage = null
            pendingTasks.clear()
            stopEverything()
        }
    }

    /**
     * v0.9.46：看门狗触发。在 watchdog 线程调用，只负责把“宽限后清理”投递到
     * 主线程；宽限期（TIMEOUT_GRACE_MS）内 Dart 若完成收尾（尤其经 showResult
     * 发出带原因的失败通知），就交给 finishCurrent 正常停服，不再重复发兜底
     * 通知，也不提前销毁引擎。
     */
    private fun onWatchdogTimeout(path: String, gen: Int) {
        try {
            if (serviceDestroyed || currentPath != path || generation != gen) return
            BgShareLog.log(
                this,
                "timeout.waiting",
                "no Dart result within ${TIMEOUT_MS}ms for path=$path; watchdog firing; grace=${TIMEOUT_GRACE_MS}ms",
            )
            mainHandler.postDelayed({
                try {
                    if (serviceDestroyed || currentPath != path || generation != gen) {
                        BgShareLog.log(
                            this,
                            "timeout.graceSkipped",
                            "task already finished within grace path=$path gen=$gen",
                        )
                        return@postDelayed
                    }
                    if (dartResultHandled) {
                        // Dart 已交结果（通知已发），等 process 方法回调触发
                        // finishCurrent；这里只做二次兜底清理，防止引擎卡在收尾。
                        BgShareLog.log(
                            this,
                            "timeout.dartHandled",
                            "Dart result handled within grace; force cleanup in ${TIMEOUT_POST_RESULT_MS}ms",
                        )
                        mainHandler.postDelayed({
                            if (serviceDestroyed || currentPath != path || generation != gen) {
                                return@postDelayed
                            }
                            BgShareLog.log(
                                this,
                                "timeout.forceCleanup",
                                "Dart handled but finishCurrent not received",
                            )
                            finishTimeoutCleanup(path, gen)
                        }, TIMEOUT_POST_RESULT_MS)
                        return@postDelayed
                    }
                    BgShareLog.log(
                        this,
                        "timeout.fallback",
                        "Dart did not handle result within grace; native fallback timeout notification",
                    )
                    showFallbackResultNotification(
                        timeout = true,
                        reason = getString(R.string.bg_share_timeout_body),
                    )
                    finishTimeoutCleanup(path, gen)
                } catch (t: Throwable) {
                    BgShareLog.log(
                        this,
                        "error.timeoutCleanup",
                        "${t.javaClass.name}: ${t.message}\n${Log.getStackTraceString(t)}",
                    )
                    finishTimeoutCleanup(path, gen)
                }
            }, TIMEOUT_GRACE_MS)
        } catch (t: Throwable) {
            BgShareLog.log(
                this,
                "error.timeout",
                "${t.javaClass.name}: ${t.message}\n${Log.getStackTraceString(t)}",
            )
            mainHandler.post {
                try {
                    finishTimeoutCleanup(path, gen)
                } catch (_: Throwable) {
                }
            }
        }
    }

    private fun finishTimeoutCleanup(path: String, gen: Int) {
        try {
            if (serviceDestroyed || currentPath != path || generation != gen) return
            try {
                notificationManager?.cancel(NOTIFICATION_ID)
            } catch (_: Throwable) {
            }
            cleanupEngine()
            currentPath = null
            currentSourcePackage = null
            pendingTasks.clear()
            stopEverything()
        } catch (t: Throwable) {
            BgShareLog.log(
                this,
                "error.timeoutCleanup",
                "${t.javaClass.name}: ${t.message}\n${Log.getStackTraceString(t)}",
            )
            try {
                stopEverything()
            } catch (_: Throwable) {
            }
        }
    }

    private fun scheduleHeartbeat(gen: Int, path: String) {
        var ticks = 0
        val runnable = object : Runnable {
            override fun run() {
                try {
                    if (serviceDestroyed || generation != gen || currentPath != path) return
                    ticks += 1
                    BgShareLog.log(
                        this@ShareProcessService,
                        "service.heartbeat",
                        "still waiting for Dart result (~${ticks * 10}s) path=$path",
                    )
                    mainHandler.postDelayed(this, 10_000L)
                } catch (_: Throwable) {
                }
            }
        }
        heartbeatRunnable = runnable
        mainHandler.postDelayed(runnable, 10_000L)
    }

    private fun postLiveUpdate(
        stage: String,
        notification: Notification,
        fallbackTitle: String,
        fallbackText: String,
        gen: Int,
        result: MethodChannel.Result,
    ) {
        try {
            notificationManager?.notify(NOTIFICATION_ID, notification)
            val titleRes = if (stage == "success") {
                R.string.screenshot_live_update_success_title
            } else {
                R.string.screenshot_live_update_recognizing_title
            }
            BgShareLog.log(
                this,
                "liveUpdate.posted",
                "stage=$stage id=$NOTIFICATION_ID title=${getString(titleRes)}; " +
                    "${ScreenshotLiveUpdate.diagnostics(this)}; " +
                    ScreenshotLiveUpdate.activeState(this, NOTIFICATION_ID),
            )
        } catch (t: Throwable) {
            BgShareLog.log(
                this,
                "error.liveUpdate",
                "stage=$stage ${t.javaClass.name}: ${t.message}",
            )
            result.success(false)
            return
        }
        mainHandler.postDelayed({
            if (serviceDestroyed || generation != gen) return@postDelayed
            try {
                val promoted = ScreenshotLiveUpdate.isPromoted(this, NOTIFICATION_ID)
                val state = ScreenshotLiveUpdate.activeState(this, NOTIFICATION_ID)
                BgShareLog.log(
                    this,
                    "liveUpdate.promotion",
                    "stage=$stage promoted=$promoted $state",
                )
                if (promoted) {
                    if (stage == "success") {
                        liveUpdateResultShown = true
                    }
                    result.success(true)
                    return@postDelayed
                }
                if (stage == "success") {
                    liveUpdateResultShown = false
                }
                // 未被系统提升时恢复旧通知，避免通知栏空窗；只尝试一次，不再延迟重试。
                try {
                    notificationManager?.notify(
                        NOTIFICATION_ID,
                        buildLegacyNotification(fallbackTitle, fallbackText),
                    )
                } catch (t: Throwable) {
                    BgShareLog.log(
                        this,
                        "error.liveUpdateFallback",
                        "${t.javaClass.name}: ${t.message}",
                    )
                }
                BgShareLog.log(
                    this,
                    "liveUpdate.fallback",
                    "stage=$stage not promoted; use legacy notification and plugin",
                )
                result.success(false)
            } catch (t: Throwable) {
                BgShareLog.log(
                    this,
                    "error.liveUpdateCheck",
                    "${t.javaClass.name}: ${t.message}",
                )
                result.success(false)
            }
        }, LIVE_UPDATE_PROMOTION_CHECK_MS)
    }

    private fun handleDartCall(
        call: MethodCall,
        result: MethodChannel.Result,
        path: String,
        gen: Int,
    ) {
        try {
            when (call.method) {
                "isBackgroundEngine" -> {
                    BgShareLog.log(this, "dart.isBackgroundEngine", "native answered true")
                    result.success(true)
                }
                "dataChanged" -> {
                    result.success(null)
                    BgShareLog.log(this, "dart.dataChanged", "background write committed; notify main engine")
                    BgShareBus.notifyDataChanged()
                }
                "log" -> {
                    val args = call.arguments
                    val stage = if (args is Map<*, *>) args["stage"]?.toString() ?: "dart" else "dart"
                    val message = if (args is Map<*, *>) args["message"]?.toString() ?: "" else args?.toString() ?: ""
                    BgShareLog.log(this, "dart.$stage", message)
                    result.success(null)
                }
                "resultHandled" -> {
                    dartResultHandled = true
                    BgShareLog.log(this, "dart.resultHandled", "Dart reports result notification attempted")
                    result.success(null)
                }
                // v0.9.46：后台引擎的失败/结果通知交给原生直接发，不依赖
                // flutter_local_notifications 插件与引擎存活；Dart 把已本地化
                // 的标题与失败原因（body）传过来，原生直接 notify。
                "showResult" -> {
                    val args = call.arguments as? Map<*, *>
                    val title = args?.get("title")?.toString()?.trim().orEmpty()
                    val body = args?.get("body")?.toString()?.trim().orEmpty()
                    val shown = postDartResultNotification(title, body)
                    result.success(shown)
                }
                // v0.9.6：Dart 通知桥接。Android 16+ 命中 Live Updates 时返回 true，
                // Dart 侧不再重复发 flutter_local_notifications 通知；否则返回 false 走旧通知。
                "liveUpdate" -> {
                    val args = call.arguments as? Map<*, *>
                    val stage = args?.get("stage")?.toString() ?: "recognizing"
                    val body = args?.get("body")?.toString() ?: ""
                    val titleRes = if (stage == "success") {
                        R.string.screenshot_live_update_success_title
                    } else {
                        R.string.screenshot_live_update_recognizing_title
                    }
                    val chipRes = if (stage == "success") {
                        R.string.screenshot_live_update_success_chip
                    } else {
                        R.string.screenshot_live_update_recognizing_chip
                    }
                    val notification = ScreenshotLiveUpdate.build(
                        this,
                        stage = stage,
                        title = getString(titleRes),
                        body = body,
                        shortText = getString(chipRes),
                    )
                    if (notification == null) {
                        BgShareLog.log(
                            this,
                            "liveUpdate.unsupported",
                            "stage=$stage; ${ScreenshotLiveUpdate.diagnostics(this)}; fallback to plugin",
                        )
                        result.success(false)
                    } else {
                        val fallbackTitle = if (stage == "success") {
                            getString(R.string.screenshot_live_update_success_title)
                        } else {
                            getString(R.string.bg_share_notification_title)
                        }
                        val fallbackText = if (body.isNotBlank()) {
                            body
                        } else {
                            getString(R.string.bg_share_notification_text)
                        }
                        // v0.9.14：恢复单次发送；未提升则 450ms 后立即回落旧通知，
                        // 不再自动重试/重建前台通知，避免首次触发被拖慢。
                        postLiveUpdate(
                            stage = stage,
                            notification = notification,
                            fallbackTitle = fallbackTitle,
                            fallbackText = fallbackText,
                            gen = gen,
                            result = result,
                        )
                    }
                }
                "cancelLiveUpdate" -> {
                    // 前台服务通知由 finishCurrent/stopEverything 统一清理；这里不取消，
                    // 避免服务还在运行就把 FGS 通知删掉。
                    BgShareLog.log(this, "liveUpdate.cancelSkipped", "background FGS owns notification")
                    result.success(true)
                }
                "ready" -> {
                    BgShareLog.log(this, "dart.ready", "ready received from backgroundMain path=$path")
                    result.success(null)
                    if (!serviceDestroyed && currentPath == path && generation == gen) {
                        updateProgressNotification(getString(R.string.bg_share_stage_connected))
                        dispatchProcess(path, gen)
                    } else {
                        BgShareLog.log(this, "dart.readyIgnored", "stale ready path=$path gen=$gen")
                    }
                }
                else -> {
                    BgShareLog.log(this, "dart.unknownMethod", "method=${call.method}")
                    result.notImplemented()
                }
            }
        } catch (t: Throwable) {
            BgShareLog.log(
                this,
                "error.dartCall",
                "method=${call.method}: ${t.javaClass.name}: ${t.message}\n${Log.getStackTraceString(t)}",
            )
            try {
                result.error("BG_SHARE_ERROR", t.message, null)
            } catch (_: Throwable) {
            }
        }
    }

    private fun dispatchProcess(path: String, gen: Int) {
        val methodChannel = channel
        if (methodChannel == null) {
            BgShareLog.log(this, "error.dispatch", "bg_share channel null")
            finishCurrent(path, gen, ok = false)
            return
        }
        BgShareLog.log(
            this,
            "process.invoke",
            "invoke Dart process path=$path sourcePackage=${currentSourcePackage ?: "-"}",
        )
        try {
            methodChannel.invokeMethod(
                "process",
                mapOf("path" to path, "sourcePackage" to currentSourcePackage),
                object : MethodChannel.Result {
                    override fun success(result: Any?) {
                        val ok = result == true
                        BgShareLog.log(this@ShareProcessService, "process.result", "Dart returned ok=$ok")
                        finishCurrent(path, gen, ok)
                    }

                    override fun error(
                        errorCode: String,
                        errorMessage: String?,
                        errorDetails: Any?,
                    ) {
                        BgShareLog.log(
                            this@ShareProcessService,
                            "error.processChannel",
                            "code=$errorCode message=$errorMessage",
                        )
                        finishCurrent(path, gen, ok = false)
                    }

                    override fun notImplemented() {
                        BgShareLog.log(this@ShareProcessService, "error.processChannel", "notImplemented")
                        finishCurrent(path, gen, ok = false)
                    }
                },
            )
        } catch (t: Throwable) {
            BgShareLog.log(
                this,
                "error.dispatch",
                "${t.javaClass.name}: ${t.message}\n${Log.getStackTraceString(t)}",
            )
            finishCurrent(path, gen, ok = false)
        }
    }

    private fun finishCurrent(path: String, gen: Int, ok: Boolean) {
        try {
            if (serviceDestroyed || currentPath != path || generation != gen) {
                BgShareLog.log(this, "service.finishIgnored", "stale finish path=$path gen=$gen ok=$ok")
                return
            }
            BgShareLog.log(
                this,
                "service.taskDone",
                "path=$path ok=$ok dartResultHandled=$dartResultHandled pending=${pendingTasks.size}",
            )
            if (!ok && !dartResultHandled) {
                showFallbackResultNotification(
                    timeout = false,
                    reason = getString(R.string.bg_share_channel_error_body),
                )
            }
            cleanupEngine()
            currentPath = null
            currentSourcePackage = null
            if (pendingTasks.isNotEmpty()) {
                BgShareLog.log(this, "service.nextQueued", "remaining=${pendingTasks.size}")
                startNext()
            } else if (ok && liveUpdateResultShown) {
                // v0.9.6：成功结果已作为 Live Update 显示，停留 5 秒让用户看到岛上状态。
                BgShareLog.log(this, "service.holdResult", "hold success live update ${RESULT_HOLD_MS}ms")
                scheduleStopAfterResult()
            } else {
                stopEverything()
            }
        } catch (t: Throwable) {
            BgShareLog.log(this, "error.finishCurrent", "${t.javaClass.name}: ${t.message}\n${Log.getStackTraceString(t)}")
            try {
                showFallbackResultNotification(timeout = false)
                stopEverything()
            } catch (_: Throwable) {
            }
        }
    }

    /** v0.9.46：构建结果通知（失败/超时/后台 Dart 失败），统一使用高优先级结果渠道。 */
    private fun buildResultNotification(title: String, body: String): Notification {
        return NotificationCompat.Builder(this, RESULT_CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setAutoCancel(true)
            .setShowWhen(true)
            .setWhen(System.currentTimeMillis())
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_ERROR)
            .setContentIntent(buildLaunchPendingIntent())
            .build()
    }

    /**
     * v0.9.46：Dart 后台引擎经 showResult 发来的失败/结果通知。
     * 直接走原生 NotificationManager，不依赖 Flutter 通知插件；发完即视为
     * 本次结果已处理，看门狗不再重复发兜底。
     */
    private fun postDartResultNotification(title: String, body: String): Boolean {
        return try {
            val nm = notificationManager
            if (nm == null) {
                BgShareLog.log(this, "dart.resultNotify.error", "notificationManager null")
                return false
            }
            val safeTitle = title.ifBlank { getString(R.string.bg_share_fail_title) }
            val safeBody = body.ifBlank { getString(R.string.bg_share_fallback_body) }
            // 进度通知（含 Dart 1001/1002）由原生一并清掉，避免残留“正在识别”。
            try {
                nm.cancel(NOTIFICATION_ID)
                nm.cancel(DART_PROGRESS_ID_SCREENSHOT)
                nm.cancel(DART_PROGRESS_ID_TEXT)
            } catch (_: Throwable) {
            }
            BgShareLog.log(
                this,
                "dart.resultNotify.attempt",
                "title=$safeTitle body=$safeBody id=$RESULT_NOTIFICATION_ID channel=$RESULT_CHANNEL_ID",
            )
            nm.notify(RESULT_NOTIFICATION_ID, buildResultNotification(safeTitle, safeBody))
            fallbackNotificationShown.set(true)
            dartResultHandled = true
            BgShareLog.log(
                this,
                "dart.resultNotify.shown",
                "title=$safeTitle body=$safeBody id=$RESULT_NOTIFICATION_ID",
            )
            true
        } catch (t: Throwable) {
            BgShareLog.log(
                this,
                "dart.resultNotify.error",
                "${t.javaClass.name}: ${t.message}\n${Log.getStackTraceString(t)}",
            )
            false
        }
    }

    private fun showFallbackResultNotification(timeout: Boolean, reason: String? = null) {
        if (!fallbackNotificationShown.compareAndSet(false, true)) {
            BgShareLog.log(this, "fallback.skip", "already shown for this task")
            return
        }
        try {
            val nm = notificationManager
            if (nm == null) {
                BgShareLog.log(this, "error.fallback", "notificationManager null")
                return
            }
            val enabled = try {
                NotificationManagerCompat.from(this).areNotificationsEnabled()
            } catch (_: Throwable) {
                true
            }
            BgShareLog.log(this, "fallback.notificationsEnabled", "enabled=$enabled")
            val title = getString(if (timeout) R.string.bg_share_timeout_title else R.string.bg_share_fail_title)
            val body = reason ?: getString(R.string.bg_share_fallback_body)
            val notification = buildResultNotification(title, body)
            BgShareLog.log(
                this,
                "fallback.notifyAttempt",
                "timeout=$timeout title=$title body=$body id=$RESULT_NOTIFICATION_ID channel=$RESULT_CHANNEL_ID",
            )
            nm.notify(RESULT_NOTIFICATION_ID, notification)
            try {
                nm.cancel(NOTIFICATION_ID)
                nm.cancel(DART_PROGRESS_ID_SCREENSHOT)
                nm.cancel(DART_PROGRESS_ID_TEXT)
                BgShareLog.log(
                    this,
                    "fallback.cancelProgress",
                    "cancelled native=$NOTIFICATION_ID dart=$DART_PROGRESS_ID_SCREENSHOT/$DART_PROGRESS_ID_TEXT",
                )
            } catch (_: Throwable) {
            }
            BgShareLog.log(
                this,
                "fallback.resultNotification",
                "shown timeout=$timeout title=$title body=$body id=$RESULT_NOTIFICATION_ID",
            )
        } catch (t: Throwable) {
            BgShareLog.log(
                this,
                "error.fallbackNotify",
                "${t.javaClass.name}: ${t.message}\n${Log.getStackTraceString(t)}",
            )
        }
    }

    private fun cleanupEngine() {
        try {
            try {
                timeoutFuture?.cancel(false)
            } catch (_: Throwable) {
            }
            timeoutFuture = null
            heartbeatRunnable?.let { mainHandler.removeCallbacks(it) }
            heartbeatRunnable = null
            generation++
            try {
                channel?.setMethodCallHandler(null)
            } catch (_: Throwable) {
            }
            channel = null
            val oldEngine = engine
            engine = null
            if (oldEngine != null) {
                try {
                    oldEngine.destroy()
                    BgShareLog.log(this, "engine.destroyed", "FlutterEngine destroyed")
                } catch (t: Throwable) {
                    BgShareLog.log(this, "error.engineDestroy", "${t.javaClass.name}: ${t.message}")
                }
            }
        } catch (t: Throwable) {
            BgShareLog.log(this, "error.cleanupEngine", "${t.javaClass.name}: ${t.message}")
        }
    }

    private fun scheduleStopAfterResult() {
        cancelScheduledStop()
        val runnable = Runnable {
            stopDelayRunnable = null
            try {
                if (!serviceDestroyed) {
                    BgShareLog.log(this, "service.stopAfterResult", "hold finished; stopEverything")
                    stopEverything()
                }
            } catch (t: Throwable) {
                BgShareLog.log(this, "error.stopAfterResult", "${t.javaClass.name}: ${t.message}")
            }
        }
        stopDelayRunnable = runnable
        mainHandler.postDelayed(runnable, RESULT_HOLD_MS)
    }

    private fun cancelScheduledStop() {
        stopDelayRunnable?.let { mainHandler.removeCallbacks(it) }
        stopDelayRunnable = null
    }

    private fun stopEverything() {
        try {
            if (serviceDestroyed) return
            cancelScheduledStop()
            cleanupEngine()
            pendingTasks.clear()
            currentPath = null
            currentSourcePackage = null
            try {
                if (foregroundStarted) {
                    stopForegroundCompat()
                    foregroundStarted = false
                }
                notificationManager?.cancel(NOTIFICATION_ID)
            } catch (t: Throwable) {
                BgShareLog.log(this, "error.stopForeground", "${t.javaClass.name}: ${t.message}")
            }
            releaseLocks()
            BgShareLog.log(this, "service.stopSelf", "progress removed; stopSelf")
            try {
                stopSelf()
            } catch (t: Throwable) {
                BgShareLog.log(this, "error.stopSelf", "${t.javaClass.name}: ${t.message}")
            }
        } catch (t: Throwable) {
            BgShareLog.log(this, "error.stopEverything", "${t.javaClass.name}: ${t.message}")
        }
    }

    private fun acquireLocks() {
        try {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "BeeCount:BgShare").apply {
                setReferenceCounted(false)
                acquire(3 * 60 * 1000L)
            }
            BgShareLog.log(this, "service.wakeLock", "partial wake lock acquired (max 3min)")
        } catch (t: Throwable) {
            BgShareLog.log(this, "service.wakeLock", "acquire failed: ${t.javaClass.name}: ${t.message}")
        }
        try {
            val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            wifiLock = wm.createWifiLock(WifiManager.WIFI_MODE_FULL, "BeeCount:BgShare").apply {
                setReferenceCounted(false)
                acquire()
            }
            BgShareLog.log(this, "service.wifiLock", "wifi lock acquired")
        } catch (t: Throwable) {
            BgShareLog.log(this, "service.wifiLock", "acquire failed: ${t.javaClass.name}: ${t.message}")
        }
    }

    private fun releaseLocks() {
        try {
            val wl = wakeLock
            wakeLock = null
            if (wl != null && wl.isHeld) {
                wl.release()
                BgShareLog.log(this, "service.wakeLock", "partial wake lock released")
            }
        } catch (t: Throwable) {
            BgShareLog.log(this, "service.wakeLock", "release failed: ${t.javaClass.name}: ${t.message}")
        }
        try {
            val wf = wifiLock
            wifiLock = null
            if (wf != null) {
                wf.release()
                BgShareLog.log(this, "service.wifiLock", "wifi lock released")
            }
        } catch (t: Throwable) {
            BgShareLog.log(this, "service.wifiLock", "release failed: ${t.javaClass.name}: ${t.message}")
        }
    }

    private fun stopForegroundCompat() {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
        } catch (_: Throwable) {
        }
    }
}
