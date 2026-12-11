package com.memesync.memesync

import android.app.Activity
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest

/**
 * Native Android clipboard, system share, and SAF export bridge for ovolite.
 *
 * Strictly preserves original unmodified GIF bytes:
 * - copyGifBytes: persists raw bytes into cacheDir/clipboard_gif/ and places
 *   a FileProvider content:// URI with MIME image/gif onto ClipboardManager.
 * - readGifBytes: reads raw bytes back via ContentResolver for SHA-256 verification.
 * - shareGifFile: launches Android system share sheet (ACTION_SEND, image/gif).
 * - saveGifFile: launches Android SAF ACTION_CREATE_DOCUMENT to export raw GIF bytes.
 */
class ClipboardPlugin(
    private val activity: Activity,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {

    companion object {
        const val CHANNEL_NAME = "com.memesync/clipboard"
        private const val REQUEST_CODE_SAVE_GIF = 41027
        private const val MAX_CLIPBOARD_CACHE_FILES = 12
    }

    private val channel = MethodChannel(messenger, CHANNEL_NAME)
    private var pendingSaveResult: MethodChannel.Result? = null
    private var pendingSaveSourcePath: String? = null

    init {
        channel.setMethodCallHandler(this)
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "copyGifBytes" -> handleCopyGifBytes(call, result)
            "readGifBytes" -> handleReadGifBytes(result)
            "shareGifFile" -> handleShareGifFile(call, result)
            "saveGifFile" -> handleSaveGifFile(call, result)
            "listClipboardTypes" -> result.success(collectClipboardMimeTypes())
            "copyGifFile", "copyGifMacExperimentalBoth" -> result.success(
                mapOf(
                    "ok" to false,
                    "errorCode" to "unsupported_platform",
                    "errorMessage" to "Android 不使用桌面文件引用复制；请使用原始 GIF 写入或系统分享。",
                ),
            )
            else -> result.notImplemented()
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_CODE_SAVE_GIF) {
            return false
        }
        val callback = pendingSaveResult
        val sourcePath = pendingSaveSourcePath
        pendingSaveResult = null
        pendingSaveSourcePath = null

        if (callback == null) {
            return true
        }
        if (resultCode != Activity.RESULT_OK || data?.data == null) {
            callback.success(
                mapOf(
                    "ok" to false,
                    "cancelled" to true,
                    "errorCode" to "cancelled",
                    "errorMessage" to "已取消导出。",
                ),
            )
            return true
        }
        if (sourcePath.isNullOrEmpty()) {
            callback.success(
                mapOf(
                    "ok" to false,
                    "errorCode" to "missing_source",
                    "errorMessage" to "缺少待导出的 GIF 源文件路径。",
                ),
            )
            return true
        }

        val targetUri: Uri = data.data!!
        try {
            val sourceFile = File(sourcePath)
            if (!sourceFile.exists() || !sourceFile.isFile) {
                callback.success(
                    mapOf(
                        "ok" to false,
                        "errorCode" to "file_not_found",
                        "errorMessage" to "待导出的本地 GIF 文件不存在。",
                    ),
                )
                return true
            }
            val bytes = sourceFile.readBytes()
            activity.contentResolver.openOutputStream(targetUri)?.use { out ->
                out.write(bytes)
                out.flush()
            } ?: throw IllegalStateException("无法打开目标文件输出流。")

            callback.success(
                mapOf(
                    "ok" to true,
                    "bytesWritten" to bytes.size,
                    "uri" to targetUri.toString(),
                ),
            )
        } catch (e: Exception) {
            callback.success(
                mapOf(
                    "ok" to false,
                    "errorCode" to "export_failed",
                    "errorMessage" to "写入目标文件失败：${e.localizedMessage ?: e.message}",
                ),
            )
        }
        return true
    }

    private fun handleCopyGifBytes(call: MethodCall, result: MethodChannel.Result) {
        val bytes = call.argument<ByteArray>("bytes")
        if (bytes == null || bytes.isEmpty()) {
            result.success(
                mapOf(
                    "ok" to false,
                    "errorCode" to "empty_bytes",
                    "errorMessage" to "GIF 字节为空，拒绝写入剪贴板。",
                ),
            )
            return
        }

        try {
            val clipDir = ensureClipboardCacheDir()
            val hashPrefix = sha256Prefix(bytes)
            val targetFile = File(clipDir, "ovolite_$hashPrefix.gif")
            if (!targetFile.exists() || targetFile.length() != bytes.size.toLong()) {
                val tmp = File(clipDir, "ovolite_${hashPrefix}_${System.nanoTime()}.tmp")
                tmp.writeBytes(bytes)
                if (targetFile.exists()) {
                    targetFile.delete()
                }
                if (!tmp.renameTo(targetFile)) {
                    targetFile.writeBytes(bytes)
                    tmp.delete()
                }
            }
            pruneOldCacheFiles(clipDir, keep = targetFile)

            val uri = FileProvider.getUriForFile(
                activity,
                "${activity.packageName}.fileprovider",
                targetFile,
            )
            val clipboard = activity.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            val description = ClipDescription("GIF", arrayOf("image/gif"))
            val clip = ClipData(description, ClipData.Item(uri))
            clipboard.setPrimaryClip(clip)

            result.success(
                mapOf(
                    "ok" to true,
                    "formatUsed" to "Android ClipData URI (image/gif)",
                    "bytesWritten" to bytes.size,
                ),
            )
        } catch (e: Exception) {
            result.success(
                mapOf(
                    "ok" to false,
                    "errorCode" to "clipboard_write_failed",
                    "errorMessage" to "写入 Android 剪贴板失败：${e.localizedMessage ?: e.message}",
                ),
            )
        }
    }

    private fun handleReadGifBytes(result: MethodChannel.Result) {
        val availableFormats = collectClipboardMimeTypes()
        try {
            val clipboard = activity.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            val clip = clipboard.primaryClip
            if (clip == null || clip.itemCount == 0) {
                result.success(
                    mapOf(
                        "ok" to false,
                        "availableFormats" to availableFormats,
                        "errorCode" to "no_gif_data",
                        "errorMessage" to "剪贴板为空，未找到 GIF 数据。",
                    ),
                )
                return
            }

            var targetUri: Uri? = null
            for (i in 0 until clip.itemCount) {
                val uri = clip.getItemAt(i).uri
                if (uri != null) {
                    targetUri = uri
                    break
                }
            }

            if (targetUri == null) {
                result.success(
                    mapOf(
                        "ok" to false,
                        "availableFormats" to availableFormats,
                        "errorCode" to "no_gif_data",
                        "errorMessage" to "剪贴板中未找到 image/gif URI 数据。当前可用类型：${
                            if (availableFormats.isEmpty()) "无" else availableFormats.joinToString(", ")
                        }",
                    ),
                )
                return
            }

            val bytes = activity.contentResolver.openInputStream(targetUri)?.use { it.readBytes() }
            if (bytes == null || bytes.isEmpty()) {
                result.success(
                    mapOf(
                        "ok" to false,
                        "availableFormats" to availableFormats,
                        "errorCode" to "empty_clipboard_bytes",
                        "errorMessage" to "从剪贴板 URI 读取到的 GIF 字节为空。",
                    ),
                )
                return
            }

            val resolvedMime = activity.contentResolver.getType(targetUri)
                ?: availableFormats.firstOrNull()
                ?: "image/gif"
            result.success(
                mapOf(
                    "ok" to true,
                    "formatFound" to resolvedMime,
                    "bytes" to bytes,
                    "availableFormats" to availableFormats,
                ),
            )
        } catch (e: Exception) {
            result.success(
                mapOf(
                    "ok" to false,
                    "availableFormats" to availableFormats,
                    "errorCode" to "read_failed",
                    "errorMessage" to "读取 Android 剪贴板失败：${e.localizedMessage ?: e.message}",
                ),
            )
        }
    }

    private fun handleShareGifFile(call: MethodCall, result: MethodChannel.Result) {
        val filePath = call.argument<String>("filePath")
        if (filePath.isNullOrEmpty()) {
            result.success(
                mapOf(
                    "ok" to false,
                    "errorCode" to "invalid_arguments",
                    "errorMessage" to "缺少有效的文件路径。",
                ),
            )
            return
        }

        val sourceFile = File(filePath)
        if (!sourceFile.exists() || !sourceFile.isFile) {
            result.success(
                mapOf(
                    "ok" to false,
                    "errorCode" to "file_not_found",
                    "errorMessage" to "找不到待分享的 GIF 文件：$filePath",
                ),
            )
            return
        }

        try {
            val uri = toShareableUri(sourceFile)
            val sendIntent = Intent(Intent.ACTION_SEND).apply {
                type = "image/gif"
                putExtra(Intent.EXTRA_STREAM, uri)
                clipData = ClipData.newRawUri("GIF", uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            val chooser = Intent.createChooser(sendIntent, "分享原始 GIF").apply {
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            activity.startActivity(chooser)

            result.success(
                mapOf(
                    "ok" to true,
                    "formatUsed" to "Android Intent.ACTION_SEND (image/gif)",
                    "notice" to "已调起 Android 系统分享面板传递原始 GIF 文件。",
                ),
            )
        } catch (e: Exception) {
            result.success(
                mapOf(
                    "ok" to false,
                    "errorCode" to "share_error",
                    "errorMessage" to "调起系统分享失败：${e.localizedMessage ?: e.message}",
                ),
            )
        }
    }

    private fun handleSaveGifFile(call: MethodCall, result: MethodChannel.Result) {
        val sourcePath = call.argument<String>("sourcePath")
        val suggestedName = call.argument<String>("suggestedName") ?: "ovolite.gif"
        if (sourcePath.isNullOrEmpty()) {
            result.success(
                mapOf(
                    "ok" to false,
                    "errorCode" to "invalid_arguments",
                    "errorMessage" to "缺少有效的源文件路径。",
                ),
            )
            return
        }
        if (pendingSaveResult != null) {
            result.success(
                mapOf(
                    "ok" to false,
                    "errorCode" to "busy",
                    "errorMessage" to "已有正在进行的导出操作，请稍候。",
                ),
            )
            return
        }

        try {
            val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "image/gif"
                putExtra(Intent.EXTRA_TITLE, suggestedName)
            }
            pendingSaveResult = result
            pendingSaveSourcePath = sourcePath
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, REQUEST_CODE_SAVE_GIF)
        } catch (e: Exception) {
            pendingSaveResult = null
            pendingSaveSourcePath = null
            result.success(
                mapOf(
                    "ok" to false,
                    "errorCode" to "export_failed",
                    "errorMessage" to "无法打开系统保存对话框：${e.localizedMessage ?: e.message}",
                ),
            )
        }
    }

    private fun toShareableUri(sourceFile: File): Uri {
        return try {
            FileProvider.getUriForFile(
                activity,
                "${activity.packageName}.fileprovider",
                sourceFile,
            )
        } catch (_: IllegalArgumentException) {
            val clipDir = ensureClipboardCacheDir()
            val bytes = sourceFile.readBytes()
            val copied = File(clipDir, "share_${sha256Prefix(bytes)}.gif")
            copied.writeBytes(bytes)
            pruneOldCacheFiles(clipDir, keep = copied)
            FileProvider.getUriForFile(
                activity,
                "${activity.packageName}.fileprovider",
                copied,
            )
        }
    }

    private fun collectClipboardMimeTypes(): List<String> {
        val clipboard = activity.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        val desc = clipboard.primaryClipDescription ?: return emptyList()
        val list = mutableListOf<String>()
        for (i in 0 until desc.mimeTypeCount) {
            list.add(desc.getMimeType(i))
        }
        return list
    }

    private fun ensureClipboardCacheDir(): File {
        val dir = File(activity.cacheDir, "clipboard_gif")
        if (!dir.exists()) {
            dir.mkdirs()
        }
        return dir
    }

    private fun pruneOldCacheFiles(dir: File, keep: File) {
        val files = dir.listFiles()?.filter { it.isFile && it.absolutePath != keep.absolutePath }
            ?.sortedByDescending { it.lastModified() }
            ?: return
        if (files.size > MAX_CLIPBOARD_CACHE_FILES) {
            for (old in files.drop(MAX_CLIPBOARD_CACHE_FILES)) {
                runCatching { old.delete() }
            }
        }
    }

    private fun sha256Prefix(bytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
        val sb = StringBuilder(16)
        for (i in 0 until 8) {
            sb.append(String.format("%02x", digest[i]))
        }
        return sb.toString()
    }
}
