package org.omarchypad.shell.wing

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import uniffi.opad_core.WingControlEnvelope
import uniffi.opad_core.WingMonitor
import uniffi.opad_core.WingPanePayload
import uniffi.opad_core.WingPtyFrameKind
import uniffi.opad_core.WingTerminalMode
import uniffi.opad_core.coreVersion
import uniffi.opad_core.wingBase64Decode
import uniffi.opad_core.wingBase64Encode
import uniffi.opad_core.wingEncodeControlJson
import uniffi.opad_core.wingSha256Hex

class WingSlice3Test {

    private fun nativeCoreAvailable(): Boolean =
        runCatching { coreVersion() == "0.2.0" }.getOrDefault(false)

    @Test
    fun paneThrowPtyFrameAndBidirectionalClipboardDispatchOverUniFFI() {
        assumeTrue("Host libopad_core not on jna.library.path", nativeCoreAvailable())

        val thrownPanes = mutableListOf<Triple<String, Int?, WingPanePayload>>()
        val ptyFrames = mutableListOf<Triple<String, WingPtyFrameKind, ByteArray?>>()
        var syncedImage: Pair<String, ByteArray>? = null
        var stripState: WingUnifiedWorkspaceState? = null

        val dispatcher = WingControlDispatcher(
            onThemeSlugSelected = { true },
            onThemeSyncedMetadata = { _, _, _, _ -> },
            onWorkspaceStripUpdated = { stripState = it },
            onClipboardSynced = { _, _ -> },
            onClipboardImageSynced = { mime, bytes, _ -> syncedImage = mime to bytes },
            onPaneThrow = { paneId, _, targetWs, payload, _, _ ->
                thrownPanes += Triple(paneId, targetWs, payload)
            },
            onPtyFrame = { streamId, kind, data, _, _ ->
                ptyFrames += Triple(streamId, kind, data)
            },
            onHeartbeatRtt = {},
            onReleaseAll = {},
            onDisconnect = {},
        )

        // 1. Unified Waybar [1 2 3] | [4 5] sync
        dispatcher.applyJson(
            wingEncodeControlJson(
                WingControlEnvelope.WorkspaceStripSync(
                    hostWorkspaces = listOf(1u, 2u, 3u),
                    wingWorkspaces = listOf(4u, 5u),
                    activeWorkspace = 4u,
                    activeMonitor = WingMonitor.WING,
                ),
            ),
        )
        assertEquals(listOf(1, 2, 3), stripState?.hostWorkspaces)
        assertEquals(listOf(4, 5), stripState?.wingWorkspaces)
        assertEquals(WingMonitor.WING, stripState?.activeMonitor)

        // 2. Web PaneThrow with exact scroll offset & flags
        val webThrow = WingControlEnvelope.PaneThrow(
            paneId = "web-42",
            targetMonitor = WingMonitor.WING,
            targetWorkspace = 4u,
            payload = WingPanePayload.Web(
                url = "https://omarchy.org/manual",
                scrollX = 0.0,
                scrollY = 380.0,
                title = "Omarchy Manual",
                desktopMode = true,
                shieldsEnabled = true,
            ),
            startDrag = false,
            dropNormY = null,
        )
        assertNotNull(dispatcher.applyJson(wingEncodeControlJson(webThrow)))
        assertEquals(1, thrownPanes.size)
        val webPayload = thrownPanes[0].third as WingPanePayload.Web
        assertEquals("https://omarchy.org/manual", webPayload.url)
        assertEquals(380.0, webPayload.scrollY, 0.01)
        assertTrue(webPayload.desktopMode)

        // 3. Offline PtyProxy Terminal PaneThrow + live stdout PtyFrame
        val termThrow = WingControlEnvelope.PaneThrow(
            paneId = "term-9",
            targetMonitor = WingMonitor.WING,
            targetWorkspace = 4u,
            payload = WingPanePayload.Terminal(
                mode = WingTerminalMode.PTY_PROXY,
                host = null,
                user = null,
                port = null,
                attachCmd = null,
                cwd = "/home/user/opad",
                ptyStreamId = "mux-0",
                title = "Local Linux",
            ),
            startDrag = false,
            dropNormY = null,
        )
        dispatcher.applyJson(wingEncodeControlJson(termThrow))
        assertEquals(2, thrownPanes.size)
        val termPayload = thrownPanes[1].third as WingPanePayload.Terminal
        assertEquals(WingTerminalMode.PTY_PROXY, termPayload.mode)
        assertEquals("mux-0", termPayload.ptyStreamId)

        val ansiOut = "\u001b[32mhello-wing\u001b[0m\r\n".toByteArray(Charsets.UTF_8)
        val ptyOut = WingControlEnvelope.PtyFrame(
            streamId = "mux-0",
            kind = WingPtyFrameKind.STDOUT,
            dataBase64 = wingBase64Encode(ansiOut),
            cols = null,
            rows = null,
        )
        dispatcher.applyJson(wingEncodeControlJson(ptyOut))
        assertEquals(1, ptyFrames.size)
        assertEquals("mux-0", ptyFrames[0].first)
        assertEquals(WingPtyFrameKind.STDOUT, ptyFrames[0].second)
        assertArrayEquals(ansiOut, ptyFrames[0].third)

        // 4. Image clipboard sync over offline Wing TCP with SHA-256 verification
        val pngStub = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A)
        val imgEnv = WingControlEnvelope.ClipboardSync(
            mimeType = "image/png",
            text = null,
            bytesBase64 = wingBase64Encode(pngStub),
            sha256Hex = wingSha256Hex(pngStub),
            timestampMs = 1700000100000u,
        )
        dispatcher.applyJson(wingEncodeControlJson(imgEnv))
        assertEquals("image/png", syncedImage?.first)
        assertArrayEquals(pngStub, syncedImage?.second)
        assertArrayEquals(pngStub, wingBase64Decode(wingBase64Encode(pngStub)))
    }
}
