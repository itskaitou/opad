package org.omarchypad.shell.wing

import android.os.SystemClock
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import org.omarchypad.shell.LoadedTheme
import uniffi.opad_core.WingArrangement
import uniffi.opad_core.WingControlEvent
import uniffi.opad_core.WingCursorTracker
import uniffi.opad_core.WingDeskLayout
import uniffi.opad_core.WingDisplayRect
import uniffi.opad_core.WingEdgeCrossing
import uniffi.opad_core.WingMsgType
import uniffi.opad_core.WmDividerInfo
import uniffi.opad_core.WmRect
import uniffi.opad_core.WmTilePlacement
import kotlin.math.abs

/**
 * Maps canonical Linux `evdev` keycodes (from `OGC1` UDP `MSG_KEY`) to Android `KeyEvent.KEYCODE_*`.
 */
object WingEvdevAndroidMap {
    private val map: Map<Int, Int> = mapOf(
        1 to KeyEvent.KEYCODE_ESCAPE,
        2 to KeyEvent.KEYCODE_1,
        3 to KeyEvent.KEYCODE_2,
        4 to KeyEvent.KEYCODE_3,
        5 to KeyEvent.KEYCODE_4,
        6 to KeyEvent.KEYCODE_5,
        7 to KeyEvent.KEYCODE_6,
        8 to KeyEvent.KEYCODE_7,
        9 to KeyEvent.KEYCODE_8,
        10 to KeyEvent.KEYCODE_9,
        11 to KeyEvent.KEYCODE_0,
        12 to KeyEvent.KEYCODE_MINUS,
        13 to KeyEvent.KEYCODE_EQUALS,
        14 to KeyEvent.KEYCODE_DEL,
        15 to KeyEvent.KEYCODE_TAB,
        16 to KeyEvent.KEYCODE_Q,
        17 to KeyEvent.KEYCODE_W,
        18 to KeyEvent.KEYCODE_E,
        19 to KeyEvent.KEYCODE_R,
        20 to KeyEvent.KEYCODE_T,
        21 to KeyEvent.KEYCODE_Y,
        22 to KeyEvent.KEYCODE_U,
        23 to KeyEvent.KEYCODE_I,
        24 to KeyEvent.KEYCODE_O,
        25 to KeyEvent.KEYCODE_P,
        26 to KeyEvent.KEYCODE_LEFT_BRACKET,
        27 to KeyEvent.KEYCODE_RIGHT_BRACKET,
        28 to KeyEvent.KEYCODE_ENTER,
        29 to KeyEvent.KEYCODE_CTRL_LEFT,
        30 to KeyEvent.KEYCODE_A,
        31 to KeyEvent.KEYCODE_S,
        32 to KeyEvent.KEYCODE_D,
        33 to KeyEvent.KEYCODE_F,
        34 to KeyEvent.KEYCODE_G,
        35 to KeyEvent.KEYCODE_H,
        36 to KeyEvent.KEYCODE_J,
        37 to KeyEvent.KEYCODE_K,
        38 to KeyEvent.KEYCODE_L,
        39 to KeyEvent.KEYCODE_SEMICOLON,
        40 to KeyEvent.KEYCODE_APOSTROPHE,
        41 to KeyEvent.KEYCODE_GRAVE,
        42 to KeyEvent.KEYCODE_SHIFT_LEFT,
        43 to KeyEvent.KEYCODE_BACKSLASH,
        44 to KeyEvent.KEYCODE_Z,
        45 to KeyEvent.KEYCODE_X,
        46 to KeyEvent.KEYCODE_C,
        47 to KeyEvent.KEYCODE_V,
        48 to KeyEvent.KEYCODE_B,
        49 to KeyEvent.KEYCODE_N,
        50 to KeyEvent.KEYCODE_M,
        51 to KeyEvent.KEYCODE_COMMA,
        52 to KeyEvent.KEYCODE_PERIOD,
        53 to KeyEvent.KEYCODE_SLASH,
        54 to KeyEvent.KEYCODE_SHIFT_RIGHT,
        56 to KeyEvent.KEYCODE_ALT_LEFT,
        57 to KeyEvent.KEYCODE_SPACE,
        58 to KeyEvent.KEYCODE_CAPS_LOCK,
        59 to KeyEvent.KEYCODE_F1,
        60 to KeyEvent.KEYCODE_F2,
        61 to KeyEvent.KEYCODE_F3,
        62 to KeyEvent.KEYCODE_F4,
        63 to KeyEvent.KEYCODE_F5,
        64 to KeyEvent.KEYCODE_F6,
        65 to KeyEvent.KEYCODE_F7,
        66 to KeyEvent.KEYCODE_F8,
        67 to KeyEvent.KEYCODE_F9,
        68 to KeyEvent.KEYCODE_F10,
        87 to KeyEvent.KEYCODE_F11,
        88 to KeyEvent.KEYCODE_F12,
        96 to KeyEvent.KEYCODE_NUMPAD_ENTER,
        97 to KeyEvent.KEYCODE_CTRL_RIGHT,
        100 to KeyEvent.KEYCODE_ALT_RIGHT,
        102 to KeyEvent.KEYCODE_MOVE_HOME,
        103 to KeyEvent.KEYCODE_DPAD_UP,
        104 to KeyEvent.KEYCODE_PAGE_UP,
        105 to KeyEvent.KEYCODE_DPAD_LEFT,
        106 to KeyEvent.KEYCODE_DPAD_RIGHT,
        107 to KeyEvent.KEYCODE_MOVE_END,
        108 to KeyEvent.KEYCODE_DPAD_DOWN,
        109 to KeyEvent.KEYCODE_PAGE_DOWN,
        111 to KeyEvent.KEYCODE_FORWARD_DEL,
        125 to KeyEvent.KEYCODE_META_LEFT,
        126 to KeyEvent.KEYCODE_META_RIGHT,
    )

