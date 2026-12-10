package com.github.lingyan000.fluxdo

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ContentResolver
import android.content.ContentValues
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.util.Log
import android.webkit.MimeTypeMap
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.lang.ref.WeakReference
import java.util.WeakHashMap

/**
 * 公共文件落盘通道(Android 腿),与 Dart 侧 PublicFileChannel 协议对应。
 *
 * 按 Activity、FlutterEngine、后台 I/O 三种寿命分离治理:
 * - Activity 寿命:本实例仅通过 [WeakReference] 访问宿主 Activity,用于拉起 SAF、
 *   打开或分享 URI;宿主销毁或重建时以 `success(null)` 收口等待中的 SAF 请求,
 *   避免 Dart 侧回退到把整文件读入内存的备用选择器。
 * - Engine 寿命:已进入复制阶段的后台 I/O 回调保存在按引擎托管的独立记录表里;
 *   同一引擎跨 Activity 存活时继续回复原调用,引擎真正销毁时摘除回调不再回复。
 * - I/O 寿命:后台工作线程只持有应用级 [ContentResolver]、路径、URI 与操作 ID,
 *   绝不捕获 Activity 或 [MethodChannel.Result],引擎销毁后仍安全关闭流并清理残件。
 *
 * - saveToDownloads: MediaStore.Downloads 静默写入公共「下载」目录
 *   (API 29+,零权限、卸载不删);API 28 及以下返回 null,由 Dart 侧回退到
 *   应用私有下载目录(不为极少数老机型引入 WRITE_EXTERNAL_STORAGE)。
 * - saveAs: SAF ACTION_CREATE_DOCUMENT 让用户自选位置,成功后持久化 uri
 *   授权,保证「导出历史」在进程重启后仍能打开该文件。
 * - openUri / shareUri: 以 ACTION_VIEW / ACTION_SEND 处理 content uri。
 *
 * 均返回 `{uri, displayName}`:uri 用于后续打开,displayName 用于提示文案。
 */
