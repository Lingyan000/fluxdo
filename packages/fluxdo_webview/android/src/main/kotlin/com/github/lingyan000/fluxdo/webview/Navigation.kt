package com.github.lingyan000.fluxdo.webview

import android.graphics.Bitmap
import android.net.Uri
import android.net.http.SslCertificate
import android.net.http.SslError
import android.os.Build
import android.os.Looper
import android.webkit.RenderProcessGoneDetail
import android.webkit.SslErrorHandler
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import java.io.ByteArrayInputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

internal class Navigation(private val page: BrowserPage, private val options: Args) : WebViewClient() {
    private var navigation = 0

    private fun WebResourceRequest.info() = mapOf(
        "url" to url.toString(), "headers" to requestHeaders, "method" to method,
        "main" to isForMainFrame, "gesture" to hasGesture()
    )

    override fun onPageStarted(view: WebView, url: String, icon: Bitmap?) {
        if (page.closed) return
        ++navigation
        page.bridge.started()
        page.emit("start", url)
    }

    override fun onPageCommitVisible(view: WebView, url: String) = page.emit("commit", url)
    override fun onPageFinished(view: WebView, url: String) {
        if (page.closed) return
        page.bridge.finished()
        page.emit("stop", url)
    }

    override fun doUpdateVisitedHistory(view: WebView, url: String, reload: Boolean) =
        page.emit("history", mapOf("url" to url, "reload" to reload))

    override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
        if (!options.flag("navigation") || request.method != "GET") return false
        if (!request.isForMainFrame) return false
        val ticket = ++navigation
        page.decide("navigate", request.info()) {
            if (it == true && !page.closed && navigation == ticket) {
                view.loadUrl(request.url.toString(), request.requestHeaders)
            }
        }
        return true
    }

    // Android 仅在 WebView 的网络工作线程中同步请求主文档。界面线程绝不等待 Dart。
    @Suppress("UNCHECKED_CAST")
    override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
        if (!options.flag("intercept") || page.closed || request.method != "GET" ||
            !request.isForMainFrame || Looper.myLooper() == Looper.getMainLooper()) return null
        val latch = CountDownLatch(1)
        var response: Args? = null
        val params = request.info()
        main.post {
            page.decide("intercept", params, 5000) {
                response = it as? Args
                latch.countDown()
            }
        }
        try {
            if (!latch.await(5, TimeUnit.SECONDS)) return null
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            return null
        }
        val result = response ?: return null
        val data = result["data"] as? ByteArray ?: return null
        return WebResourceResponse(result["mimeType"] as? String, result["encoding"] as? String,
            result["status"] as? Int ?: 200, result["reason"] as? String ?: "OK",
            result["headers"] as? Map<String, String>, ByteArrayInputStream(data))
    }

    override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
        val type = when (error.errorCode) {
            ERROR_TIMEOUT -> "timeout"
            ERROR_HOST_LOOKUP -> "hostLookup"
            ERROR_FAILED_SSL_HANDSHAKE -> "certificate"
            ERROR_CONNECT -> "connectionAborted"
            else -> "unknown"
        }
        page.emit("error", request.info() + mapOf("type" to type, "description" to error.description.toString()))
    }

    override fun onReceivedHttpError(view: WebView, request: WebResourceRequest, response: WebResourceResponse) {
        page.emit("httpError", request.info() + mapOf("status" to response.statusCode,
            "reason" to response.reasonPhrase, "responseHeaders" to response.responseHeaders))
    }

    @Suppress("DEPRECATION")
    override fun onReceivedSslError(view: WebView, handler: SslErrorHandler, error: SslError) {
        if (!options.flag("trust")) return handler.cancel()
        val uri = Uri.parse(error.url)
        val host = uri.host ?: return handler.cancel()
        val der = runCatching {
            if (Build.VERSION.SDK_INT >= 29) error.certificate.x509Certificate?.encoded
            else SslCertificate.saveState(error.certificate)?.getByteArray("x509-certificate")
        }.getOrNull() ?: return handler.cancel()
        page.decide("trust", mapOf("host" to host, "port" to uri.port.takeIf { it > 0 },
            "certificate" to der)) {
            if (it == "proceed" && !page.closed) handler.proceed() else handler.cancel()
        }
    }

    override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
        page.emit("terminated")
        page.close(crashed = true)
        return true
    }
}