    fun toAndroidKeyCode(evdevCode: Int): Int? = map[evdevCode]
}

/**
 * Converts canonical OGC1 depressed modifier bitmask (`0x01` Shift, `0x04` Ctrl, `0x08` Alt, `0x40` Meta)
 * into an Android `KeyEvent.META_*` mask.
 */
fun wingDepressedToAndroidMeta(depressedMask: Int): Int {
    var meta = 0
    if ((depressedMask and 0x01) != 0) meta = meta or KeyEvent.META_SHIFT_ON or KeyEvent.META_SHIFT_LEFT_ON
    if ((depressedMask and 0x04) != 0) meta = meta or KeyEvent.META_CTRL_ON or KeyEvent.META_CTRL_LEFT_ON
    if ((depressedMask and 0x08) != 0) meta = meta or KeyEvent.META_ALT_ON or KeyEvent.META_ALT_LEFT_ON
    if ((depressedMask and 0x40) != 0) meta = meta or KeyEvent.META_META_ON or KeyEvent.META_META_LEFT_ON
    return meta
}

/**
 * Dynamic Wing cursor shapes matching `#contract` `cursor_shape` wire values and desktop hit-test zones.
 */
enum class WingCursorShape(val wireName: String) {
    ARROW("arrow"),
    IBEAM("ibeam"),
    POINTER("pointer"),
    RESIZE_EW("resize_ew"),
    RESIZE_NS("resize_ns");

    companion object {
        fun fromWire(raw: String?): WingCursorShape = when (raw?.trim()?.lowercase()) {
            "ibeam", "text", "xterm" -> IBEAM
            "pointer", "hand", "link" -> POINTER
            "resize_ew", "ew-resize", "col-resize", "horizontal" -> RESIZE_EW
            "resize_ns", "ns-resize", "row-resize", "vertical" -> RESIZE_NS
            else -> ARROW
        }
    }
}

/**
 * Pure context-aware cursor shape resolver for the secondary Wing desktop canvas.
 */
