package com.svjiu.beecount

import android.content.Context
import android.util.Log
import java.io.File
import java.io.FileOutputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * v0.9.2 后台分享专用诊断日志：
 *  - 同步追加写入 `filesDir/bg_share.log`（不依赖 SharedPreferences / LoggerService 的
 *    2 秒节流；进程崩溃/超时也保留已写内容）；
 *  - 同时 best-effort 写入 `getExternalFilesDir(null)/bg_share.log`，方便 `adb pull`
 *    或文件管理器查看（无需额外存储权限）；
 *  - 每条同时输出到 Logcat（tag = BgShare，Log.i / Log.e）。
 *
 * 本类所有异常自行吞掉，保证日志失败绝不影响分享/识别主流程。
 */
object BgShareLog {
    private const val TAG = "BgShare"
    private const val FILE_NAME = "bg_share.log"
    private const val MAX_BYTES = 1_000_000L
    private val lock = Any()
    private val formatter = SimpleDateFormat("yyyy-MM-dd HH:mm:ss.SSS", Locale.US)

    fun log(context: Context?, stage: String, message: String) {
        val safeStage = stage.ifBlank { "info" }
        val safeMessage = message.replace("\n", "\\n")
        val line = "${formatNow()} [${Thread.currentThread().name}] [$safeStage] $safeMessage"
        try {
            if (safeStage.startsWith("error") || safeStage.startsWith("timeout") ||
                safeStage.startsWith("fail") || safeStage.startsWith("fallback")
            ) {
                Log.e(TAG, line)
            } else {
                Log.i(TAG, line)
            }
        } catch (_: Throwable) {
        }
        if (context == null) return
        synchronized(lock) {
            try {
                appendRotated(context.applicationContext.filesDir, line)
            } catch (_: Throwable) {
            }
            try {
                val external = context.applicationContext.getExternalFilesDir(null)
                if (external != null) appendRotated(external, line)
            } catch (_: Throwable) {
            }
        }
    }

    private fun formatNow(): String {
        return try {
            synchronized(formatter) { formatter.format(Date()) }
        } catch (_: Throwable) {
            System.currentTimeMillis().toString()
        }
    }

    private fun appendRotated(dir: File, line: String) {
        try {
            if (!dir.exists()) dir.mkdirs()
            val file = File(dir, FILE_NAME)
            if (file.exists() && file.length() > MAX_BYTES) {
                val old = File(dir, "$FILE_NAME.1")
                try {
                    if (old.exists()) old.delete()
                } catch (_: Throwable) {
                }
                try {
                    file.renameTo(old)
                } catch (_: Throwable) {
                }
            }
            FileOutputStream(file, true).use { out ->
                out.write((line + "\n").toByteArray(Charsets.UTF_8))
                out.flush()
            }
        } catch (_: Throwable) {
        }
    }
}
