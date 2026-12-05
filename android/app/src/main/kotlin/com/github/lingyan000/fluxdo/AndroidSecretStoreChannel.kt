package com.github.lingyan000.fluxdo

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import java.util.concurrent.Executors

/**
 * Android 安全存储辅助通道（对齐 flutter_secure_storage 默认自定义加密布局）。
 *
 * - 按前缀列键与删键直接操作 SharedPreferences 键名，避免 deleteScope / readScope
 *   触发全库 readAll() 解密或因单条损坏数据导致误清全库。
 * - 当 AndroidKeyStore 密钥或包裹密钥损坏（UnrecoverableKeyException / ProviderException
 *   等绕过插件 resetOnError 的异常）导致初始化永久失败时，提供受控重建入口。
 */
object AndroidSecretStoreChannel {
    const val CHANNEL = "com.fluxdo/android_secret_store"
    const val DEFAULT_PREFS_NAME = "FlutterSecureStorage"
    const val DEFAULT_KEY_PREFIX = "VGhpcyBpcyB0aGUgcHJlZml4IGZvciBhIHNlY3VyZSBzdG9yYWdlCg"
    private const val KEY_STORAGE_PREFS_NAME = "FlutterSecureKeyStorage"
    private const val LEGACY_CONFIG_PREFS_NAME = "FlutterSecureStorageConfiguration"
    private const val ANDROID_KEYSTORE = "AndroidKeyStore"

