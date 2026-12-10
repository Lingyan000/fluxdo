package com.github.lingyan000.fluxdo

import android.content.Context
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.system.Os
import android.util.Log
import androidx.annotation.RequiresApi
import androidx.media3.common.Effect
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.ChannelMixingAudioProcessor
import androidx.media3.common.audio.ChannelMixingMatrix
import androidx.media3.common.audio.SonicAudioProcessor
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.FrameDropEffect
import androidx.media3.effect.Presentation
import androidx.media3.transformer.AudioEncoderSettings
import androidx.media3.transformer.Composition
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import androidx.media3.transformer.VideoEncoderSettings
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.lang.ref.WeakReference
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.util.WeakHashMap

/**
 * 媒体转码通道 Android 腿(音视频压缩到站点上限):
 * media3 Transformer,底层系统 MediaCodec 硬编,码率经 VideoEncoderSettings/
 * AudioEncoderSettings 精确指定。与 Dart 侧 MediaTranscoder 协议对应。
 *
 * 治理要点:
 * - 只持有 applicationContext,绝不经通道闭包捕获 Activity;
 * - 区分宿主解绑与引擎真实销毁:保留引擎跨 Activity 重建时,在途 probe 与转码由
 *   [EngineScope] 持续托管并照常结算原回调,引擎真正销毁时才摘除回调并取消任务;
 * - [FlutterEngine.EngineLifecycleListener.onEngineWillDestroy] 回调内绝不调用
 *   `removeEngineLifecycleListener`,避免遍历监听集合时抛出 ConcurrentModificationException;
 * - 不同 taskId 并发提交按 FIFO 队列有序执行(仅同一活跃 taskId 重复提交报错 BUSY),
 *   排队任务可按 taskId 独立取消而不影响正在编码的任务;
 * - 参数/规范路径校验先于一切磁盘操作(input/output 缺失或相同均返回 ARGS),
 *   每次转码写入任务独享 staging 临时文件,成功后原子替换目标,失败/取消仅清理本任务 staging。
 */
@UnstableApi
object MediaTranscodeChannel {
    private const val CHANNEL = "com.fluxdo/media_transcode"
    private const val TAG = "MediaTranscode"
    private const val PROGRESS_POLL_INTERVAL_MS = 300L

    private val mainHandler = Handler(Looper.getMainLooper())
    private val progressHolder = ProgressHolder()
    private val activeBindings = WeakHashMap<BinaryMessenger, WeakReference<Binding>>()
    private val engineScopes = WeakHashMap<BinaryMessenger, EngineScope>()

    private var nextGeneration = 0L
    private var nextProbeId = 0L
    private var nextTaskInternalId = 0L

    private var runningTask: TranscodeTask? = null
    private val queuedTasks = ArrayDeque<TranscodeTask>()
    private val activeTasksById = HashMap<String, TranscodeTask>()
    private var pumpingQueue = false

    /** 按引擎寿命托管的探针回调与存亡状态(仅主线程读写,绝不被工作线程强持)。 */
    internal class EngineScope(
        flutterEngine: FlutterEngine,
        messenger: BinaryMessenger,
    ) {
        private val engineRef = WeakReference(flutterEngine)
        private val messengerRef = WeakReference(messenger)
        private val pendingProbes = HashMap<Long, MethodChannel.Result>()
        var isDestroyed: Boolean = false
            private set

        private val lifecycleListener = object : FlutterEngine.EngineLifecycleListener {
            override fun onPreEngineRestart() {}

            override fun onEngineWillDestroy() {
                // FlutterEngine.destroy() 遍历监听集合期间严禁调用 removeEngineLifecycleListener
                markDestroyed(removeListener = false)
            }
        }

        init {
            flutterEngine.addEngineLifecycleListener(lifecycleListener)
        }

        fun registerProbeResult(result: MethodChannel.Result): Long {
            if (isDestroyed) return -1L
            val id = ++nextProbeId
            pendingProbes[id] = result
            return id
        }

        fun completeProbe(probeId: Long, payload: Map<String, Any?>?) {
            val result = pendingProbes.remove(probeId) ?: return
            if (isDestroyed) return
            result.success(payload)
        }

        /** 非销毁回调路径的主动注销清理。 */
        fun destroyForEngine() {
            markDestroyed(removeListener = true)
        }

        private fun markDestroyed(removeListener: Boolean) {
            if (isDestroyed) return
            isDestroyed = true
            pendingProbes.clear()
            messengerRef.get()?.let { key ->
                if (engineScopes[key] === this) {
                    engineScopes.remove(key)
                }
            }
            messengerRef.clear()
            val engine = engineRef.get()
            engineRef.clear()
            if (removeListener && engine != null) {
                engine.removeEngineLifecycleListener(lifecycleListener)
            }
            cancelAllTasksForEngine(this)
        }
    }

