package org.omarchypad.shell.wing

import android.view.KeyEvent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.omarchypad.shell.AppearanceSyncMapper
import org.omarchypad.shell.BarPanelKind
import org.omarchypad.shell.CloseFocusedOutcome
import org.omarchypad.shell.HardwareKeyRouter
import org.omarchypad.shell.LeaderKeyMode
import org.omarchypad.shell.ScreensaverEffect
import org.omarchypad.shell.ScreensaverIdlePolicy
import org.omarchypad.shell.ShellAction
import org.omarchypad.shell.ShellCloseFocusedPolicy
import org.omarchypad.shell.ShellModal
import org.omarchypad.shell.SshTarget
import org.omarchypad.shell.TerminalMode
import uniffi.opad_core.BarBackgroundMode
import uniffi.opad_core.WingArrangement
import uniffi.opad_core.WingControlEvent
import uniffi.opad_core.WingDeskLayout
import uniffi.opad_core.WingDisplayRect
import uniffi.opad_core.WingMsgType
import uniffi.opad_core.WingPanePayload
import uniffi.opad_core.WingTerminalMode
import uniffi.opad_core.WmDividerInfo
import uniffi.opad_core.WmEngine
import uniffi.opad_core.WmRect
import uniffi.opad_core.WmTilePlacement
import uniffi.opad_core.coreVersion

class WingContinuityTest {

    private fun nativeCoreAvailable(): Boolean =
        runCatching { coreVersion() == "0.2.0" }.getOrDefault(false)

    private fun testLayout(
        widthPx: Double = 2000.0,
        heightPx: Double = 1600.0,
    ) = WingDeskLayout(
        hostDisplay = WingDisplayRect("Primary Host", 1366.0, 1024.0, 2.0),
        wingDisplay = WingDisplayRect("Secondary Wing", widthPx, heightPx, 2.0),
        arrangement = WingArrangement.WING_ON_RIGHT,
        verticalOffset = 0.0,
    )

    private fun makeKeyEvent(
        keycode: UShort,
        state: UByte = 1u,
        depressed: UInt = 0u,
        modifiers: UShort = 0u,
    ) = WingControlEvent(
        msgType = WingMsgType.KEY,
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
        modifiers = modifiers,
        depressed = depressed,
        latched = 0u,
        locked = 0u,
        sessionId = 0uL,
        roleFlags = 0u,
        nonceVal = 0uL,
    )

    @Test
    fun atomicMsgKeyModifiersDispatchWithoutPriorModifiersPacket() {
        assumeTrue("Host libopad_core not available on jna.library.path", nativeCoreAvailable())

        val dispatchedMods = mutableListOf<Int>()
        val dispatchedKeys = mutableListOf<Triple<Int, Boolean, Int>>()
        val resolvedActions = mutableListOf<ShellAction>()

        val sink = object : WingNativeInputSink {
            override fun dispatchHover(x: Float, y: Float) {}
            override fun dispatchButton(x: Float, y: Float, button: Int, pressed: Boolean) {}
            override fun dispatchMove(x: Float, y: Float, buttonMask: Int) {}
            override fun dispatchScroll(x: Float, y: Float, dx: Float, dy: Float) {}
            override fun dispatchModifiers(metaState: Int) {
                dispatchedMods += metaState
            }
            override fun dispatchKey(androidKeyCode: Int, pressed: Boolean, metaState: Int) {
                dispatchedKeys += Triple(androidKeyCode, pressed, metaState)
                WingForwardedKeyDispatcher.dispatch(
                    androidKeyCode = androidKeyCode,
                    pressed = pressed,
                    metaState = metaState,
                    leaderMode = LeaderKeyMode.ALT,
                    overlayOpen = false,
                    onAction = { resolvedActions += it },
                    onWakeIdleWorkspace = {},
                    onFallbackKey = { _, _, _ -> },
                )
            }
        }

        val bridge = WingInputBridge(testLayout(), sink = sink)

        // 1. Atomic 7-byte MSG_KEY with depressed = 0x40 (Meta/Cmd) + evdev W (17) — ZERO prior MSG_MODIFIERS!
        bridge.handleEvent(makeKeyEvent(keycode = 17u, state = 1u, depressed = 0x40u))
        assertTrue(dispatchedMods.isNotEmpty())
        assertEquals(KeyEvent.KEYCODE_W, dispatchedKeys.last().first)
        assertTrue((dispatchedKeys.last().third and KeyEvent.META_META_ON) != 0)
        assertEquals(listOf(ShellAction.CloseFocused), resolvedActions)

        // 2. Fallback modifiers field (ev.modifiers = 0x08 Alt) + evdev Space (57) -> OpenOmarchyMenu
        bridge.handleEvent(makeKeyEvent(keycode = 57u, state = 1u, depressed = 0u, modifiers = 0x08u))
        assertTrue((dispatchedKeys.last().third and KeyEvent.META_ALT_ON) != 0)
        assertEquals(listOf(ShellAction.CloseFocused, ShellAction.OpenOmarchyMenu), resolvedActions)
    }

