package org.omarchypad.shell

import android.view.KeyEvent
import android.view.MotionEvent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.omarchypad.shell.wing.WingInputBridge
import org.omarchypad.shell.wing.WingNativeInputSink
import uniffi.opad_core.WingArrangement
import uniffi.opad_core.WingControlEvent
import uniffi.opad_core.WingDeskLayout
import uniffi.opad_core.WingDisplayRect
import uniffi.opad_core.WingMsgType
import uniffi.opad_core.WmDirection
import uniffi.opad_core.WmDropZone
import uniffi.opad_core.WmEngine
import uniffi.opad_core.WmLayoutMode
import uniffi.opad_core.WmRect

class OmarchyTilingParityTest {
    private val stage = WmRect(0.0, 40.0, 1200.0, 800.0)

    @Test
    fun fixedAndNewOmarchyChordsResolveAccurately() {
        // Fixed chords
        assertEquals(
            ShellAction.TogglePin,
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_O, isMetaPressed = false, isAltPressed = true, isShiftPressed = false, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.ToggleMonocle,
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_F, isMetaPressed = false, isAltPressed = true, isShiftPressed = false, isCtrlPressed = true),
        )
        assertEquals(
            ShellAction.ToggleMaximized,
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_F, isMetaPressed = false, isAltPressed = true, isShiftPressed = true, isCtrlPressed = true),
        )
        assertEquals(
            ShellAction.ToggleSplit,
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_BACKSLASH, isMetaPressed = false, isAltPressed = true, isShiftPressed = false, isCtrlPressed = false),
        )

        // 10 workspaces + silent move
        assertEquals(
            ShellAction.SwitchWorkspace(9),
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_0, isMetaPressed = false, isAltPressed = true, isShiftPressed = false, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.MoveToWorkspace(4),
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_5, isMetaPressed = false, isAltPressed = true, isShiftPressed = true, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.MoveToWorkspaceSilent(4),
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_5, isMetaPressed = false, isAltPressed = true, isShiftPressed = true, isCtrlPressed = true),
        )

        // Workspace cycling & former workspace
        assertEquals(
            ShellAction.SwitchWorkspaceRelative(1),
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_TAB, isMetaPressed = false, isAltPressed = true, isShiftPressed = false, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.SwitchWorkspaceRelative(-1),
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_TAB, isMetaPressed = false, isAltPressed = true, isShiftPressed = true, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.SwitchToFormerWorkspace,
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_TAB, isMetaPressed = false, isAltPressed = true, isShiftPressed = false, isCtrlPressed = true),
        )

        // Z-order cycle, fine resize, pixel resize, scratchpad, close-all, save/restore width
        assertEquals(
            ShellAction.CycleFocus(true),
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_RIGHT_BRACKET, isMetaPressed = false, isAltPressed = true, isShiftPressed = false, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.CycleFocus(false),
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_LEFT_BRACKET, isMetaPressed = false, isAltPressed = true, isShiftPressed = false, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.ResizeFineDirection(WmDirection.RIGHT),
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_DPAD_RIGHT, isMetaPressed = false, isAltPressed = true, isShiftPressed = true, isCtrlPressed = true),
        )
        assertEquals(
            ShellAction.ResizePixels(-100.0, 0.0),
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_MINUS, isMetaPressed = false, isAltPressed = true, isShiftPressed = false, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.ResizePixels(300.0, 0.0),
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_EQUALS, isMetaPressed = false, isAltPressed = true, isShiftPressed = false, isCtrlPressed = true),
        )
        assertEquals(
            ShellAction.ResizePixels(0.0, 100.0),
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_EQUALS, isMetaPressed = false, isAltPressed = true, isShiftPressed = true, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.ToggleScratchpad,
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_S, isMetaPressed = false, isAltPressed = true, isShiftPressed = false, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.MoveToScratchpad,
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_S, isMetaPressed = false, isAltPressed = true, isShiftPressed = true, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.CloseAllTiles,
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_FORWARD_DEL, isMetaPressed = false, isAltPressed = true, isShiftPressed = false, isCtrlPressed = true),
        )
        assertEquals(
            ShellAction.RestoreFocusedWidth,
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_MOVE_HOME, isMetaPressed = false, isAltPressed = true, isShiftPressed = false, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.SaveFocusedWidth,
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_MOVE_HOME, isMetaPressed = false, isAltPressed = true, isShiftPressed = true, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.ToggleQuakeConsole,
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_GRAVE, isMetaPressed = false, isAltPressed = true, isShiftPressed = false, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.MoveToScratchpad,
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_GRAVE, isMetaPressed = false, isAltPressed = true, isShiftPressed = true, isCtrlPressed = false),
        )
    }

    @Test
    fun rustWmEngineFiveZoneDropCornerResizeAndDividerDrag() {
        val engine = WmEngine()
        val t1 = engine.openTile("terminal", "T1", null, stage)!!
        val t2 = engine.openTile("web", "T2", "https://omarchy.org", stage)!!
        val t3 = engine.openTile("notes", "T3", null, stage)!!

        val before = engine.layoutPlacements(stage)
        val t3Rect = before.first { it.id == t3 }.rect

        // 5-zone preview + commit (top split of t3)
        val preview = engine.previewTileDrop(t1, t3Rect.x + t3Rect.w * 0.5, t3Rect.y + 10.0, stage)
        assertNotNull(preview)
        assertEquals(t3, preview!!.targetTileId)
        assertEquals(WmDropZone.SPLIT_TOP, preview.zone)
        assertTrue(engine.commitTileDrop(t1, t3Rect.x + t3Rect.w * 0.5, t3Rect.y + 10.0, stage))
        assertEquals(setOf(t1, t2, t3), engine.layoutPlacements(stage).map { it.id }.toSet())

        // Tiled BSP dividers & ratio update
        val divs = engine.tiledDividers(stage)
        assertTrue(divs.isNotEmpty())
        val d0 = divs.first()
        assertTrue(engine.setDividerRatio(d0.splitId, 0.65, stage))
        val updatedRatio = engine.tiledDividers(stage).first { it.splitId == d0.splitId }.ratio
        assertEquals(0.65, updatedRatio, 0.01)

        // Smart 2-axis corner resize (respects >=160x100 min leaf size)
        val p1 = engine.layoutPlacements(stage).first { it.id == t1 }.rect
        val corner = engine.beginCornerResize(t1, p1.x + p1.w - 5.0, p1.y + p1.h - 5.0, stage)
        assertNotNull(corner)
        assertTrue(engine.updateCornerResize(t1, corner!!, -60.0, 20.0, stage))
        engine.endCornerResize()

        // Silent workspace move keeps active workspace 0
        engine.focusTile(t2)
        assertTrue(engine.moveFocusedToWorkspace(4u, false, stage))
        assertEquals(0u, engine.activeWorkspace())
        engine.switchWorkspace(4u)
        assertEquals(listOf(t2), engine.layoutPlacements(stage).map { it.id })
        assertEquals(0u, engine.switchToFormerWorkspace())

        // Minimize works on tiled & scrolling layouts too
        engine.setLayout(WmLayoutMode.DWINDLE, stage)
        assertTrue(engine.toggleMinimize())
        assertNotNull(engine.unminimizeLast())

        // Close all clears all workspaces
        val closed = engine.closeAllTiles()
        assertEquals(3, closed.size)
        assertTrue(engine.layoutPlacements(stage).isEmpty())
    }

    @Test
    fun wingInputBridgeForwardsModifierMetaStateAndButtonMasksForRemoteAltDrag() {
        var latestMeta = 0
        val buttonEvents = mutableListOf<Pair<Int, Boolean>>()
        val moveMasks = mutableListOf<Int>()

        val sink = object : WingNativeInputSink {
            override fun dispatchHover(x: Float, y: Float) {}
            override fun dispatchButton(x: Float, y: Float, button: Int, pressed: Boolean) {
                buttonEvents += button to pressed
            }
            override fun dispatchMove(x: Float, y: Float, buttonMask: Int) {
                moveMasks += buttonMask
            }
            override fun dispatchScroll(x: Float, y: Float, dx: Float, dy: Float) {}
            override fun dispatchKey(androidKeyCode: Int, pressed: Boolean, metaState: Int) {}
            override fun dispatchModifiers(metaState: Int) {
                latestMeta = metaState
            }
        }

        val layout = WingDeskLayout(
            hostDisplay = WingDisplayRect("iPad", 1366.0, 1024.0, 2.0),
            wingDisplay = WingDisplayRect("Fold", 2156.0, 1968.0, 2.5),
            arrangement = WingArrangement.WING_ON_RIGHT,
            verticalOffset = 0.0,
        )
        val bridge = WingInputBridge(layout, sink = sink)

        fun ev(
            msgType: WingMsgType,
            pos: Float = 0f,
            dx: Float = 0f,
            dy: Float = 0f,
            button: UShort = 0u,
            state: UByte = 0u,
            depressed: UInt = 0u,
        ) = WingControlEvent(
            msgType = msgType,
            seq = 1u,
            tsMs = 0u,
            edge = null,
            pos = pos,
            dx = dx,
            dy = dy,
            nx = 0f,
            ny = 0f,
            button = button,
            keycode = 0u,
            state = state,
            modifiers = 0u,
            depressed = depressed,
            latched = 0u,
            locked = 0u,
            sessionId = 0uL,
            roleFlags = 0u,
            nonceVal = 0uL,
        )

        // Enter Wing
        bridge.handleEvent(ev(WingMsgType.ENTER, pos = 0.5f))
        // Alt modifier depressed (0x08)
        bridge.handleEvent(ev(WingMsgType.MODIFIERS, depressed = 0x08u))
        assertTrue((latestMeta and KeyEvent.META_ALT_ON) != 0)
        assertTrue((bridge.currentMetaState and KeyEvent.META_ALT_ON) != 0)

        // Right button (evdev 273) press + drag move
        bridge.handleEvent(ev(WingMsgType.BUTTON, button = 273u, state = 1u))
        assertEquals(MotionEvent.BUTTON_SECONDARY, bridge.activeButtonMask)
        bridge.handleEvent(ev(WingMsgType.POINTER_REL, dx = 18f, dy = 12f))
        assertTrue(moveMasks.last() == MotionEvent.BUTTON_SECONDARY)
        assertEquals(273 to true, buttonEvents.first())

        // Release all clears modifiers & buttons cleanly
        bridge.releaseAll()
        assertEquals(0, latestMeta)
        assertEquals(0, bridge.currentMetaState)
        assertEquals(0, bridge.activeButtonMask)
        assertFalse(bridge.cursorVisible)
        assertNotEquals(0, buttonEvents.size)
    }

    @Test
    fun continuousCrossMonitorDragCallbacksAndPaneThrowStartDrag() {
        var movedCount = 0
        var releaseCancelled: Boolean? = null
        val layout = WingDeskLayout(
            hostDisplay = WingDisplayRect("iPad", 1366.0, 1024.0, 2.0),
            wingDisplay = WingDisplayRect("Fold", 2156.0, 1968.0, 2.5),
            arrangement = WingArrangement.WING_ON_RIGHT,
            verticalOffset = 0.0,
        )
        val bridge = WingInputBridge(
            layout,
            onRemotePointerMove = { _, _, _ -> movedCount += 1 },
            onRemoteButtonRelease = { cancelled -> releaseCancelled = cancelled },
        )
        fun ev(msgType: WingMsgType, pos: Float = 0f, dx: Float = 0f, dy: Float = 0f, button: UShort = 0u, state: UByte = 0u) =
            WingControlEvent(msgType, 1u, 0u, null, pos, dx, dy, 0f, 0f, button, 0u, state, 0u, 0u, 0u, 0u, 0uL, 0u, 0uL)

        bridge.handleEvent(ev(WingMsgType.ENTER, pos = 0.4f))
        bridge.handleEvent(ev(WingMsgType.BUTTON, button = 272u, state = 1u))
        bridge.handleEvent(ev(WingMsgType.POINTER_REL, dx = 45f, dy = 12f))
        assertTrue(movedCount >= 1)
        bridge.handleEvent(ev(WingMsgType.BUTTON, button = 272u, state = 0u))
        assertEquals(false, releaseCancelled)

        // PaneThrow startDrag + dropNormY wire dispatch
        var gotStartDrag = false
        var gotNormY: Double? = null
        val dispatcher = org.omarchypad.shell.wing.WingControlDispatcher(
            onThemeSlugSelected = { true },
            onThemeSyncedMetadata = { _, _, _, _ -> },
            onWorkspaceStripUpdated = {},
            onClipboardSynced = { _, _ -> },
            onPaneThrow = { _, _, _, _, startDrag, dropNormY ->
                gotStartDrag = startDrag
                gotNormY = dropNormY
            },
            onHeartbeatRtt = {},
            onReleaseAll = {},
            onDisconnect = {},
        )
        val raw = uniffi.opad_core.wingEncodeControlJson(
            uniffi.opad_core.WingControlEnvelope.PaneThrow(
                paneId = "drag-tile-1",
                targetMonitor = uniffi.opad_core.WingMonitor.WING,
                targetWorkspace = 4u,
                payload = uniffi.opad_core.WingPanePayload.Web("https://omarchy.org", 0.0, 0.0, "Omarchy", true, true),
                startDrag = true,
                dropNormY = 0.35,
            ),
        )
        assertNotNull(dispatcher.applyJson(raw))
        assertTrue(gotStartDrag)
        assertEquals(0.35, gotNormY ?: -1.0, 0.001)
    }
}
