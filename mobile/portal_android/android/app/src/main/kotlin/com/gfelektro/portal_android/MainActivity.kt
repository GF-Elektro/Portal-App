package com.gfelektro.portal_android

import android.Manifest
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.view.View
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.WebView
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import android.util.SparseArray
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.platform.PlatformView
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.OutputStream
import java.net.HttpURLConnection
import java.net.URL
import kotlin.concurrent.thread

class MainActivity : FlutterFragmentActivity() {
    private val filesChannelName = "com.gfelektro.portal/files"
    private val maxDownloadBytes = 80L * 1024L * 1024L

    private lateinit var filesChannel: MethodChannel
    private var captureResult: MethodChannel.Result? = null
    private var captureFile: File? = null
    private var storagePermissionResult: ((Boolean) -> Unit)? = null

    private val captureLauncher =
        registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
            val pending = captureResult
            val file = captureFile
            captureResult = null
            captureFile = null
            if (pending == null) return@registerForActivityResult
            if (result.resultCode == Activity.RESULT_OK && file != null) {
                if (file.exists() && file.length() > 0L) {
                    pending.success(mapOf("path" to file.absolutePath, "unavailable" to false))
                    return@registerForActivityResult
                }
                val bitmap = thumbnail(result.data)
                if (bitmap != null) {
                    FileOutputStream(file).use { bitmap.compress(Bitmap.CompressFormat.JPEG, 90, it) }
                    pending.success(mapOf("path" to file.absolutePath, "unavailable" to false))
                    return@registerForActivityResult
                }
            }
            file?.delete()
            pending.success(mapOf("path" to null, "unavailable" to false))
        }

    private val storagePermissionLauncher =
        registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
            val callback = storagePermissionResult
            storagePermissionResult = null
            callback?.invoke(granted)
        }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        filesChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, filesChannelName)
        filesChannel.setMethodCallHandler(::onFileCall)
    }

    private fun onFileCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "installDownloadListener" -> result.success(installDownloadListener())
            "capturePhoto" -> capturePhoto(result)
            "downloadUrl" -> downloadUrl(call, result)
            "saveBytes" -> saveBytes(call, result)
            "openUri" -> openUri(call, result)
            else -> result.notImplemented()
        }
    }

    private fun installDownloadListener(): Boolean {
        val webViews = collectWebViews()
        if (webViews.isEmpty()) return false
        for (webView in webViews) {
            webView.setDownloadListener { url, userAgent, contentDisposition, mimetype, _ ->
                if (url.isNullOrBlank()) return@setDownloadListener
                if (!url.startsWith("https://") && !url.startsWith("http://")) return@setDownloadListener
                filesChannel.invokeMethod(
                    "onDownloadStart",
                    mapOf(
                        "url" to url,
                        "userAgent" to (userAgent ?: ""),
                        "contentDisposition" to (contentDisposition ?: ""),
                        "mimetype" to (mimetype ?: ""),
                    ),
                )
            }
        }
        return true
    }

    private fun capturePhoto(result: MethodChannel.Result) {
        if (captureResult != null) {
            result.error("busy", "Camera is already open", null)
            return
        }
        val directory = File(cacheDir, "capture")
        if (!directory.exists() && !directory.mkdirs()) {
            result.success(mapOf("path" to null, "unavailable" to true))
            return
        }
        val file = File(directory, "${System.currentTimeMillis()}.jpg")
        val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
        val intent = Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
            putExtra(MediaStore.EXTRA_OUTPUT, uri)
            addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        val handlers = packageManager.queryIntentActivities(intent, PackageManager.MATCH_DEFAULT_ONLY)
        if (handlers.isEmpty()) {
            result.success(mapOf("path" to null, "unavailable" to true))
            return
        }
        for (handler in handlers) {
            grantUriPermission(
                handler.activityInfo.packageName,
                uri,
                Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_READ_URI_PERMISSION,
            )
        }
        captureResult = result
        captureFile = file
        try {
            captureLauncher.launch(intent)
        } catch (_: ActivityNotFoundException) {
            captureResult = null
            captureFile = null
            result.success(mapOf("path" to null, "unavailable" to true))
        }
    }

    private fun downloadUrl(call: MethodCall, result: MethodChannel.Result) {
        val url = call.argument<String>("url")?.trim().orEmpty()
        val filename = safeName(call.argument<String>("filename"))
        val mime = mimeOrGuess(call.argument<String>("mimetype"), filename)
        val userAgent = call.argument<String>("userAgent").orEmpty()
        val parsed = runCatching { Uri.parse(url) }.getOrNull()
        if (parsed == null || (parsed.scheme != "https" && parsed.scheme != "http")) {
            result.error("bad_url", "Only http(s) downloads are saved", null)
            return
        }
        withLegacyStorage(result) {
            thread(name = "portal-download") {
                try {
                    val saved = fetchToDownloads(url, filename, mime, userAgent)
                    runOnUiThread { result.success(saved.toString()) }
                } catch (error: Exception) {
                    runOnUiThread { result.error("download_failed", error.message, null) }
                }
            }
        }
    }

    private fun saveBytes(call: MethodCall, result: MethodChannel.Result) {
        val filename = safeName(call.argument<String>("filename"))
        val mime = mimeOrGuess(call.argument<String>("mimetype"), filename)
        val bytes = call.argument<ByteArray>("bytes")
        if (bytes == null || bytes.isEmpty()) {
            result.error("empty", "Nothing to save", null)
            return
        }
        if (bytes.size > maxDownloadBytes) {
            result.error("file_too_large", "File is larger than 80 MB", null)
            return
        }
        withLegacyStorage(result) {
            thread(name = "portal-save") {
                try {
                    val saved = writeBytes(filename, mime, bytes)
                    runOnUiThread { result.success(saved.toString()) }
                } catch (error: Exception) {
                    runOnUiThread { result.error("save_failed", error.message, null) }
                }
            }
        }
    }

    private fun openUri(call: MethodCall, result: MethodChannel.Result) {
        val raw = call.argument<String>("uri")?.trim().orEmpty()
        val mime = call.argument<String>("mimetype")?.ifBlank { "*/*" } ?: "*/*"
        val uri = runCatching { Uri.parse(raw) }.getOrNull()
        if (uri == null || raw.isEmpty()) {
            result.success(false)
            return
        }
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, mime)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        try {
            startActivity(intent)
            result.success(true)
        } catch (_: ActivityNotFoundException) {
            result.success(false)
        }
    }

    private fun withLegacyStorage(result: MethodChannel.Result, block: () -> Unit) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q ||
            ContextCompat.checkSelfPermission(this, Manifest.permission.WRITE_EXTERNAL_STORAGE) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            block()
            return
        }
        if (storagePermissionResult != null) {
            result.error("busy", "Storage permission is already being requested", null)
            return
        }
        storagePermissionResult = { granted ->
            if (granted) {
                block()
            } else {
                result.error("storage_denied", "Storage permission denied", null)
            }
        }
        storagePermissionLauncher.launch(Manifest.permission.WRITE_EXTERNAL_STORAGE)
    }

    private fun fetchToDownloads(url: String, filename: String, mime: String, userAgent: String): Uri {
        val connection = URL(url).openConnection() as HttpURLConnection
        try {
            connection.instanceFollowRedirects = true
            connection.connectTimeout = 20000
            connection.readTimeout = 60000
            connection.doInput = true
            if (userAgent.isNotEmpty()) connection.setRequestProperty("User-Agent", userAgent)
            val cookie = runCatching { CookieManager.getInstance().getCookie(url) }.getOrNull()
            if (!cookie.isNullOrEmpty()) connection.setRequestProperty("Cookie", cookie)
            connection.connect()
            val status = connection.responseCode
            if (status !in 200..299) throw IOException("HTTP $status")
            val contentType = connection.contentType?.substringBefore(';')?.trim()?.lowercase()
            if (contentType == "text/html") throw IOException("html")
            val savedMime = if (contentType.isNullOrEmpty() || contentType == "application/octet-stream") {
                mime
            } else {
                contentType
            }
            val savedName = if (!filename.contains('.') && savedMime == "application/pdf") {
                "dokument.pdf"
            } else {
                filename
            }
            val target = openDownload(savedName, savedMime)
            try {
                connection.inputStream.use { input ->
                    target.stream.use { output ->
                        val buffer = ByteArray(8192)
                        var total = 0L
                        while (true) {
                            val read = input.read(buffer)
                            if (read < 0) break
                            total += read
                            if (total > maxDownloadBytes) throw IOException("file_too_large")
                            output.write(buffer, 0, read)
                        }
                        if (total == 0L) throw IOException("empty")
                    }
                }
                target.finish()
                return target.uri
            } catch (error: Exception) {
                target.abandon()
                throw error
            }
        } finally {
            connection.disconnect()
        }
    }

    private fun writeBytes(filename: String, mime: String, bytes: ByteArray): Uri {
        val target = openDownload(filename, mime)
        try {
            target.stream.use { it.write(bytes) }
            target.finish()
            return target.uri
        } catch (error: Exception) {
            target.abandon()
            throw error
        }
    }

    private fun openDownload(filename: String, mime: String): DownloadTarget {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, filename)
                put(MediaStore.MediaColumns.MIME_TYPE, mime)
                put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
                put(MediaStore.MediaColumns.IS_PENDING, 1)
            }
            val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: throw IOException("downloads_unavailable")
            val stream = contentResolver.openOutputStream(uri)
            if (stream == null) {
                contentResolver.delete(uri, null, null)
                throw IOException("downloads_unavailable")
            }
            return DownloadTarget(
                uri = uri,
                stream = stream,
                onFinish = {
                    val done = ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }
                    contentResolver.update(uri, done, null, null)
                },
                onAbandon = { contentResolver.delete(uri, null, null) },
            )
        }
        val directory = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
        if (!directory.exists() && !directory.mkdirs()) throw IOException("downloads_unavailable")
        val file = uniqueFile(directory, filename)
        val stream = FileOutputStream(file)
        val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
        return DownloadTarget(
            uri = uri,
            stream = stream,
            onFinish = {
                MediaScannerConnection.scanFile(this, arrayOf(file.absolutePath), arrayOf(mime), null)
            },
            onAbandon = { file.delete() },
        )
    }

    private fun uniqueFile(directory: File, name: String): File {
        var candidate = File(directory, name)
        if (!candidate.exists()) return candidate
        val dot = name.lastIndexOf('.')
        val base = if (dot > 0) name.substring(0, dot) else name
        val extension = if (dot > 0) name.substring(dot) else ""
        var index = 1
        while (candidate.exists() && index < 1000) {
            candidate = File(directory, "$base ($index)$extension")
            index += 1
        }
        return candidate
    }

    private fun safeName(raw: String?): String {
        val cleaned = raw?.trim()
            ?.substringAfterLast('/')
            ?.substringAfterLast('\\')
            ?.replace(Regex("[\\u0000-\\u001F<>:\"|?*]"), "_")
            ?.take(120)
            .orEmpty()
        if (cleaned.isEmpty() || cleaned == "." || cleaned == "..") return "download.bin"
        return cleaned
    }

    private fun mimeOrGuess(raw: String?, filename: String): String {
        val mime = raw?.substringBefore(';')?.trim()?.lowercase().orEmpty()
        if (mime.isNotEmpty() && mime != "application/octet-stream") return mime
        return when (filename.substringAfterLast('.', "").lowercase()) {
            "pdf" -> "application/pdf"
            "png" -> "image/png"
            "jpg", "jpeg" -> "image/jpeg"
            "doc" -> "application/msword"
            "docx" -> "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
            "xls" -> "application/vnd.ms-excel"
            "xlsx" -> "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
            "csv" -> "text/csv"
            "zip" -> "application/zip"
            else -> "application/octet-stream"
        }
    }

    private fun thumbnail(intent: Intent?): Bitmap? {
        if (intent == null) return null
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra("data", Bitmap::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra("data")
        }
    }

    private fun collectWebViews(): List<WebView> {
        val found = mutableListOf<WebView>()
        val root = window?.decorView
        if (root != null) findWebViews(root, found)
        val engine = flutterEngine
        if (engine != null) {
            collectPlatformWebViews(engine.platformViewsController, found)
            collectPlatformWebViews(engine.platformViewsController2, found)
        }
        return found
    }

    private fun collectPlatformWebViews(controller: Any, out: MutableList<WebView>) {
        try {
            val field = controller.javaClass.getDeclaredField("platformViews")
            field.isAccessible = true
            val views = field.get(controller) as? SparseArray<*> ?: return
            for (index in 0 until views.size()) {
                val platformView = views.valueAt(index) as? PlatformView ?: continue
                val view = platformView.view
                if (view is WebView && view !in out) out.add(view)
            }
        } catch (_: Exception) {
        }
    }

    private fun findWebViews(view: View, out: MutableList<WebView>) {
        if (view is WebView && view !in out) out.add(view)
        if (view is ViewGroup) {
            for (index in 0 until view.childCount) {
                findWebViews(view.getChildAt(index), out)
            }
        }
    }
}

private class DownloadTarget(
    val uri: Uri,
    val stream: OutputStream,
    private val onFinish: () -> Unit,
    private val onAbandon: () -> Unit,
) {
    fun finish() = onFinish()

    fun abandon() {
        runCatching { stream.close() }
        runCatching { onAbandon() }
    }
}
