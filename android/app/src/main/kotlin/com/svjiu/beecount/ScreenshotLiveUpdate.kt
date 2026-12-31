package com.svjiu.beecount

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.core.app.NotificationManagerCompat

/**
 * v0.9.6：Android 16（API 36）标准 Live Updates 通知。
 *
 * 设计目标：
 *  - 不使用小米私有的 miui.focus.param，不依赖白名单、Root、LSPosed 或 XMSF 绕过；
 *  - 仅当 API >= 36 且系统允许发布 promoted ongoing 通知时启用；
 *  - 不满足条件时返回 null，由调用方回落到原有普通通知，记账逻辑不受影响；
 *  - 通知结构严格满足 Android 官方要求：ProgressStyle + ongoing + contentTitle
 *    + requestPromotedOngoing extra + 非 IMPORTANCE_MIN 渠道 + 无自定义视图/无 colorized。
 *
 * 同一通知 id 原地更新：正在识别（indeterminate）→ 识别成功（100%）。
 * HyperOS 是否把它放进超级岛/焦点通知区由系统决定；本类只负责按标准发出请求。
 */
object ScreenshotLiveUpdate {
    private const val TAG = "ScreenshotLiveUpdate"
    const val CHANNEL_ID = "screenshot_live_update"
    const val MAIN_NOTIFICATION_ID = 1904

    // 每次 notify/cancel 自增；延迟自动清理只在期间没有新通知覆盖时生效，
    // 避免上一次“识别成功”的 5 秒定时器误删紧接着的新一轮“正在识别”。
    private val postGeneration = java.util.concurrent.atomic.AtomicInteger(0)

    // compileSdk 36 尚未暴露 Notification.EXTRA_REQUEST_PROMOTED_ONGOING（API 36.1 才加入公开字段），
    // 官方文档 / AndroidX 1.17 使用的是同一个字符串键。
    private const val EXTRA_REQUEST_PROMOTED_ONGOING = "android.requestPromotedOngoing"

    fun ensureChannel(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        try {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (nm.getNotificationChannel(CHANNEL_ID) == null) {
                val channel = NotificationChannel(
                    CHANNEL_ID,
                    context.getString(R.string.screenshot_live_update_channel_name),
                    NotificationManager.IMPORTANCE_LOW,
                ).apply {
                    description = context.getString(R.string.screenshot_live_update_channel_desc)
                    setShowBadge(false)
                    enableVibration(false)
                    setSound(null, null)
                    lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                }
                nm.createNotificationChannel(channel)
            }
        } catch (t: Throwable) {
            Log.w(TAG, "create live update channel failed: ${t.javaClass.name}: ${t.message}")
        }
    }