    @Test
    fun unifiedSuperLeaderAcceptsAltAndMetaFromWingWhileProtectingLocalMetaSpace() {
        // Local Android input in default ALT mode must NOT steal bare Meta+Space
        assertNull(
            HardwareKeyRouter.resolve(
                keyCode = KeyEvent.KEYCODE_SPACE,
                isMetaPressed = true,
                isAltPressed = false,
                isShiftPressed = false,
                isCtrlPressed = false,
                leaderMode = LeaderKeyMode.ALT,
                fromWing = false,
            ),
        )

        // Wing-forwarded chords accept BOTH Meta and Alt regardless of local leaderMode
        assertEquals(
            ShellAction.CloseFocused,
            HardwareKeyRouter.resolve(
                keyCode = KeyEvent.KEYCODE_W,
                isMetaPressed = true,
                isAltPressed = false,
                isShiftPressed = false,
                isCtrlPressed = false,
                leaderMode = LeaderKeyMode.ALT,
                fromWing = true,
            ),
        )
        assertEquals(
            ShellAction.OpenOmarchyMenu,
            HardwareKeyRouter.resolve(
                keyCode = KeyEvent.KEYCODE_SPACE,
                isMetaPressed = true,
                isAltPressed = false,
                isShiftPressed = false,
                isCtrlPressed = false,
                leaderMode = LeaderKeyMode.ALT,
                fromWing = true,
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
                leaderMode = LeaderKeyMode.META,
                fromWing = true,
            ),
        )
    }

