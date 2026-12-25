package org.omarchypad.shell.wing

import android.content.SharedPreferences
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import uniffi.opad_core.WingArrangement
import uniffi.opad_core.WingControlEnvelope
import uniffi.opad_core.WingDiscoveryBeacon
import uniffi.opad_core.WingInterfaceCandidate
import uniffi.opad_core.WingMonitor
import uniffi.opad_core.WingPanePayload
import uniffi.opad_core.WingMsgType
import uniffi.opad_core.WingPairingPayload
import uniffi.opad_core.WingReplayWindow
import uniffi.opad_core.WingTransportKind
import uniffi.opad_core.coreVersion
import uniffi.opad_core.wingDecodeDiscoveryBeacon
import uniffi.opad_core.wingDecodePacket
import uniffi.opad_core.wingDecodePairingUri
import uniffi.opad_core.wingDeriveLanKeys
import uniffi.opad_core.wingEncodeControlJson
import uniffi.opad_core.wingEncodeDiscoveryBeacon
import uniffi.opad_core.wingEncodePacket
import uniffi.opad_core.wingEncodePairingUri
import uniffi.opad_core.wingPairingConfirmCode
import uniffi.opad_core.wingSha256Hex
import uniffi.opad_core.wingRankConnectAddresses
import uniffi.opad_core.wingShouldAutoPair
import uniffi.opad_core.wingShouldAutoRelease

class WingSlice1Test {

    private fun nativeCoreAvailable(): Boolean =
        runCatching { coreVersion() == "0.2.0" }.getOrDefault(false)

    @Test
    fun displayModeDefaultsToWingAndTogglesCleanlyToStandalone() {
        val prefs = InMemorySharedPreferences()
        val store = DisplayModeStore(prefs)
        assertEquals(DisplayMode.WING, store.load())

        val afterToggle = store.toggle()
        assertEquals(DisplayMode.STANDALONE, afterToggle)
        assertEquals(DisplayMode.STANDALONE, store.load())

        val backToWing = store.toggle()
        assertEquals(DisplayMode.WING, backToWing)
        assertEquals(DisplayMode.WING, store.load())

        assertEquals(DisplayMode.WING, DisplayMode.fromPref(null))
        assertEquals(DisplayMode.WING, DisplayMode.fromPref("unknown"))
        assertEquals(DisplayMode.STANDALONE, DisplayMode.fromPref("STANDALONE"))
    }

    @Test
    fun transportInterfaceRankingPrioritizesUsbThenHotspotThenLanThenTailscale() {
        assumeTrue("Host libopad_core not available on jna.library.path", nativeCoreAvailable())

        val candidates = listOf(
            WingInterfaceCandidate("tun0", "100.64.0.99", WingTransportKind.OTHER, 0u),
            WingInterfaceCandidate("lo", "127.0.0.1", WingTransportKind.OTHER, 0u),
            WingInterfaceCandidate("wlan0", "192.168.1.44", WingTransportKind.OTHER, 0u),
            WingInterfaceCandidate("swlan0", "192.168.43.1", WingTransportKind.OTHER, 0u),
            WingInterfaceCandidate("rndis0", "192.168.42.129", WingTransportKind.OTHER, 0u),
        )

        val ranked = WingLinkDetector.rankCandidates(candidates)
        assertEquals(4, ranked.size)
        assertEquals(WingTransportKind.USB_TETHER, ranked[0].kind)
        assertEquals("rndis0", ranked[0].ifaceName)
        assertEquals("USB-C", WingLinkDetector.badgeLabel(ranked[0].kind))

        assertEquals(WingTransportKind.LOCAL_HOTSPOT, ranked[1].kind)
        assertEquals("Hotspot", WingLinkDetector.badgeLabel(ranked[1].kind))

        assertEquals(WingTransportKind.SHARED_LAN, ranked[2].kind)
        assertEquals("LAN", WingLinkDetector.badgeLabel(ranked[2].kind))

        assertEquals(WingTransportKind.TAILSCALE, ranked[3].kind)
        assertEquals("Tailscale", WingLinkDetector.badgeLabel(ranked[3].kind))
    }

