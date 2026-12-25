package org.omarchypad.shell.wing

import android.view.KeyEvent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.omarchypad.shell.LeaderKeyMode
import org.omarchypad.shell.ShellAction
import uniffi.opad_core.WingArrangement
import uniffi.opad_core.WingControlEvent
import uniffi.opad_core.WingDeskLayout
import uniffi.opad_core.WingDisplayRect
import uniffi.opad_core.WingMsgType

class WingInputDispatchTest {

    private fun testLayout() = WingDeskLayout(
        hostDisplay = WingDisplayRect("iPad Pro", 1366.0, 1024.0, 2.0),
        wingDisplay = WingDisplayRect("Fold", 2156.0, 1968.0, 2.5),
        arrangement = WingArrangement.WING_ON_RIGHT,
        verticalOffset = 0.0,
    )

    private fun makeEvent(
        msgType: WingMsgType,
        keycode: UShort = 0u,
        state: UByte = 0u,
        depressed: UInt = 0u,
    ) = WingControlEvent(
        msgType = msgType,
        seq = 1u,
        tsMs = 0u,
        edge = null,
        pos = 0.5f,
        dx = 0f,
        dy = 0f,
        nx = 0f,
        ny = 0f,
        button = 0u,
        keycode = keycode,
        state = state,
        modifiers = 0u,
        depressed = depressed,
        latched = 0u,
        locked = 0u,
        sessionId = 0uL,
        roleFlags = 0u,
        nonceVal = 0uL,
    )

    @Test
    fun forwardedSuperSpaceFromIdleOpensFoldSearchAndWakesWorkspace() {
        var liveWorkspaceActive = false
        val actions = mutableListOf<ShellAction>()
        val fallbackKeys = mutableListOf<Triple<Int, Boolean, Int>>()

        val sink = object : WingNativeInputSink {
            override fun dispatchHover(x: Float, y: Float) {}
            override fun dispatchButton(x: Float, y: Float, button: Int, pressed: Boolean) {}
            override fun dispatchMove(x: Float, y: Float, buttonMask: Int) {}
            override fun dispatchScroll(x: Float, y: Float, dx: Float, dy: Float) {}
            override fun dispatchKey(androidKeyCode: Int, pressed: Boolean, metaState: Int) {
                WingForwardedKeyDispatcher.dispatch(
                    androidKeyCode = androidKeyCode,
                    pressed = pressed,
                    metaState = metaState,
                    leaderMode = LeaderKeyMode.ALT,
                    overlayOpen = false,
                    onAction = { actions += it },
                    onWakeIdleWorkspace = { liveWorkspaceActive = true },
                    onFallbackKey = { code, down, meta -> fallbackKeys += Triple(code, down, meta) },
                )
            }
        }

        val bridge = WingInputBridge(testLayout(), sink = sink)
        assertFalse(liveWorkspaceActive)

        // Super+Space (Option/Alt 0x08 + evdev Space 57)
        bridge.handleEvent(makeEvent(WingMsgType.MODIFIERS, depressed = 0x08u))
        bridge.handleEvent(makeEvent(WingMsgType.KEY, keycode = 57u, state = 1u))
        bridge.handleEvent(makeEvent(WingMsgType.KEY, keycode = 57u, state = 0u))

        assertTrue("Super+Space must wake Fold from Idle", liveWorkspaceActive)
        assertEquals(listOf(ShellAction.OpenOmarchyMenu), actions)
    }