    @Test
    fun pointerAbsSnapsAuthoritativelyWithZeroCumulativeDriftAndDynamicCursorShapes() {
        assumeTrue("Host libopad_core not available on jna.library.path", nativeCoreAvailable())

        val moves = mutableListOf<Pair<Float, Float>>()
        val sink = object : WingNativeInputSink {
            override fun dispatchHover(x: Float, y: Float) {}
            override fun dispatchButton(x: Float, y: Float, button: Int, pressed: Boolean) {}
            override fun dispatchMove(x: Float, y: Float, buttonMask: Int) {
                moves += x to y
            }
            override fun dispatchScroll(x: Float, y: Float, dx: Float, dy: Float) {}
            override fun dispatchKey(androidKeyCode: Int, pressed: Boolean, metaState: Int) {}
        }

        val bridge = WingInputBridge(testLayout(widthPx = 2000.0, heightPx = 1000.0), sink = sink)

        // Repeated authoritative POINTER_ABS jumps snap with zero cumulative drift
        val abs1 = WingController.emptyEvent(WingMsgType.POINTER_ABS, 1u, 10u).copy(nx = 0.25f, ny = 0.50f)
        bridge.handleEvent(abs1)
        assertTrue(bridge.cursorVisible)
        assertEquals(500.0f, bridge.cursorX, 0.01f)
        assertEquals(500.0f, bridge.cursorY, 0.01f)

        // Even after relative steps, next POINTER_ABS snaps cleanly to exact target
        bridge.handleEvent(WingController.emptyEvent(WingMsgType.POINTER_REL, 2u, 20u).copy(dx = 133f, dy = -77f))
        val abs2 = WingController.emptyEvent(WingMsgType.POINTER_ABS, 3u, 30u).copy(nx = 0.75f, ny = 0.10f)
        bridge.handleEvent(abs2)
        assertEquals(1500.0f, bridge.cursorX, 0.01f)
        assertEquals(100.0f, bridge.cursorY, 0.01f)

        // Clamps out-of-range coordinates safely inside viewport
        val absEdge = WingController.emptyEvent(WingMsgType.POINTER_ABS, 4u, 40u).copy(nx = 1.2f, ny = -0.3f)
        bridge.handleEvent(absEdge)
        assertEquals(1999.0f, bridge.cursorX, 0.01f)
        assertEquals(0.0f, bridge.cursorY, 0.01f)
        assertEquals(4, moves.size)

        // Dynamic context-aware cursor shapes over dividers, terminal, notes, waybar, and canvas
        val stage = WmRect(4.0, 44.0, 952.0, 752.0)
        val termTile = WmTilePlacement(
            id = "t1",
            kind = "terminal",
            title = "Terminal",
            address = null,
            rect = WmRect(10.0, 50.0, 460.0, 600.0),
            focused = true,
            floatingChrome = false,
            minimized = false,
            pinned = false,
            hidden = false,
            zIndex = 1u,
            workspaceIndex = 0u,
        )
        val notesTile = WmTilePlacement(
            id = "n1",
            kind = "notes",
            title = "Notes",
            address = null,
            rect = WmRect(480.0, 50.0, 460.0, 300.0),
            focused = false,
            floatingChrome = false,
            minimized = false,
            pinned = false,
            hidden = false,
            zIndex = 2u,
            workspaceIndex = 0u,
        )
        val colDiv = WmDividerInfo("split-v", isColumns = true, bounds = WmRect(472.0, 50.0, 6.0, 600.0), ratio = 0.5)
        val rowDiv = WmDividerInfo("split-h", isColumns = false, bounds = WmRect(480.0, 352.0, 460.0, 6.0), ratio = 0.5)

        assertEquals(
            WingCursorShape.POINTER,
            WingCursorShapeResolver.resolve(100.0, 16.0, listOf(termTile, notesTile), listOf(colDiv, rowDiv), stage),
        )
        assertEquals(
            WingCursorShape.RESIZE_EW,
            WingCursorShapeResolver.resolve(475.0, 200.0, listOf(termTile, notesTile), listOf(colDiv, rowDiv), stage),
        )
        assertEquals(
            WingCursorShape.RESIZE_NS,
            WingCursorShapeResolver.resolve(600.0, 355.0, listOf(termTile, notesTile), listOf(colDiv, rowDiv), stage),
        )
        assertEquals(
            WingCursorShape.IBEAM,
            WingCursorShapeResolver.resolve(150.0, 200.0, listOf(termTile, notesTile), listOf(colDiv, rowDiv), stage),
        )
        assertEquals(
            WingCursorShape.IBEAM,
            WingCursorShapeResolver.resolve(600.0, 180.0, listOf(termTile, notesTile), listOf(colDiv, rowDiv), stage),
        )
        assertEquals(
            WingCursorShape.ARROW,
            WingCursorShapeResolver.resolve(600.0, 500.0, listOf(termTile, notesTile), listOf(colDiv, rowDiv), stage),
        )

        // Remote cursor_shape override takes precedence until cleared
        bridge.updateLocalCursorShape(WingCursorShape.IBEAM)
        assertEquals(WingCursorShape.IBEAM, bridge.cursorShape)
        bridge.setRemoteCursorShape(WingCursorShape.RESIZE_EW)
        assertEquals(WingCursorShape.RESIZE_EW, bridge.cursorShape)
        bridge.setRemoteCursorShape(null)
        assertEquals(WingCursorShape.IBEAM, bridge.cursorShape)
    }

