package com.github.lingyan000.fluxdo.webview

import android.net.Uri
import androidx.webkit.ScriptHandler
import androidx.webkit.WebMessageCompat
import androidx.webkit.WebMessagePortCompat
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature

internal class PageBridge(private val page: BrowserPage) {
    private val view get() = page.view
    private val scripts = mutableListOf<ScriptHandler>()
    private val ports = mutableMapOf<String, Array<WebMessagePortCompat>>()
    private val fallback = mutableListOf<String>()
    private val afterLoad = mutableListOf<String>()
    private var listening = false

    fun install(items: List<*>) {
        if (items.isEmpty()) return
        val origins = setOf("*")
        // 不回退到无法判断帧来源的 addJavascriptInterface。
        if (supports(WebViewFeature.WEB_MESSAGE_LISTENER)) {
            listening = true
            WebViewCompat.addWebMessageListener(view, "fluxdoNative", origins) { _, message, origin, main, response ->
                if (page.closed || message.type != WebMessageCompat.TYPE_STRING) return@addWebMessageListener
                val body = message.data ?: return@addWebMessageListener
                page.decide("message", mapOf(
                    "body" to body, "main" to main, "origin" to origin.toString(),
                    "url" to if (main) view.url else origin.toString()
                ), 60000) { result ->
                    if (!page.closed && result is String) response.postMessage(result)
                }
            }
        }
        val documentStart = supports(WebViewFeature.DOCUMENT_START_SCRIPT)
        for (item in items.filterIsInstance<Args>()) {
            val source = item["source"] as String
            val code = if (item.flag("main")) "if(window===top){\n$source\n}" else source
            when {
                !item.flag("start") -> afterLoad.add(code)
                documentStart -> scripts.add(WebViewCompat.addDocumentStartJavaScript(view, code, origins))
                else -> fallback.add(code)
            }
        }
    }

    fun started() {
        ports.keys.toList().forEach(::closePort)
        fallback.forEach { view.evaluateJavascript(it, null) }
    }

    fun finished() = afterLoad.forEach { view.evaluateJavascript(it, null) }

    // null 交由网页创建通道，原生通道同时告知是否支持二进制收发。
    fun createPort(id: String): Boolean? {
        if (!supports(WebViewFeature.CREATE_WEB_MESSAGE_CHANNEL)) return null
        val binary = supports(WebViewFeature.WEB_MESSAGE_ARRAY_BUFFER)
        val pair = WebViewCompat.createWebMessageChannel(view)
        ports[id] = pair
        pair[0].setWebMessageCallback(object : WebMessagePortCompat.WebMessageCallbackCompat() {
            override fun onMessage(port: WebMessagePortCompat, message: WebMessageCompat?) {
                if (message == null || ports[id] == null) return
                val data = if (message.type == WebMessageCompat.TYPE_ARRAY_BUFFER) message.arrayBuffer else message.data
                page.emit("port", mapOf("id" to id, "data" to data))
            }
        })
        return binary
    }

    fun port(args: Args) {
        val id = args["id"] as String
        val pair = ports[id] ?: return
        val value = args["data"]
        when (args["op"]) {
            "transfer" -> WebViewCompat.postWebMessage(view,
                WebMessageCompat(value as String, arrayOf(pair[1])), Uri.parse(args["origin"] as String))
            "send" -> pair[0].postMessage(
                if (value is ByteArray) WebMessageCompat(value) else WebMessageCompat(value as String))
            "close" -> closePort(id)
        }
    }

    private fun closePort(id: String) {
        // 已转交的端口属于网页，Android 禁止原宿主再次关闭它。
        ports.remove(id)?.forEach { port -> runCatching { port.close() } }
    }

    fun close(crashed: Boolean) {
        ports.keys.toList().forEach(::closePort)
        if (!crashed) {
            if (listening) WebViewCompat.removeWebMessageListener(view, "fluxdoNative")
            scripts.forEach { it.remove() }
        }
        scripts.clear()
    }
}