    /**
     * 通道绑定句柄,由宿主持有并在 cleanUpFlutterEngine 中调用 [unbind]。
     */
    class Binding internal constructor(
        internal val appContext: Context,
        internal val messenger: BinaryMessenger,
        internal val generation: Long,
        internal val engineScope: EngineScope,
        private var methodChannel: MethodChannel?,
    ) {
        internal var active: Boolean = true

        internal val isCurrentOwner: Boolean
            get() {
                val current = activeBindings[messenger]?.get()
                return active && current === this && current.generation == generation
            }

        /** 同一 messenger 上新绑定覆盖旧绑定时调用:释放旧句柄但不卸载新 handler。 */
        internal fun detachForReplacement() {
            if (!active) return
            active = false
            methodChannel = null
        }

        /**
         * 幂等解绑当前代次;仅在仍为该 messenger 最新代次时卸载 handler。
         *
         * 保留引擎跨 Activity 重建([engineDestroying] == false)时保留 [engineScope],
         * 让在途 probe 与转码任务照常向存活引擎结算一次;引擎销毁时才摘除回调并终止任务。
         */
        fun unbind(engine: FlutterEngine? = null, engineDestroying: Boolean = false) {
            runOnMain {
                if (!active) return@runOnMain
                if (engine != null && engine.dartExecutor.binaryMessenger !== messenger) {
                    return@runOnMain
                }
                val wasCurrentOwner = isCurrentOwner
                active = false
                if (wasCurrentOwner) {
                    activeBindings.remove(messenger)
                    methodChannel?.setMethodCallHandler(null)
                    if (engineDestroying) {
                        engineScope.destroyForEngine()
                    }
                }
                methodChannel = null
            }
        }
    }

    private class TranscodeTask(
        val internalId: Long,
        val taskId: String?,
        val inputPath: String,
        val finalOutputPath: String,
        val audioOnly: Boolean,
        val audioBitrate: Int,
        val videoBitrate: Int?,
        val videoCodec: String,
        val maxHeight: Int?,
        val sampleRate: Int,
        val channels: Int,
        val fps: Float?,
        val appContext: Context,
        val engineScope: EngineScope,
        var pendingResult: MethodChannel.Result?,
    ) {
        var stagingFile: File? = null
        var transformer: Transformer? = null
        var finished: Boolean = false
        var lastProgress: Double = 0.0
        var ticker: Runnable? = null
    }

    private sealed interface TaskOutcome {
        data object Completed : TaskOutcome
        data object Cancelled : TaskOutcome
        data class Error(val message: String?) : TaskOutcome
        data object EngineDestroyed : TaskOutcome
    }