    @Test
    fun silentReconnectStateMachineUsesExponentialBackoffAndLanFirstRanking() {
        // LAN-first paired ranking: USB-C > Hotspot > LAN > Tailscale > Other
        val ranked = WingTransportPriority.rankLanFirst(
            listOf(
                "127.0.0.1",
                "100.64.0.74",
                "192.168.1.55",
                "172.20.10.2",
                "192.168.42.129",
                "192.168.1.55", // duplicate
            ),
        )
        assertEquals(
            listOf("192.168.42.129", "172.20.10.2", "192.168.1.55", "100.64.0.74"),
            ranked,
        )

        // Exponential backoff state machine: 300ms -> 600ms -> 1200ms -> 2500ms -> 5000ms cap
        val sm = WingReconnectStateMachine(maxWindowMs = 20_000L)
        assertFalse(sm.onTransientSocketLoss(wasConnected = false, manuallyDisconnected = false, nowMs = 1_000L))
        assertFalse(sm.onTransientSocketLoss(wasConnected = true, manuallyDisconnected = true, nowMs = 1_000L))

        assertTrue(sm.onTransientSocketLoss(wasConnected = true, manuallyDisconnected = false, nowMs = 1_000L))
        assertTrue(sm.reconnecting)
        assertFalse(sm.timedOut)

        assertEquals(300L, sm.nextBackoffDelayMs(1_000L))
        assertEquals(600L, sm.nextBackoffDelayMs(1_300L))
        assertEquals(1_200L, sm.nextBackoffDelayMs(1_900L))
        assertEquals(2_500L, sm.nextBackoffDelayMs(3_100L))
        assertEquals(5_000L, sm.nextBackoffDelayMs(5_600L))
        assertEquals(5_000L, sm.nextBackoffDelayMs(10_600L))

        // Prolonged timeout expires cleanly so UI can offer 1-tap Retry
        assertNull(sm.nextBackoffDelayMs(21_000L))
        assertFalse(sm.reconnecting)
        assertTrue(sm.timedOut)

        // Successful reconnect resets all counters cleanly
        sm.onConnected()
        assertFalse(sm.reconnecting)
        assertFalse(sm.timedOut)
        assertEquals(0, sm.attemptCount)
    }

    @Test
    fun clipboardSha256LoopGuardBlocksEchoesAndAllowsFreshCopies() {
        val guard = WingClipboardLoopGuard()

        // Remote clipboard received from host -> local listener echo MUST be suppressed
        val remoteHash = guard.recordRemoteReceived("hello from primary display")
        assertEquals(64, remoteHash.length)
        assertNull(guard.shouldSendLocal("hello from primary display"))

        // Genuinely new local copy -> allowed with exact SHA-256 hex
        val localHash = guard.shouldSendLocal("copied on secondary display")
        assertNotNull(localHash)
        assertEquals(WingClipboardLoopGuard.sha256Hex("copied on secondary display"), localHash)

        // Duplicate notification of the same local copy -> suppressed
        assertNull(guard.shouldSendLocal("copied on secondary display"))

        // Empty text -> suppressed
        assertNull(guard.shouldSendLocal(""))
    }

    @Test
    fun controlDispatcherParsesAllFourContinuityEnvelopesViaJsonFallback() {
        var layoutPayload: WingLayoutSyncPayload? = null
        var screensaverPayload: WingScreensaverSyncPayload? = null
        var appearancePayload: WingAppearanceSyncPayload? = null
        var cursorShape: WingCursorShape? = null

        val dispatcher = WingControlDispatcher(
            onThemeSlugSelected = { true },
            onThemeSyncedMetadata = { _, _, _, _ -> },
            onWorkspaceStripUpdated = {},
            onClipboardSynced = { _, _ -> },
            onHeartbeatRtt = {},
            onReleaseAll = {},
            onDisconnect = {},
            onLayoutSync = { layoutPayload = it },
            onScreensaverSync = { screensaverPayload = it },
            onAppearanceSync = { appearancePayload = it },
            onCursorShape = { cursorShape = it },
        )

        // 1. layout_sync encode + decode round-trip
        val layoutJson = WingControlExtensionCodec.encodeLayoutSync(WingArrangement.WING_ON_LEFT, -0.5)
        assertTrue(dispatcher.applyJsonHandled(layoutJson))
        assertEquals(WingArrangement.WING_ON_LEFT, layoutPayload?.arrangement)
        assertEquals(-0.5, layoutPayload?.verticalAlign ?: 99.0, 0.001)

        // 2. screensaver_sync
        val ssJson = """{"type":"screensaver_sync","active":true,"effect":"matrix","seed":987654321,"started_at_ms":1700000123456}"""
        assertTrue(dispatcher.applyJsonHandled(ssJson))
        assertEquals(true, screensaverPayload?.active)
        assertEquals("matrix", screensaverPayload?.effect)
        assertEquals(987654321L, screensaverPayload?.seed)
        assertEquals(1700000123456L, screensaverPayload?.startedAtMs)
        assertEquals(ScreensaverEffect.MATRIX, ScreensaverEffect.fromWireName(screensaverPayload?.effect))

        // 3. appearance_sync
        val appJson = """{"type":"appearance_sync","theme_slug":"catppuccin","theme_name":"Catppuccin","is_dark":true,"palette_hex":{"bg":"#1e1e2e","accent":"#89b4fa"},"wallpaper_id":"2","bar_style":"glassy","animations_enabled":false,"locked":true}"""
        assertTrue(dispatcher.applyJsonHandled(appJson))
        assertEquals("catppuccin", appearancePayload?.themeSlug)
        assertEquals("Catppuccin", appearancePayload?.themeName)
        assertEquals(true, appearancePayload?.isDark)
        assertEquals("#89b4fa", appearancePayload?.paletteHex?.get("accent"))
        assertEquals("2", appearancePayload?.wallpaperId)
        assertEquals("glassy", appearancePayload?.barStyle)
        assertEquals(false, appearancePayload?.animationsEnabled)
        assertEquals(true, appearancePayload?.locked)

        // 4. cursor_shape
        val shapeJson = WingControlExtensionCodec.encodeCursorShape(WingCursorShape.RESIZE_NS)
        assertTrue(dispatcher.applyJsonHandled(shapeJson))
        assertEquals(WingCursorShape.RESIZE_NS, cursorShape)
    }

