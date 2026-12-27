package com.github.lingyan000.fluxdo.webview

import android.Manifest
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ContentResolver
import android.content.Intent
import android.content.pm.PackageManager.PERMISSION_GRANTED
import android.net.Uri
import android.os.Process
import android.provider.MediaStore
import android.webkit.MimeTypeMap
import android.webkit.ValueCallback
import android.webkit.WebChromeClient.FileChooserParams
import androidx.core.content.FileProvider
import io.flutter.plugin.common.PluginRegistry.ActivityResultListener
import io.flutter.plugin.common.PluginRegistry.RequestPermissionsResultListener
import java.io.File

class WebViewCaptureProvider : FileProvider()

internal class WebViewFileChooser(private val activity: () -> Activity?) :
    ActivityResultListener, RequestPermissionsResultListener {
    private class Request(
        val owner: Int, val code: Int, val params: FileChooserParams,
        val callback: ValueCallback<Array<Uri>>
    ) {
        var file: File? = null
        var output: Uri? = null
    }

    private var pending: Request? = null
    private var sequence = 0
    private val uploads = mutableMapOf<Int, MutableList<File>>()

    fun choose(owner: Int, params: FileChooserParams, callback: ValueCallback<Array<Uri>>): Boolean {
        val host = activity() ?: return false
        if (pending != null || host.isFinishing || host.isDestroyed) return false
        // 页面收起后旧选择器可能仍会返回，不能把旧结果交给下一次请求。
        val request = Request(owner, 0xf000 + (sequence++ and 0xfff), params, callback)
        pending = request
        val capture = captureAction(params)
        if (capture != null && host.checkSelfPermission(Manifest.permission.CAMERA) != PERMISSION_GRANTED) {
            try {
                host.requestPermissions(arrayOf(Manifest.permission.CAMERA), request.code)
            } catch (_: RuntimeException) {
                cancel(owner)
            }
        } else {
            launch(request, capture)
        }
        return true
    }

    private fun captureAction(params: FileChooserParams): String? {
        if (!params.isCaptureEnabled || params.mode != FileChooserParams.MODE_OPEN) return null
        val types = params.acceptTypes.flatMap { it.split(',') }.map {
            val type = it.trim().lowercase()
            val mime = if (type.startsWith('.')) {
                MimeTypeMap.getSingleton().getMimeTypeFromExtension(type.drop(1))
            } else type
            mime?.substringBefore('/')
        }
        return when (types.distinct().singleOrNull()) {
            "image" -> MediaStore.ACTION_IMAGE_CAPTURE
            "video" -> MediaStore.ACTION_VIDEO_CAPTURE
            else -> null
        }
    }

    private fun launch(request: Request, capture: String?) {
        val host = activity() ?: return cancel(request.owner)
        try {
            val intent = if (capture == null) request.params.createIntent() else {
                val dir = File(host.cacheDir, "webview-capture").apply { mkdirs() }
                val suffix = if (capture == MediaStore.ACTION_IMAGE_CAPTURE) ".jpg" else ".mp4"
                val file = File.createTempFile("capture-", suffix, dir)
                request.file = file
                val uri = FileProvider.getUriForFile(host, "${host.packageName}.webview.capture", file)
                request.output = uri
                Intent(capture).apply {
                    putExtra(MediaStore.EXTRA_OUTPUT, uri)
                    clipData = ClipData.newRawUri(null, uri)
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                }
            }
            host.startActivityForResult(intent, request.code)
        } catch (_: ActivityNotFoundException) {
            if (capture == null) return cancel(request.owner)
            request.file?.delete()
            request.file = null
            request.output = null
            launch(request, null)
        } catch (_: Exception) {
            cancel(request.owner)
        }
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray): Boolean {
        val request = pending?.takeIf { it.code == code } ?: return false
        if (permissions.singleOrNull() == Manifest.permission.CAMERA && results.singleOrNull() == PERMISSION_GRANTED) {
            launch(request, captureAction(request.params))
        } else cancel(request.owner)
        return true
    }

    override fun onActivityResult(code: Int, result: Int, data: Intent?): Boolean {
        val request = pending?.takeIf { it.code == code } ?: return false
        val file = request.file
        val output = request.output
        pending = null
        val captured = result == Activity.RESULT_OK && file != null && file.length() > 0
        val uris = try {
            when {
                result != Activity.RESULT_OK -> null
                captured && output != null -> arrayOf(output)
                file == null -> FileChooserParams.parseResult(result, data)?.takeIf { it.all(::readable) }
                else -> data?.data?.takeIf(::readable)?.let { arrayOf(it) }
            }
        } catch (_: RuntimeException) {
            null
        }
        if (file != null) {
            // WebView 会在回调后异步读取，上传中的文件要留到所属网页关闭。
            if (!captured) file.delete()
            else uploads.getOrPut(request.owner) { mutableListOf() }.add(file)
        }
        request.callback.onReceiveValue(uris)
        return true
    }

    // 外部选择器的结果不能指向应用私有文件或借用宿主已有的读取权限。
    private fun readable(uri: Uri): Boolean {
        val host = activity() ?: return false
        val authority = uri.authority?.substringAfterLast('@') ?: return false
        if (uri.scheme != ContentResolver.SCHEME_CONTENT) return false
        val provider = host.packageManager.resolveContentProvider(authority, 0)
        if (provider?.applicationInfo?.uid == Process.myUid()) return false
        return host.checkUriPermission(uri, Process.myPid(), Process.myUid(),
            Intent.FLAG_GRANT_READ_URI_PERMISSION) == PERMISSION_GRANTED
    }

    fun cancel(owner: Int? = null) {
        val request = pending ?: return
        if (owner != null && request.owner != owner) return
        pending = null
        request.file?.delete()
        request.callback.onReceiveValue(null)
    }

    fun close(owner: Int) {
        cancel(owner)
        uploads.remove(owner)?.forEach { it.delete() }
    }
}