object WingCursorShapeResolver {
    fun resolve(
        xDp: Double,
        yDp: Double,
        placements: List<WmTilePlacement>,
        dividers: List<WmDividerInfo>,
        stageArea: WmRect,
        barHeightDp: Double = 40.0,
        barHidden: Boolean = false,
        modalOpen: Boolean = false,
    ): WingCursorShape {
        if (modalOpen) return WingCursorShape.POINTER

        // 1. Waybar strip -> interactive pointer
        if (!barHidden && yDp >= 0.0 && yDp <= barHeightDp) {
            return WingCursorShape.POINTER
        }

        // 2. Tiled split dividers -> resize_ew / resize_ns
        val dividerPad = 7.0
        for (div in dividers) {
            val r = div.bounds
            if (xDp >= r.x - dividerPad &&
                xDp <= r.x + r.w + dividerPad &&
                yDp >= r.y - dividerPad &&
                yDp <= r.y + r.h + dividerPad
            ) {
                return if (div.isColumns) WingCursorShape.RESIZE_EW else WingCursorShape.RESIZE_NS
            }
        }

        // 3. Topmost visible tile (floating borders, chrome, and content type)
        val visible = placements.filter { !it.hidden && !it.minimized }.sortedBy { it.zIndex }
        val hit = visible.lastOrNull { p ->
            val topY = if (p.floatingChrome) (p.rect.y - 30.0).coerceAtLeast(0.0) else p.rect.y
            xDp >= p.rect.x - 6.0 &&
                xDp <= p.rect.x + p.rect.w + 6.0 &&
                yDp >= topY - 6.0 &&
                yDp <= p.rect.y + p.rect.h + 6.0
        }
        if (hit != null) {
            val borderPad = 6.0
            val nearLeftOrRight = abs(xDp - hit.rect.x) <= borderPad ||
                abs(xDp - (hit.rect.x + hit.rect.w)) <= borderPad
            val nearTopOrBottom = abs(yDp - hit.rect.y) <= borderPad ||
                abs(yDp - (hit.rect.y + hit.rect.h)) <= borderPad
            if (hit.floatingChrome && nearLeftOrRight && !nearTopOrBottom) {
                return WingCursorShape.RESIZE_EW
            }
            if (hit.floatingChrome && nearTopOrBottom && !nearLeftOrRight) {
                return WingCursorShape.RESIZE_NS
            }
            if (hit.floatingChrome && yDp < hit.rect.y) {
                return WingCursorShape.POINTER
            }
            return when (hit.kind) {
                "terminal", "notes" -> WingCursorShape.IBEAM
                "web" -> {
                    val isWebApp = !hit.title.equals("Browser", ignoreCase = true) && !hit.address.isNullOrBlank()
                    val chromeH = 36.0
                    if (!isWebApp && yDp <= hit.rect.y + chromeH) {
                        val relX = xDp - hit.rect.x
                        if (relX in 94.0..(hit.rect.w - 118.0)) {
                            WingCursorShape.IBEAM
                        } else {
                            WingCursorShape.POINTER
                        }
                    } else {
                        WingCursorShape.POINTER
                    }
                }
                "calculator", "files" -> WingCursorShape.POINTER
                else -> WingCursorShape.ARROW
            }
        }

        // 4. Dock hot-zone at bottom of stage -> pointer
        if (yDp >= stageArea.y + stageArea.h - 46.0) {
            return WingCursorShape.POINTER
        }

        return WingCursorShape.ARROW
    }
}

/**
 * Pure Wing key dispatch helper matching `MainActivity.dispatchKeyEvent`:
 * resolves `HardwareKeyRouter` shortcuts FIRST (waking live Wing workspace when opening Search/Apps/Tiles),
 * and forwards all non-shortcut keys (typing, arrows, Enter, Backspace) directly to the focused view.
 */
object WingForwardedKeyDispatcher {
    fun dispatch(
        androidKeyCode: Int,
        pressed: Boolean,
        metaState: Int,
        leaderMode: org.omarchypad.shell.LeaderKeyMode = org.omarchypad.shell.LeaderKeyMode.ALT,
        overlayOpen: Boolean = false,
        onAction: (org.omarchypad.shell.ShellAction) -> Unit,
        onWakeIdleWorkspace: () -> Unit,
        onFallbackKey: (androidKeyCode: Int, pressed: Boolean, metaState: Int) -> Unit,
    ): Boolean {
        if (pressed) {
            val isAlt = (metaState and KeyEvent.META_ALT_ON) != 0
            val isMeta = (metaState and KeyEvent.META_META_ON) != 0
            val isShift = (metaState and KeyEvent.META_SHIFT_ON) != 0
            val isCtrl = (metaState and KeyEvent.META_CTRL_ON) != 0
            val isRightAlt = (metaState and KeyEvent.META_ALT_RIGHT_ON) != 0
            val action = org.omarchypad.shell.HardwareKeyRouter.resolve(
                keyCode = androidKeyCode,
                isMetaPressed = isMeta,
                isAltPressed = isAlt,
                isShiftPressed = isShift,
                isCtrlPressed = isCtrl,
                leaderMode = leaderMode,
                overlayOpen = overlayOpen,
                isRightAltPressed = isRightAlt,
                fromWing = true,
            )
            if (action != null) {
                onWakeIdleWorkspace()
                onAction(action)
                return true
            }
        }
        onFallbackKey(androidKeyCode, pressed, metaState)
        return false
    }
}

/**
 * Pure sink interface for native Android MotionEvent / KeyEvent injection (also mockable in JVM tests).
 */
interface WingNativeInputSink {
    fun dispatchHover(x: Float, y: Float)
    fun dispatchButton(x: Float, y: Float, button: Int, pressed: Boolean)
    fun dispatchMove(x: Float, y: Float, buttonMask: Int)
    fun dispatchScroll(x: Float, y: Float, dx: Float, dy: Float)
    fun dispatchKey(androidKeyCode: Int, pressed: Boolean, metaState: Int)
    fun dispatchModifiers(metaState: Int) {}
}

