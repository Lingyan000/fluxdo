package com.github.lingyan000.fluxdo

import android.app.Activity
import android.graphics.PixelFormat
import android.os.Build
import android.util.Log
import android.view.Surface
import android.view.SurfaceControl
import android.view.View
import android.view.ViewGroup
import androidx.annotation.Keep
import androidx.annotation.RequiresApi
import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterJNI
import io.flutter.embedding.engine.FlutterOverlaySurface
import io.flutter.embedding.engine.mutatorsstack.FlutterMutatorsStack
import io.flutter.plugin.platform.PlatformViewsController2
import java.lang.ref.WeakReference
import java.util.WeakHashMap

/**
 * 修复 Android 14+ HCPP 模式与 Chromium WebView 160+ 同事务合并时的原生崩溃。
 *
 * 根因链：
 * 1. Flutter 的 PlatformViewsController2 对单个 overlaySurfaceControl 调用
 *    new Surface(sc)，导致 AOSP 在其内部生成 mBbqChild 子层，使
 *    getLayerStateHandle()（父层）与 getHandle()（子层）句柄不一致；
 * 2. show/hideOverlaySurface 将该 SurfaceControl 合入主窗口 BLASTBufferQueue
 *    事务；当 WebView 160+（kWebViewSurfaceControlPresentationTimestamps）把带
 *    ASurfaceTransaction_setOnComplete 的事务合并进来时，libgui 回调表查表 miss
 *    插入 nullptr，随后 libandroid CHECK_NOT_NULL 触发 SIGABRT。
 *
 * 修复策略（效仿 Android SurfaceView 双层结构）：
 * - 父层 containerControl：纯容器层，不设 bufferSize、永不 new Surface()，
 *   因此无 mBbqChild，getLayerStateHandle() == getHandle()，仅由它进事务控制显隐；
 * - 子层 contentControl：挂在 containerControl 下，承载 new Surface() 供渲染写入，
 *   永不进入 applyTransactionOnDraw 事务。
 */
@Keep
class HcppOverlayWorkaroundFlutterJNI : FlutterJNI() {

    companion object {
        private const val TAG = "HcppOverlayFix"
        // 与 Flutter PlatformViewsController2.createOverlaySurface 保持同一图层深度
        private const val OVERLAY_LAYER = 1000

        // 按 PlatformViewsController2 精准映射对应的 FlutterJNI 实例（仅主线程访问）
        private val instances =
            WeakHashMap<PlatformViewsController2, WeakReference<HcppOverlayWorkaroundFlutterJNI>>()
        private var installed = false
        // 新版引擎会在光栅线程封帧，不能把其事务留到平台线程才 publish。
        private val canPaceFrames by lazy {
            FlutterJNI::class.java.methods.none { it.name == "sealFrameTransactions" }
        }

        /**
         * 在 Application.onCreate（任何 FlutterEngine 创建之前）注册自定义 FlutterJNI 工厂。
         * 仅 Android 14+（API 34+，HCPP 最低版本）生效。
         */
        fun install() {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) return
            if (installed) return
            try {
                FlutterInjector.setInstance(
                    FlutterInjector.Builder()
                        .setFlutterJNIFactory(
                            object : FlutterJNI.Factory() {
                                override fun provideFlutterJNI(): FlutterJNI =
                                    HcppOverlayWorkaroundFlutterJNI()
                            }
                        )
                        .build()
                )
                installed = true
            } catch (e: IllegalStateException) {
                // FlutterInjector 已提前初始化时不阻断启动，退回原实现
                Log.w(TAG, "FlutterInjector 已初始化，跳过 HCPP 双层浮层注册: ${e.message}")
            }
        }

