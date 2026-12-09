package com.bobomusic

import android.app.NotificationManager
import android.app.job.JobScheduler
import android.content.ContentValues
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.MediaStore
import android.webkit.MimeTypeMap
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException

/**
 * 继承 AudioServiceActivity 以保持后台播放能力，
 * 同时接管「分享到满满音乐」的文本 / 链接。
 */
class MainActivity : AudioServiceActivity() {

    private var pendingShare: String? = null
    private var channel: MethodChannel? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        clearLegacyFriendAlerts()
        // 冷启动时可能已经带了分享内容
        pendingShare = extractSharedText(intent)
    }

    private fun clearLegacyFriendAlerts() {
        val prefs = getSharedPreferences("FlutterSharedPreferences", MODE_PRIVATE)
        val keys = listOf(
            "flutter.manman_party_watch_friends",
            "flutter.manman_party_watch_last",
            "flutter.manman_party_watch_baseline"
        )
        if (keys.none { prefs.contains(it) }) return

        // Friend alerts were the only feature that scheduled WorkManager jobs.
        val jobs = getSystemService(JOB_SCHEDULER_SERVICE) as JobScheduler
        for (job in jobs.allPendingJobs) {
            if (job.service.className == "androidx.work.impl.background.systemjob.SystemJobService") {
                jobs.cancel(job.id)
            }
        }
        val notifications = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        notifications.cancel(1001)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            notifications.deleteNotificationChannel("party_friend_online")
        }
        val editor = prefs.edit()
        for (key in keys) editor.remove(key)
        editor.apply()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        channel = ch
        ch.setMethodCallHandler { call, result ->
            if (call.method == "getInitialSharedText") {
                result.success(pendingShare)
                pendingShare = null
            } else {
                result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "manman/downloads")
            .setMethodCallHandler { call, result ->
                if (call.method != "publish") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val sourcePath = call.argument<String>("sourcePath")
                val filename = call.argument<String>("filename")
                when {
                    Build.VERSION.SDK_INT < Build.VERSION_CODES.Q ->
                        result.error("unsupported", "MediaStore.Downloads requires Android 10", null)
                    sourcePath == null || filename.isNullOrBlank() ||
                        File(filename).name != filename || filename == "." || filename == ".." ->
                        result.error("invalid_download", "Invalid download file", null)
                    else -> Thread {
                        try {
                            publishDownload(File(sourcePath), filename)
                            runOnUiThread { result.success(null) }
                        } catch (_: Exception) {
                            runOnUiThread {
                                result.error("save_failed", "Could not save the download", null)
                            }
                        }
                    }.start()
                }
            }
    }

    @android.annotation.TargetApi(Build.VERSION_CODES.Q)
    private fun publishDownload(source: File, filename: String) {
        val resolver = contentResolver
        val mimeType = MimeTypeMap.getSingleton()
            .getMimeTypeFromExtension(filename.substringAfterLast('.', ""))
        val details = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, filename)
            put(MediaStore.MediaColumns.MIME_TYPE, mimeType ?: "application/octet-stream")
            put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/满满音乐")
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, details)
            ?: throw IOException("Could not create the download")
        try {
            val output = resolver.openOutputStream(uri)
                ?: throw IOException("Could not open the download")
            output.use { stream -> source.inputStream().use { it.copyTo(stream) } }
            val ready = ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }
            if (resolver.update(uri, ready, null, null) == 0) {
                throw IOException("Could not publish the download")
            }
        } catch (error: Exception) {
            resolver.delete(uri, null, null)
            throw error
        }
    }


    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val text = extractSharedText(intent) ?: return
        // 直接覆盖也是安全的：Dart 侧只消费一次
        pendingShare = text
        channel?.invokeMethod("onSharedText", text)
    }

    /** 从 ACTION_SEND / ACTION_VIEW 中取出文本或链接 */
    private fun extractSharedText(intent: Intent?): String? {
        if (intent == null) return null
        return when (intent.action) {
            Intent.ACTION_SEND -> {
                val text = intent.getStringExtra(Intent.EXTRA_TEXT)
                if (text.isNullOrBlank()) null else text
            }
            Intent.ACTION_VIEW -> intent.dataString
            else -> null
        }
    }

    companion object {
        private const val CHANNEL = "manman/share"
    }
}