/**
 * Dispatches real Android [MotionEvent] and [KeyEvent] directly into the Activity's root [View]
 * (zero Accessibility Service, zero root required — works natively inside Compose, WebView, and xterm.js).
 */
class AndroidViewInputSink(
    private val viewProvider: () -> View?,
    private val keyDispatcher: (KeyEvent) -> Boolean,
) : WingNativeInputSink {
    private var activeDownTimeMs: Long = 0L
    private var activeMetaState: Int = 0
    private var activeButtonState: Int = 0

    override fun dispatchModifiers(metaState: Int) {
        activeMetaState = metaState
    }

    private fun obtainMouseEvent(
        downTime: Long,
        eventTime: Long,
        action: Int,
        x: Float,
        y: Float,
        buttonState: Int,
    ): MotionEvent {
        val props = arrayOf(
            MotionEvent.PointerProperties().apply {
                id = 0
                toolType = MotionEvent.TOOL_TYPE_MOUSE
            },
        )
        val coords = arrayOf(
            MotionEvent.PointerCoords().apply {
                this.x = x
                this.y = y
                pressure = if (buttonState != 0 || action == MotionEvent.ACTION_DOWN) 1f else 0f
                size = 1f
            },
        )
        return MotionEvent.obtain(
            downTime,
            eventTime,
            action,
            1,
            props,
            coords,
            activeMetaState,
            buttonState,
            1f,
            1f,
            0,
            0,
            InputDevice.SOURCE_MOUSE,
            0,
        )
    }

    override fun dispatchHover(x: Float, y: Float) {
        val view = viewProvider() ?: return
        val now = SystemClock.uptimeMillis()
        val ev = obtainMouseEvent(now, now, MotionEvent.ACTION_HOVER_MOVE, x, y, activeButtonState)
        runCatching { view.dispatchGenericMotionEvent(ev) }
        ev.recycle()
    }

    override fun dispatchButton(x: Float, y: Float, button: Int, pressed: Boolean) {
        val view = viewProvider() ?: return
        val now = SystemClock.uptimeMillis()
        val buttonBit = when (button) {
            272 -> MotionEvent.BUTTON_PRIMARY
            273 -> MotionEvent.BUTTON_SECONDARY
            274 -> MotionEvent.BUTTON_TERTIARY
            else -> MotionEvent.BUTTON_PRIMARY
        }
        val prevButtons = activeButtonState
        if (pressed) {
            if (prevButtons == 0) activeDownTimeMs = now
            activeButtonState = activeButtonState or buttonBit
        } else {
            activeButtonState = activeButtonState and buttonBit.inv()
        }
        val downTime = if (activeDownTimeMs > 0L) activeDownTimeMs else now
        val action = if (pressed) MotionEvent.ACTION_DOWN else MotionEvent.ACTION_UP
        val eventButtons = if (pressed) activeButtonState else (activeButtonState or buttonBit)
        val ev = obtainMouseEvent(downTime, now, action, x, y, eventButtons)
        runCatching { view.dispatchTouchEvent(ev) }
        ev.recycle()
        if (activeButtonState == 0) {
            activeDownTimeMs = 0L
        }
    }

    override fun dispatchMove(x: Float, y: Float, buttonMask: Int) {
        val view = viewProvider() ?: return
        val now = SystemClock.uptimeMillis()
        val effectiveButtons = if (buttonMask != 0) buttonMask else activeButtonState
        if (effectiveButtons != 0 && activeDownTimeMs > 0L) {
            val ev = obtainMouseEvent(activeDownTimeMs, now, MotionEvent.ACTION_MOVE, x, y, effectiveButtons)
            runCatching { view.dispatchTouchEvent(ev) }
            ev.recycle()
        } else {
            dispatchHover(x, y)
        }
    }

    override fun dispatchScroll(x: Float, y: Float, dx: Float, dy: Float) {
        val view = viewProvider() ?: return
        val now = SystemClock.uptimeMillis()
        val props = arrayOf(
            MotionEvent.PointerProperties().apply {
                id = 0
                toolType = MotionEvent.TOOL_TYPE_MOUSE
            },
        )
        val coords = arrayOf(
            MotionEvent.PointerCoords().apply {
                this.x = x
                this.y = y
                setAxisValue(MotionEvent.AXIS_HSCROLL, dx)
                setAxisValue(MotionEvent.AXIS_VSCROLL, dy)
            },
        )
        val ev = MotionEvent.obtain(
            now,
            now,
            MotionEvent.ACTION_SCROLL,
            1,
            props,
            coords,
            0,
            0,
            1f,
            1f,
            0,
            0,
            InputDevice.SOURCE_MOUSE,
            0,
        )
        runCatching { view.dispatchGenericMotionEvent(ev) }
        ev.recycle()
    }

    override fun dispatchKey(androidKeyCode: Int, pressed: Boolean, metaState: Int) {
        activeMetaState = metaState
        val now = SystemClock.uptimeMillis()
        val action = if (pressed) KeyEvent.ACTION_DOWN else KeyEvent.ACTION_UP
        val ev = KeyEvent(now, now, action, androidKeyCode, 0, metaState)
        runCatching { keyDispatcher(ev) }
    }
}

