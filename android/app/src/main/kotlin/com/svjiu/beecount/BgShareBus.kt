package com.svjiu.beecount

import android.os.Handler
import android.os.Looper

/**
 * 后台无头 FlutterEngine 写库完成后，通知主 FlutterEngine 刷新的进程内总线。
 * 仅当 MainActivity/主引擎仍存活时有效；Activity 重建/冷启动路径由前端
 * AppLifecycleState.resumed 兜底刷新。
 */
object BgShareBus {
    @Volatile
    private var listener: (() -> Unit)? = null

    fun setListener(l: (() -> Unit)?) {
        listener = l
    }

    fun notifyDataChanged() {
        val l = listener ?: return
        Handler(Looper.getMainLooper()).post {
            try {
                l()
            } catch (_: Throwable) {
            }
        }
    }
}