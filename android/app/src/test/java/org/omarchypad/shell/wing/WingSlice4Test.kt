package org.omarchypad.shell.wing

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import uniffi.opad_core.WingArrangement
import uniffi.opad_core.WingDeskLayout
import uniffi.opad_core.WingDisplayRect
import uniffi.opad_core.WingMsgType
import uniffi.opad_core.coreVersion

class WingSlice4Test {

    private fun nativeCoreAvailable(): Boolean =
        runCatching { coreVersion() == "0.2.0" }.getOrDefault(false)

    @Test
    fun rotationAndFoldToCoverRescaleCursorBoundsCleanlyWithoutDroppingState() {
        assumeTrue("Host libopad_core not on jna.library.path", nativeCoreAvailable())

        val unfolded = WingDeskLayout(
            hostDisplay = WingDisplayRect("iPad Pro", 1366.0, 1024.0, 2.0),
            wingDisplay = WingDisplayRect("Fold Unfolded", 2156.0, 1968.0, 2.5),
            arrangement = WingArrangement.WING_ON_RIGHT,
            verticalOffset = 0.0,
        )
        val bridge = WingInputBridge(initialLayout = unfolded)

        // Move deep into unfolded Fold right side
        bridge.handleEvent(WingController.emptyEvent(WingMsgType.ENTER, 1u, 100u).copy(pos = 0.5f))
        bridge.handleEvent(WingController.emptyEvent(WingMsgType.POINTER_REL, 2u, 110u).copy(dx = 1800f, dy = 400f))
        assertTrue(bridge.cursorVisible)
        assertTrue(bridge.cursorX > 1500f)

        // Fold closed into narrow cover screen (904 x 2316) -> cursor clamps cleanly into new bounds
        bridge.updateWingDisplaySize(904.0, 2316.0, 3.0)
        assertTrue(bridge.cursorX in 0f..903f)
        assertTrue(bridge.cursorY in 0f..2315f)
        assertTrue(bridge.cursorVisible)

        // Rotate into landscape tablet (2560 x 1600) -> cursor stays valid & responsive
        bridge.updateWingDisplaySize(2560.0, 1600.0, 2.0)
        assertTrue(bridge.cursorX in 0f..2559f)
        assertTrue(bridge.cursorY in 0f..1599f)

        // Clean release clears cursor
        bridge.releaseAll()
        assertFalse(bridge.cursorVisible)
        assertEquals(0, bridge.heldButtonCount())
        assertEquals(0, bridge.heldKeyCount())
    }
}
