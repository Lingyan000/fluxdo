package com.github.lingyan000.fluxdo.webview

import android.webkit.CookieManager
import androidx.webkit.CookieManagerCompat
import androidx.webkit.ProxyConfig
import androidx.webkit.ProxyController
import androidx.webkit.WebViewFeature
import io.flutter.plugin.common.MethodCall
import java.text.ParsePosition
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.Executor

internal fun supports(feature: String) = WebViewFeature.isFeatureSupported(feature)

internal object Storage {
    private val executor = Executor { main.post(it) }
    private val reads = worker()

    fun handle(call: MethodCall, reply: Reply) {
        val args = call.arguments as? Args
        when (call.method) {
            "supports" -> reply.success(when (call.arguments) {
                "proxyOverride" -> supports(WebViewFeature.PROXY_OVERRIDE)
                "reverseBypass" -> supports(WebViewFeature.PROXY_OVERRIDE_REVERSE_BYPASS)
                else -> false
            })
            "proxy" -> proxy(args, reply)
            "clearCookies" -> CookieManager.getInstance().removeAllCookies { reply.success(true) }
            "cookies" -> {
                // Android 不提供跨域枚举。读取可能等待 Chromium 的 IO 线程。
                val url = args?.get("url") as? String ?: return reply.success(emptyList<Any>())
                reads.execute {
                    try { reply.success(WebViewCookies.read(url)) }
                    catch (e: Exception) { reply.failed(e) }
                }
            }
            "setCookie", "deleteCookie" -> {
                val a = requireNotNull(args)
                val expire = call.method == "deleteCookie"
                val header = buildString {
                    append(a["name"]).append('=')
                    if (!expire) append(a["value"])
                    append("; Path=").append(a["path"] ?: "/")
                    a["domain"]?.let { append("; Domain=").append(it) }
                    if (expire) append("; Max-Age=0")
                    else (a["expiresMillis"] as? Number)?.let {
                        val format = SimpleDateFormat("EEE, dd MMM yyyy HH:mm:ss 'GMT'", Locale.US)
                        format.timeZone = TimeZone.getTimeZone("GMT")
                        append("; Expires=").append(format.format(Date(it.toLong())))
                    }
                    if (a.flag("isSecure")) append("; Secure")
                    if (a.flag("isHttpOnly")) append("; HttpOnly")
                    a["sameSite"]?.let { append("; SameSite=").append(it) }
                }
                CookieManager.getInstance().setCookie(a["url"] as String, header) { reply.success(it) }
            }
            else -> reply.notImplemented()
        }
    }

    private fun proxy(args: Args?, reply: Reply) {
        check(supports(WebViewFeature.PROXY_OVERRIDE))
        val proxy = ProxyController.getInstance()
        if (args == null) {
            proxy.clearProxyOverride(executor) { reply.success(null) }
            return
        }
        val config = ProxyConfig.Builder()
        (args["rules"] as List<*>).filterIsInstance<Args>().forEach { rule ->
            val scheme = if (rule["scheme"] == "https") ProxyConfig.MATCH_HTTPS else ProxyConfig.MATCH_ALL_SCHEMES
            config.addProxyRule(rule["url"] as String, scheme)
        }
        (args["bypass"] as List<*>).filterIsInstance<String>().forEach { config.addBypassRule(it) }
        if (args.flag("removeImplicit")) config.removeImplicitRules()
        if (args.flag("reverse")) {
            check(supports(WebViewFeature.PROXY_OVERRIDE_REVERSE_BYPASS))
            config.setReverseBypassEnabled(true)
        }
        proxy.setProxyOverride(config.build(), executor) { reply.success(null) }
    }
}

// 按地址读取同一份 Cookie 信息。应用的批量同步和单个页面查询都用这套解析。
object WebViewCookies {
    fun read(url: String): List<Map<String, Any?>> {
        val manager = CookieManager.getInstance()
        val detailed = supports(WebViewFeature.GET_COOKIE_INFO)
        val lines = if (detailed) CookieManagerCompat.getCookieInfo(manager, url)
                    else manager.getCookie(url).orEmpty().split(';')
        val dates by lazy(LazyThreadSafetyMode.NONE) {
            listOf("EEE, dd MMM yyyy HH:mm:ss zzz", "EEE, dd-MMM-yyyy HH:mm:ss zzz")
                .map { SimpleDateFormat(it, Locale.US).apply { timeZone = TimeZone.getTimeZone("GMT") } }
        }
        return lines.mapNotNull { raw ->
            val parts = raw.split(';')
            val name = parts.first().substringBefore('=').trim()
            if (name.isEmpty()) return@mapNotNull null
            val info = mutableMapOf<String, Any?>(
                "name" to name, "value" to parts.first().substringAfter('=', "").trim()
            )
            if (!detailed) return@mapNotNull info
            info["partitioned"] = false
            for (i in 1 until parts.size) {
                val field = parts[i].trim()
                val value = field.substringAfter('=', "").trim()
                when (field.substringBefore('=').trim().lowercase(Locale.ROOT)) {
                    "domain" -> info["domain"] = value
                    "path" -> info["path"] = value
                    "secure" -> info["isSecure"] = true
                    "httponly" -> info["isHttpOnly"] = true
                    "samesite" -> info["sameSite"] = value
                    "partitioned" -> info["partitioned"] = true
                    "expires" -> info["expiresMillis"] = dates.firstNotNullOfOrNull {
                        it.parse(value, ParsePosition(0))?.time
                    }
                }
            }
            info
        }
    }
}