    private val worker = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "fluxdo.android_secret_store").apply { isDaemon = true }
    }

    fun register(context: Context, messenger: BinaryMessenger) {
        val appContext = context.applicationContext
        val main = Handler(Looper.getMainLooper())
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            val prefsName = (call.argument<String>("prefsName") ?: "").ifEmpty { DEFAULT_PREFS_NAME }
            val keyPrefix = (call.argument<String>("keyPrefix") ?: "").ifEmpty { DEFAULT_KEY_PREFIX }
            when (call.method) {
                "listKeys" -> {
                    val prefix = call.argument<String>("prefix")
                    if (prefix.isNullOrEmpty()) {
                        result.error("invalid_arguments", "需要键前缀", null)
                        return@setMethodCallHandler
                    }
                    worker.execute {
                        try {
                            val keys = listKeys(appContext, prefsName, keyPrefix, prefix)
                            main.post { result.success(keys) }
                        } catch (error: Exception) {
                            main.post { result.error("list_keys_failed", error.message, null) }
                        }
                    }
                }
                "deleteKeys" -> {
                    val rawKeys = call.argument<List<*>>("keys")
                    if (rawKeys == null || rawKeys.any { it !is String }) {
                        result.error("invalid_arguments", "需要字符串键列表", null)
                        return@setMethodCallHandler
                    }
                    val keys = rawKeys.filterIsInstance<String>()
                    worker.execute {
                        try {
                            val removed = deleteKeys(appContext, prefsName, keyPrefix, keys)
                            main.post { result.success(removed) }
                        } catch (error: Exception) {
                            main.post { result.error("delete_keys_failed", error.message, null) }
                        }
                    }
                }
                "deleteByPrefix" -> {
                    val prefix = call.argument<String>("prefix")
                    if (prefix.isNullOrEmpty()) {
                        result.error("invalid_arguments", "需要键前缀", null)
                        return@setMethodCallHandler
                    }
                    worker.execute {
                        try {
                            val removed = deleteByPrefix(appContext, prefsName, keyPrefix, prefix)
                            main.post { result.success(removed) }
                        } catch (error: Exception) {
                            main.post { result.error("delete_scope_failed", error.message, null) }
                        }
                    }
                }
                "resetCorruptedStorage" -> {
                    worker.execute {
                        try {
                            val summary = resetCorruptedStorage(appContext, prefsName)
                            main.post { result.success(summary) }
                        } catch (error: Exception) {
                            main.post { result.error("reset_failed", error.message, null) }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    internal fun listKeys(
        context: Context,
        prefsName: String = DEFAULT_PREFS_NAME,
        keyPrefix: String = DEFAULT_KEY_PREFIX,
        prefix: String,
    ): List<String> {
        val prefs = context.getSharedPreferences(prefsName, Context.MODE_PRIVATE)
        val rawPrefix = "${keyPrefix}_"
        val targetPrefix = "$rawPrefix$prefix"
        return prefs.all.keys
            .filter { it.startsWith(targetPrefix) }
            .map { it.substring(rawPrefix.length) }
    }

    internal fun deleteKeys(
        context: Context,
        prefsName: String = DEFAULT_PREFS_NAME,
        keyPrefix: String = DEFAULT_KEY_PREFIX,
        keys: List<String>,
    ): Int {
        if (keys.isEmpty()) return 0
        val prefs = context.getSharedPreferences(prefsName, Context.MODE_PRIVATE)
        val rawPrefix = "${keyPrefix}_"
        val editor = prefs.edit()
        var removed = 0
        for (key in keys) {
            if (key.isEmpty()) continue
            val rawKey = "$rawPrefix$key"
            if (prefs.contains(rawKey)) {
                editor.remove(rawKey)
                removed++
            }
        }
        if (removed > 0) editor.apply()
        return removed
    }

    internal fun deleteByPrefix(
        context: Context,
        prefsName: String = DEFAULT_PREFS_NAME,
        keyPrefix: String = DEFAULT_KEY_PREFIX,
        prefix: String,
    ): Int {
        val prefs = context.getSharedPreferences(prefsName, Context.MODE_PRIVATE)
        val targetPrefix = "${keyPrefix}_${prefix}"
        val matched = prefs.all.keys.filter { it.startsWith(targetPrefix) }
        if (matched.isEmpty()) return 0
        val editor = prefs.edit()
        for (rawKey in matched) {
            editor.remove(rawKey)
        }
        editor.apply()
        return matched.size
    }

    internal fun resetCorruptedStorage(
        context: Context,
        prefsName: String = DEFAULT_PREFS_NAME,
        deleteKeystoreAlias: (String) -> Boolean = ::deleteAndroidKeystoreAlias,
    ): Map<String, Any?> {
        val packageName = context.packageName
        val aliases = listOf(
            "$packageName.FlutterSecureStoragePluginKey",
            "$packageName.FlutterSecureStoragePluginKeyOAEP",
        )
        val deletedAliases = mutableListOf<String>()
        val keystoreErrors = mutableListOf<String>()
        for (alias in aliases) {
            try {
                if (deleteKeystoreAlias(alias)) {
                    deletedAliases.add(alias)
                }
            } catch (error: Exception) {
                keystoreErrors.add("$alias: ${error.javaClass.simpleName}: ${error.message}")
            }
        }

        val prefsNames = listOf(
            prefsName,
            KEY_STORAGE_PREFS_NAME,
            LEGACY_CONFIG_PREFS_NAME,
            "$LEGACY_CONFIG_PREFS_NAME:$prefsName",
        )
        val clearedPrefs = mutableListOf<String>()
        for (name in prefsNames) {
            val prefs = context.getSharedPreferences(name, Context.MODE_PRIVATE)
            if (prefs.edit().clear().commit()) {
                clearedPrefs.add(name)
            }
        }
        return mapOf(
            "clearedPrefs" to clearedPrefs,
            "deletedAliases" to deletedAliases,
            "keystoreErrors" to keystoreErrors,
        )
    }

    private fun deleteAndroidKeystoreAlias(alias: String): Boolean {
        val ks = KeyStore.getInstance(ANDROID_KEYSTORE)
        ks.load(null)
        val existed = try {
            ks.containsAlias(alias)
        } catch (_: Exception) {
            true
        }
        if (!existed) return false
        ks.deleteEntry(alias)
        return true
    }
}