    @Test
    fun superWCloseFocusedDismissesBarPanelAndSettingsModalBeforeWmTile() {
        assumeTrue("Host libopad_core not available on jna.library.path", nativeCoreAvailable())

        val engine = WmEngine()
        val stage = WmRect(0.0, 40.0, 960.0, 920.0)
        assertNotNull(engine.openTile("terminal", "Terminal", null, stage))
        assertEquals(1, engine.snapshot().workspaces[0].tiles.size)

        var activeBarPanel: BarPanelKind? = BarPanelKind.NETWORK
        var activeModal: ShellModal = ShellModal.SETTINGS

        fun runCloseFocused() {
            when (ShellCloseFocusedPolicy.decide(activeBarPanel, activeModal)) {
                CloseFocusedOutcome.CLOSE_BAR_PANEL -> activeBarPanel = null
                CloseFocusedOutcome.DISMISS_MODAL -> activeModal = ShellModal.NONE
                CloseFocusedOutcome.CLOSE_WM_TILE -> engine.closeFocused(stage)
            }
        }

        // 1st Super+W -> closes activeBarPanel only
        runCloseFocused()
        assertNull(activeBarPanel)
        assertEquals(ShellModal.SETTINGS, activeModal)
        assertEquals(1, engine.snapshot().workspaces[0].tiles.size)

        // 2nd Super+W -> dismisses ShellModal.SETTINGS without closing tile
        runCloseFocused()
        assertEquals(ShellModal.NONE, activeModal)
        assertEquals(1, engine.snapshot().workspaces[0].tiles.size)

        // 3rd Super+W -> closes focused WM tile now that no panel/modal is open
        runCloseFocused()
        assertEquals(0, engine.snapshot().workspaces[0].tiles.size)
    }

    @Test
    fun independentIdleTimerSuppressedInWingModeAndActiveInStandalone() {
        val t0 = 1_000_000L
        val fiveMinLater = t0 + 300_000L

        // Connected or reconnecting in Wing mode -> primary host owns unified idle clock
        assertTrue(ScreensaverIdlePolicy.isIndependentIdleSuppressed(DisplayMode.WING, keepWorkspaceVisible = true))
        assertFalse(
            ScreensaverIdlePolicy.shouldTriggerLocalIdle(
                displayMode = DisplayMode.WING,
                keepWorkspaceVisible = true,
                idleSeconds = 150,
                activeModal = ShellModal.NONE,
                lastActivityWallMs = t0,
                nowMs = fiveMinLater,
            ),
        )

        // Standalone mode -> local idle clock triggers normally after timeout
        assertFalse(ScreensaverIdlePolicy.isIndependentIdleSuppressed(DisplayMode.STANDALONE, keepWorkspaceVisible = false))
        assertTrue(
            ScreensaverIdlePolicy.shouldTriggerLocalIdle(
                displayMode = DisplayMode.STANDALONE,
                keepWorkspaceVisible = false,
                idleSeconds = 150,
                activeModal = ShellModal.NONE,
                lastActivityWallMs = t0,
                nowMs = fiveMinLater,
            ),
        )
        // Before idle threshold -> does not trigger
        assertFalse(
            ScreensaverIdlePolicy.shouldTriggerLocalIdle(
                displayMode = DisplayMode.STANDALONE,
                keepWorkspaceVisible = false,
                idleSeconds = 150,
                activeModal = ShellModal.NONE,
                lastActivityWallMs = t0,
                nowMs = t0 + 60_000L,
            ),
        )
    }

