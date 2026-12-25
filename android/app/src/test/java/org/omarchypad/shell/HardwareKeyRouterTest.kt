package org.omarchypad.shell

import android.view.KeyEvent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.opad_core.WmDirection

class HardwareKeyRouterTest {
    @Test
    fun altDefaultInterceptsOptionChordsAndLeavesMetaSpaceUntouched() {
        // Default mode MUST be Option/Alt so Fold global search (Meta+Space) is never eaten!
        assertEquals(
            ShellAction.OpenOmarchyMenu,
            HardwareKeyRouter.resolve(
                keyCode = KeyEvent.KEYCODE_SPACE,
                isMetaPressed = false,
                isAltPressed = true,
                isShiftPressed = false,
                isCtrlPressed = false,
            ),
        )
        assertNull(
            HardwareKeyRouter.resolve(
                keyCode = KeyEvent.KEYCODE_SPACE,
                isMetaPressed = true,
                isAltPressed = false,
                isShiftPressed = false,
                isCtrlPressed = false,
            ),
        )
        assertEquals(
            ShellAction.OpenSettings,
            HardwareKeyRouter.resolve(
                keyCode = KeyEvent.KEYCODE_COMMA,
                isMetaPressed = false,
                isAltPressed = true,
                isShiftPressed = false,
                isCtrlPressed = false,
            ),
        )
    }

    @Test
    fun resolvesCoreOmarchy46WindowManagerChordsUnderAltDefault() {
        assertEquals(
            ShellAction.OpenThemeSwitcher,
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_T, isMetaPressed = false, isAltPressed = true, isShiftPressed = false, isCtrlPressed = true),
        )
        assertEquals(
            ShellAction.TogglePopout,
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_T, isMetaPressed = false, isAltPressed = true, isShiftPressed = false, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.TogglePin,
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_O, isMetaPressed = false, isAltPressed = true, isShiftPressed = false, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.CycleLayout(backwards = false),
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_L, isMetaPressed = false, isAltPressed = true, isShiftPressed = false, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.CycleLayout(backwards = true),
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_L, isMetaPressed = false, isAltPressed = true, isShiftPressed = true, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.ToggleSplit,
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_J, isMetaPressed = false, isAltPressed = true, isShiftPressed = false, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.MinimizeFocused,
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_M, isMetaPressed = false, isAltPressed = true, isShiftPressed = false, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.UnminimizeLast,
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_M, isMetaPressed = false, isAltPressed = true, isShiftPressed = true, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.CloseFocused,
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_W, isMetaPressed = false, isAltPressed = true, isShiftPressed = false, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.CloseFocused,
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_Q, isMetaPressed = false, isAltPressed = true, isShiftPressed = false, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.OpenKeybindings,
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_K, isMetaPressed = false, isAltPressed = true, isShiftPressed = false, isCtrlPressed = false),
        )
    }

    @Test
    fun resolvesAppLaunchersWorkspacesAndArrowNavigationUnderAltDefault() {
        assertEquals(
            ShellAction.OpenTerminal,
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_ENTER, isMetaPressed = false, isAltPressed = true, isShiftPressed = false, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.OpenBrowser,
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_B, isMetaPressed = false, isAltPressed = true, isShiftPressed = true, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.OpenFiles,
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_F, isMetaPressed = false, isAltPressed = true, isShiftPressed = true, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.OpenNotes,
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_W, isMetaPressed = false, isAltPressed = true, isShiftPressed = true, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.SwitchWorkspace(4),
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_5, isMetaPressed = false, isAltPressed = true, isShiftPressed = false, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.MoveToWorkspace(8),
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_9, isMetaPressed = false, isAltPressed = true, isShiftPressed = true, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.FocusDirection(WmDirection.LEFT),
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_DPAD_LEFT, isMetaPressed = false, isAltPressed = true, isShiftPressed = false, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.SwapDirection(WmDirection.RIGHT),
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_DPAD_RIGHT, isMetaPressed = false, isAltPressed = true, isShiftPressed = true, isCtrlPressed = false),
        )
        assertEquals(
            ShellAction.ResizeDirection(WmDirection.DOWN),
            HardwareKeyRouter.resolve(KeyEvent.KEYCODE_DPAD_DOWN, isMetaPressed = false, isAltPressed = true, isShiftPressed = false, isCtrlPressed = true),
        )
    }

    @Test
    fun respectsRightAltMetaModesAndEscapeDismissal() {
        // Right Alt mode ignores left Alt and Meta, responds to Right Alt only
        assertNull(
            HardwareKeyRouter.resolve(
                KeyEvent.KEYCODE_SPACE,
                isMetaPressed = false,
                isAltPressed = true,
                isShiftPressed = false,
                isCtrlPressed = false,
                leaderMode = LeaderKeyMode.RIGHT_ALT,
                isRightAltPressed = false,
            ),
        )
        assertEquals(
            ShellAction.OpenOmarchyMenu,
            HardwareKeyRouter.resolve(
                KeyEvent.KEYCODE_SPACE,
                isMetaPressed = false,
                isAltPressed = true,
                isShiftPressed = false,
                isCtrlPressed = false,
                leaderMode = LeaderKeyMode.RIGHT_ALT,
                isRightAltPressed = true,
            ),
        )
        // Meta mode responds to Meta, ignores Alt
        assertEquals(
            ShellAction.OpenOmarchyMenu,
            HardwareKeyRouter.resolve(
                KeyEvent.KEYCODE_SPACE,
                isMetaPressed = true,
                isAltPressed = false,
                isShiftPressed = false,
                isCtrlPressed = false,
                leaderMode = LeaderKeyMode.META,
            ),
        )
        assertNull(
            HardwareKeyRouter.resolve(
                KeyEvent.KEYCODE_SPACE,
                isMetaPressed = false,
                isAltPressed = true,
                isShiftPressed = false,
                isCtrlPressed = false,
                leaderMode = LeaderKeyMode.META,
            ),
        )
        assertEquals(
            ShellAction.DismissOverlay,
            HardwareKeyRouter.resolve(
                KeyEvent.KEYCODE_ESCAPE,
                isMetaPressed = false,
                isAltPressed = false,
                isShiftPressed = false,
                isCtrlPressed = false,
                overlayOpen = true,
            ),
        )
        assertNull(
            HardwareKeyRouter.resolve(
                KeyEvent.KEYCODE_ESCAPE,
                isMetaPressed = false,
                isAltPressed = false,
                isShiftPressed = false,
                isCtrlPressed = false,
                overlayOpen = false,
            ),
        )
        assertTrue(HardwareKeyRouter.catalog(LeaderKeyMode.ALT).size >= 18)
    }

    @Test
    fun altAOpensAppGridAndAltCtrlLOpensLockScreen() {
        val appGrid = HardwareKeyRouter.resolve(
            keyCode = KeyEvent.KEYCODE_A,
            isMetaPressed = false,
            isAltPressed = true,
            isShiftPressed = false,
            isCtrlPressed = false,
            leaderMode = LeaderKeyMode.ALT,
            overlayOpen = false,
        )
        assertEquals(ShellAction.OpenAppGrid, appGrid)

        val lock = HardwareKeyRouter.resolve(
            keyCode = KeyEvent.KEYCODE_L,
            isMetaPressed = false,
            isAltPressed = true,
            isShiftPressed = false,
            isCtrlPressed = true,
            leaderMode = LeaderKeyMode.ALT,
            overlayOpen = false,
        )
        assertEquals(ShellAction.OpenLockScreen, lock)
    }
}