    /**
     * 在 [flutterEngine] 上注册媒体转码通道。
     *
     * 内部始终转为 [Context.getApplicationContext],确保闭包绝不捕获 Activity。
     */
    fun register(context: Context, flutterEngine: FlutterEngine): Binding {
        val appContext = context.applicationContext
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        val engineScope = obtainEngineScope(flutterEngine, messenger)
        val generation = ++nextGeneration
        val channel = MethodChannel(messenger, CHANNEL)
        val binding = Binding(appContext, messenger, generation, engineScope, channel)

        val previous = activeBindings[messenger]?.get()
        if (previous != null && previous !== binding) {
            previous.detachForReplacement()
        }
        activeBindings[messenger] = WeakReference(binding)

        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "probe" -> probe(binding.engineScope, call.arguments as? String, result)
                "transcode" -> {
                    @Suppress("UNCHECKED_CAST")
                    val args = call.arguments as? Map<String, Any?>
                    runOnMain { transcode(binding, args, result) }
                }
                "progress" -> {
                    val requestedTaskId = extractTaskId(call.arguments)
                    runOnMain { handleProgress(requestedTaskId, result) }
                }
                "cancel" -> {
                    val requestedTaskId = extractTaskId(call.arguments)
                    runOnMain { handleCancel(requestedTaskId, result) }
                }
                else -> result.notImplemented()
            }
        }
        return binding
    }

    private fun obtainEngineScope(
        flutterEngine: FlutterEngine,
        messenger: BinaryMessenger,
    ): EngineScope {
        val existing = engineScopes[messenger]
        if (existing != null && !existing.isDestroyed) {
            return existing
        }
        return EngineScope(flutterEngine, messenger).also {
            engineScopes[messenger] = it
        }
    }

    private fun runOnMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            block()
        } else {
            mainHandler.post(block)
        }
    }

    private fun extractTaskId(arguments: Any?): String? = when (arguments) {
        is String -> arguments.takeIf { it.isNotEmpty() }
        is Map<*, *> -> (arguments["taskId"] as? String)?.takeIf { it.isNotEmpty() }
        else -> null
    }

    private fun handleProgress(requestedTaskId: String?, result: MethodChannel.Result) {
        if (requestedTaskId != null) {
            val task = activeTasksById[requestedTaskId]
            if (task == null || task.finished || task !== runningTask) {
                result.success(0.0)
                return
            }
            updateProgressFromTransformer(task)
            result.success(task.lastProgress)
            return
        }
        val running = runningTask
        if (running == null || running.finished) {
            result.success(0.0)
            return
        }
        updateProgressFromTransformer(running)
        result.success(running.lastProgress)
    }

    private fun handleCancel(requestedTaskId: String?, result: MethodChannel.Result) {
        if (requestedTaskId != null) {
            val target = activeTasksById[requestedTaskId]
            if (target != null && !target.finished) {
                finishTask(target, TaskOutcome.Cancelled)
            }
            result.success(null)
            return
        }
        val running = runningTask
        if (running != null && !running.finished) {
            finishTask(running, TaskOutcome.Cancelled)
        }
        result.success(null)
    }

    private fun cancelAllTasksForEngine(scope: EngineScope) {
        val toCancel = ArrayList<TranscodeTask>()
        val running = runningTask
        if (running != null && running.engineScope === scope && !running.finished) {
            toCancel.add(running)
        }
        for (queued in queuedTasks) {
            if (queued.engineScope === scope && !queued.finished) {
                toCancel.add(queued)
            }
        }
        for (task in toCancel) {
            finishTask(task, TaskOutcome.EngineDestroyed)
        }
    }

    private fun updateProgressFromTransformer(task: TranscodeTask) {
        if (task.finished || runningTask !== task) return
        val t = task.transformer ?: return
        runCatching {
            if (t.getProgress(progressHolder) == Transformer.PROGRESS_STATE_AVAILABLE) {
                task.lastProgress = (progressHolder.progress / 100.0).coerceIn(0.0, 1.0)
            }
        }
    }

    /**
     * 主 Looper 上唯一的一次性终态出口:
     * 核对任务身份 -> 标记结束 -> 停 ticker -> 从索引/槽位/队列移除
     * -> 安全取消 Transformer -> 完成则原子移动 staging 到目标,否则仅删本任务 staging
     * -> 回复原 Result -> 推进队列下一任务。
     */
    private fun finishTask(task: TranscodeTask, outcome: TaskOutcome) {
        if (task.finished) return
        task.finished = true
        stopTicker(task)

        if (task.taskId != null && activeTasksById[task.taskId] === task) {
            activeTasksById.remove(task.taskId)
        }
        if (runningTask === task) {
            runningTask = null
        } else {
            queuedTasks.remove(task)
        }

        val t = task.transformer
        task.transformer = null
        if (outcome != TaskOutcome.Completed && t != null) {
            runCatching { t.cancel() }
        }

        var finalOutcome = outcome
        if (finalOutcome == TaskOutcome.Completed) {
            val staging = task.stagingFile
            if (staging == null || !staging.exists()) {
                finalOutcome = TaskOutcome.Error("转码输出文件缺失")
            } else {
                try {
                    moveStagingToFinal(staging, File(task.finalOutputPath))
                    task.stagingFile = null
                    task.lastProgress = 1.0
                } catch (e: Throwable) {
                    runCatching { staging.delete() }
                    task.stagingFile = null
                    finalOutcome = TaskOutcome.Error(e.message ?: e.javaClass.simpleName)
                }
            }
        } else {
            task.stagingFile?.let { runCatching { it.delete() } }
            task.stagingFile = null
        }

        val reply = task.pendingResult
        task.pendingResult = null
        if (reply != null &&
            finalOutcome != TaskOutcome.EngineDestroyed &&
            !task.engineScope.isDestroyed
        ) {
            when (finalOutcome) {
                TaskOutcome.Completed -> reply.success(true)
                TaskOutcome.Cancelled -> reply.success(false)
                is TaskOutcome.Error -> reply.error("TRANSCODE", finalOutcome.message, null)
                TaskOutcome.EngineDestroyed -> Unit
            }
        }

        pumpNextTask()
    }

    private fun pumpNextTask() {
        if (pumpingQueue) return
        pumpingQueue = true
        try {
            while (runningTask == null) {
                val next = queuedTasks.removeFirstOrNull() ?: break
                if (next.finished) continue
                if (next.engineScope.isDestroyed) {
                    finishTask(next, TaskOutcome.EngineDestroyed)
                    continue
                }
                startTask(next)
            }
        } finally {
            pumpingQueue = false
        }
    }

    private fun probe(scope: EngineScope, path: String?, result: MethodChannel.Result) {
        if (path == null) {
            result.success(null)
            return
        }
        val probeId = scope.registerProbeResult(result)
        if (probeId < 0) return

        val scopeRef = WeakReference(scope)
        Thread({
            var out: Map<String, Any?>? = null
            try {
                val retriever = MediaMetadataRetriever()
                try {
                    retriever.setDataSource(path)
                    val durationMs = retriever
                        .extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                        ?.toLongOrNull()
                    val hasVideo =
                        retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_VIDEO) == "yes"
                    val width = retriever
                        .extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)
                        ?.toIntOrNull()
                    val height = retriever
                        .extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)
                        ?.toIntOrNull()
                    val rotation = retriever
                        .extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)
                        ?.toIntOrNull() ?: 0
                    val rotated = rotation == 90 || rotation == 270

                    var channels: Int? = null
                    var sampleRate: Int? = null
                    var fps: Float? = null
                    var hasAudio = false

                    val extractor = MediaExtractor()
                    try {
                        extractor.setDataSource(path)
                        for (index in 0 until extractor.trackCount) {
                            val format = extractor.getTrackFormat(index)
                            val mime = format.getString(MediaFormat.KEY_MIME) ?: continue
                            if (mime.startsWith("audio/")) {
                                hasAudio = true
                                if (format.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                                    channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                                }
                                if (format.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                                    sampleRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                                }
                            } else if (mime.startsWith("video/") && format.containsKey(MediaFormat.KEY_FRAME_RATE)) {
                                fps = try {
                                    format.getInteger(MediaFormat.KEY_FRAME_RATE).toFloat()
                                } catch (_: Exception) {
                                    format.getFloat(MediaFormat.KEY_FRAME_RATE)
                                }
                            }
                        }
                    } finally {
                        runCatching { extractor.release() }
                    }

                    if (durationMs != null && durationMs > 0) {
                        out = mapOf(
                            "durationMs" to durationMs.toInt(),
                            "hasVideo" to hasVideo,
                            "hasAudio" to hasAudio,
                            "fps" to fps,
                            "audioChannels" to channels,
                            "audioSampleRate" to sampleRate,
                            "width" to if (rotated) height else width,
                            "height" to if (rotated) width else height,
                        )
                    }
                } finally {
                    runCatching { retriever.release() }
                }
            } catch (_: Throwable) {
            }
            val payload = out
            mainHandler.post {
                scopeRef.get()?.completeProbe(probeId, payload)
            }
        }, "fluxdo-media-probe").start()
    }

    private fun transcode(
        binding: Binding,
        args: Map<String, Any?>?,
        result: MethodChannel.Result,
    ) {
        if (binding.engineScope.isDestroyed) return
        if (args == null) {
            result.error("ARGS", "参数缺失", null)
            return
        }
        val input = (args["input"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        val output = (args["output"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        if (input == null || output == null) {
            result.error("ARGS", "input/output 缺失", null)
            return
        }
        // 在触碰任何输出文件之前校验规范路径,绝不允许 input 与 output 指向同一文件
        if (canonicalPathEquals(input, output)) {
            result.error("ARGS", "input 与 output 不能相同", null)
            return
        }

        val taskId = (args["taskId"] as? String)?.takeIf { it.isNotEmpty() }
        if (taskId != null && activeTasksById.containsKey(taskId)) {
            result.error("BUSY", "同一转码任务已在进行中", null)
            return
        }

        val audioOnly = args["audioOnly"] as? Boolean ?: false
        val audioBitrate = (args["audioBitrate"] as? Number)?.toInt() ?: 64000
        val videoBitrate = (args["videoBitrate"] as? Number)?.toInt()
        val videoCodec = args["videoCodec"] as? String ?: "h264"
        val maxHeight = (args["maxHeight"] as? Number)?.toInt()
        val sampleRate = (args["audioSampleRate"] as? Number)?.toInt() ?: 44100
        val channels = ((args["audioChannels"] as? Number)?.toInt() ?: 2).coerceAtLeast(1)
        val fps = (args["fps"] as? Number)?.toFloat()

        val task = TranscodeTask(
            internalId = ++nextTaskInternalId,
            taskId = taskId,
            inputPath = input,
            finalOutputPath = output,
            audioOnly = audioOnly,
            audioBitrate = audioBitrate,
            videoBitrate = videoBitrate,
            videoCodec = videoCodec,
            maxHeight = maxHeight,
            sampleRate = sampleRate,
            channels = channels,
            fps = fps,
            appContext = binding.appContext,
            engineScope = binding.engineScope,
            pendingResult = result,
        )
        if (taskId != null) {
            activeTasksById[taskId] = task
        }

        if (runningTask == null) {
            startTask(task)
        } else {
            queuedTasks.addLast(task)
        }
    }

    private fun startTask(task: TranscodeTask) {
        if (task.finished) return
        if (task.engineScope.isDestroyed) {
            finishTask(task, TaskOutcome.EngineDestroyed)
            return
        }
        runningTask = task
        try {
            val staging = allocateStagingFile(task)
            task.stagingFile = staging

            val audioProcessors = mutableListOf<AudioProcessor>()
            val mixer = ChannelMixingAudioProcessor()
            // 常见1～8声道输入转换到目标布局;普通单声道在Dart侧保持单声道。
            for (inputChannels in 1..8) {
                val coefficients = FloatArray(inputChannels * task.channels)
                for (i in 0 until inputChannels) {
                    if (task.channels == 1) {
                        coefficients[i] = 1f / inputChannels
                    } else {
                        coefficients[i * task.channels + (i % task.channels)] =
                            1f / ((inputChannels + task.channels - 1 - (i % task.channels)) / task.channels)
                    }
                }
                mixer.putChannelMixingMatrix(
                    ChannelMixingMatrix(inputChannels, task.channels, coefficients),
                )
            }
            audioProcessors.add(mixer)
            audioProcessors.add(SonicAudioProcessor().apply { setOutputSampleRateHz(task.sampleRate) })

            val videoEffects = mutableListOf<Effect>()
            if (!task.audioOnly && task.maxHeight != null) {
                videoEffects.add(Presentation.createForHeight(task.maxHeight))
            }
            if (!task.audioOnly && task.fps != null && task.fps > 0f) {
                videoEffects.add(FrameDropEffect.createDefaultFrameDropEffect(task.fps))
            }

            val edited = EditedMediaItem.Builder(MediaItem.fromUri(Uri.fromFile(File(task.inputPath))))
                .setRemoveVideo(task.audioOnly)
                .setEffects(Effects(audioProcessors, videoEffects))
                .build()

            val encoderFactory = DefaultEncoderFactory.Builder(task.appContext).apply {
                if (task.videoBitrate != null) {
                    setRequestedVideoEncoderSettings(
                        VideoEncoderSettings.Builder().setBitrate(task.videoBitrate).build(),
                    )
                }
                setRequestedAudioEncoderSettings(
                    AudioEncoderSettings.Builder().setBitrate(task.audioBitrate).build(),
                )
            }.build()

            val t = Transformer.Builder(task.appContext)
                .setLooper(Looper.getMainLooper())
                .setAudioMimeType(MimeTypes.AUDIO_AAC)
                .apply {
                    if (!task.audioOnly) {
                        // HEVC 优先档;设备无硬编时 Transformer onError,
                        // 策略层回退 H264 档
                        setVideoMimeType(
                            if (task.videoCodec == "hevc") MimeTypes.VIDEO_H265
                            else MimeTypes.VIDEO_H264,
                        )
                    }
                }
                .setEncoderFactory(encoderFactory)
                .addListener(object : Transformer.Listener {
                    override fun onCompleted(
                        composition: Composition,
                        exportResult: ExportResult,
                    ) {
                        runOnMain { finishTask(task, TaskOutcome.Completed) }
                    }

                    override fun onError(
                        composition: Composition,
                        exportResult: ExportResult,
                        exportException: ExportException,
                    ) {
                        runOnMain {
                            finishTask(
                                task,
                                TaskOutcome.Error(
                                    exportException.message ?: exportException.javaClass.simpleName,
                                ),
                            )
                        }
                    }
                })
                .build()

            if (task.finished || runningTask !== task) {
                runCatching { t.cancel() }
                return
            }
            task.transformer = t
            t.start(edited, staging.absolutePath)
            startTicker(task)
        } catch (e: Throwable) {
            finishTask(task, TaskOutcome.Error(e.message ?: e.javaClass.simpleName))
        }
    }

    private fun canonicalPathEquals(first: String, second: String): Boolean {
        val fileA = runCatching { File(first).canonicalFile }.getOrElse { File(first).absoluteFile }
        val fileB = runCatching { File(second).canonicalFile }.getOrElse { File(second).absoluteFile }
        return fileA == fileB
    }

    private fun allocateStagingFile(task: TranscodeTask): File {
        val target = File(task.finalOutputPath).absoluteFile
        val parent = target.parentFile ?: throw IllegalArgumentException("无效的输出目录")
        if (!parent.exists() && !parent.mkdirs() && !parent.exists()) {
            throw IllegalStateException("无法创建输出目录: ${parent.absolutePath}")
        }
        val ext = target.extension.takeIf { it.isNotEmpty() }
            ?: if (task.audioOnly) "m4a" else "mp4"
        var attempt = 0
        while (true) {
            val candidate = File(
                parent,
                ".fluxdo_transcode_${task.internalId}_${System.nanoTime()}_$attempt.$ext",
            )
            if (!candidate.exists()) {
                return candidate
            }
            attempt++
        }
    }

    private fun moveStagingToFinal(staging: File, target: File) {
        if (target.exists() && target.isDirectory) {
            throw IllegalStateException("目标路径是目录,无法覆盖: ${target.absolutePath}")
        }
        val parent = target.absoluteFile.parentFile
        if (parent != null && !parent.exists()) {
            parent.mkdirs()
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            moveStagingWithNio(staging, target)
            return
        }
        moveStagingLegacy(staging, target, parent)
    }

    @RequiresApi(Build.VERSION_CODES.O)
    private fun moveStagingWithNio(staging: File, target: File) {
        val srcPath = staging.toPath()
        val dstPath = target.toPath()
        try {
            Files.move(
                srcPath,
                dstPath,
                StandardCopyOption.REPLACE_EXISTING,
                StandardCopyOption.ATOMIC_MOVE,
            )
        } catch (_: AtomicMoveNotSupportedException) {
            if (target.exists() && target.isDirectory) {
                throw IllegalStateException("目标路径是目录,无法覆盖: ${target.absolutePath}")
            }
            Files.move(srcPath, dstPath, StandardCopyOption.REPLACE_EXISTING)
        }
    }

    /**
     * API 24/25 兼容安全替换:
     * - 绝不覆盖目录;
     * - 先将待发布数据完整准备到目标同目录(保持旧目标在原位直至就绪),再执行同目录替换;
     * - 失败回滚时绝不盲删可能已被并发写入者创建的目标文件,并显式校验 backup.renameTo(target)。
     */
    private fun moveStagingLegacy(staging: File, target: File, parent: File?) {
        if (target.exists() && target.isDirectory) {
            throw IllegalStateException("目标路径是目录,无法覆盖: ${target.absolutePath}")
        }
        val targetDir = parent ?: throw IllegalStateException("无效的目标目录: ${target.absolutePath}")
        val canonicalStagingDir = runCatching { staging.absoluteFile.parentFile?.canonicalFile }
            .getOrElse { staging.absoluteFile.parentFile }
        val canonicalTargetDir = runCatching { targetDir.canonicalFile }.getOrElse { targetDir }

        var siblingTemp: File? = null
        val readyFile: File = if (canonicalStagingDir == canonicalTargetDir) {
            staging
        } else {
            val copied = allocateSiblingTempFile(targetDir, ".fluxdo_publish_")
            try {
                staging.inputStream().use { input ->
                    copied.outputStream().use { output -> input.copyTo(output) }
                }
                siblingTemp = copied
                copied
            } catch (e: Throwable) {
                runCatching { copied.delete() }
                throw e
            }
        }

        // 先尝试同目录直接 renameTo(大多数 POSIX 文件系统可一步原子覆盖已有普通文件)
        if (readyFile.renameTo(target)) {
            if (siblingTemp != null) {
                runCatching { staging.delete() }
            }
            return
        }

        if (!target.exists()) {
            siblingTemp?.let { runCatching { it.delete() } }
            throw IllegalStateException("无法移动发布文件到目标: ${target.absolutePath}")
        }
        if (target.isDirectory) {
            siblingTemp?.let { runCatching { it.delete() } }
            throw IllegalStateException("目标路径是目录,无法覆盖: ${target.absolutePath}")
        }

        // 目标为已有普通文件且文件系统拒绝覆盖式 renameTo:同目录备份 -> 一步 rename 就位 -> 失败回滚校验
        val backup = allocateSiblingTempFile(targetDir, ".fluxdo_backup_")
        if (!target.renameTo(backup)) {
            siblingTemp?.let { runCatching { it.delete() } }
            throw IllegalStateException("无法备份原目标文件: ${target.absolutePath}")
        }
        if (readyFile.renameTo(target)) {
            runCatching { backup.delete() }
            if (siblingTemp != null) {
                runCatching { staging.delete() }
            }
            return
        }

        // 替换失败:严禁盲删 target 或用可覆盖式 renameTo 覆写并发新文件；
        // 使用 POSIX link(2) 仅在目标路径不存在时原子恢复备份，成功后再移除备份硬链接。
        siblingTemp?.let { runCatching { it.delete() } }
        val restoreResult = runCatching {
            Os.link(backup.absolutePath, target.absolutePath)
        }
        if (restoreResult.isSuccess) {
            runCatching { backup.delete() }
        } else {
            Log.w(
                TAG,
                "目标文件替换失败且原子恢复备份未执行(可能已被并发占用或文件系统不支持硬链接),保留目标与备份避免丢数据: target=${target.absolutePath}, backup=${backup.absolutePath}",
                restoreResult.exceptionOrNull(),
            )
        }
        throw IllegalStateException("无法替换目标文件: ${target.absolutePath}")
    }

    private fun allocateSiblingTempFile(parent: File, prefix: String): File {
        var attempt = 0
        while (true) {
            val candidate = File(parent, "${prefix}${System.nanoTime()}_$attempt.tmp")
            if (!candidate.exists()) {
                return candidate
            }
            attempt++
        }
    }

    private fun startTicker(task: TranscodeTask) {
        stopTicker(task)
        if (task.finished || runningTask !== task) return
        val tick = object : Runnable {
            override fun run() {
                if (task.finished || runningTask !== task) return
                updateProgressFromTransformer(task)
                mainHandler.postDelayed(this, PROGRESS_POLL_INTERVAL_MS)
            }
        }
        task.ticker = tick
        mainHandler.postDelayed(tick, PROGRESS_POLL_INTERVAL_MS)
    }

    private fun stopTicker(task: TranscodeTask) {
        task.ticker?.let { mainHandler.removeCallbacks(it) }
        task.ticker = null
    }
}
