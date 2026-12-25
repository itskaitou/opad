package org.omarchypad.shell

import android.view.KeyEvent
import uniffi.opad_core.WmDirection

/**
 * Super / Leader key choices matching iPad OPad's exact physical key position.
 * Defaults to `ALT` (`Option / Alt`, ⌥) so Meta/Cmd + Space stays free for Android/Fold global search.
 */
enum class LeaderKeyMode(val label: String, val glyph: String, val prefValue: String) {
    ALT("Option / Alt", "⌥", "alt"),
    RIGHT_ALT("Right Alt", "⌥R", "right_alt"),
    META("Meta / Cmd", "❖", "meta");

    companion object {
        fun fromPref(value: String?): LeaderKeyMode = when (value) {
            "right_alt" -> RIGHT_ALT
            "meta", "super" -> META
            else -> ALT
        }
    }
}

sealed interface ShellAction {
    data object OpenOmarchyMenu : ShellAction
    data object OpenAppGrid : ShellAction
    data object OpenLockScreen : ShellAction
    data object OpenSetupTUI : ShellAction
    data object StartScreensaver : ShellAction
    data object CycleWallpaper : ShellAction
    data object OpenSettings : ShellAction
    data object OpenThemeSwitcher : ShellAction
    data object OpenPluginStore : ShellAction
    data object OpenKeybindings : ShellAction
    data object OpenTerminal : ShellAction
    data object OpenBrowser : ShellAction
    data object OpenFiles : ShellAction
    data object OpenNotes : ShellAction
    data object OpenGameVibes : ShellAction
    data object OpenCalculator : ShellAction
    data object OpenSketch : ShellAction
    data object OpenClipboard : ShellAction
    data object OpenEmojiPicker : ShellAction
    data object ToggleVoiceDictation : ShellAction
    data object TogglePopout : ShellAction
    data object TogglePin : ShellAction
    data class CycleLayout(val backwards: Boolean) : ShellAction
    data object ToggleSplit : ShellAction
    data object MinimizeFocused : ShellAction
    data object UnminimizeLast : ShellAction
    data object CloseFocused : ShellAction
    data object CloseAllTiles : ShellAction
    data object ToggleFullscreen : ShellAction
    data object ToggleMonocle : ShellAction
    data object ToggleMaximized : ShellAction
    data object ToggleScratchpad : ShellAction
    data object ToggleQuakeConsole : ShellAction
    data object MoveToScratchpad : ShellAction
    data object SaveFocusedWidth : ShellAction
    data object RestoreFocusedWidth : ShellAction
    data class SwitchWorkspace(val index: Int) : ShellAction
    data class SwitchWorkspaceRelative(val delta: Int) : ShellAction
    data object SwitchToFormerWorkspace : ShellAction
    data class MoveToWorkspace(val index: Int) : ShellAction
    data class MoveToWorkspaceSilent(val index: Int) : ShellAction
    data class CycleFocus(val forward: Boolean) : ShellAction
    data class FocusDirection(val direction: WmDirection) : ShellAction
    data class SwapDirection(val direction: WmDirection) : ShellAction
    data class ResizeDirection(val direction: WmDirection) : ShellAction
    data class ResizeFineDirection(val direction: WmDirection) : ShellAction
    data class ResizePixels(val dx: Double, val dy: Double) : ShellAction
    data object DismissOverlay : ShellAction
}

data class KeybindingSpec(
    val shortcut: String,
    val label: String,
    val category: String,
)

/**
 * Exact 1:1 Omarchy 4.6 / iPad OPad hardware keyboard chord router.
 * Default leader is Option / Alt (`⌥`) so Meta/Cmd + Space is never stolen from Fold global search.
 */