class PublicFileChannel private constructor(
    activity: Activity,
    flutterEngine: FlutterEngine,
    private val messenger: BinaryMessenger,
    private val generation: Long,
    private val ioRegistry: EngineIoRegistry,
) {
    private val appResolver: ContentResolver = activity.applicationContext.contentResolver
    private val activityRef = WeakReference(activity)
    private val engineRef = WeakReference(flutterEngine)
    private var methodChannel: MethodChannel? = null
    private var unbound = false

    /** 等待 SAF 回调的一次性上下文(与已进入后台复制的 I/O 态严格隔离)。 */
    private var pendingSaf: PendingSafRequest? = null

    private class PendingSafRequest(
        val requestCode: Int,
        val sourcePath: String,
        val result: MethodChannel.Result,
    )

    /** 按引擎寿命托管的在途复制 I/O 回调表(仅主线程读写,绝不被工作线程强持)。 */
    private class EngineIoRegistry(
        flutterEngine: FlutterEngine,
        messenger: BinaryMessenger,
    ) {
        private val engineRef = WeakReference(flutterEngine)
        private val messengerRef = WeakReference(messenger)
        private val inFlightIos = HashMap<Long, MethodChannel.Result>()
        var isDestroyed: Boolean = false
            private set

        private val lifecycleListener = object : FlutterEngine.EngineLifecycleListener {
            override fun onPreEngineRestart() {}

            override fun onEngineWillDestroy() {
                // FlutterEngine.destroy() 正在遍历 HashSet<EngineLifecycleListener>,
                // 回调内严禁调用 removeEngineLifecycleListener,否则抛 CME 中断后续清理。
                markDestroyed(removeListener = false)
            }
        }

        init {
            flutterEngine.addEngineLifecycleListener(lifecycleListener)
        }

        fun register(result: MethodChannel.Result): Long {
            if (isDestroyed) return -1L
            val opId = ++nextIoOpId
            inFlightIos[opId] = result
            return opId
        }

        fun complete(opId: Long, payload: Map<String, String>?, failure: String?) {
            val result = inFlightIos.remove(opId) ?: return
            if (isDestroyed) return
            if (payload != null) {
                result.success(payload)
            } else {
                result.error("SAVE_FAILED", failure, null)
            }
        }

        /** 非引擎销毁回调路径的主动注销清理:安全移除 EngineLifecycleListener。 */
        fun destroyForEngine() {
            markDestroyed(removeListener = true)
        }

        private fun markDestroyed(removeListener: Boolean) {
            if (isDestroyed) return
            isDestroyed = true
            // 仅摘除未完成的 Dart 回调,绝不给仍在写的 saveToDownloads 提前回 null,
            // 后台线程继续安全完成流关闭与 MediaStore 残件清理。
            inFlightIos.clear()
            messengerRef.get()?.let { key ->
                if (engineRegistries[key] === this) {
                    engineRegistries.remove(key)
                }
            }
            messengerRef.clear()
            val engine = engineRef.get()
            engineRef.clear()
            if (removeListener && engine != null) {
                engine.removeEngineLifecycleListener(lifecycleListener)
            }
        }
    }

    private fun attachHandler() {
        val channel = MethodChannel(messenger, CHANNEL)
        methodChannel = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "saveToDownloads" -> saveToDownloads(call.args(), result)
                "saveAs" -> saveAs(call.args(), result)
                "openUri" -> openUri(call.args(), result)
                "shareUri" -> shareUri(call.args(), result)
                else -> result.notImplemented()
            }
        }
    }

    /** 同一 messenger 上新宿主覆盖旧绑定时调用:收口旧 SAF 等待态但不动新 handler。 */
    private fun detachForReplacement() {
        if (unbound) return
        unbound = true
        activityRef.clear()
        methodChannel = null
        resolvePendingSafAsCancelled()
    }

    /**
     * 幂等解绑当前 Activity 绑定(主入口在 cleanUpFlutterEngine,onDestroy 亦执行同一清理)。
     *
     * 核对 Activity、engine/messenger 与绑定代次,旧宿主绝不清掉同一 messenger 上
     * 新安装的 handler,也不破坏跨 Activity 存活引擎的在途复制 I/O 回调表。
     */
    fun unbind(
        activity: Activity? = null,
        engine: FlutterEngine? = null,
        engineDestroying: Boolean = false,
    ) {
        if (unbound) return
        val boundActivity = activityRef.get()
        if (activity != null && boundActivity != null && boundActivity !== activity) return
        val boundEngine = engineRef.get()
        if (engine != null && boundEngine != null && boundEngine !== engine) return
        if (engine != null && engine.dartExecutor.binaryMessenger !== messenger) return

        unbound = true
        activityRef.clear()
        resolvePendingSafAsCancelled()

        val isCurrentOwner = isCurrentMessengerOwner()
        if (isCurrentOwner) {
            activeBindings.remove(messenger)
            methodChannel?.setMethodCallHandler(null)
        }
        methodChannel = null

        if (engineDestroying && isCurrentOwner) {
            ioRegistry.destroyForEngine()
        }
    }

    private fun isCurrentMessengerOwner(): Boolean {
        val current = activeBindings[messenger]?.get()
        return current === this && current.generation == generation
    }

    private fun activeActivity(): Activity? {
        if (unbound) return null
        val activity = activityRef.get() ?: return null
        if (activity.isFinishing || activity.isDestroyed) return null
        return activity
    }

    private fun takePendingSaf(expected: PendingSafRequest? = null): PendingSafRequest? {
        val current = pendingSaf ?: return null
        if (expected != null && current !== expected) return null
        pendingSaf = null
        return current
    }

    private fun resolvePendingSafAsCancelled() {
        val pending = takePendingSaf() ?: return
        if (!ioRegistry.isDestroyed) {
            runCatching { pending.result.success(null) }
        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun MethodCall.args(): Map<String, Any?> =
        (arguments as? Map<String, Any?>) ?: emptyMap()

    // ---------------------------------------------------------------- MediaStore

    private fun saveToDownloads(args: Map<String, Any?>, result: MethodChannel.Result) {
        val sourcePath = args["sourcePath"] as? String
        val fileName = args["fileName"] as? String
        if (sourcePath == null || fileName == null) {
            result.error("INVALID_ARGS", "sourcePath / fileName is null", null)
            return
        }
        // MediaStore.Downloads 集合从 Android 10 起才有,更早版本交给 Dart 回退
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            result.success(null)
            return
        }
        val opId = ioRegistry.register(result)
        if (opId < 0) return

        startSaveToDownloadsWorker(
            resolver = appResolver,
            sourcePath = sourcePath,
            fileName = fileName,
            opId = opId,
            registryRef = WeakReference(ioRegistry),
        )
    }

    // ---------------------------------------------------------------------- SAF

    private fun saveAs(args: Map<String, Any?>, result: MethodChannel.Result) {
        val sourcePath = args["sourcePath"] as? String
        val fileName = args["fileName"] as? String
        if (sourcePath == null || fileName == null) {
            result.error("INVALID_ARGS", "sourcePath / fileName is null", null)
            return
        }
        val activity = activeActivity()
        if (activity == null) {
            result.error("NO_ACTIVITY", "activity is null", null)
            return
        }
        if (pendingSaf != null) {
            result.error("BUSY", "another save-as is in progress", null)
            return
        }

        val requestCode = allocateSafRequestCode()
        val pending = PendingSafRequest(requestCode, sourcePath, result)
        pendingSaf = pending
        try {
            // 建档 Intent 的 type 决定系统建议的扩展名;系统认不出扩展名时用通用
            // 二进制流,文件名本身已带扩展名,不会丢。
            val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = inferredMimeType(fileName) ?: "application/octet-stream"
                putExtra(Intent.EXTRA_TITLE, fileName)
            }
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, requestCode)
        } catch (e: ActivityNotFoundException) {
            takePendingSaf(pending)?.result?.error("NO_PICKER", e.message, null)
        } catch (e: Throwable) {
            Log.w(TAG, "saveAs launch failed: ${e.message}")
            takePendingSaf(pending)?.result?.error(
                "SAVE_FAILED",
                e.message ?: e.javaClass.simpleName,
                null,
            )
        }
    }

    /** MainActivity.onActivityResult 转发进来;返回 true 表示本通道已消费。 */
    fun handleActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (!isOwnedSafRequestCode(requestCode)) return false
        val current = pendingSaf
        // 跨重建迟到的旧 SAF 请求码直接吞掉,绝不撞上当前新请求或误交给无关插件
        if (current == null || current.requestCode != requestCode) return true
        val pending = takePendingSaf(current) ?: return true

        val target = data?.data
        if (resultCode != Activity.RESULT_OK || target == null) {
            // 用户取消:与 Dart 侧「未保存」同一表达
            if (!ioRegistry.isDestroyed) {
                pending.result.success(null)
            }
            return true
        }

        // 离开 SAF 等待态,转入独立 I/O 态(同一引擎跨 Activity 存活时照常回复)
        val opId = ioRegistry.register(pending.result)
        if (opId < 0) return true

        startSaveAsCopyWorker(
            resolver = appResolver,
            sourcePath = pending.sourcePath,
            target = target,
            opId = opId,
            registryRef = WeakReference(ioRegistry),
        )
        return true
    }

    // --------------------------------------------------------------------- open

    private fun openUri(args: Map<String, Any?>, result: MethodChannel.Result) {
        val uriString = args["uri"] as? String
        if (uriString == null) {
            result.error("INVALID_ARGS", "uri is null", null)
            return
        }
        val activity = activeActivity()
        if (activity == null) {
            result.error("NO_ACTIVITY", "activity is null", null)
            return
        }
        val uri = runCatching { Uri.parse(uriString) }.getOrNull()
        if (uri == null) {
            result.success(false)
            return
        }
        val mime = args["mimeType"] as? String
            ?: appResolver.getType(uri)
            ?: "*/*"
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, mime)
            // content uri 必须显式授权,否则接收方读不到
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        try {
            activity.startActivity(intent)
            result.success(true)
        } catch (e: ActivityNotFoundException) {
            Log.w(TAG, "openUri: no handler for $mime")
            result.success(false)
        }
    }

    /**
     * 把 content uri 交给系统分享面板。
     *
     * share_plus 只能分享文件路径,落在公共目录/SAF 的产物只有 uri,
     * 分享这类内容必须走 ACTION_SEND + EXTRA_STREAM。
     */
    private fun shareUri(args: Map<String, Any?>, result: MethodChannel.Result) {
        val uriString = args["uri"] as? String
        if (uriString == null) {
            result.error("INVALID_ARGS", "uri is null", null)
            return
        }
        val activity = activeActivity()
        if (activity == null) {
            result.error("NO_ACTIVITY", "activity is null", null)
            return
        }
        val uri = runCatching { Uri.parse(uriString) }.getOrNull()
        if (uri == null) {
            result.success(false)
            return
        }
        val mime = args["mimeType"] as? String
            ?: appResolver.getType(uri)
            ?: "*/*"
        val send = Intent(Intent.ACTION_SEND).apply {
            type = mime
            putExtra(Intent.EXTRA_STREAM, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        try {
            activity.startActivity(Intent.createChooser(send, null))
            result.success(true)
        } catch (e: ActivityNotFoundException) {
            Log.w(TAG, "shareUri: no handler for $mime")
            result.success(false)
        }
    }

    companion object {
        private const val CHANNEL = "com.fluxdo/public_file"
        private const val TAG = "PublicFile"

        /** SAF 建档请求码区间(0x5A00..0x5AFF),递增分配以隔离跨重建旧请求。 */
        private const val REQUEST_CODE_START = 0x5A00
        private const val REQUEST_CODE_COUNT = 256
        private const val REQUEST_CODE_END = REQUEST_CODE_START + REQUEST_CODE_COUNT - 1

        private val mainHandler = Handler(Looper.getMainLooper())
        private var nextGeneration = 0L
        private var nextSafCodeOffset = 0
        private var nextIoOpId = 0L

        private val activeBindings = WeakHashMap<BinaryMessenger, WeakReference<PublicFileChannel>>()
        private val engineRegistries = WeakHashMap<BinaryMessenger, EngineIoRegistry>()

        /** 判断是否为本通道保留的 SAF 请求码区间。 */
        fun isOwnedSafRequestCode(requestCode: Int): Boolean =
            requestCode in REQUEST_CODE_START..REQUEST_CODE_END

        /** 为当前宿主与 FlutterEngine 绑定可解绑的公共文件通道实例。 */
        fun bind(activity: Activity, flutterEngine: FlutterEngine): PublicFileChannel {
            val messenger = flutterEngine.dartExecutor.binaryMessenger
            val ioRegistry = obtainIoRegistry(flutterEngine, messenger)
            val generation = ++nextGeneration
            val instance = PublicFileChannel(
                activity = activity,
                flutterEngine = flutterEngine,
                messenger = messenger,
                generation = generation,
                ioRegistry = ioRegistry,
            )
            val previous = activeBindings[messenger]?.get()
            if (previous != null && previous !== instance) {
                previous.detachForReplacement()
            }
            activeBindings[messenger] = WeakReference(instance)
            instance.attachHandler()
            return instance
        }

        private fun obtainIoRegistry(
            flutterEngine: FlutterEngine,
            messenger: BinaryMessenger,
        ): EngineIoRegistry {
            val existing = engineRegistries[messenger]
            if (existing != null && !existing.isDestroyed) {
                return existing
            }
            return EngineIoRegistry(flutterEngine, messenger).also {
                engineRegistries[messenger] = it
            }
        }

        private fun allocateSafRequestCode(): Int {
            val code = REQUEST_CODE_START + (nextSafCodeOffset % REQUEST_CODE_COUNT)
            nextSafCodeOffset = (nextSafCodeOffset + 1) % REQUEST_CODE_COUNT
            return code
        }

        /**
         * 扩展名能被系统 MIME 表认出时返回对应类型,否则返回 null(不写 MIME_TYPE,
         * 让 MediaStore 保留原文件名)。
         */
        private fun inferredMimeType(fileName: String): String? {
            val ext = fileName.substringAfterLast('.', "")
            if (ext.isEmpty()) return null
            return MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext.lowercase())
        }

        private fun startSaveToDownloadsWorker(
            resolver: ContentResolver,
            sourcePath: String,
            fileName: String,
            opId: Long,
            registryRef: WeakReference<EngineIoRegistry>,
        ) {
            Thread({
                var reply: Map<String, String>? = null
                var error: String? = null
                var target: Uri? = null
                try {
                    val values = ContentValues().apply {
                        put(MediaStore.MediaColumns.DISPLAY_NAME, fileName)
                        put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
                        // MIME 只在系统能从扩展名推断出同一结果时才写:传一个系统不认的
                        // 类型(如 text/markdown)会让 MediaStore 追加它认为正确的扩展名,
                        // 把 xxx.md 变成 xxx.md.txt。
                        inferredMimeType(fileName)?.let {
                            put(MediaStore.MediaColumns.MIME_TYPE, it)
                        }
                        // 写入期间对其它应用不可见,避免半成品被扫描/打开
                        put(MediaStore.MediaColumns.IS_PENDING, 1)
                    }
                    val collection =
                        MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
                    target = resolver.insert(collection, values)
                        ?: throw IllegalStateException("insert returned null")

                    resolver.openOutputStream(target)?.use { out ->
                        File(sourcePath).inputStream().use { it.copyTo(out) }
                    } ?: throw IllegalStateException("openOutputStream returned null")

                    val updatedRows = resolver.update(
                        target,
                        ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) },
                        null,
                        null,
                    )
                    if (updatedRows <= 0) {
                        throw IllegalStateException("publish failed: updatedRows=$updatedRows")
                    }
                    // 同名时 MediaStore 会自动改成 "xxx (1).md",回读真实名用于提示
                    reply = mapOf(
                        "uri" to target.toString(),
                        "displayName" to (queryDisplayName(resolver, target) ?: fileName),
                    )
                } catch (e: Throwable) {
                    Log.w(TAG, "saveToDownloads failed: ${e.message}")
                    error = e.message ?: e.javaClass.simpleName
                    target?.let { runCatching { resolver.delete(it, null, null) } }
                }
                val payload = reply
                val failure = error
                mainHandler.post {
                    registryRef.get()?.complete(opId, payload, failure)
                }
            }, "fluxdo-public-file-io").start()
        }

        private fun startSaveAsCopyWorker(
            resolver: ContentResolver,
            sourcePath: String,
            target: Uri,
            opId: Long,
            registryRef: WeakReference<EngineIoRegistry>,
        ) {
            Thread({
                var reply: Map<String, String>? = null
                var error: String? = null
                try {
                    resolver.openOutputStream(target)?.use { out ->
                        File(sourcePath).inputStream().use { it.copyTo(out) }
                    } ?: throw IllegalStateException("openOutputStream returned null")
                    // 持久化授权:否则进程重启后「导出历史」再点这条就打不开了
                    runCatching {
                        resolver.takePersistableUriPermission(
                            target,
                            Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
                        )
                    }
                    reply = mapOf(
                        "uri" to target.toString(),
                        "displayName" to (queryDisplayName(resolver, target) ?: ""),
                    )
                } catch (e: Throwable) {
                    Log.w(TAG, "saveAs write failed: ${e.message}")
                    error = e.message ?: e.javaClass.simpleName
                }
                val payload = reply
                val failure = error
                mainHandler.post {
                    registryRef.get()?.complete(opId, payload, failure)
                }
            }, "fluxdo-public-file-io").start()
        }

        private fun queryDisplayName(resolver: ContentResolver, uri: Uri): String? {
            return runCatching {
                resolver.query(
                    uri,
                    arrayOf(OpenableColumns.DISPLAY_NAME),
                    null,
                    null,
                    null,
                )?.use { cursor ->
                    if (cursor.moveToFirst()) cursor.getString(0) else null
                }
            }.getOrNull()
        }
    }
}