/**
 * Observable 120 Hz Wing pointer & input state backed by Rust [WingCursorTracker].
 * Guarantees zero stuck buttons or keys on `MSG_LEAVE`, `MSG_RELEASE_ALL`, or disconnect.
 */
@Stable
class WingInputBridge(
    initialLayout: WingDeskLayout,
    private val sink: WingNativeInputSink? = null,
    private val onSlideBackToHost: ((WingEdgeCrossing) -> Unit)? = null,
    private val onRemotePointerMove: ((xPx: Float, yPx: Float, buttonMask: Int) -> Unit)? = null,
    private val onRemoteButtonRelease: ((cancelled: Boolean) -> Unit)? = null,
) {
    private val tracker = WingCursorTracker(initialLayout)
    private var currentLayout: WingDeskLayout = initialLayout

    var cursorVisible by mutableStateOf(false)
        private set
    var cursorX by mutableFloatStateOf((initialLayout.wingDisplay.width / 2.0).toFloat())
        private set
    var cursorY by mutableFloatStateOf((initialLayout.wingDisplay.height / 2.0).toFloat())
        private set
    var activeButtonMask by mutableIntStateOf(0)
        private set
    var cursorShape by mutableStateOf(WingCursorShape.ARROW)
        private set
    private var remoteCursorShapeOverride: WingCursorShape? = null
    private var localContextShape: WingCursorShape = WingCursorShape.ARROW

    fun setRemoteCursorShape(shape: WingCursorShape?) {
        remoteCursorShapeOverride = shape
        cursorShape = shape ?: localContextShape
    }

    fun updateLocalCursorShape(shape: WingCursorShape) {
        localContextShape = shape
        if (remoteCursorShapeOverride == null) {
            cursorShape = shape
        }
    }

    private val heldButtons = LinkedHashSet<Int>()
    private val heldKeys = LinkedHashSet<Int>()
    private var activeMetaState: Int = 0
    val currentMetaState: Int get() = activeMetaState

    fun updateLayout(layout: WingDeskLayout) {
        currentLayout = layout
        tracker.updateLayout(layout)
        val pos = tracker.currentPosition()
        cursorX = pos.x.toFloat()
        cursorY = pos.y.toFloat()
    }

    fun updateWingDisplaySize(widthPx: Double, heightPx: Double, scale: Double) {
        if (widthPx < 1.0 || heightPx < 1.0) return
        val next = WingDeskLayout(
            hostDisplay = currentLayout.hostDisplay,
            wingDisplay = WingDisplayRect(
                name = currentLayout.wingDisplay.name,
                width = widthPx,
                height = heightPx,
                scale = scale.coerceAtLeast(0.5),
            ),
            arrangement = currentLayout.arrangement,
            verticalOffset = currentLayout.verticalOffset,
        )
        updateLayout(next)
    }

    fun updateArrangement(arrangement: WingArrangement, verticalOffset: Double) {
        val next = WingDeskLayout(
            hostDisplay = currentLayout.hostDisplay,
            wingDisplay = currentLayout.wingDisplay,
            arrangement = arrangement,
            verticalOffset = verticalOffset.coerceIn(-1.0, 1.0),
        )
        updateLayout(next)
    }

    fun handleEvent(event: WingControlEvent) {
        when (event.msgType) {
            WingMsgType.ENTER -> {
                val p = tracker.enterWing(event.pos.toDouble())
                cursorX = p.x.toFloat()
                cursorY = p.y.toFloat()
                cursorVisible = true
                sink?.dispatchHover(cursorX, cursorY)
            }
            WingMsgType.LEAVE -> {
                releaseAll()
            }
            WingMsgType.POINTER_REL -> {
                if (!cursorVisible) {
                    cursorVisible = true
                }
                val step = tracker.stepRemoteCursor(event.dx.toDouble(), event.dy.toDouble())
                cursorX = step.x.toFloat()
                cursorY = step.y.toFloat()
                val crossing = step.crossing
                if (crossing != null) {
                    onRemoteButtonRelease?.invoke(true)
                    releaseAll()
                    onSlideBackToHost?.invoke(crossing)
                } else {
                    onRemotePointerMove?.invoke(cursorX, cursorY, activeButtonMask)
                    sink?.dispatchMove(cursorX, cursorY, activeButtonMask)
                }
            }
            WingMsgType.POINTER_ABS -> {
                val widthPx = currentLayout.wingDisplay.width.coerceAtLeast(1.0)
                val heightPx = currentLayout.wingDisplay.height.coerceAtLeast(1.0)
                val maxX = (widthPx - 1.0).coerceAtLeast(0.0)
                val maxY = (heightPx - 1.0).coerceAtLeast(0.0)
                cursorX = (event.nx.toDouble().coerceIn(0.0, 1.0) * widthPx).coerceIn(0.0, maxX).toFloat()
                cursorY = (event.ny.toDouble().coerceIn(0.0, 1.0) * heightPx).coerceIn(0.0, maxY).toFloat()
                cursorVisible = true
                onRemotePointerMove?.invoke(cursorX, cursorY, activeButtonMask)
                sink?.dispatchMove(cursorX, cursorY, activeButtonMask)
            }
            WingMsgType.BUTTON -> {
                val btn = event.button.toInt()
                val pressed = event.state.toInt() != 0
                if (pressed) {
                    heldButtons.add(btn)
                } else {
                    heldButtons.remove(btn)
                }
                recomputeButtonMask()
                if (!pressed && btn == 272) {
                    onRemoteButtonRelease?.invoke(false)
                }
                sink?.dispatchButton(cursorX, cursorY, btn, pressed)
            }
            WingMsgType.SCROLL -> {
                sink?.dispatchScroll(cursorX, cursorY, event.dx, event.dy)
            }
            WingMsgType.KEY -> {
                val evdev = event.keycode.toInt()
                val pressed = event.state.toInt() != 0
                val androidCode = WingEvdevAndroidMap.toAndroidKeyCode(evdev) ?: return
                // Atomic OGC1 7-byte MSG_KEY modifiers: apply before synthesizing KeyEvent
                // so UDP drop/reordering never strips Super/Alt/Ctrl/Shift off shortcuts.
                val packetModMask = if (event.depressed != 0u) {
                    event.depressed.toInt()
                } else {
                    event.modifiers.toInt()
                }
                if (packetModMask != 0) {
                    activeMetaState = wingDepressedToAndroidMeta(packetModMask)
                    sink?.dispatchModifiers(activeMetaState)
                }
                updateModifierMeta(androidCode, pressed)
                if (pressed) {
                    heldKeys.add(androidCode)
                } else {
                    heldKeys.remove(androidCode)
                }
                sink?.dispatchKey(androidCode, pressed, activeMetaState)
            }
            WingMsgType.MODIFIERS -> {
                activeMetaState = wingDepressedToAndroidMeta(event.depressed.toInt())
                sink?.dispatchModifiers(activeMetaState)
            }
            WingMsgType.RELEASE_ALL -> {
                onRemoteButtonRelease?.invoke(true)
                releaseAll()
            }
            WingMsgType.HELLO, WingMsgType.PING, WingMsgType.PONG -> Unit
        }
    }

    /**
     * Releases every held button and key cleanly and hides the software pointer.
     * Guarantees zero stuck input states on escape, unplug, or watchdog timeout.
     */
    fun releaseAll() {
        for (btn in heldButtons.toList()) {
            sink?.dispatchButton(cursorX, cursorY, btn, false)
        }
        heldButtons.clear()
        activeButtonMask = 0

        for (kc in heldKeys.toList()) {
            sink?.dispatchKey(kc, false, 0)
        }
        heldKeys.clear()
        activeMetaState = 0
        sink?.dispatchModifiers(0)
        remoteCursorShapeOverride = null
        localContextShape = WingCursorShape.ARROW
        cursorShape = WingCursorShape.ARROW
        cursorVisible = false
    }

    fun heldButtonCount(): Int = heldButtons.size
    fun heldKeyCount(): Int = heldKeys.size

    private fun recomputeButtonMask() {
        var mask = 0
        if (heldButtons.contains(272)) mask = mask or MotionEvent.BUTTON_PRIMARY
        if (heldButtons.contains(273)) mask = mask or MotionEvent.BUTTON_SECONDARY
        if (heldButtons.contains(274)) mask = mask or MotionEvent.BUTTON_TERTIARY
        activeButtonMask = mask
    }

    private fun updateModifierMeta(androidKeyCode: Int, pressed: Boolean) {
        val bit = when (androidKeyCode) {
            KeyEvent.KEYCODE_SHIFT_LEFT -> KeyEvent.META_SHIFT_ON or KeyEvent.META_SHIFT_LEFT_ON
            KeyEvent.KEYCODE_SHIFT_RIGHT -> KeyEvent.META_SHIFT_ON or KeyEvent.META_SHIFT_RIGHT_ON
            KeyEvent.KEYCODE_CTRL_LEFT -> KeyEvent.META_CTRL_ON or KeyEvent.META_CTRL_LEFT_ON
            KeyEvent.KEYCODE_CTRL_RIGHT -> KeyEvent.META_CTRL_ON or KeyEvent.META_CTRL_RIGHT_ON
            KeyEvent.KEYCODE_ALT_LEFT -> KeyEvent.META_ALT_ON or KeyEvent.META_ALT_LEFT_ON
            KeyEvent.KEYCODE_ALT_RIGHT -> KeyEvent.META_ALT_ON or KeyEvent.META_ALT_RIGHT_ON
            KeyEvent.KEYCODE_META_LEFT -> KeyEvent.META_META_ON or KeyEvent.META_META_LEFT_ON
            KeyEvent.KEYCODE_META_RIGHT -> KeyEvent.META_META_ON or KeyEvent.META_META_RIGHT_ON
            else -> 0
        }
        if (bit != 0) {
            activeMetaState = if (pressed) activeMetaState or bit else activeMetaState and bit.inv()
            sink?.dispatchModifiers(activeMetaState)
        }
    }
}