object HardwareKeyRouter {
    fun resolve(
        keyCode: Int,
        isMetaPressed: Boolean,
        isAltPressed: Boolean,
        isShiftPressed: Boolean,
        isCtrlPressed: Boolean,
        leaderMode: LeaderKeyMode = LeaderKeyMode.ALT,
        overlayOpen: Boolean = false,
        isRightAltPressed: Boolean = false,
        fromWing: Boolean = false,
    ): ShellAction? {
        if (keyCode == KeyEvent.KEYCODE_ESCAPE && overlayOpen) {
            return ShellAction.DismissOverlay
        }

        // Wing-forwarded chords honor both Alt and Meta consistently with the host Super leader,
        // while local Android input respects leaderMode so bare system Meta+Space stays untouched.
        val leaderHeld = if (fromWing) {
            isAltPressed || isMetaPressed
        } else {
            when (leaderMode) {
                LeaderKeyMode.ALT -> isAltPressed
                LeaderKeyMode.RIGHT_ALT -> isRightAltPressed
                LeaderKeyMode.META -> isMetaPressed
            }
        }
        if (!leaderHeld) return null

        // Workspaces 1–9, 0 (= workspace 10)
        val wsIndex = when (keyCode) {
            KeyEvent.KEYCODE_1 -> 0
            KeyEvent.KEYCODE_2 -> 1
            KeyEvent.KEYCODE_3 -> 2
            KeyEvent.KEYCODE_4 -> 3
            KeyEvent.KEYCODE_5 -> 4
            KeyEvent.KEYCODE_6 -> 5
            KeyEvent.KEYCODE_7 -> 6
            KeyEvent.KEYCODE_8 -> 7
            KeyEvent.KEYCODE_9 -> 8
            KeyEvent.KEYCODE_0 -> 9
            else -> null
        }
        if (wsIndex != null) {
            return when {
                isCtrlPressed && isShiftPressed -> ShellAction.MoveToWorkspaceSilent(wsIndex)
                !isCtrlPressed && isShiftPressed -> ShellAction.MoveToWorkspace(wsIndex)
                !isCtrlPressed && !isShiftPressed -> ShellAction.SwitchWorkspace(wsIndex)
                else -> null
            }
        }

        // Direction arrows: Focus / Shift=Swap / Ctrl=Resize / Ctrl+Shift=Fine Resize
        val dir = when (keyCode) {
            KeyEvent.KEYCODE_DPAD_LEFT -> WmDirection.LEFT
            KeyEvent.KEYCODE_DPAD_RIGHT -> WmDirection.RIGHT
            KeyEvent.KEYCODE_DPAD_UP -> WmDirection.UP
            KeyEvent.KEYCODE_DPAD_DOWN -> WmDirection.DOWN
            else -> null
        }
        if (dir != null) {
            return when {
                isCtrlPressed && isShiftPressed -> ShellAction.ResizeFineDirection(dir)
                isCtrlPressed -> ShellAction.ResizeDirection(dir)
                isShiftPressed -> ShellAction.SwapDirection(dir)
                else -> ShellAction.FocusDirection(dir)
            }
        }

        return when (keyCode) {
            KeyEvent.KEYCODE_SPACE -> when {
                !isShiftPressed && !isCtrlPressed -> ShellAction.OpenOmarchyMenu
                !isShiftPressed && isCtrlPressed -> ShellAction.CycleWallpaper
                else -> null
            }
            KeyEvent.KEYCODE_TAB -> when {
                isCtrlPressed && !isShiftPressed -> ShellAction.SwitchToFormerWorkspace
                !isCtrlPressed && isShiftPressed -> ShellAction.SwitchWorkspaceRelative(-1)
                !isCtrlPressed && !isShiftPressed -> ShellAction.SwitchWorkspaceRelative(1)
                else -> null
            }
            KeyEvent.KEYCODE_RIGHT_BRACKET -> if (!isShiftPressed && !isCtrlPressed) ShellAction.CycleFocus(forward = true) else null
            KeyEvent.KEYCODE_LEFT_BRACKET -> if (!isShiftPressed && !isCtrlPressed) ShellAction.CycleFocus(forward = false) else null
            KeyEvent.KEYCODE_MINUS -> when {
                isCtrlPressed && isShiftPressed -> ShellAction.ResizePixels(0.0, -300.0)
                isCtrlPressed -> ShellAction.ResizePixels(-300.0, 0.0)
                isShiftPressed -> ShellAction.ResizePixels(0.0, -100.0)
                else -> ShellAction.ResizePixels(-100.0, 0.0)
            }
            KeyEvent.KEYCODE_EQUALS -> when {
                isCtrlPressed && isShiftPressed -> ShellAction.ResizePixels(0.0, 300.0)
                isCtrlPressed -> ShellAction.ResizePixels(300.0, 0.0)
                isShiftPressed -> ShellAction.ResizePixels(0.0, 100.0)
                else -> ShellAction.ResizePixels(100.0, 0.0)
            }
            KeyEvent.KEYCODE_S -> when {
                isShiftPressed && !isCtrlPressed -> ShellAction.MoveToScratchpad
                !isShiftPressed && !isCtrlPressed -> ShellAction.ToggleScratchpad
                else -> null
            }
            KeyEvent.KEYCODE_GRAVE -> when {
                isShiftPressed && !isCtrlPressed -> ShellAction.MoveToScratchpad
                !isShiftPressed && !isCtrlPressed -> ShellAction.ToggleQuakeConsole
                else -> null
            }
            KeyEvent.KEYCODE_FORWARD_DEL -> if (isCtrlPressed && !isShiftPressed) ShellAction.CloseAllTiles else null
            KeyEvent.KEYCODE_MOVE_HOME -> when {
                isShiftPressed && !isCtrlPressed -> ShellAction.SaveFocusedWidth
                !isShiftPressed && !isCtrlPressed -> ShellAction.RestoreFocusedWidth
                else -> null
            }
            KeyEvent.KEYCODE_A -> if (!isShiftPressed && !isCtrlPressed) ShellAction.OpenAppGrid else null
            KeyEvent.KEYCODE_COMMA -> if (!isShiftPressed && !isCtrlPressed) ShellAction.OpenSettings else null
            KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER ->
                if (!isShiftPressed && !isCtrlPressed) ShellAction.OpenTerminal else null
            KeyEvent.KEYCODE_T -> when {
                isCtrlPressed -> ShellAction.OpenThemeSwitcher
                !isShiftPressed -> ShellAction.TogglePopout
                else -> null
            }
            KeyEvent.KEYCODE_O -> if (!isShiftPressed) ShellAction.TogglePin else null
            KeyEvent.KEYCODE_L -> if (isCtrlPressed && !isShiftPressed) ShellAction.OpenLockScreen else if (!isCtrlPressed) ShellAction.CycleLayout(backwards = isShiftPressed) else null
            KeyEvent.KEYCODE_J, KeyEvent.KEYCODE_BACKSLASH -> if (!isShiftPressed && !isCtrlPressed) ShellAction.ToggleSplit else null
            KeyEvent.KEYCODE_M -> if (!isCtrlPressed) {
                if (isShiftPressed) ShellAction.UnminimizeLast else ShellAction.MinimizeFocused
            } else null
            KeyEvent.KEYCODE_W -> when {
                isShiftPressed && !isCtrlPressed -> ShellAction.OpenNotes
                !isShiftPressed && !isCtrlPressed -> ShellAction.CloseFocused
                else -> null
            }
            KeyEvent.KEYCODE_Q -> if (!isShiftPressed && !isCtrlPressed) ShellAction.CloseFocused else null
            KeyEvent.KEYCODE_B -> if (isShiftPressed && !isCtrlPressed) ShellAction.OpenBrowser else null
            KeyEvent.KEYCODE_F -> when {
                isCtrlPressed && isShiftPressed -> ShellAction.ToggleMaximized
                isCtrlPressed && !isShiftPressed -> ShellAction.ToggleMonocle
                isShiftPressed && !isCtrlPressed -> ShellAction.OpenFiles
                else -> ShellAction.ToggleFullscreen
            }
            KeyEvent.KEYCODE_G -> if (isShiftPressed && !isCtrlPressed) ShellAction.OpenGameVibes else null
            KeyEvent.KEYCODE_K -> if (!isShiftPressed && !isCtrlPressed) ShellAction.OpenKeybindings else null
            KeyEvent.KEYCODE_P -> if (isShiftPressed && !isCtrlPressed) ShellAction.OpenPluginStore else null
            KeyEvent.KEYCODE_Z -> if (!isShiftPressed && !isCtrlPressed) ShellAction.ToggleMonocle else null
            KeyEvent.KEYCODE_V -> if (isCtrlPressed && !isShiftPressed) ShellAction.OpenClipboard else null
            KeyEvent.KEYCODE_C -> if (isShiftPressed && !isCtrlPressed) ShellAction.OpenCalculator else null
            KeyEvent.KEYCODE_E -> if (isCtrlPressed && !isShiftPressed) ShellAction.OpenEmojiPicker else null
            KeyEvent.KEYCODE_X -> if (isShiftPressed && !isCtrlPressed) ShellAction.ToggleVoiceDictation else null
            else -> null
        }
    }