    @Test
    fun appearanceSyncMapperAppliesPaletteBarStyleAndWallpaperIndex() {
        val merged = AppearanceSyncMapper.mergePalette(
            base = null,
            hexMap = mapOf(
                "bg" to "#101218",
                "surface" to "#1a1e28",
                "fg" to "#e5e9f0",
                "accent" to "#ff8800",
                "color2" to "#a3be8c",
            ),
            isDark = true,
        )
        assertEquals(0x101218u, merged.bg)
        assertEquals(0x1A1E28u, merged.surface)
        assertEquals(0xE5E9F0u, merged.fg)
        assertEquals(0xFF8800u, merged.accent)
        assertEquals(0xA3BE8Cu, merged.ansi[2])
        assertTrue(merged.isDark)

        assertEquals(BarBackgroundMode.GLASSY, AppearanceSyncMapper.parseBarStyle("glassy"))
        assertEquals(BarBackgroundMode.OPAQUE, AppearanceSyncMapper.parseBarStyle("solid"))
        assertEquals(BarBackgroundMode.NONE, AppearanceSyncMapper.parseBarStyle("transparent"))

        val walls = listOf("1-night.jpg", "2-aurora.png", "3-wave.webp")
        assertEquals(1, AppearanceSyncMapper.resolveWallpaperIndex(walls, "2-aurora"))
        assertEquals(2, AppearanceSyncMapper.resolveWallpaperIndex(walls, "3-wave.webp"))
        assertEquals(2, AppearanceSyncMapper.resolveWallpaperIndex(walls, "2"))
    }

    @Test
    fun paneThrowBuilderPreservesRealWebScrollAndSshTerminalMetadata() {
        assumeTrue("Host libopad_core not available on jna.library.path", nativeCoreAvailable())

        val engine = WmEngine()
        val stage = WmRect(0.0, 40.0, 960.0, 920.0)
        val webId = engine.openTile("web", "Docs", "https://omarchy.org/docs", stage)!!
        val termId = engine.openTile("terminal", "workstation", "dev@10.0.0.42:2222", stage)!!
        val tiles = engine.snapshot().workspaces[0].tiles
        val webTile = tiles.first { it.id == webId }
        val termTile = tiles.first { it.id == termId }

        val webPayload = WingPaneThrowBuilder.buildPayloadFromInputs(
            tile = webTile,
            browserUrl = "https://omarchy.org/docs#wing",
            webScrollX = 48.0,
            webScrollY = 1240.0,
            webDesktopMode = true,
            shieldsEnabled = true,
        ) as WingPanePayload.Web
        assertEquals("https://omarchy.org/docs#wing", webPayload.url)
        assertEquals(48.0, webPayload.scrollX, 0.01)
        assertEquals(1240.0, webPayload.scrollY, 0.01)
        assertTrue(webPayload.desktopMode)

        val sshTarget = SshTarget(
            username = "dev",
            hostname = "10.0.0.42",
            port = 2222,
            name = "workstation",
            attachCommand = "tmux new-session -A -s main",
            isDefault = true,
        )
        val termPayload = WingPaneThrowBuilder.buildPayloadFromInputs(
            tile = termTile,
            sshTarget = sshTarget,
            terminalMode = TerminalMode.SSH_CONNECTED,
        ) as WingPanePayload.Terminal
        assertEquals(WingTerminalMode.SSH_ATTACH, termPayload.mode)
        assertEquals("10.0.0.42", termPayload.host)
        assertEquals("dev", termPayload.user)
        assertEquals(2222.toUShort(), termPayload.port)
        assertEquals("tmux new-session -A -s main", termPayload.attachCmd)
    }
}