/**
 * 120 Hz native Compose vector cursor overlay with dynamic context-aware cursor shapes
 * (`arrow`, `ibeam`, `pointer`, `resize_ew`, `resize_ns`), zero animation lag, and
 * non-blocking rendering (`pointerInput` untouched).
 */
@Composable
fun WingCursorOverlay(
    inputBridge: WingInputBridge,
    modifier: Modifier = Modifier,
) {
    if (!inputBridge.cursorVisible) return
    val x = inputBridge.cursorX
    val y = inputBridge.cursorY
    val shape = inputBridge.cursorShape

    Canvas(
        modifier = modifier
            .fillMaxSize()
            .testTag("wing_cursor_overlay"),
    ) {
        val s = (density * 1.15f).coerceAtLeast(1.25f)
        translate(left = x, top = y) {
            when (shape) {
                WingCursorShape.ARROW -> {
                    val arrow = Path().apply {
                        moveTo(1f * s, 1f * s)
                        lineTo(1f * s, 18f * s)
                        lineTo(5.6f * s, 13.7f * s)
                        lineTo(8.6f * s, 20f * s)
                        lineTo(11.2f * s, 18.8f * s)
                        lineTo(8.2f * s, 12.6f * s)
                        lineTo(14f * s, 12.6f * s)
                        close()
                    }
                    translate(left = 0.8f * s, top = 1.0f * s) {
                        drawPath(path = arrow, color = Color(0x66000000))
                    }
                    drawPath(path = arrow, color = Color.White)
                    drawPath(
                        path = arrow,
                        color = Color.Black,
                        style = Stroke(width = 1.2f * s, join = StrokeJoin.Round),
                    )
                }

                WingCursorShape.IBEAM -> {
                    val halfH = 9.5f * s
                    val serifW = 3.5f * s
                    val ibeam = Path().apply {
                        moveTo(-serifW, -halfH)
                        lineTo(serifW, -halfH)
                        moveTo(0f, -halfH)
                        lineTo(0f, halfH)
                        moveTo(-serifW, halfH)
                        lineTo(serifW, halfH)
                    }
                    translate(left = 0.7f * s, top = 0.9f * s) {
                        drawPath(
                            path = ibeam,
                            color = Color(0x55000000),
                            style = Stroke(width = 3.4f * s, cap = StrokeCap.Round, join = StrokeJoin.Round),
                        )
                    }
                    drawPath(
                        path = ibeam,
                        color = Color.Black,
                        style = Stroke(width = 3.0f * s, cap = StrokeCap.Round, join = StrokeJoin.Round),
                    )
                    drawPath(
                        path = ibeam,
                        color = Color.White,
                        style = Stroke(width = 1.4f * s, cap = StrokeCap.Round, join = StrokeJoin.Round),
                    )
                }

                WingCursorShape.POINTER -> {
                    // Crisp pointing hand with hotspot near index fingertip (0, 0)
                    val hand = Path().apply {
                        moveTo(0f, 0f)
                        lineTo(2.4f * s, 0f)
                        lineTo(2.4f * s, 7.2f * s)
                        lineTo(5.2f * s, 6.4f * s)
                        lineTo(8.0f * s, 7.2f * s)
                        lineTo(10.6f * s, 8.2f * s)
                        lineTo(10.6f * s, 14.5f * s)
                        lineTo(8.4f * s, 18.6f * s)
                        lineTo(1.2f * s, 18.6f * s)
                        lineTo(-2.6f * s, 13.0f * s)
                        lineTo(-3.4f * s, 10.6f * s)
                        lineTo(-1.4f * s, 9.6f * s)
                        lineTo(0f, 11.4f * s)
                        close()
                    }
                    translate(left = 0.8f * s, top = 1.0f * s) {
                        drawPath(path = hand, color = Color(0x66000000))
                    }
                    drawPath(path = hand, color = Color.White)
                    drawPath(
                        path = hand,
                        color = Color.Black,
                        style = Stroke(width = 1.2f * s, join = StrokeJoin.Round),
                    )
                }

                WingCursorShape.RESIZE_EW -> {
                    val resize = Path().apply {
                        moveTo(-10f * s, 0f)
                        lineTo(-5.2f * s, -4.4f * s)
                        lineTo(-5.2f * s, -1.6f * s)
                        lineTo(5.2f * s, -1.6f * s)
                        lineTo(5.2f * s, -4.4f * s)
                        lineTo(10f * s, 0f)
                        lineTo(5.2f * s, 4.4f * s)
                        lineTo(5.2f * s, 1.6f * s)
                        lineTo(-5.2f * s, 1.6f * s)
                        lineTo(-5.2f * s, 4.4f * s)
                        close()
                    }
                    translate(left = 0.7f * s, top = 0.9f * s) {
                        drawPath(path = resize, color = Color(0x66000000))
                    }
                    drawPath(path = resize, color = Color.White)
                    drawPath(
                        path = resize,
                        color = Color.Black,
                        style = Stroke(width = 1.2f * s, join = StrokeJoin.Round),
                    )
                }

                WingCursorShape.RESIZE_NS -> {
                    val resize = Path().apply {
                        moveTo(0f, -10f * s)
                        lineTo(4.4f * s, -5.2f * s)
                        lineTo(1.6f * s, -5.2f * s)
                        lineTo(1.6f * s, 5.2f * s)
                        lineTo(4.4f * s, 5.2f * s)
                        lineTo(0f, 10f * s)
                        lineTo(-4.4f * s, 5.2f * s)
                        lineTo(-1.6f * s, 5.2f * s)
                        lineTo(-1.6f * s, -5.2f * s)
                        lineTo(-4.4f * s, -5.2f * s)
                        close()
                    }
                    translate(left = 0.7f * s, top = 0.9f * s) {
                        drawPath(path = resize, color = Color(0x66000000))
                    }
                    drawPath(path = resize, color = Color.White)
                    drawPath(
                        path = resize,
                        color = Color.Black,
                        style = Stroke(width = 1.2f * s, join = StrokeJoin.Round),
                    )
                }
            }
        }
    }
}