        /** 关联宿主 Activity 与对应引擎的 FlutterJNI 实例，供按需解析 FlutterView。 */
        fun bindHost(activity: Activity, engine: FlutterEngine) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) return
            instances[engine.platformViewsController2]?.get()?.bindActivity(activity)
        }

        /** 引擎清理时解除宿主 Activity 引用。 */
        fun unbindHost(engine: FlutterEngine) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) return
            instances[engine.platformViewsController2]?.get()?.unbindActivity()
        }
    }

    private var controller2: PlatformViewsController2? = null
    private var hostActivityRef: WeakReference<Activity>? = null

    private var containerControl: SurfaceControl? = null
    private var contentControl: SurfaceControl? = null
    private var overlaySurface: Surface? = null
    private var overlayOcclusion: HcppOverlayOcclusion? = null

    // 跟踪通过 publishTransaction 交给 PlatformViewsController2 的显隐事务：
    // 只在 super.swapTransactions() / super.endFrame2() 消费完对应批次或引擎销毁后
    // 才 close()，绝不提前关闭仍在 pendingRasterTransactions / activeRasterTransactions
    // 中的事务，避免 merge 时触碰已关闭 native 句柄。
    private val pendingVisibilityTxs = ArrayList<SurfaceControl.Transaction>()
    private val activeVisibilityTxs = ArrayList<SurfaceControl.Transaction>()

    private val framePacer =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE && canPaceFrames) {
            HcppFramePacer { super.publishTransaction(it) }
        } else null
    private var needsWindow = true
    private var pacedFrame = false
    private var overlayCreated = false
    private val webViewOrder = HcppWebViewOrder()

    private fun bindActivity(activity: Activity) {
        needsWindow = true
        hostActivityRef = WeakReference(activity)
    }

    private fun unbindActivity() {
        resetFramePacing()
        stopObservingOcclusion()
        hostActivityRef = null
    }

    private fun resetFramePacing() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            framePacer?.reset()
            needsWindow = true
        }
    }

    private fun stopObservingOcclusion() {
        overlayOcclusion?.dispose()
        overlayOcclusion = null
    }

    @Keep
    override fun setPlatformViewsController2(platformViewsController: PlatformViewsController2) {
        controller2?.let { old ->
            resetFramePacing()
            if (instances[old]?.get() === this) {
                instances.remove(old)
            }
        }
        controller2 = platformViewsController
        instances[platformViewsController] = WeakReference(this)
        super.setPlatformViewsController2(platformViewsController)
    }

    @Keep
    override fun createOverlaySurface2(): FlutterOverlaySurface {
        // 引擎创建浮层后可同时发布两张缓冲，包括下方退回原生浮层的情况。
        overlayCreated = true
        needsWindow = true
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            return super.createOverlaySurface2()
        }
        return createTwoLayerOverlaySurface() ?: super.createOverlaySurface2()
    }

    @RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
    private fun createTwoLayerOverlaySurface(): FlutterOverlaySurface? {
        val existingSurface = overlaySurface
        val existingContainer = containerControl
        val existingContent = contentControl
        if (existingSurface != null &&
            existingSurface.isValid &&
            existingContainer != null &&
            existingContainer.isValid &&
            existingContent != null &&
            existingContent.isValid
        ) {
            return FlutterOverlaySurface(0, existingSurface)
        }
        // 清理可能残留的失效对象，再按当前窗口重新创建
        releaseOverlaySurfaces()

        val flutterView = resolveFlutterView()
        if (flutterView == null) {
            Log.w(TAG, "未找到关联的 FlutterView，回退默认 HCPP overlay 实现")
            return null
        }
        val rootSurfaceControl = flutterView.rootSurfaceControl
        if (rootSurfaceControl == null) {
            Log.w(TAG, "FlutterView.rootSurfaceControl 尚未就绪，回退默认 HCPP overlay 实现")
            return null
        }
        val width = flutterView.width
        val height = flutterView.height
        if (width <= 0 || height <= 0) {
            Log.w(TAG, "FlutterView 尺寸无效(${width}x$height)，回退默认 HCPP overlay 实现")
            return null
        }

        var container: SurfaceControl? = null
        var content: SurfaceControl? = null
        var surface: Surface? = null
        try {
            // 1. 纯容器父层：不设 bufferSize、永不 new Surface() → 无 mBbqChild
            container = SurfaceControl.Builder()
                .setName("Flutter Overlay Container")
                .setHidden(false)
                .build()

            // 2. 子内容层：承载实际绘制缓冲，永不放进 applyTransactionOnDraw
            content = SurfaceControl.Builder()
                .setParent(container)
                .setBufferSize(width, height)
                .setFormat(PixelFormat.RGBA_8888)
                .setName("Flutter Overlay Surface")
                .setOpaque(false)
                .setHidden(false)
                .build()

            val reparentTx = rootSurfaceControl.buildReparentTransaction(container)
            if (reparentTx == null) {
                Log.w(TAG, "buildReparentTransaction 返回 null，回退默认 HCPP overlay 实现")
                releaseSurfaceControls(content, container)
                return null
            }
            try {
                // 引擎仅在叠加层有无内容切换时调用 show/hide。原生遮挡单独控制
                // 父层透明度，退出全屏时保留引擎在此期间设置的显隐状态。
                overlayOcclusion = HcppOverlayOcclusion.observe(flutterView) { alpha ->
                    if (container.isValid) {
                        SurfaceControl.Transaction().use { tx ->
                            tx.setAlpha(container, alpha)
                            rootSurfaceControl.applyTransactionOnDraw(tx)
                        }
                    }
                }
                reparentTx.setLayer(container, OVERLAY_LAYER)
                reparentTx.setAlpha(container, overlayOcclusion?.alpha ?: 1f)
                reparentTx.apply()
            } finally {
                reparentTx.close()
            }

            surface = Surface(content)
            containerControl = container
            contentControl = content
            overlaySurface = surface
            return FlutterOverlaySurface(0, surface)
        } catch (e: Throwable) {
            Log.w(TAG, "创建双层 HCPP overlay 失败，回退默认实现: ${e.message}", e)
            stopObservingOcclusion()
            try {
                surface?.release()
            } catch (_: Throwable) {
            }
            releaseSurfaceControls(content, container)
            return null
        }
    }

    @Keep
    override fun showOverlaySurface2() {
        needsWindow = true
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            super.showOverlaySurface2()
            return
        }
        if (!enqueueContainerVisibility(visible = true)) {
            super.showOverlaySurface2()
        }
    }

    @Keep
    override fun hideOverlaySurface2() {
        needsWindow = true
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            super.hideOverlaySurface2()
            return
        }
        if (!enqueueContainerVisibility(visible = false)) {
            super.hideOverlaySurface2()
        }
    }

    /**
     * 将纯容器层 containerControl 的显隐写入本帧事务队列。
     * 返回 false 表示当前处于默认单层回退态（未持有 containerControl），需转交 super。
     */
    @RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
    private fun enqueueContainerVisibility(visible: Boolean): Boolean {
        val container = containerControl ?: return false
        if (!container.isValid) {
            // 双层已失效，不把无效句柄交给 super 或事务
            return true
        }
        val controller = controller2 ?: return true
        val tx = SurfaceControl.Transaction()
        tx.setVisibility(container, visible)
        pendingVisibilityTxs.add(tx)
        controller.publishTransaction(tx)
        return true
    }

    @Keep
    override fun publishTransaction(tx: SurfaceControl.Transaction) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE && framePacer != null) {
            framePacer.publish(tx)
        } else {
            super.publishTransaction(tx)
        }
    }

    // 平台视图即使没有 Flutter 浮层，也必须与本帧的位移、裁剪、显隐同步。
    @Keep
    override fun onDisplayPlatformView2(
        viewId: Int, x: Int, y: Int, width: Int, height: Int,
        viewWidth: Int, viewHeight: Int, mutatorsStack: FlutterMutatorsStack,
    ) {
        needsWindow = true
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE &&
            updateWebViewPosition(
                controller2?.getPlatformViewById(viewId), x, y, width, height,
                viewWidth, viewHeight, mutatorsStack,
                webViewOrder,
            )
        ) return
        // 其他平台视图仍由引擎立即置顶，先完成它之前的 WebView 排序。
        webViewOrder.flush()
        super.onDisplayPlatformView2(viewId, x, y, width, height, viewWidth, viewHeight, mutatorsStack)
    }

    @Keep
    override fun hidePlatformView2(viewId: Int) {
        needsWindow = true
        super.hidePlatformView2(viewId)
    }

    @Keep
    override fun swapTransactions() {
        webViewOrder.flush()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE && framePacer != null) {
            val decor = hostActivityRef?.get()?.window?.peekDecorView()
            val independent = !needsWindow && decor?.isShown == true &&
                decor.windowVisibility == View.VISIBLE
            needsWindow = false
            pacedFrame = framePacer.swap(independent, singleLayer = !overlayCreated)
            if (pacedFrame) return
        }

        // 先让 PlatformViewsController2 把上一批 activeRasterTransactions 切换掉，
        // 再安全关闭其中未被 endFrame2 消费的旧显隐事务。
        super.swapTransactions()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            closeTransactions(activeVisibilityTxs)
            if (pendingVisibilityTxs.isNotEmpty()) {
                activeVisibilityTxs.addAll(pendingVisibilityTxs)
                pendingVisibilityTxs.clear()
            }
        }
    }

    @Keep
    override fun endFrame2() {
        if (pacedFrame) {
            pacedFrame = false
            return
        }
        super.endFrame2()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            closeTransactions(activeVisibilityTxs)
        }
    }

    @Keep
    override fun destroyOverlaySurface2() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            releaseOverlaySurfaces()
        }
        super.destroyOverlaySurface2()
    }

    @Keep
    override fun onSurfaceWindowChanged(surface: Surface) {
        resetFramePacing()
        super.onSurfaceWindowChanged(surface)
    }

    @Keep
    override fun onSurfaceChanged(width: Int, height: Int) {
        resetFramePacing()
        super.onSurfaceChanged(width, height)
    }

    @Keep
    override fun onSurfaceDestroyed() {
        resetFramePacing()
        // 先走 super，让 C++ 侧 NotifyDestroyed -> DestroySurfaces 同步停止对 overlay Surface 的写入
        super.onSurfaceDestroyed()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            releaseOverlaySurfaces()
        }
    }

    @Keep
    override fun detachFromNativeAndReleaseResources() {
        resetFramePacing()
        super.detachFromNativeAndReleaseResources()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            releaseOverlaySurfaces()
            closeTransactions(pendingVisibilityTxs)
            closeTransactions(activeVisibilityTxs)
        }
        controller2?.let { old ->
            if (instances[old]?.get() === this) {
                instances.remove(old)
            }
        }
        controller2 = null
        hostActivityRef = null
    }

    private fun resolveFlutterView(): FlutterView? {
        val controller = controller2 ?: return null
        val decorView = hostActivityRef?.get()?.window?.decorView ?: return null
        return findMatchingFlutterView(decorView, controller)
    }

    private fun findMatchingFlutterView(
        view: View,
        targetController: PlatformViewsController2,
    ): FlutterView? {
        if (view is FlutterView) {
            if (view.attachedFlutterEngine?.platformViewsController2 === targetController) {
                return view
            }
        }
        if (view is ViewGroup) {
            for (i in 0 until view.childCount) {
                val found = findMatchingFlutterView(view.getChildAt(i), targetController)
                if (found != null) return found
            }
        }
        return null
    }

    @RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
    private fun releaseOverlaySurfaces() {
        stopObservingOcclusion()
        overlaySurface?.let { surface ->
            try {
                surface.release()
            } catch (e: Throwable) {
                Log.w(TAG, "释放 overlay Surface 失败: ${e.message}")
            }
        }
        overlaySurface = null

        val content = contentControl
        val container = containerControl
        contentControl = null
        containerControl = null
        releaseSurfaceControls(content, container)
    }

    @RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
    private fun releaseSurfaceControls(content: SurfaceControl?, container: SurfaceControl?) {
        if (content == null && container == null) return
        var tx: SurfaceControl.Transaction? = null
        try {
            tx = SurfaceControl.Transaction()
            if (content != null && content.isValid) {
                tx.reparent(content, null)
            }
            if (container != null && container.isValid) {
                tx.reparent(container, null)
            }
            tx.apply()
        } catch (e: Throwable) {
            Log.w(TAG, "卸载 overlay SurfaceControl 失败: ${e.message}")
        } finally {
            try {
                tx?.close()
            } catch (_: Throwable) {
            }
        }
        try {
            content?.release()
        } catch (_: Throwable) {
        }
        try {
            container?.release()
        } catch (_: Throwable) {
        }
    }

    @RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
    private fun closeTransactions(txs: MutableList<SurfaceControl.Transaction>) {
        if (txs.isEmpty()) return
        for (i in txs.indices) {
            try {
                txs[i].close()
            } catch (_: Throwable) {
            }
        }
        txs.clear()
    }
}
