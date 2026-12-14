package com.github.lingyan000.fluxdo

import android.graphics.RectF
import android.view.Gravity
import android.view.View
import android.widget.FrameLayout
import com.pichillilorenzo.flutter_inappwebview_android.webview.in_app_webview.InAppWebView
import io.flutter.embedding.engine.mutatorsstack.FlutterMutatorView
import io.flutter.embedding.engine.mutatorsstack.FlutterMutatorsStack
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [34, 36])
class HcppWebViewLayoutTest {
    private val context = RuntimeEnvironment.getApplication()
    private val root = FrameLayout(context)
    private val order = HcppWebViewOrder()
    private lateinit var currentStack: FlutterMutatorsStack
    private val parent = object : FlutterMutatorView(context) {
        override fun readyToDisplay(
            stack: FlutterMutatorsStack, x: Int, y: Int, width: Int, height: Int,
        ) {
            currentStack = stack
            super.readyToDisplay(stack, x, y, width, height)
        }
    }
    private val webView = InAppWebView(context)
    private val scrollPositions = listOf(270, 100, -20, 10, 200)
    private var measures = 0
    private var layouts = 0
    private val view = object : FrameLayout(context) {
        override fun onMeasure(widthSpec: Int, heightSpec: Int) {
            measures++
            super.onMeasure(widthSpec, heightSpec)
        }
        override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
            layouts++
            super.onLayout(changed, left, top, right, bottom)
        }
    }

    @After fun dispose() {
        view.removeView(webView)
        webView.destroy()
    }

    private fun layout() {
        root.measure(
            View.MeasureSpec.makeMeasureSpec(400, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(800, View.MeasureSpec.EXACTLY),
        )
        root.layout(0, 0, 400, 800)
    }

    private fun mount() {
        root.addView(parent)
        parent.readyToDisplay(FlutterMutatorsStack(), 10, 300, 360, 200)
        parent.addView(view, FrameLayout.LayoutParams(360, 200, Gravity.LEFT or Gravity.TOP))
        view.addView(webView)
        layout()
    }

    private fun move(y: Int, width: Int = 360, height: Int = 200) =
        updateWebViewPosition(view, 10, y, width, height, width, height, FlutterMutatorsStack(), order)
            .also { order.flush() }

    @GraphicsMode(GraphicsMode.Mode.NATIVE)
    @Test fun scrollingOnlyMovesBoundsAndKeepsTransformsAndClipsLocal() {
        mount()
        assertTrue(move(210))
        layout()
        val stable = parent.layoutParams
        for (y in scrollPositions) {
            val frame = FlutterMutatorsStack()
            frame.pushClipRect(10f, 0f, 370f, 600f)
            frame.pushTransform(floatArrayOf(2f, 0f, 10.25f, 0f, 2f, y + 0.5f, 0f, 0f, 1f))
            assertTrue(updateWebViewPosition(view, 10, y, 360, 200, 360, 200, frame, order))
            order.flush()
            assertFalse(root.isLayoutRequested)
            assertTrue(stable === parent.layoutParams)
            assertEquals(y, parent.top)
            val coords = floatArrayOf(1f, 2f)
            currentStack.finalMatrix.mapPoints(coords)
            assertEquals(2.25f, coords[0], 0.001f)
            assertEquals(4.5f, coords[1], 0.001f)
            val bounds = RectF()
            currentStack.finalClippingPaths.single().computeBounds(bounds, true)
            assertEquals(RectF(0f, -y.toFloat(), 360f, 600f - y), bounds)
            frame.finalClippingPaths.single().computeBounds(bounds, true)
            assertEquals(RectF(10f, 0f, 370f, 600f), bounds)
        }
        assertTrue(move(-30))
        assertTrue(currentStack.finalClippingPaths.isEmpty())
        root.requestLayout()
        layout()
        assertEquals(-30, parent.top)
    }

    @Test fun twoVisibleCardsDoNotReorderUntilCompositionChanges() {
        mount()
        val second = FlutterMutatorView(context)
        root.addView(second)
        layout()
        order.add(parent)
        order.add(second)
        order.flush()
        assertFalse(root.isLayoutRequested)
        order.add(second)
        order.add(parent)
        order.flush()
        assertEquals(parent, root.getChildAt(1))
    }

    @Test fun settingIdenticalLayoutParamsForcesContainerLayoutOnEveryFrame() {
        mount()
        val initialMeasures = measures
        val initialLayouts = layouts
        // 对照当前 Flutter 引擎对已挂载平台视图的处理顺序。
        for (top in scrollPositions) {
            parent.readyToDisplay(FlutterMutatorsStack(), 10, top, 360, 200)
            parent.visibility = View.VISIBLE
            parent.bringToFront()
            view.layoutParams = FrameLayout.LayoutParams(360, 200, Gravity.LEFT or Gravity.TOP)
            view.bringToFront()
            layout()
        }
        assertEquals(scrollPositions.size, measures - initialMeasures)
        assertEquals(scrollPositions.size, layouts - initialLayouts)
    }

    @Test fun scrollMovesParentWithoutMeasuringOrLayingOutWebViewAgain() {
        mount()
        val initialMeasures = measures
        val initialLayouts = layouts
        root.addView(FrameLayout(context))
        for (top in scrollPositions) {
            assertTrue(move(top))
            layout()
            assertEquals(top, parent.top)
            assertEquals(parent, root.getChildAt(root.childCount - 1))
            assertEquals(initialMeasures, measures)
            assertEquals(initialLayouts, layouts)
        }
        // 网页自己触发布局时仍正常响应。
        view.requestLayout()
        assertTrue(move(210))
        layout()
        assertTrue(measures > initialMeasures)
        assertTrue(layouts > initialLayouts)
    }

    @Test fun engineHandlesMountResizeVisibilityAndUnexpectedLayout() {
        assertFalse(move(100))
        mount()
        assertFalse(move(100, width = 350))
        assertFalse(move(100, height = 180))
        parent.visibility = View.GONE
        assertFalse(move(100))
        parent.visibility = View.VISIBLE
        (view.layoutParams as FrameLayout.LayoutParams).leftMargin = 2
        assertFalse(move(100))
        assertEquals(300, parent.top)
        assertFalse(updateWebViewPosition(View(context), 0, 0, 1, 1, 1, 1, FlutterMutatorsStack(), order))
    }
}
