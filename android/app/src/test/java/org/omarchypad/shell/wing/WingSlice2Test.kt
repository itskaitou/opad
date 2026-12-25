package org.omarchypad.shell.wing

import android.view.KeyEvent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import uniffi.opad_core.WingArrangement
import uniffi.opad_core.WingDeskLayout
import uniffi.opad_core.WingDisplayRect
import uniffi.opad_core.WingEdgeCrossing
import uniffi.opad_core.WingMonitor
import uniffi.opad_core.WingMsgType
import uniffi.opad_core.coreVersion

class WingSlice2Test {

    private fun nativeCoreAvailable(): Boolean =
        runCatching { coreVersion() == "0.2.0" }.getOrDefault(false)

    private class RecordingSink : WingNativeInputSink {
        val hovers = mutableListOf<Pair<Float, Float>>()
        val buttons = mutableListOf<Triple<Int, Boolean, Pair<Float, Float>>>()
        val moves = mutableListOf<Triple<Float, Float, Int>>()
        val scrolls = mutableListOf<Pair<Float, Float>>()
        val keys = mutableListOf<Triple<Int, Boolean, Int>>()

        override fun dispatchHover(x: Float, y: Float) {
            hovers += x to y
        }

        override fun dispatchButton(x: Float, y: Float, button: Int, pressed: Boolean) {
            buttons += Triple(button, pressed, x to y)
        }

        override fun dispatchMove(x: Float, y: Float, buttonMask: Int) {
            moves += Triple(x, y, buttonMask)
        }

        override fun dispatchScroll(x: Float, y: Float, dx: Float, dy: Float) {
            scrolls += dx to dy
        }

        override fun dispatchKey(androidKeyCode: Int, pressed: Boolean, metaState: Int) {
            keys += Triple(androidKeyCode, pressed, metaState)
        }
    }

    @Test
    fun cursorOverlayBridgeHandlesEnterMoveClickScrollKeysSlideBackAndReleaseAll() {
        assumeTrue("Host libopad_core not on jna.library.path", nativeCoreAvailable())

        val sink = RecordingSink()
        var slideBackCrossing: WingEdgeCrossing? = null
        val layout = WingDeskLayout(
            hostDisplay = WingDisplayRect("iPad Pro", 1366.0, 1024.0, 2.0),
            wingDisplay = WingDisplayRect("Fold", 1224.0, 924.0, 2.0),
            arrangement = WingArrangement.WING_ON_RIGHT,
            verticalOffset = WingVerticalAlign.CENTER.offset,
        )
        val bridge = WingInputBridge(
            initialLayout = layout,
            sink = sink,
            onSlideBackToHost = { crossing -> slideBackCrossing = crossing },
        )

        // 1. Enter Wing at Y = 0.5 -> cursor becomes visible at left inset (12 px, crisp edge crossing)
        bridge.handleEvent(WingController.emptyEvent(WingMsgType.ENTER, 1u, 100u).copy(pos = 0.5f))
        assertTrue(bridge.cursorVisible)
        assertEquals(12.0f, bridge.cursorX, 0.1f)
        assertEquals(1, sink.hovers.size)

        // 2. Relative move + left button press + drag + scroll
        bridge.handleEvent(WingController.emptyEvent(WingMsgType.POINTER_REL, 2u, 108u).copy(dx = 120f, dy = 40f))
        assertEquals(132.0f, bridge.cursorX, 0.1f)
        bridge.handleEvent(WingController.emptyEvent(WingMsgType.BUTTON, 3u, 116u).copy(button = 272u, state = 1u))
        assertEquals(1, bridge.heldButtonCount())
        bridge.handleEvent(WingController.emptyEvent(WingMsgType.SCROLL, 4u, 124u).copy(dx = 0f, dy = -3.0f))
        assertEquals(1, sink.scrolls.size)

        // 3. Key press + modifier tracking
        bridge.handleEvent(WingController.emptyEvent(WingMsgType.KEY, 5u, 130u).copy(keycode = 30u, state = 1u)) // KEY_A
        assertEquals(1, bridge.heldKeyCount())
        assertEquals(KeyEvent.KEYCODE_A, sink.keys.last().first)
        assertTrue(sink.keys.last().second)

        // 4. RELEASE_ALL releases every held button & key cleanly (zero stuck state)
        bridge.handleEvent(WingController.emptyEvent(WingMsgType.RELEASE_ALL, 6u, 140u))
        assertFalse(bridge.cursorVisible)
        assertEquals(0, bridge.heldButtonCount())
        assertEquals(0, bridge.heldKeyCount())
        assertFalse(sink.buttons.last().second)
        assertFalse(sink.keys.last().second)

        // 5. Re-enter and slide left past x=0 -> instant 0 ms slide-back to Host
        bridge.handleEvent(WingController.emptyEvent(WingMsgType.ENTER, 7u, 150u).copy(pos = 0.5f))
        bridge.handleEvent(WingController.emptyEvent(WingMsgType.POINTER_REL, 8u, 154u).copy(dx = -5f, dy = 0f))
        assertTrue(bridge.cursorVisible)
        bridge.handleEvent(WingController.emptyEvent(WingMsgType.POINTER_REL, 9u, 158u).copy(dx = -30f, dy = 0f))
        assertNotNull(slideBackCrossing)
        assertEquals(WingMonitor.HOST, slideBackCrossing?.toMonitor)
        assertFalse(bridge.cursorVisible)
    }

    @Test
    fun evdevToAndroidKeyMapAndVerticalAlignOffsetsAreExact() {
        assertEquals(KeyEvent.KEYCODE_ESCAPE, WingEvdevAndroidMap.toAndroidKeyCode(1))
        assertEquals(KeyEvent.KEYCODE_A, WingEvdevAndroidMap.toAndroidKeyCode(30))
        assertEquals(KeyEvent.KEYCODE_ENTER, WingEvdevAndroidMap.toAndroidKeyCode(28))
        assertEquals(KeyEvent.KEYCODE_DPAD_LEFT, WingEvdevAndroidMap.toAndroidKeyCode(105))
        assertEquals(KeyEvent.KEYCODE_DPAD_RIGHT, WingEvdevAndroidMap.toAndroidKeyCode(106))

        assertEquals(-0.5, WingVerticalAlign.TOP.offset, 0.001)
        assertEquals(0.0, WingVerticalAlign.CENTER.offset, 0.001)
        assertEquals(0.5, WingVerticalAlign.BOTTOM.offset, 0.001)
        assertEquals(WingVerticalAlign.TOP, WingVerticalAlign.fromPref("top"))
        assertEquals(WingVerticalAlign.BOTTOM, WingVerticalAlign.fromPref("bottom"))
        assertEquals(WingVerticalAlign.CENTER, WingVerticalAlign.fromPref(null))
    }
}
