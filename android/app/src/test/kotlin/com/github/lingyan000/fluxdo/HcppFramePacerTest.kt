package com.github.lingyan000.fluxdo

import android.os.Looper
import android.view.SurfaceControl.Transaction
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowChoreographer
import java.time.Duration

@RunWith(RobolectricTestRunner::class)
@Config(manifest = Config.NONE, sdk = [34, 36])
class HcppFramePacerTest {
    private val applied = mutableListOf<Int>()
    private val window = mutableListOf<Int>()
    private val pacer = HcppFramePacer { window.add((it as Frame).id) }
    private val interval = Duration.ofMillis(8)

    private inner class Frame(val id: Int) : Transaction() {
        override fun apply() { applied.add(id) }
    }

    @Before fun setFrameInterval() {
        ShadowChoreographer.setPaused(true)
        ShadowChoreographer.setFrameDelay(interval)
    }

    private fun tick() = shadowOf(Looper.getMainLooper()).idleFor(interval)

    private fun submit(id: Int) {
        pacer.publish(Frame(id))
        assertTrue(pacer.swap(independent = true))
    }

    @Test fun twoFlutterFramesBeforeOneDrawGetSeparateRefreshes() {
        submit(1)
        submit(2)
        assertTrue(applied.isEmpty())
        tick()
        assertEquals(listOf(1), applied)
        tick()
        assertEquals(listOf(1, 2), applied)
        assertTrue(window.isEmpty())
    }

    @Test fun twoRasterFramesBeforeFirstSwapKeepTheirOrderOnOneLayer() {
        pacer.publish(Frame(1))
        pacer.publish(Frame(2))
        repeat(2) { assertTrue(pacer.swap(independent = true, singleLayer = true)) }
        tick()
        assertEquals(listOf(1), applied)
        tick()
        assertEquals(listOf(1, 2), applied)
        assertTrue(window.isEmpty())
    }

    @Test fun lateCallbackDoesNotKeepAnExtraFrameQueuedAtLowRefresh() {
        ShadowChoreographer.setFrameDelay(Duration.ofMillis(20))
        submit(1)
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(17))
        submit(2)
        assertEquals(listOf(1), applied)
        tick()
        assertEquals(listOf(1, 2), applied)
    }

    @Test fun platformViewTakesPendingFramesAndCannotBeOvertaken() {
        submit(1)
        pacer.publish(Frame(2))
        assertFalse(pacer.swap(independent = false))
        assertEquals(listOf(1, 2), window)
        submit(3)
        tick()
        assertTrue(applied.isEmpty())
        tick()
        assertEquals(listOf(3), applied)
    }

    @Test fun ambiguousBatchPreservesOrderAndDoesNotSplitLayers() {
        pacer.publish(Frame(1))
        pacer.publish(Frame(2))
        assertFalse(pacer.swap(independent = true))
        assertFalse(pacer.swap(independent = true))
        tick()
        assertEquals(listOf(1, 2), window)
        assertTrue(applied.isEmpty())
    }

    @Test fun backlogDuringWindowHandoffCannotPassTheWindow() {
        pacer.publish(Frame(1))
        assertFalse(pacer.swap(independent = false))
        submit(2)
        submit(3)
        pacer.publish(Frame(4))
        assertFalse(pacer.swap(independent = true))
        assertEquals(listOf(1, 2, 3, 4), window)
        tick()
        assertTrue(applied.isEmpty())
        submit(5)
        tick()
        assertEquals(listOf(5), applied)
    }

    @Test fun resetCancelsWindowBarrierBeforeTheNextSurface() {
        pacer.publish(Frame(1))
        assertFalse(pacer.swap(independent = false))
        submit(2)
        pacer.publish(Frame(3))
        pacer.reset()
        assertTrue(applied.isEmpty())
        assertEquals(listOf(1, 2, 3), window)
        submit(4)
        submit(5)
        tick()
        assertEquals(listOf(4), applied)
        tick()
        assertEquals(listOf(4, 5), applied)
    }

    @Test fun repeatedWindowFramesStillUseOneCallback() {
        pacer.publish(Frame(1))
        assertFalse(pacer.swap(independent = false))
        pacer.publish(Frame(2))
        assertFalse(pacer.swap(independent = false))
        submit(3)
        submit(4)
        tick()
        assertEquals(listOf(1, 2), window)
        assertTrue(applied.isEmpty())
        tick()
        assertEquals(listOf(3), applied)
        tick()
        assertEquals(listOf(3, 4), applied)
    }

    @Test fun backlogIsBoundedAndTeardownLeavesNoCallback() {
        submit(1)
        submit(2)
        submit(3)
        assertEquals(listOf(1), applied)
        pacer.publish(Frame(4))
        pacer.reset()
        assertEquals(listOf(1, 2, 3), applied)
        assertEquals(listOf(4), window)
        submit(5)
        submit(6)
        tick()
        assertEquals(listOf(1, 2, 3, 5), applied)
        tick()
        assertEquals(listOf(1, 2, 3, 5, 6), applied)
    }
}