    @Test
    fun forwardedSuperShortcutsOpenTerminalBrowserAndCloseTileOnFold() {
        val actions = mutableListOf<ShellAction>()
        var woken = false

        val sink = object : WingNativeInputSink {
            override fun dispatchHover(x: Float, y: Float) {}
            override fun dispatchButton(x: Float, y: Float, button: Int, pressed: Boolean) {}
            override fun dispatchMove(x: Float, y: Float, buttonMask: Int) {}
            override fun dispatchScroll(x: Float, y: Float, dx: Float, dy: Float) {}
            override fun dispatchKey(androidKeyCode: Int, pressed: Boolean, metaState: Int) {
                WingForwardedKeyDispatcher.dispatch(
                    androidKeyCode = androidKeyCode,
                    pressed = pressed,
                    metaState = metaState,
                    leaderMode = LeaderKeyMode.ALT,
                    overlayOpen = false,
                    onAction = { actions += it },
                    onWakeIdleWorkspace = { woken = true },
                    onFallbackKey = { _, _, _ -> },
                )
            }
        }

        val bridge = WingInputBridge(testLayout(), sink = sink)

        // Super+Enter (evdev 28) -> OpenTerminal
        bridge.handleEvent(makeEvent(WingMsgType.MODIFIERS, depressed = 0x08u))
        bridge.handleEvent(makeEvent(WingMsgType.KEY, keycode = 28u, state = 1u))
        bridge.handleEvent(makeEvent(WingMsgType.KEY, keycode = 28u, state = 0u))

        // Super+Shift+B (0x09 + evdev 48) -> OpenBrowser
        bridge.handleEvent(makeEvent(WingMsgType.MODIFIERS, depressed = 0x09u))
        bridge.handleEvent(makeEvent(WingMsgType.KEY, keycode = 48u, state = 1u))
        bridge.handleEvent(makeEvent(WingMsgType.KEY, keycode = 48u, state = 0u))

        // Super+W (0x08 + evdev 17) -> CloseFocused
        bridge.handleEvent(makeEvent(WingMsgType.MODIFIERS, depressed = 0x08u))
        bridge.handleEvent(makeEvent(WingMsgType.KEY, keycode = 17u, state = 1u))
        bridge.handleEvent(makeEvent(WingMsgType.KEY, keycode = 17u, state = 0u))

        // iPad Cmd+Option+Space (0x48 + evdev 57) -> also opens Omarchy Menu on Fold
        bridge.handleEvent(makeEvent(WingMsgType.MODIFIERS, depressed = 0x48u))
        bridge.handleEvent(makeEvent(WingMsgType.KEY, keycode = 57u, state = 1u))

        assertTrue(woken)
        assertEquals(
            listOf(
                ShellAction.OpenTerminal,
                ShellAction.OpenBrowser,
                ShellAction.CloseFocused,
                ShellAction.OpenOmarchyMenu,
            ),
            actions,
        )
    }

    @Test
    fun regularTypingReachesFocusedFoldViewWithExactKeyCodesAndMetaState() {
        val actions = mutableListOf<ShellAction>()
        val deliveredDown = mutableListOf<Pair<Int, Int>>()

        val sink = object : WingNativeInputSink {
            override fun dispatchHover(x: Float, y: Float) {}
            override fun dispatchButton(x: Float, y: Float, button: Int, pressed: Boolean) {}
            override fun dispatchMove(x: Float, y: Float, buttonMask: Int) {}
            override fun dispatchScroll(x: Float, y: Float, dx: Float, dy: Float) {}
            override fun dispatchKey(androidKeyCode: Int, pressed: Boolean, metaState: Int) {
                WingForwardedKeyDispatcher.dispatch(
                    androidKeyCode = androidKeyCode,
                    pressed = pressed,
                    metaState = metaState,
                    leaderMode = LeaderKeyMode.ALT,
                    overlayOpen = false,
                    onAction = { actions += it },
                    onWakeIdleWorkspace = {},
                    onFallbackKey = { code, down, meta ->
                        if (down) deliveredDown += code to meta
                    },
                )
            }
        }

        val bridge = WingInputBridge(testLayout(), sink = sink)
        // Type "Hello" + Space + Backspace + Enter:
        // Shift+H (35), then plain e(18), l(38), l(38), o(24), Space(57), Backspace(14), Enter(28)
        bridge.handleEvent(makeEvent(WingMsgType.MODIFIERS, depressed = 0x01u))
        bridge.handleEvent(makeEvent(WingMsgType.KEY, keycode = 35u, state = 1u))
        bridge.handleEvent(makeEvent(WingMsgType.KEY, keycode = 35u, state = 0u))

        bridge.handleEvent(makeEvent(WingMsgType.MODIFIERS, depressed = 0u))
        for (evdev in listOf(18u, 38u, 38u, 24u, 57u, 14u, 28u)) {
            bridge.handleEvent(makeEvent(WingMsgType.KEY, keycode = evdev.toUShort(), state = 1u))
            bridge.handleEvent(makeEvent(WingMsgType.KEY, keycode = evdev.toUShort(), state = 0u))
        }

        assertTrue("Regular typing must NOT trigger WM shortcuts", actions.isEmpty())
        assertEquals(
            listOf(
                KeyEvent.KEYCODE_H,
                KeyEvent.KEYCODE_E,
                KeyEvent.KEYCODE_L,
                KeyEvent.KEYCODE_L,
                KeyEvent.KEYCODE_O,
                KeyEvent.KEYCODE_SPACE,
                KeyEvent.KEYCODE_DEL,
                KeyEvent.KEYCODE_ENTER,
            ),
            deliveredDown.map { it.first },
        )
        assertTrue((deliveredDown[0].second and KeyEvent.META_SHIFT_ON) != 0)
        for (i in 1 until deliveredDown.size) {
            assertEquals(0, deliveredDown[i].second)
        }
    }
}
