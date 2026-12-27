package com.svjiu.beecount

import android.app.Activity
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Bundle
import androidx.core.content.ContextCompat
import java.io.File
import java.io.FileOutputStream
import kotlin.math.roundToInt

/**
 * v0.9.1/v0.9.2 无界面图片分享中转：
 *  - 只接收 ACTION_SEND + image 类型 + EXTRA_STREAM(Uri)；
 *  - 同步把图片复制到 cacheDir/incoming/shot_<ts>.jpg；
 *  - 启动 ShareProcessService（短时前台服务 + 无头 FlutterEngine）后台识别；
 *  - 本 Activity 立即 finish，不初始化 Flutter UI、不显示任何界面。
 *
 * v0.9.2：每一步写 BgShareLog（filesDir/bg_share.log + Logcat tag BgShare），
 * 所有异常 catch Throwable，保证必定 finish、不向用户抛错。
 */
class SilentShareActivity : Activity() {
    companion object {
        private const val STAGE = "SilentShare"
        private const val INCOMING_DIR = "incoming"
        private const val CACHE_MAX_AGE_MS = 24 * 60 * 60 * 1000L
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        BgShareLog.log(this, "$STAGE.onCreate", "activity created")
        try {
            window.setWindowAnimations(0)
        } catch (_: Throwable) {
        }
        try {
            handleShare(intent)
        } catch (t: Throwable) {
            BgShareLog.log(this, "$STAGE.error", "onCreate handleShare failed: ${t.javaClass.name}: ${t.message}")
        } finally {
            finishSilently()
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        BgShareLog.log(this, "$STAGE.onNewIntent", "new share intent received")
        try {
            handleShare(intent)
        } catch (t: Throwable) {
            BgShareLog.log(this, "$STAGE.error", "onNewIntent handleShare failed: ${t.javaClass.name}: ${t.message}")
        } finally {
            finishSilently()
        }
    }

    private fun handleShare(intent: Intent?) {
        if (intent == null) {
            BgShareLog.log(this, "$STAGE.skip", "intent=null")
            return
        }
        val action = intent.action
        val type = intent.type
        if (action != Intent.ACTION_SEND) {
            BgShareLog.log(this, "$STAGE.skip", "action=$action (not ACTION_SEND)")
            return
        }
        if (type == null || !type.startsWith("image/")) {
            BgShareLog.log(this, "$STAGE.skip", "type=$type (not image/*)")
            return
        }
        val uri = extractStreamUri(intent)
        if (uri == null) {
            BgShareLog.log(this, "$STAGE.error", "ACTION_SEND image but no EXTRA_STREAM/clipData Uri")
            return
        }
        // v46 支付链路：来源 App 包名（如快记账增强写入的 beecount_source_package；
        // 不存在则为空，由 Dart 侧决定是否忽略）。不查询包管理器，无需额外权限。
        val sourcePackage = intent
            .getStringExtra(ShareProcessService.EXTRA_SOURCE_PACKAGE)?.trim()
            .orEmpty()
        BgShareLog.log(
            this,
            "$STAGE.received",
            "action=$action type=$type uri=$uri sourcePackage=${sourcePackage.ifEmpty { "-" }}",
        )
        val file = copyToIncomingCache(uri) ?: return
        try {
            val serviceIntent = Intent(this, ShareProcessService::class.java)
                .putExtra(ShareProcessService.EXTRA_IMAGE_PATH, file.absolutePath)
                .putExtra(ShareProcessService.EXTRA_SOURCE_PACKAGE, sourcePackage)
            ContextCompat.startForegroundService(this, serviceIntent)
            BgShareLog.log(
                this,
                "$STAGE.serviceStarted",
                "path=${file.absolutePath} size=${file.length()} " +
                    "sourcePackage=${sourcePackage.ifEmpty { "-" }}",
            )
        } catch (t: Throwable) {
            BgShareLog.log(
                this,
                "$STAGE.error",
                "startForegroundService failed: ${t.javaClass.name}: ${t.message}",
            )
            try {
                file.delete()
            } catch (_: Throwable) {
            }
        }
    }

    private fun extractStreamUri(intent: Intent): Uri? {
        try {
            @Suppress("DEPRECATION")
            val extra = intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
            if (extra != null) return extra
        } catch (t: Throwable) {
            BgShareLog.log(this, "$STAGE.error", "read EXTRA_STREAM failed: ${t.javaClass.name}: ${t.message}")
        }
        try {
            val clip = intent.clipData
            if (clip != null && clip.itemCount > 0) return clip.getItemAt(0).uri
        } catch (t: Throwable) {
            BgShareLog.log(this, "$STAGE.error", "read clipData failed: ${t.javaClass.name}: ${t.message}")
        }
        return null
    }

    private fun copyToIncomingCache(uri: Uri): File? {
        var rawFile: File? = null
        return try {
            val dir = File(cacheDir, INCOMING_DIR)
            if (!dir.exists()) dir.mkdirs()
            cleanupOldIncoming(dir)
            var ts = System.currentTimeMillis()
            var target = File(dir, "shot_$ts.jpg")
            while (target.exists()) {
                ts += 1
                target = File(dir, "shot_$ts.jpg")
            }
            rawFile = File(dir, "raw_$ts.tmp")
            BgShareLog.log(this, "$STAGE.copyStart", "uri=$uri target=${target.absolutePath}")
            val input = contentResolver.openInputStream(uri)
            if (input == null) {
                BgShareLog.log(this, "$STAGE.error", "openInputStream returned null for $uri")
                return null
            }
            input.use { ins ->
                rawFile!!.outputStream().use { out -> ins.copyTo(out) }
            }
            val rawBytes = rawFile!!.length()
            if (rawBytes <= 0) {
                BgShareLog.log(this, "$STAGE.error", "copied file empty: $uri")
                return null
            }
            BgShareLog.log(
                this,
                "$STAGE.copyDone",
                "rawPath=${rawFile!!.absolutePath} rawBytes=$rawBytes",
            )
            // v0.9.3：先压缩再交给 AI（长边 ≤1600 / JPEG quality 80），避免
            // 原始大图 base64 上传在后台慢/卡死；压缩前/后字节数写 bg_share.log。
            val t0 = System.currentTimeMillis()
            if (compressToJpeg(rawFile!!, target)) {
                val outBytes = target.length()
                BgShareLog.log(
                    this,
                    "$STAGE.compressDone",
                    "beforeBytes=$rawBytes afterBytes=$outBytes outPath=${target.absolutePath} " +
                        "elapsed=${System.currentTimeMillis() - t0}ms",
                )
                try {
                    rawFile!!.delete()
                } catch (_: Throwable) {
                }
                rawFile = null
                target
            } else {
                BgShareLog.log(
                    this,
                    "$STAGE.compressError",
                    "decode/compress failed; fallback to raw rawBytes=$rawBytes",
                )
                try {
                    if (target.exists()) target.delete()
                    if (rawFile!!.renameTo(target)) {
                        rawFile = null
                        BgShareLog.log(
                            this,
                            "$STAGE.compressFallback",
                            "using raw bytes=${target.length()} path=${target.absolutePath}",
                        )
                        target
                    } else {
                        null
                    }
                } catch (_: Throwable) {
                    null
                }
            }
        } catch (t: Throwable) {
            BgShareLog.log(
                this,
                "$STAGE.error",
                "copy/compress failed: ${t.javaClass.name}: ${t.message}",
            )
            null
        } finally {
            try {
                rawFile?.delete()
            } catch (_: Throwable) {
            }
        }
    }

    /// v0.9.3：用 Android BitmapFactory/Bitmap 把分享图片缩放到长边 ≤1600、
    /// JPEG quality 80 再上传；不依赖 Flutter 插件。记录原图尺寸/采样/输出尺寸。
    private fun compressToJpeg(source: File, target: File): Boolean {
        var bitmap: Bitmap? = null
        var scaled: Bitmap? = null
        return try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(source.absolutePath, bounds)
            val srcW = bounds.outWidth
            val srcH = bounds.outHeight
            if (srcW <= 0 || srcH <= 0) {
                BgShareLog.log(this, "$STAGE.compressError", "decode bounds failed src=${srcW}x$srcH")
                return false
            }
            val maxEdge = 1600
            var sample = 1
            while (srcW / sample > maxEdge * 2 || srcH / sample > maxEdge * 2) {
                sample *= 2
            }
            val opts = BitmapFactory.Options().apply {
                inSampleSize = sample
                inPreferredConfig = Bitmap.Config.ARGB_8888
            }
            val decoded = BitmapFactory.decodeFile(source.absolutePath, opts)
            if (decoded == null) {
                BgShareLog.log(this, "$STAGE.compressError", "decode failed src=${srcW}x$srcH sample=$sample")
                return false
            }
            bitmap = decoded
            val bw = decoded.width
            val bh = decoded.height
            val scale = minOf(maxEdge.toFloat() / bw, maxEdge.toFloat() / bh, 1f)
            val outW = maxOf(1, (bw * scale).roundToInt())
            val outH = maxOf(1, (bh * scale).roundToInt())
            val outBitmap = if (outW == bw && outH == bh) {
                decoded
            } else {
                Bitmap.createScaledBitmap(decoded, outW, outH, true)
            }
            scaled = outBitmap
            var ok = false
            FileOutputStream(target).use { out ->
                ok = outBitmap.compress(Bitmap.CompressFormat.JPEG, 80, out)
                out.flush()
            }
            if (!ok || target.length() <= 0) {
                BgShareLog.log(
                    this,
                    "$STAGE.compressError",
                    "jpeg write failed ok=$ok outBytes=${target.length()}",
                )
                try {
                    target.delete()
                } catch (_: Throwable) {
                }
                false
            } else {
                BgShareLog.log(
                    this,
                    "$STAGE.compress",
                    "src=${srcW}x$srcH sample=$sample out=${outW}x$outH quality=80",
                )
                true
            }
        } catch (t: Throwable) {
            BgShareLog.log(this, "$STAGE.compressError", "${t.javaClass.name}: ${t.message}")
            false
        } finally {
            try {
                if (scaled != null && scaled !== bitmap) scaled.recycle()
            } catch (_: Throwable) {
            }
            try {
                bitmap?.recycle()
            } catch (_: Throwable) {
            }
        }
    }

    private fun cleanupOldIncoming(dir: File) {
        try {
            val cutoff = System.currentTimeMillis() - CACHE_MAX_AGE_MS
            dir.listFiles()?.forEach { f ->
                if (f.isFile && f.lastModified() < cutoff) {
                    try {
                        f.delete()
                    } catch (_: Throwable) {
                    }
                }
            }
        } catch (_: Throwable) {
        }
    }

    private fun finishSilently() {
        try {
            finish()
        } catch (_: Throwable) {
        }
        try {
            @Suppress("DEPRECATION")
            overridePendingTransition(0, 0)
        } catch (_: Throwable) {
        }
    }
}