    @Test
    fun qrPairingUriAndDiscoveryBeaconRoundTripOverUniFFI() {
        assumeTrue("Host libopad_core not available on jna.library.path", nativeCoreAvailable())

        val secret = "ephemeral-flight-pair-token"
        val payload = WingPairingPayload(
            version = 1u,
            deviceName = "iPad Pro",
            hostIps = listOf("192.168.42.2", "192.168.43.15"),
            tcpPort = 8493u,
            udpPort = 8492u,
            secret = secret,
            arrangement = WingArrangement.WING_ON_RIGHT,
            confirmCode = wingPairingConfirmCode(secret),
        )

        val uri = wingEncodePairingUri(payload)
        assertTrue(uri.startsWith("opad-wing://v1?d="))
        val decoded = wingDecodePairingUri(uri)
        assertEquals(payload, decoded)
        assertEquals(6, decoded.confirmCode.length)

        val beacon = WingDiscoveryBeacon(
            nodeId = "ipad-host-01",
            deviceName = "iPad Pro",
            os = "ipados",
            tcpPort = 8493u,
            udpPort = 8492u,
            pairingActive = true,
            arrangement = WingArrangement.WING_ON_LEFT,
            hosts = listOf("192.168.1.40", "100.64.0.22"),
        )
        val rawBeacon = wingEncodeDiscoveryBeacon(beacon)
        assertEquals(beacon, wingDecodeDiscoveryBeacon(rawBeacon))
    }

    @Test
    fun controlDispatcherAppliesThemeSyncWorkspaceStripClipboardAndWatchdog() {
        assumeTrue("Host libopad_core not available on jna.library.path", nativeCoreAvailable())

        var appliedThemeSlug: String? = null
        var syncedPaletteSize = 0
        var latestStrip: WingUnifiedWorkspaceState? = null
        var syncedClipboard: String? = null
        var measuredRtt = -1.0
        var releaseReason: String? = null
        var disconnectReason: String? = null

        val dispatcher = WingControlDispatcher(
            onThemeSlugSelected = { slug ->
                appliedThemeSlug = slug
                true
            },
            onThemeSyncedMetadata = { _, _, _, palette ->
                syncedPaletteSize = palette.size
            },
            onWorkspaceStripUpdated = { strip ->
                latestStrip = strip
            },
            onClipboardSynced = { text, _ ->
                syncedClipboard = text
            },
            onHeartbeatRtt = { rtt ->
                measuredRtt = rtt
            },
            onReleaseAll = { reason ->
                releaseReason = reason
            },
            onDisconnect = { reason ->
                disconnectReason = reason
            },
        )

        val themeJson = wingEncodeControlJson(
            WingControlEnvelope.ThemeSync(
                slug = "tokyo-night",
                name = "Tokyo Night",
                isDark = true,
                paletteHex = mapOf("background" to "#1a1b26", "accent" to "#7aa2f7"),
            ),
        )
        assertNotNull(dispatcher.applyJson(themeJson))
        assertEquals("tokyo-night", appliedThemeSlug)
        assertEquals(2, syncedPaletteSize)

        val stripJson = wingEncodeControlJson(
            WingControlEnvelope.WorkspaceStripSync(
                hostWorkspaces = listOf(1u, 2u, 3u),
                wingWorkspaces = listOf(4u, 5u),
                activeWorkspace = 4u,
                activeMonitor = WingMonitor.WING,
            ),
        )
        dispatcher.applyJson(stripJson)
        assertEquals(listOf(1, 2, 3), latestStrip?.hostWorkspaces)
        assertEquals(listOf(4, 5), latestStrip?.wingWorkspaces)
        assertEquals(4, latestStrip?.activeWorkspace)
        assertEquals(WingMonitor.WING, latestStrip?.activeMonitor)

        val clipText = "copied on plane offline"
        val clipJson = wingEncodeControlJson(
            WingControlEnvelope.ClipboardSync(
                mimeType = "text/plain",
                text = clipText,
                bytesBase64 = null,
                sha256Hex = wingSha256Hex(clipText.toByteArray(Charsets.UTF_8)),
                timestampMs = 1700000000000u,
            ),
        )
        dispatcher.applyJson(clipJson)
        assertEquals(clipText, syncedClipboard)

        val hbJson = wingEncodeControlJson(
            WingControlEnvelope.Heartbeat(seq = 7u, sentAtMs = 1000u, rttMs = 0.72),
        )
        dispatcher.applyJson(hbJson)
        assertEquals(0.72, measuredRtt, 0.001)

        dispatcher.applyJson(wingEncodeControlJson(WingControlEnvelope.ReleaseAll("watchdog")))
        assertEquals("watchdog", releaseReason)

        dispatcher.applyJson(wingEncodeControlJson(WingControlEnvelope.Disconnect("sleep")))
        assertEquals("sleep", disconnectReason)

        // Verify AEAD UDP ping packet round-trip + replay rejection + 400ms watchdog
        val keys = wingDeriveLanKeys("wing-android-aead-secret")
        val replay = WingReplayWindow(256u)
        val ping = WingController.emptyEvent(WingMsgType.PING, 11u, 500u).copy(nonceVal = 999u)
        val wire = wingEncodePacket(ping, keys, 1u)
        val decoded = wingDecodePacket(wire, keys, true, replay)
        assertTrue(decoded.wasEncrypted)
        assertEquals(999uL, decoded.event.nonceVal)
        assertTrue(runCatching { wingDecodePacket(wire, keys, true, replay) }.isFailure)
        assertFalse(wingShouldAutoRelease(1400u, 1000u, 400u))
        assertTrue(wingShouldAutoRelease(1401u, 1000u, 400u))
    }