/**
 * Clean bottom-centered pill toast from Fable's approved mockup (`Cursor returned to iPad · link lost`).
 */
@Composable
fun WingToastOverlay(
    title: String?,
    detail: String?,
    theme: LoadedTheme,
    fontFamily: FontFamily,
    modifier: Modifier = Modifier,
) {
    AnimatedVisibility(
        visible = !title.isNullOrBlank(),
        enter = fadeIn(),
        exit = fadeOut(),
        modifier = modifier.padding(bottom = 18.dp),
    ) {
        Row(
            modifier = Modifier
                .testTag("wing_toast")
                .background(theme.surface, RoundedCornerShape(999.dp))
                .border(1.dp, theme.muted, RoundedCornerShape(999.dp))
                .padding(horizontal = 16.dp, vertical = 10.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(
                modifier = Modifier
                    .size(7.dp)
                    .background(theme.warn, CircleShape),
            )
            Text(
                text = title.orEmpty(),
                color = theme.fg,
                fontFamily = fontFamily,
                fontSize = 12.sp,
                fontWeight = FontWeight.Medium,
            )
            if (!detail.isNullOrBlank()) {
                Text(
                    text = detail,
                    color = theme.fgMuted,
                    fontFamily = fontFamily,
                    fontSize = 11.sp,
                )
            }
        }
    }
}
