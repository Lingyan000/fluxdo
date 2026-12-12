package com.github.lingyan000.fluxdo

import android.app.Activity
import android.graphics.Color
import android.graphics.Rect
import android.view.Gravity
import android.view.View
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.widget.FrameLayout
import com.pichillilorenzo.flutter_inappwebview_android.InAppWebViewFlutterPlugin
import com.pichillilorenzo.flutter_inappwebview_android.webview.in_app_webview.InAppWebView
import com.pichillilorenzo.flutter_inappwebview_android.webview.in_app_webview.InAppWebViewChromeClient
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [34, 36])
class HcppOverlayOcclusionTest {
    private val context = RuntimeEnvironment.getApplication()
    private val content = FrameLayout(context).apply { id = android.R.id.content }
    private val flutter = FrameLayout(context)
    private val changes = mutableListOf<Float>()

    private fun observe() = checkNotNull(HcppOverlayOcclusion.observe(flutter) { changes.add(it) })

    // 与 InAppWebViewChromeClient.onShowCustomView 添加的原生视图一致。
    private fun showFullscreen() = FrameLayout(context).apply {
        setBackgroundColor(Color.BLACK)
        content.addView(this, FrameLayout.LayoutParams(MATCH_PARENT, MATCH_PARENT, Gravity.CENTER))
    }

    private fun draw(width: Int = 400, height: Int = 860, root: View = content) {
        root.measure(
            View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(height, View.MeasureSpec.EXACTLY),
        )
        root.layout(0, 0, width, height)
        root.viewTreeObserver.dispatchOnPreDraw()
    }

    @Test fun webViewPluginCoversAndRestoresOverlayWithoutFlutterFrames() {
        Robolectric.buildActivity(Activity::class.java).setup().use { controller ->
            val activity = controller.get()
            activity.setContentView(flutter)
            val root = checkNotNull(activity.findViewById<View>(android.R.id.content))
            val plugin = InAppWebViewFlutterPlugin().also { it.activity = activity }
            val webView = InAppWebView(activity)
            val chrome = InAppWebViewChromeClient(plugin, webView, null)
            val mask = observe()
            try {
                chrome.onShowCustomView(FrameLayout(activity)) {}
                draw(root = root)
                assertEquals(listOf(0f), changes)
                chrome.onHideCustomView()
                draw(root = root)
                assertEquals(listOf(0f, 1f), changes)
            } finally {
                mask.dispose()
                chrome.dispose()
                webView.destroy()
            }
        }
    }

    @Test fun fullscreenCoversFragmentHostUntilLastPlayerLeaves() {
        val fragment = FrameLayout(context)
        content.addView(fragment)
        fragment.addView(flutter)
        flutter.addView(View(context).apply { setBackgroundColor(Color.BLACK) })
        val mask = observe()
        draw()
        assertEquals(1f, mask.alpha)
        val first = showFullscreen()
        draw()
        draw(width = 860, height = 400)
        val second = showFullscreen()
        content.removeView(first)
        draw()
        assertEquals(listOf(0f), changes)
        content.removeView(second)
        draw()
        draw()
        assertEquals(listOf(0f, 1f), changes)
        mask.dispose()
    }

    @Test fun newOverlayStartsCoveredAndOldObserverStopsOnRelease() {
        content.addView(flutter)
        val player = showFullscreen()
        draw()
        val old = observe()
        assertEquals(0f, old.alpha)
        old.dispose()
        val current = observe()
        assertEquals(0f, current.alpha)
        content.removeView(player)
        draw()
        assertEquals(listOf(1f), changes)
        current.dispose()
    }

    @Test fun partialTransparentAndBehindViewsKeepOverlayVisible() {
        showFullscreen()
        content.addView(flutter)
        val mask = observe()
        draw()
        val popup = showFullscreen()
        popup.layoutParams = FrameLayout.LayoutParams(MATCH_PARENT, 120)
        draw()
        popup.layoutParams = FrameLayout.LayoutParams(MATCH_PARENT, MATCH_PARENT)
        popup.alpha = 0.5f
        draw()
        popup.alpha = 1f
        popup.visibility = View.INVISIBLE
        draw()
        popup.visibility = View.VISIBLE
        popup.translationY = 50f
        draw()
        popup.translationY = 0f
        popup.clipBounds = Rect(0, 0, 100, 100)
        draw()
        popup.clipBounds = null
        popup.z = -1f
        draw()
        assertEquals(emptyList<Float>(), changes)
        popup.z = 0f
        draw()
        assertEquals(listOf(0f), changes)
        mask.dispose()
    }

    @Test fun unattachedViewDoesNotObserveOtherWindows() {
        assertNull(HcppOverlayOcclusion.observe(flutter) { error("未挂载的视图不应收到回调") })
    }
}