    private class InMemorySharedPreferences : SharedPreferences {
        private val map = LinkedHashMap<String, Any?>()

        override fun getAll(): MutableMap<String, *> = LinkedHashMap(map)
        override fun getString(key: String?, defValue: String?): String? =
            (map[key] as? String) ?: defValue
        @Suppress("UNCHECKED_CAST")
        override fun getStringSet(key: String?, defValues: MutableSet<String>?): MutableSet<String>? =
            (map[key] as? MutableSet<String>) ?: defValues
        override fun getInt(key: String?, defValue: Int): Int = (map[key] as? Int) ?: defValue
        override fun getLong(key: String?, defValue: Long): Long = (map[key] as? Long) ?: defValue
        override fun getFloat(key: String?, defValue: Float): Float = (map[key] as? Float) ?: defValue
        override fun getBoolean(key: String?, defValue: Boolean): Boolean = (map[key] as? Boolean) ?: defValue
        override fun contains(key: String?): Boolean = map.containsKey(key)
        override fun registerOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit
        override fun unregisterOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener?) = Unit

        override fun edit(): SharedPreferences.Editor = object : SharedPreferences.Editor {
            private val pending = LinkedHashMap<String, Any?>()
            private var clearAll = false

            override fun putString(key: String?, value: String?): SharedPreferences.Editor = apply {
                if (key != null) pending[key] = value
            }
            override fun putStringSet(key: String?, values: MutableSet<String>?): SharedPreferences.Editor = apply {
                if (key != null) pending[key] = values?.toMutableSet()
            }
            override fun putInt(key: String?, value: Int): SharedPreferences.Editor = apply {
                if (key != null) pending[key] = value
            }
            override fun putLong(key: String?, value: Long): SharedPreferences.Editor = apply {
                if (key != null) pending[key] = value
            }
            override fun putFloat(key: String?, value: Float): SharedPreferences.Editor = apply {
                if (key != null) pending[key] = value
            }
            override fun putBoolean(key: String?, value: Boolean): SharedPreferences.Editor = apply {
                if (key != null) pending[key] = value
            }
            override fun remove(key: String?): SharedPreferences.Editor = apply {
                if (key != null) pending[key] = null
            }
            override fun clear(): SharedPreferences.Editor = apply { clearAll = true }
            override fun commit(): Boolean {
                apply()
                return true
            }
            override fun apply() {
                if (clearAll) map.clear()
                for ((k, v) in pending) {
                    if (v == null) map.remove(k) else map[k] = v
                }
            }
        }
    }

    @Test
    fun autoPairPolicyAndControlApiWingRoutes() {
        assertTrue(wingShouldAutoPair(WingTransportKind.USB_TETHER, "172.20.10.2", false))
        assertTrue(wingShouldAutoPair(WingTransportKind.TAILSCALE, "100.64.0.99", false))
        assertFalse(wingShouldAutoPair(WingTransportKind.TAILSCALE, "100.63.255.1", false))
        assertFalse(wingShouldAutoPair(WingTransportKind.TAILSCALE, "100.128.0.1", false))
        assertFalse(wingShouldAutoPair(WingTransportKind.SHARED_LAN, "192.168.1.50", false))
        assertTrue(wingShouldAutoPair(WingTransportKind.SHARED_LAN, "192.168.1.50", true))

        var connectedPayload: String? = null
        var disconnected = false
        val srv = org.omarchypad.shell.ControlApiServer(
            delegate = object : org.omarchypad.shell.ControlApiDelegate {
                override fun statusJson() = "{\"ok\":true}"
                override fun switchWorkspace(index: Int) = true
                override fun selectTheme(slug: String) = true
                override fun openTile(kind: String, title: String?, address: String?) = true
                override fun closeFocused() = true
                override fun openModal(name: String) = true
                override fun sendTextToTerminal(text: String) = true
                override fun recentLogJson() = "{\"ok\":true,\"entries\":[]}"
                override fun wingStatusJson() = "{\"ok\":true,\"role\":\"wing\",\"connected\":true,\"rttMs\":0.7}"
                override fun wingConnectPeerJson(body: String): String {
                    connectedPayload = body
                    return "{\"ok\":true,\"connected\":true,\"state\":\"connected\"}"
                }
                override fun wingDisconnectJson(): String {
                    disconnected = true
                    return "{\"ok\":true,\"disconnected\":true}"
                }
            },
            port = 0,
        )
        val boundPort = srv.start()
        try {
            val statusUrl = java.net.URL("http://127.0.0.1:$boundPort/v1/wing/status")
            val statusText = statusUrl.readText()
            assertTrue(statusText.contains("\"role\":\"wing\""))
            assertTrue(statusText.contains("\"connected\":true"))

            val conn = java.net.URL("http://127.0.0.1:$boundPort/v1/wing/connect-peer").openConnection() as java.net.HttpURLConnection
            conn.requestMethod = "POST"
            conn.doOutput = true
            conn.outputStream.write("{\"pairUri\":\"opad-wing://v1?secret=test\"}".toByteArray())
            assertEquals(200, conn.responseCode)
            assertTrue(connectedPayload!!.contains("opad-wing://v1"))

            val disc = java.net.URL("http://127.0.0.1:$boundPort/v1/wing/disconnect").openConnection() as java.net.HttpURLConnection
            disc.requestMethod = "POST"
            assertEquals(200, disc.responseCode)
            assertTrue(disconnected)
        } finally {
            srv.close()
        }
    }

    @Test
    fun multiAddressRankingAndPairPendingFlow() {
        // Multi-address ranking prefers USB-C > Hotspot > LAN > Tailscale 100.64.0.0/10
        val ranked = wingRankConnectAddresses(
            listOf("127.0.0.1", "192.168.1.50", "192.168.43.1", "100.64.0.88", "192.168.42.129"),
        )
        assertEquals(
            listOf("192.168.42.129", "192.168.43.1", "192.168.1.50", "100.64.0.88"),
            ranked,
        )

        // PairPending -> AutoPairGrant control dispatch transitions cleanly without opening URI modal
        var pendingHost: String? = null
        var grantedSecret: String? = null
        val dispatcher = WingControlDispatcher(
            onThemeSlugSelected = { true },
            onThemeSyncedMetadata = { _, _, _, _ -> },
            onWorkspaceStripUpdated = {},
            onClipboardSynced = { _, _ -> },
            onHeartbeatRtt = {},
            onReleaseAll = {},
            onDisconnect = {},
            onPairPending = { hostName, _, _ -> pendingHost = hostName },
            onAutoPairGrant = { grant -> grantedSecret = grant.secretB64 },
        )
        dispatcher.apply(
            WingControlEnvelope.PairPending(
                hostName = "iPad Pro",
                peerIp = "192.168.1.77",
                expiresInSecs = 30u,
            ),
        )
        assertEquals("iPad Pro", pendingHost)

        dispatcher.apply(
            WingControlEnvelope.AutoPairGrant(
                secretB64 = "c2VjcmV0LWZyb20tYWxsb3ctYmFubmVy",
                udpPort = 8492u,
                hostName = "iPad Pro",
                side = WingArrangement.WING_ON_RIGHT,
                verticalAlign = 0.0,
                themeSlug = "tokyo-night",
                themeName = "Tokyo Night",
                themeIsDark = true,
                themePaletteHex = null,
            ),
        )
        assertEquals("c2VjcmV0LWZyb20tYWxsb3ctYmFubmVy", grantedSecret)
    }

    @Test
    fun coverTopBarFormatterIsSingleLineAndWaybarMapsWorkspaces4And5() {
        assertEquals("Wing", WingTopBarFormatter.headerTitle(wideLayout = false))
        assertEquals("Wing · Pair", WingTopBarFormatter.headerTitle(wideLayout = true))
        assertEquals("Standalone", WingTopBarFormatter.standaloneLabel(wideLayout = false))
        assertEquals("Standalone OPad", WingTopBarFormatter.standaloneLabel(wideLayout = true))
        assertEquals("Tailscale", WingTopBarFormatter.linkPillLabel("Tailscale", "100.64.0.2", wideLayout = false))
        assertEquals("Tailscale · 100.64.0.2", WingTopBarFormatter.linkPillLabel("Tailscale", "100.64.0.2", wideLayout = true))
        assertEquals("Offline", WingTopBarFormatter.linkPillLabel("LAN", null, wideLayout = false))

        assertEquals(3, WingWorkspaceMapper.wingWorkspaceToShellIndex(4))
        assertEquals(4, WingWorkspaceMapper.wingWorkspaceToShellIndex(5))
        assertEquals("Tailscale · 1.2ms", WingWorkspaceMapper.formatPopoverSummary(WingTransportKind.TAILSCALE, 1.24, connected = true))
        assertEquals("Disconnected", WingWorkspaceMapper.formatPopoverSummary(WingTransportKind.SHARED_LAN, 2.0, connected = false))
    }

    @Test
    fun controlDispatcherRoutesPaneThrowWorkspaceSwitchAndThrowFocusedRequest() {
        var thrownWs: Int? = null
        var thrownUrl: String? = null
        var switchedMonitor: WingMonitor? = null
        var switchedWs: Int? = null
        var requestedThrowTarget: WingMonitor? = null
        var requestedThrowWs: Int? = null

        val dispatcher = WingControlDispatcher(
            onThemeSlugSelected = { true },
            onThemeSyncedMetadata = { _, _, _, _ -> },
            onWorkspaceStripUpdated = {},
            onClipboardSynced = { _, _ -> },
            onPaneThrow = { _, targetMonitor, ws, payload, _, _ ->
                if (targetMonitor == WingMonitor.WING && payload is WingPanePayload.Web) {
                    thrownWs = ws
                    thrownUrl = payload.url
                }
            },
            onHeartbeatRtt = {},
            onReleaseAll = {},
            onDisconnect = {},
            onWorkspaceSwitch = { monitor, ws ->
                switchedMonitor = monitor
                switchedWs = ws
            },
            onThrowFocusedRequest = { monitor, ws ->
                requestedThrowTarget = monitor
                requestedThrowWs = ws
            },
        )

        dispatcher.apply(
            WingControlEnvelope.PaneThrow(
                paneId = "web-1",
                targetMonitor = WingMonitor.WING,
                targetWorkspace = 5u,
                payload = WingPanePayload.Web(
                    url = "https://omarchy.org",
                    scrollX = 0.0,
                    scrollY = 120.0,
                    title = "Omarchy",
                    desktopMode = true,
                    shieldsEnabled = true,
                ),
                startDrag = false,
                dropNormY = null,
            ),
        )
        assertEquals(5, thrownWs)
        assertEquals("https://omarchy.org", thrownUrl)

        dispatcher.apply(
            WingControlEnvelope.WorkspaceSwitch(
                targetMonitor = WingMonitor.WING,
                workspace = 4u,
            ),
        )
        assertEquals(WingMonitor.WING, switchedMonitor)
        assertEquals(4, switchedWs)

        dispatcher.apply(
            WingControlEnvelope.ThrowFocusedRequest(
                targetMonitor = WingMonitor.HOST,
                targetWorkspace = 2u,
            ),
        )
        assertEquals(WingMonitor.HOST, requestedThrowTarget)
        assertEquals(2, requestedThrowWs)
    }

    @Test
    fun keepaliveServiceUsesDynamicPackageActionAndReplayResetAcceptsFreshSequences() {
        assertEquals(
            "org.omarchypad.shell.ACTION_WING_DISCONNECT",
            WingKeepaliveService.disconnectAction("org.omarchypad.shell"),
        )
        assertEquals(
            "org.omarchypad.shell.wing.ACTION_WING_DISCONNECT",
            WingKeepaliveService.disconnectAction("org.omarchypad.shell.wing"),
        )

        // Default 2000 ms watchdog survives 800 ms Tailscale gap; explicit 400 ms still fires at 401 ms
        assertFalse(wingShouldAutoRelease(1800u, 1000u, 0u))
        assertTrue(wingShouldAutoRelease(3001u, 1000u, 0u))
        assertTrue(wingShouldAutoRelease(1401u, 1000u, 400u))

        // Reconnect after 1500 packets resets replay window cleanly
        val rw = WingReplayWindow(256u)
        for (seq in 1..1500) {
            assertTrue(rw.checkAndRecord(seq.toUInt()))
        }
        assertFalse(rw.checkAndRecord(1u))
        rw.reset()
        for (seq in 1..10) {
            assertTrue(rw.checkAndRecord(seq.toUInt()))
        }

        // TCP Heartbeat triggers onHeartbeatReceived callback for watchdog refresh & echo
        var echoedSeq = -1L
        val dispatcher = WingControlDispatcher(
            onThemeSlugSelected = { true },
            onThemeSyncedMetadata = { _, _, _, _ -> },
            onWorkspaceStripUpdated = {},
            onClipboardSynced = { _, _ -> },
            onHeartbeatRtt = {},
            onHeartbeatReceived = { seq, _, _ -> echoedSeq = seq },
            onReleaseAll = {},
            onDisconnect = {},
        )
        dispatcher.apply(WingControlEnvelope.Heartbeat(seq = 42u, sentAtMs = 12345u, rttMs = 1.4))
        assertEquals(42L, echoedSeq)
    }
}