    /**
     * 是否值得尝试 Live Updates。
     * 注意：这里只检查系统/用户开关，不解构通知；构造后还会用
     * Notification.hasPromotableCharacteristics() 做一次结构自检。
     */
    fun isSupported(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < 36) return false
        return try {
            if (!NotificationManagerCompat.from(context).areNotificationsEnabled()) return false
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.canPostPromotedNotifications()
        } catch (t: Throwable) {
            Log.w(TAG, "isSupported failed: ${t.javaClass.name}: ${t.message}")
            false
        }
    }

    /** 供导出日志排查：当前设备是否具备标准 Live Updates 的基本条件。 */
    fun diagnostics(context: Context): String {
        return try {
            val enabled = NotificationManagerCompat.from(context).areNotificationsEnabled()
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val canPost = if (Build.VERSION.SDK_INT >= 36) {
                nm.canPostPromotedNotifications()
            } else {
                false
            }
            val liveChannel = nm.getNotificationChannel(CHANNEL_ID)
            val liveChannelState = when {
                liveChannel == null -> "missing"
                liveChannel.importance == NotificationManager.IMPORTANCE_NONE -> "blocked"
                else -> "importance=${liveChannel.importance}"
            }
            val promotedPerm = if (Build.VERSION.SDK_INT >= 36) {
                context.checkSelfPermission("android.permission.POST_PROMOTED_NOTIFICATIONS") ==
                    android.content.pm.PackageManager.PERMISSION_GRANTED
            } else {
                false
            }
            val pm = context.getSystemService(Context.POWER_SERVICE) as android.os.PowerManager
            val km = context.getSystemService(Context.KEYGUARD_SERVICE) as android.app.KeyguardManager
            "sdk=${Build.VERSION.SDK_INT} notificationsEnabled=$enabled "
                .plus("canPostPromoted=$canPost postPromotedPerm=$promotedPerm ")
                .plus("liveChannel=$liveChannelState ")
                .plus("interactive=${pm.isInteractive} keyguardLocked=${km.isKeyguardLocked}")
        } catch (t: Throwable) {
            "sdk=${Build.VERSION.SDK_INT} diagnosticsError=${t.javaClass.name}:${t.message}"
        }
    }

    fun build(
        context: Context,
        stage: String,
        title: String,
        body: String,
        shortText: String,
        timeoutAfterMs: Long? = null,
    ): Notification? {
        if (!isSupported(context)) return null
        ensureChannel(context)
        return try {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val channel = nm.getNotificationChannel(CHANNEL_ID)
            if (channel == null || channel.importance == NotificationManager.IMPORTANCE_NONE) {
                Log.w(TAG, "live update channel $CHANNEL_ID is missing or blocked (importance=NONE); skip live update")
                return null
            }
            if (channel.importance == NotificationManager.IMPORTANCE_MIN) {
                Log.w(TAG, "channel importance is MIN; skip live update")
                return null
            }
            val done = stage == "success"
            val builder = Notification.Builder(context, CHANNEL_ID)
                .setSmallIcon(R.mipmap.ic_launcher)
                .setContentTitle(title)
                .setContentText(body)
                .setSubText(context.getString(R.string.screenshot_live_update_subtext))
                .setShortCriticalText(shortText)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setShowWhen(false)
                .setCategory(Notification.CATEGORY_PROGRESS)
                .setVisibility(Notification.VISIBILITY_PUBLIC)
                .setContentIntent(buildLaunchPendingIntent(context))

            val style = Notification.ProgressStyle()
                .setStyledByProgress(false)
                .setProgressIndeterminate(!done)
                .setProgress(if (done) 100 else 0)
                .setProgressSegments(
                    listOf(
                        Notification.ProgressStyle.Segment(100).setColor(
                            if (done) Color.rgb(255, 170, 0) else Color.rgb(150, 150, 150)
                        )
                    )
                )
            builder.setStyle(style)

            // 请求提升为 Live Update（promoted ongoing）
            builder.setExtras(Bundle().apply {
                putBoolean(EXTRA_REQUEST_PROMOTED_ONGOING, true)
            })
            // Android 16.1 / Android 17 提供了 Builder.setRequestPromotedOngoing(boolean)；
            // compileSdk 36 还没有这个公开方法，运行时存在就补调一次，双保险。
            try {
                val method = Notification.Builder::class.java.getMethod(
                    "setRequestPromotedOngoing",
                    Boolean::class.javaPrimitiveType,
                )
                method.invoke(builder, true)
            } catch (_: Throwable) {
                // 正常：Android 16.0 没有该方法，靠上面的 extra 即等价。
            }
            if (timeoutAfterMs != null) {
                builder.setTimeoutAfter(timeoutAfterMs)
            }

            val notification = builder.build()
            if (!notification.hasPromotableCharacteristics()) {
                Log.w(TAG, "notification does not meet promotable characteristics")
                return null
            }
            notification
        } catch (t: Throwable) {
            Log.w(TAG, "build failed: ${t.javaClass.name}: ${t.message}")
            null
        }
    }

    /** 排查用：当前通知是否仍在系统活动列表中，以及是否被提升为 promoted ongoing。 */
    fun activeState(context: Context, id: Int): String {
        return try {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val active = nm.activeNotifications.firstOrNull { it.id == id }?.notification
            if (active == null) {
                "activeFound=false promotedFlag=false"
            } else {
                val promoted = (active.flags and Notification.FLAG_PROMOTED_ONGOING) != 0
                "activeFound=true promotedFlag=$promoted flags=0x${Integer.toHexString(active.flags)}"
            }
        } catch (t: Throwable) {
            "activeStateError=${t.javaClass.name}:${t.message}"
        }
    }

    /** 系统是否真的把该通知提升成了 Live Update（FLAG_PROMOTED_ONGOING）。 */
    fun isPromoted(context: Context, id: Int): Boolean {
        return try {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val active = nm.activeNotifications.firstOrNull { it.id == id }?.notification
            active != null && (active.flags and Notification.FLAG_PROMOTED_ONGOING) != 0
        } catch (_: Throwable) {
            false
        }
    }

    fun notify(
        context: Context,
        id: Int,
        stage: String,
        title: String,
        body: String,
        shortText: String,
        timeoutAfterMs: Long? = null,
        autoCancelAfterMs: Long = 0L,
        logTag: String = TAG,
    ): Boolean {
        val notification = build(context, stage, title, body, shortText, timeoutAfterMs) ?: return false
        return try {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.notify(id, notification)
            val active = try {
                nm.activeNotifications.firstOrNull { it.id == id }?.notification
            } catch (_: Throwable) {
                null
            }
            val promoted = active != null &&
                (active.flags and Notification.FLAG_PROMOTED_ONGOING) != 0
            Log.i(
                logTag,
                "live update posted id=$id stage=$stage activeFound=${active != null} promotedFlag=$promoted"
            )
            val gen = postGeneration.incrementAndGet()
            if (autoCancelAfterMs > 0L) {
                Handler(Looper.getMainLooper()).postDelayed({
                    try {
                        if (postGeneration.get() == gen) {
                            nm.cancel(id)
                        }
                    } catch (_: Throwable) {
                    }
                }, autoCancelAfterMs)
            }
            true
        } catch (t: Throwable) {
            Log.w(logTag, "notify failed: ${t.javaClass.name}: ${t.message}")
            false
        }
    }

    fun cancel(context: Context, id: Int) {
        postGeneration.incrementAndGet()
        try {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.cancel(id)
        } catch (t: Throwable) {
            Log.w(TAG, "cancel failed: ${t.javaClass.name}: ${t.message}")
        }
    }

    private fun buildLaunchPendingIntent(context: Context): PendingIntent {
        val launchIntent = Intent(context, MainActivity::class.java).apply {
            addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP
            )
        }
        return PendingIntent.getActivity(
            context,
            0,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }
}