    fun catalog(leaderMode: LeaderKeyMode = LeaderKeyMode.ALT): List<KeybindingSpec> {
        val g = leaderMode.glyph
        return listOf(
            KeybindingSpec("$g+Space", "Omarchy Menu", "Navigation"),
            KeybindingSpec("$g+Return", "New Terminal", "Apps"),
            KeybindingSpec("$g+1–0", "Switch workspace (1–10)", "Workspaces"),
            KeybindingSpec("$g+⇧+1–0", "Move window to workspace", "Workspaces"),
            KeybindingSpec("$g+⌃+⇧+1–0", "Silently move window to workspace", "Workspaces"),
            KeybindingSpec("$g+Tab / $g+⇧+Tab", "Next / previous workspace", "Workspaces"),
            KeybindingSpec("$g+⌃+Tab", "Former workspace", "Workspaces"),
            KeybindingSpec("$g+Left-Drag", "Grab & rearrange tile (5-zone swap/split)", "Window Manager"),
            KeybindingSpec("$g+Right-Drag", "Grab & smart-resize tile from nearest corner", "Window Manager"),
            KeybindingSpec("$g+← ↓ ↑ →", "Focus window in direction", "Window Manager"),
            KeybindingSpec("$g+⇧+← ↓ ↑ →", "Swap window in direction", "Window Manager"),
            KeybindingSpec("$g+⌃+[⇧]+← ↓ ↑ →", "Resize split or float (fine with ⇧)", "Window Manager"),
            KeybindingSpec("$g+[⇧/⌃]+- / =", "Resize width / height (±100 / ±300 px)", "Window Manager"),
            KeybindingSpec("$g+] / $g+[", "Cycle focus with z-order raise", "Window Manager"),
            KeybindingSpec("$g+S / $g+⇧+S", "Scratchpad toggle / move to scratchpad", "Window Manager"),
            KeybindingSpec("$g+` / $g+⇧+`", "Quake drop-down terminal / send to scratchpad", "Window Manager"),
            KeybindingSpec("$g+Home / $g+⇧+Home", "Restore / save focused window width", "Window Manager"),
            KeybindingSpec("$g+T", "Toggle floating pop-out", "Window Manager"),
            KeybindingSpec("$g+O", "Pin float across workspaces", "Window Manager"),
            KeybindingSpec("$g+L / $g+⇧+L", "Cycle workspace layout", "Window Manager"),
            KeybindingSpec("$g+J / $g+\\", "Toggle BSP split axis", "Window Manager"),
            KeybindingSpec("$g+M / $g+⇧+M", "Minimize / restore window", "Window Manager"),
            KeybindingSpec("$g+F / $g+⌃+F / $g+⌃+⇧+F", "Fullscreen / monocle / maximize", "Window Manager"),
            KeybindingSpec("$g+W / ⌃+$g+⌦", "Close focused / close all windows", "Window Manager"),
            KeybindingSpec("$g+⌃+T", "Theme switcher", "Appearance"),
            KeybindingSpec("$g+,", "Settings & Hosts", "Setup"),
            KeybindingSpec("$g+⇧+B", "New Browser", "Apps"),
            KeybindingSpec("$g+⇧+F", "New Files (Folio)", "Apps"),
            KeybindingSpec("$g+⇧+W", "New Notes", "Apps"),
            KeybindingSpec("$g+⇧+G", "Game Vibes", "Apps"),
            KeybindingSpec("$g+⌃+V", "Clipboard history", "System"),
            KeybindingSpec("$g+⌃+E", "Emoji picker", "System"),
            KeybindingSpec("$g+⇧+X", "Voice dictation", "Input"),
            KeybindingSpec("$g+⇧+C", "Calculator", "Apps"),
            KeybindingSpec("$g+K", "Keybindings", "Learn"),
        )
    }
}
