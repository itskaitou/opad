package org.omarchypad.shell.wing

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.omarchypad.shell.ShellState
import org.omarchypad.shell.SshHostsBridge
import org.omarchypad.shell.SshTargetParser
import org.omarchypad.shell.TerminalMode
import java.security.MessageDigest
import uniffi.opad_core.WingArrangement
import uniffi.opad_core.WingControlEnvelope
import uniffi.opad_core.WingControlEvent
import uniffi.opad_core.WingDeskLayout
import uniffi.opad_core.WingDisplayRect
import uniffi.opad_core.WingEdgeCrossing
import uniffi.opad_core.WingEscapeReason
import uniffi.opad_core.WingInterfaceCandidate
import uniffi.opad_core.WingLanKeys
import uniffi.opad_core.WingMonitor
import uniffi.opad_core.WingMsgType
import uniffi.opad_core.WingPairingPayload
import uniffi.opad_core.WingPanePayload
import uniffi.opad_core.WingPtyFrameKind
import uniffi.opad_core.WingReplayWindow
import uniffi.opad_core.WingSessionFsm
import uniffi.opad_core.WingSessionState
import uniffi.opad_core.WingTerminalMode
import uniffi.opad_core.WingTransportKind
import uniffi.opad_core.wingBase64Decode
import uniffi.opad_core.wingBase64Encode
import uniffi.opad_core.wingDecodeControlJson
import uniffi.opad_core.wingDecodeDiscoveryBeacon
import uniffi.opad_core.wingDecodePacket
import uniffi.opad_core.wingDecodePairingUri
import uniffi.opad_core.wingDeriveLanKeys
import uniffi.opad_core.wingEncodeControlJson
import uniffi.opad_core.wingEncodePacket
import uniffi.opad_core.wingPairingConfirmCode
import uniffi.opad_core.wingProtocolDefaults
import uniffi.opad_core.wingRankConnectAddresses
import uniffi.opad_core.wingRankInterfaces
import uniffi.opad_core.wingIsTailscaleIpv4
import uniffi.opad_core.wingSha256Hex
import uniffi.opad_core.wingShouldAutoPair
import java.io.BufferedReader
import java.io.BufferedWriter
import java.io.InputStreamReader
import java.io.OutputStreamWriter
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.MulticastSocket
import java.net.NetworkInterface
import java.net.Socket
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

enum class WingVerticalAlign(val prefValue: String, val label: String, val offset: Double) {
    TOP("top", "Top", -0.5),
    CENTER("center", "Center", 0.0),
    BOTTOM("bottom", "Bottom", 0.5);

    companion object {
        fun fromPref(raw: String?): WingVerticalAlign = when (raw?.lowercase()) {
            "top" -> TOP
            "bottom" -> BOTTOM
            else -> CENTER
        }
    }
}

data class DiscoveredWingPeer(
    val id: String,
    val name: String,
    val hostIp: String,
    val hostIps: List<String> = listOf(hostIp),
    val tcpPort: Int,
    val udpPort: Int,
    val transportKind: WingTransportKind,
    val arrangement: WingArrangement,
    val pairingActive: Boolean,
    val source: String,
    val lastSeenMs: Long,
)

data class WingUnifiedWorkspaceState(
    val hostWorkspaces: List<Int> = listOf(1, 2, 3),
    val wingWorkspaces: List<Int> = listOf(4, 5),
    val activeWorkspace: Int = 4,
    val activeMonitor: WingMonitor = WingMonitor.HOST,
)

data class WingLayoutSyncPayload(
    val arrangement: WingArrangement,
    val verticalAlign: Double,
)

data class WingScreensaverSyncPayload(
    val active: Boolean,
    val effect: String,
    val seed: Long,
    val startedAtMs: Long,
)

data class WingAppearanceSyncPayload(
    val themeSlug: String,
    val themeName: String,
    val isDark: Boolean,
    val paletteHex: Map<String, String> = emptyMap(),
    val wallpaperId: String? = null,
    val barStyle: String? = null,
    val animationsEnabled: Boolean? = null,
    val locked: Boolean? = null,
)

sealed interface WingControlExtensionEnvelope {
    data class LayoutSync(val payload: WingLayoutSyncPayload) : WingControlExtensionEnvelope
    data class ScreensaverSync(val payload: WingScreensaverSyncPayload) : WingControlExtensionEnvelope
    data class AppearanceSync(val payload: WingAppearanceSyncPayload) : WingControlExtensionEnvelope
    data class CursorShape(val shape: WingCursorShape) : WingControlExtensionEnvelope
}

/**
 * Pure Kotlin JSON codec (zero Android `org.json` dependency so JVM unit tests run cleanly)
 * for the four Wing continuity control envelopes:
 * `layout_sync`, `screensaver_sync`, `appearance_sync`, and `cursor_shape`.
 */
object WingControlExtensionCodec {
    fun decode(rawLine: String): WingControlExtensionEnvelope? {
        val root = MiniJson.parseObject(rawLine) ?: return null
        val type = (root["type"] as? String)?.trim()?.lowercase(Locale.US) ?: return null
        return when (type) {
            "layout_sync" -> {
                val arrRaw = (root["arrangement"] as? String)?.trim()?.lowercase(Locale.US) ?: "wing_on_right"
                val arrangement = if (arrRaw == "wing_on_left" || arrRaw == "left") {
                    WingArrangement.WING_ON_LEFT
                } else {
                    WingArrangement.WING_ON_RIGHT
                }
                val vAlign = asDouble(root["vertical_align"], 0.0).let {
                    if (it.isFinite()) it.coerceIn(-1.0, 1.0) else 0.0
                }
                WingControlExtensionEnvelope.LayoutSync(WingLayoutSyncPayload(arrangement, vAlign))
            }
            "screensaver_sync" -> {
                val active = (root["active"] as? Boolean) ?: false
                val effect = (root["effect"] as? String)?.trim()?.takeIf { it.isNotEmpty() } ?: "beams"
                val seed = asUnsignedLong(root["seed"], 42L)
                val startedAtMs = asUnsignedLong(root["started_at_ms"], 0L)
                WingControlExtensionEnvelope.ScreensaverSync(
                    WingScreensaverSyncPayload(
                        active = active,
                        effect = effect,
                        seed = seed,
                        startedAtMs = startedAtMs,
                    ),
                )
            }
            "appearance_sync" -> {
                val themeSlug = (root["theme_slug"] as? String).orEmpty()
                val themeName = (root["theme_name"] as? String).orEmpty()
                val isDark = (root["is_dark"] as? Boolean) ?: true
                val paletteMap = LinkedHashMap<String, String>()
                @Suppress("UNCHECKED_CAST")
                val palObj = root["palette_hex"] as? Map<String, Any?>
                if (palObj != null) {
                    for ((k, v) in palObj) {
                        val s = (v as? String)?.trim().orEmpty()
                        if (s.isNotEmpty()) paletteMap[k] = s
                    }
                }
                val wallpaperId = (root["wallpaper_id"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
                val barStyle = (root["bar_style"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
                val animationsEnabled = root["animations_enabled"] as? Boolean
                val locked = root["locked"] as? Boolean
                WingControlExtensionEnvelope.AppearanceSync(
                    WingAppearanceSyncPayload(
                        themeSlug = themeSlug,
                        themeName = themeName,
                        isDark = isDark,
                        paletteHex = paletteMap,
                        wallpaperId = wallpaperId,
                        barStyle = barStyle,
                        animationsEnabled = animationsEnabled,
                        locked = locked,
                    ),
                )
            }
            "cursor_shape" -> {
                val shape = WingCursorShape.fromWire(root["shape"] as? String)
                WingControlExtensionEnvelope.CursorShape(shape)
            }
            else -> null
        }
    }

    fun encodeLayoutSync(arrangement: WingArrangement, verticalAlign: Double): String {
        val arr = if (arrangement == WingArrangement.WING_ON_LEFT) "wing_on_left" else "wing_on_right"
        val clamped = verticalAlign.coerceIn(-1.0, 1.0)
        return """{"type":"layout_sync","arrangement":"$arr","vertical_align":$clamped}"""
    }

    fun encodeScreensaverSync(
        active: Boolean,
        effect: String = "beams",
        seed: Long = 0L,
        startedAtMs: Long = 0L,
    ): String =
        """{"type":"screensaver_sync","active":$active,"effect":"${escapeJson(effect)}","seed":$seed,"started_at_ms":$startedAtMs}"""

    fun encodeCursorShape(shape: WingCursorShape): String =
        """{"type":"cursor_shape","shape":"${escapeJson(shape.wireName)}"}"""

    private fun escapeJson(s: String): String = buildString(s.length) {
        for (ch in s) {
            when (ch) {
                '\\' -> append("\\\\")
                '"' -> append("\\\"")
                '\n' -> append("\\n")
                '\r' -> append("\\r")
                '\t' -> append("\\t")
                else -> append(ch)
            }
        }
    }

    private fun asDouble(raw: Any?, fallback: Double): Double = when (raw) {
        is Number -> raw.toDouble()
        is String -> raw.trim().toDoubleOrNull() ?: fallback
        else -> fallback
    }

    private fun asUnsignedLong(raw: Any?, fallback: Long): Long = when (raw) {
        is Long -> raw
        is Number -> raw.toLong()
        is String -> raw.trim().toULongOrNull()?.toLong() ?: raw.trim().toLongOrNull() ?: fallback
        else -> fallback
    }

    private class MiniJson(private val src: String) {
        private var pos = 0

        private fun skipWs() {
            while (pos < src.length && src[pos].isWhitespace()) pos++
        }

        private fun parseValue(): Any? {
            skipWs()
            if (pos >= src.length) return null
            return when (src[pos]) {
                '{' -> parseObj()
                '[' -> parseArr()
                '"' -> parseStr()
                't' -> if (src.startsWith("true", pos)) { pos += 4; true } else null
                'f' -> if (src.startsWith("false", pos)) { pos += 5; false } else null
                'n' -> if (src.startsWith("null", pos)) { pos += 4; null } else null
                else -> parseNumber()
            }
        }

        private fun parseObj(): Map<String, Any?>? {
            skipWs()
            if (pos >= src.length || src[pos] != '{') return null
            pos++
            val map = LinkedHashMap<String, Any?>()
            skipWs()
            if (pos < src.length && src[pos] == '}') {
                pos++
                return map
            }
            while (pos < src.length) {
                skipWs()
                val key = parseStr() ?: return null
                skipWs()
                if (pos >= src.length || src[pos] != ':') return null
                pos++
                val value = parseValue()
                map[key] = value
                skipWs()
                if (pos >= src.length) return null
                when (src[pos]) {
                    ',' -> pos++
                    '}' -> { pos++; return map }
                    else -> return null
                }
            }
            return null
        }

        private fun parseArr(): List<Any?>? {
            if (pos >= src.length || src[pos] != '[') return null
            pos++
            val list = ArrayList<Any?>()
            skipWs()
            if (pos < src.length && src[pos] == ']') {
                pos++
                return list
            }
            while (pos < src.length) {
                list += parseValue()
                skipWs()
                if (pos >= src.length) return null
                when (src[pos]) {
                    ',' -> pos++
                    ']' -> { pos++; return list }
                    else -> return null
                }
            }
            return null
        }

        private fun parseStr(): String? {
            if (pos >= src.length || src[pos] != '"') return null
            pos++
            val sb = StringBuilder()
            while (pos < src.length) {
                val ch = src[pos++]
                when (ch) {
                    '"' -> return sb.toString()
                    '\\' -> {
                        if (pos >= src.length) return null
                        when (val esc = src[pos++]) {
                            '"', '\\', '/' -> sb.append(esc)
                            'b' -> sb.append('\b')
                            'f' -> sb.append('\u000C')
                            'n' -> sb.append('\n')
                            'r' -> sb.append('\r')
                            't' -> sb.append('\t')
                            'u' -> {
                                if (pos + 4 > src.length) return null
                                val code = src.substring(pos, pos + 4).toIntOrNull(16) ?: return null
                                sb.append(code.toChar())
                                pos += 4
                            }
                            else -> sb.append(esc)
                        }
                    }
                    else -> sb.append(ch)
                }
            }
            return null
        }

        private fun parseNumber(): Any? {
            val start = pos
            while (pos < src.length && src[pos] in "0123456789-+eE.") pos++
            if (pos == start) return null
            val token = src.substring(start, pos)
            if (token.contains('.') || token.contains('e') || token.contains('E')) {
                return token.toDoubleOrNull()
            }
            return token.toLongOrNull() ?: token.toULongOrNull()?.toLong() ?: token.toDoubleOrNull()
        }

        companion object {
            fun parseObject(raw: String): Map<String, Any?>? {
                val parser = MiniJson(raw)
                return parser.parseObj()
            }
        }
    }
}

/**
 * LAN-first paired transport priority ranking:
 * `USB-C (10) > LocalHotspot (20) > SharedLan (30) > Tailscale (40) > Other (100)`.
 */
object WingTransportPriority {
    fun priorityForIp(ip: String): Int = when (classifyIp(ip)) {
        WingTransportKind.USB_TETHER -> 10
        WingTransportKind.LOCAL_HOTSPOT -> 20
        WingTransportKind.SHARED_LAN -> 30
        WingTransportKind.TAILSCALE -> 40
        WingTransportKind.OTHER -> 100
    }

    fun classifyIp(ip: String): WingTransportKind {
        val clean = ip.trim()
        if (clean.startsWith("192.168.42.") || clean.startsWith("169.254.")) {
            return WingTransportKind.USB_TETHER
        }
        if (clean.startsWith("172.20.10.") || clean.startsWith("192.168.43.") || clean.startsWith("192.168.49.")) {
            return WingTransportKind.LOCAL_HOTSPOT
        }
        if (isTailscaleIpv4Pure(clean)) {
            return WingTransportKind.TAILSCALE
        }
        if (isPrivateLanIpv4(clean)) {
            return WingTransportKind.SHARED_LAN
        }
        return WingTransportKind.OTHER
    }

    fun rankLanFirst(ips: List<String>): List<String> {
        val seen = LinkedHashSet<String>()
        val filtered = ArrayList<String>()
        for (raw in ips) {
            val ip = raw.trim()
            if (ip.isEmpty() || ip == "127.0.0.1" || ip.startsWith("127.") || ip == "::1") continue
            if (seen.add(ip)) filtered += ip
        }
        return filtered.sortedBy { priorityForIp(it) }
    }

    private fun isTailscaleIpv4Pure(ip: String): Boolean {
        val parts = ip.split('.')
        if (parts.size != 4) return false
        val a = parts[0].toIntOrNull() ?: return false
        val b = parts[1].toIntOrNull() ?: return false
        val c = parts[2].toIntOrNull() ?: return false
        val d = parts[3].toIntOrNull() ?: return false
        if (c !in 0..255 || d !in 0..255) return false
        return a == 100 && b in 64..127
    }

    private fun isPrivateLanIpv4(ip: String): Boolean {
        val parts = ip.split('.')
        if (parts.size != 4) return false
        val a = parts[0].toIntOrNull() ?: return false
        val b = parts[1].toIntOrNull() ?: return false
        val c = parts[2].toIntOrNull() ?: return false
        val d = parts[3].toIntOrNull() ?: return false
        if (c !in 0..255 || d !in 0..255) return false
        return a == 10 || (a == 192 && b == 168) || (a == 172 && b in 16..31)
    }
}

/**
 * Pure exponential-backoff reconnect state machine (`300ms -> 600ms -> 1.2s -> 2.5s -> 5s` cap).
 * Keeps the live workspace visible during transient drops and only falls back to Pairing on
 * explicit user disconnect or prolonged timeout.
 */
class WingReconnectStateMachine(
    val maxWindowMs: Long = DEFAULT_MAX_WINDOW_MS,
) {
    var reconnecting: Boolean = false
        private set
    var timedOut: Boolean = false
        private set
    var attemptCount: Int = 0
        private set
    private var startedAtMs: Long = 0L

    fun onConnected() {
        reconnecting = false
        timedOut = false
        attemptCount = 0
        startedAtMs = 0L
    }

    fun onManualDisconnect() {
        reconnecting = false
        timedOut = false
        attemptCount = 0
        startedAtMs = 0L
    }

    /**
     * Transitions into silent background reconnect if the session was previously connected.
     * Returns true when silent reconnect should run (workspace stays visible).
     */
    fun onTransientSocketLoss(wasConnected: Boolean, manuallyDisconnected: Boolean, nowMs: Long): Boolean {
        if (!wasConnected || manuallyDisconnected) {
            reconnecting = false
            return false
        }
        if (!reconnecting) {
            reconnecting = true
            timedOut = false
            attemptCount = 0
            startedAtMs = nowMs
        }
        return true
    }

    /**
     * Returns the next backoff delay in ms, or `null` if the prolonged reconnect window has expired.
     */
    fun nextBackoffDelayMs(nowMs: Long): Long? {
        if (!reconnecting) return null
        val elapsed = (nowMs - startedAtMs).coerceAtLeast(0L)
        if (elapsed >= maxWindowMs) {
            reconnecting = false
            timedOut = true
            return null
        }
        val delay = delayForAttempt(attemptCount)
        attemptCount += 1
        return delay
    }

    companion object {
        val BACKOFF_STEPS_MS: List<Long> = listOf(300L, 600L, 1_200L, 2_500L, 5_000L)
        const val DEFAULT_MAX_WINDOW_MS: Long = 60_000L

        fun delayForAttempt(attemptIndex: Int): Long {
            val idx = attemptIndex.coerceAtLeast(0)
            return BACKOFF_STEPS_MS[idx.coerceAtMost(BACKOFF_STEPS_MS.lastIndex)]
        }
    }
}

/**
 * Pure SHA-256 loop guard for two-way Universal Clipboard synchronization.
 * Guarantees remote clipboard writes into Android `ClipboardManager` never echo back to the host.
 */
class WingClipboardLoopGuard {
    @Volatile private var lastRemoteSha256: String? = null
    @Volatile private var lastLocalSentSha256: String? = null

    fun recordRemoteReceived(text: String, providedSha256Hex: String? = null): String {
        val hash = providedSha256Hex?.takeIf { it.isNotBlank() }?.lowercase(Locale.US) ?: sha256Hex(text)
        lastRemoteSha256 = hash
        lastLocalSentSha256 = hash
        return hash
    }

    /**
     * Returns the SHA-256 hex digest if this local clipboard text should be transmitted to the host,
     * or `null` if empty or suppressed as an echo/duplicate.
     */
    fun shouldSendLocal(text: String): String? {
        if (text.isEmpty()) return null
        val hash = sha256Hex(text)
        if (hash.equals(lastRemoteSha256, ignoreCase = true)) return null
        if (hash.equals(lastLocalSentSha256, ignoreCase = true)) return null
        lastLocalSentSha256 = hash
        return hash
    }

    fun reset() {
        lastRemoteSha256 = null
        lastLocalSentSha256 = null
    }

    companion object {
        fun sha256Hex(text: String): String {
            val digest = MessageDigest.getInstance("SHA-256").digest(text.toByteArray(Charsets.UTF_8))
            val sb = StringBuilder(digest.size * 2)
            for (b in digest) {
                val v = b.toInt() and 0xFF
                sb.append("0123456789abcdef"[v ushr 4])
                sb.append("0123456789abcdef"[v and 0x0F])
            }
            return sb.toString()
        }
    }
}

/**
 * Pure pane-throw payload builder preserving real Web scroll offsets and active SSH terminal metadata.
 */
object WingPaneThrowBuilder {
    fun buildPayload(
        tile: uniffi.opad_core.WmTileState,
        shell: ShellState,
    ): WingPanePayload {
        val liveView = shell.webViewRefs[tile.id]
        val scrollOffset = when {
            liveView != null && (liveView.scrollX != 0 || liveView.scrollY != 0) ->
                liveView.scrollX.toDouble() to liveView.scrollY.toDouble()
            shell.webScrollOffsets[tile.id] != null ->
                shell.webScrollOffsets[tile.id]!!
            shell.pendingWebScroll[tile.id] != null ->
                shell.pendingWebScroll[tile.id]!!.let { it.first.toDouble() to it.second.toDouble() }
            else -> 0.0 to 0.0
        }
        val term = shell.terminalControllers[tile.id]
        val sshTarget = term?.resolveSshTargetForThrow()
            ?: tile.address?.takeIf { it.isNotBlank() }?.let { addr ->
                SshHostsBridge.resolveHostAlias(addr, shell.savedHosts)
                    ?: shell.savedHosts.firstOrNull {
                        it.id == addr || it.name.equals(addr, ignoreCase = true)
                    }
                    ?: SshTargetParser.parse(addr)
            }
        return buildPayloadFromInputs(
            tile = tile,
            browserUrl = shell.browserUrls[tile.id],
            webScrollX = scrollOffset.first,
            webScrollY = scrollOffset.second,
            webDesktopMode = shell.webDesktopMode[tile.id] == true,
            shieldsEnabled = shell.shieldsEnabled,
            noteFileName = shell.noteFiles[tile.id]?.name,
            noteContent = runCatching { shell.noteFiles[tile.id]?.readText().orEmpty() }.getOrDefault(""),
            sshTarget = sshTarget,
            terminalMode = term?.mode,
            wingPtyStreamId = term?.activeWingPtyStreamId,
        )
    }

    fun buildPayloadFromInputs(
        tile: uniffi.opad_core.WmTileState,
        browserUrl: String? = null,
        webScrollX: Double = 0.0,
        webScrollY: Double = 0.0,
        webDesktopMode: Boolean = false,
        shieldsEnabled: Boolean = true,
        noteFileName: String? = null,
        noteContent: String = "",
        sshTarget: org.omarchypad.shell.SshTarget? = null,
        terminalMode: TerminalMode? = null,
        wingPtyStreamId: String? = null,
    ): WingPanePayload = when (tile.kind) {
        "web" -> WingPanePayload.Web(
            url = browserUrl ?: tile.address ?: "https://omarchy.org",
            scrollX = webScrollX.coerceAtLeast(0.0),
            scrollY = webScrollY.coerceAtLeast(0.0),
            title = tile.title,
            desktopMode = webDesktopMode,
            shieldsEnabled = shieldsEnabled,
        )
        "notes" -> WingPanePayload.Note(
            title = tile.title,
            path = noteFileName,
            content = noteContent,
        )
        else -> {
            val streamId = wingPtyStreamId?.takeIf { it.isNotBlank() }
            val termMode = if (terminalMode == TerminalMode.WING_PTY_PROXY && streamId != null) {
                WingTerminalMode.PTY_PROXY
            } else {
                WingTerminalMode.SSH_ATTACH
            }
            WingPanePayload.Terminal(
                mode = termMode,
                host = sshTarget?.hostname,
                user = sshTarget?.username,
                port = sshTarget?.port?.toUShort(),
                attachCmd = sshTarget?.attachCommand,
                cwd = null,
                ptyStreamId = streamId,
                title = tile.title,
            )
        }
    }
}

object WingLinkDetector {
    fun detectRankedInterfaces(): List<WingInterfaceCandidate> {
        val raw = mutableListOf<WingInterfaceCandidate>()
        runCatching {
            val ifaces = NetworkInterface.getNetworkInterfaces() ?: return@runCatching
            while (ifaces.hasMoreElements()) {
                val iface = ifaces.nextElement()
                if (!iface.isUp || iface.isLoopback) continue
                val addrs = iface.inetAddresses
                while (addrs.hasMoreElements()) {
                    val addr = addrs.nextElement()
                    if (addr is Inet4Address && !addr.isLoopbackAddress) {
                        val ip = addr.hostAddress ?: continue
                        raw += WingInterfaceCandidate(
                            ifaceName = iface.name,
                            ip = ip,
                            kind = WingTransportKind.OTHER,
                            priority = 0u,
                        )
                    }
                }
            }
        }
        return rankCandidates(raw)
    }

    fun rankCandidates(candidates: List<WingInterfaceCandidate>): List<WingInterfaceCandidate> =
        wingRankInterfaces(candidates)

    fun badgeLabel(kind: WingTransportKind?): String = when (kind) {
        WingTransportKind.USB_TETHER -> "USB-C"
        WingTransportKind.LOCAL_HOTSPOT -> "Hotspot"
        WingTransportKind.SHARED_LAN -> "LAN"
        WingTransportKind.TAILSCALE -> "Tailscale"
        WingTransportKind.OTHER, null -> "Offline"
    }
}

/**
 * Pure control message applier so Wing TCP control handling (ThemeSync, WorkspaceStripSync,
 * ClipboardSync, Heartbeat, ReleaseAll, Disconnect) can be verified cleanly in JVM unit tests.
 */
class WingControlDispatcher(
    private val onHello: ((deviceName: String, width: Int, height: Int, scale: Double) -> Unit)? = null,
    private val onThemeSlugSelected: (slug: String) -> Boolean,
    private val onThemeSyncedMetadata: (slug: String, name: String, isDark: Boolean, paletteHex: Map<String, String>) -> Unit,
    private val onWorkspaceStripUpdated: (WingUnifiedWorkspaceState) -> Unit,
    private val onClipboardSynced: (text: String, sha256Hex: String) -> Unit,
    private val onClipboardImageSynced: ((mimeType: String, bytes: ByteArray, sha256Hex: String) -> Unit)? = null,
    private val onPaneThrow: ((paneId: String, targetMonitor: WingMonitor, targetWorkspace: Int?, payload: WingPanePayload, startDrag: Boolean, dropNormY: Double?) -> Unit)? = null,
    private val onPtyFrame: ((streamId: String, kind: WingPtyFrameKind, data: ByteArray?, cols: Int?, rows: Int?) -> Unit)? = null,
    private val onHeartbeatRtt: (Double) -> Unit,
    private val onHeartbeatReceived: ((seq: Long, sentAtMs: Long, rttMs: Double?) -> Unit)? = null,
    private val onReleaseAll: (String) -> Unit,
    private val onDisconnect: (String) -> Unit,
    private val onAutoPairGrant: ((WingControlEnvelope.AutoPairGrant) -> Unit)? = null,
    private val onPairPending: ((hostName: String, peerIp: String, expiresInSecs: Int) -> Unit)? = null,
    private val onAutoPairDenied: ((String) -> Unit)? = null,
    private val onWorkspaceSwitch: ((targetMonitor: WingMonitor, workspace: Int) -> Unit)? = null,
    private val onThrowFocusedRequest: ((targetMonitor: WingMonitor, targetWorkspace: Int?) -> Unit)? = null,
    private val onLayoutSync: ((WingLayoutSyncPayload) -> Unit)? = null,
    private val onScreensaverSync: ((WingScreensaverSyncPayload) -> Unit)? = null,
    private val onAppearanceSync: ((WingAppearanceSyncPayload) -> Unit)? = null,
    private val onCursorShape: ((WingCursorShape) -> Unit)? = null,
) {
    fun applyJson(rawLine: String): WingControlEnvelope? {
        val env = runCatching { wingDecodeControlJson(rawLine) }.getOrNull()
        if (env != null) {
            apply(env)
            return env
        }
        val ext = WingControlExtensionCodec.decode(rawLine)
        if (ext != null) {
            applyExtension(ext)
        }
        return null
    }

    fun applyJsonHandled(rawLine: String): Boolean {
        val env = runCatching { wingDecodeControlJson(rawLine) }.getOrNull()
        if (env != null) {
            apply(env)
            return true
        }
        val ext = WingControlExtensionCodec.decode(rawLine) ?: return false
        applyExtension(ext)
        return true
    }

    fun applyExtension(extension: WingControlExtensionEnvelope) {
        when (extension) {
            is WingControlExtensionEnvelope.LayoutSync -> onLayoutSync?.invoke(extension.payload)
            is WingControlExtensionEnvelope.ScreensaverSync -> onScreensaverSync?.invoke(extension.payload)
            is WingControlExtensionEnvelope.AppearanceSync -> onAppearanceSync?.invoke(extension.payload)
            is WingControlExtensionEnvelope.CursorShape -> onCursorShape?.invoke(extension.shape)
        }
    }

    fun apply(envelope: WingControlEnvelope) {
        when (envelope) {
            is WingControlEnvelope.Hello -> {
                onHello?.invoke(
                    envelope.deviceName,
                    envelope.width.toInt(),
                    envelope.height.toInt(),
                    envelope.scale,
                )
            }
            is WingControlEnvelope.ThemeSync -> {
                onThemeSlugSelected(envelope.slug)
                onThemeSyncedMetadata(
                    envelope.slug,
                    envelope.name,
                    envelope.isDark,
                    envelope.paletteHex,
                )
            }
            is WingControlEnvelope.WorkspaceStripSync -> {
                onWorkspaceStripUpdated(
                    WingUnifiedWorkspaceState(
                        hostWorkspaces = envelope.hostWorkspaces.map { it.toInt() },
                        wingWorkspaces = envelope.wingWorkspaces.map { it.toInt() },
                        activeWorkspace = envelope.activeWorkspace.toInt(),
                        activeMonitor = envelope.activeMonitor,
                    ),
                )
            }
            is WingControlEnvelope.ClipboardSync -> {
                val text = envelope.text
                if (text != null) {
                    val computed = wingSha256Hex(text.toByteArray(Charsets.UTF_8))
                    if (envelope.sha256Hex.isEmpty() || envelope.sha256Hex.equals(computed, ignoreCase = true)) {
                        onClipboardSynced(text, computed)
                    }
                } else {
                    val b64 = envelope.bytesBase64
                    if (!b64.isNullOrBlank()) {
                        val bytes = runCatching { wingBase64Decode(b64) }.getOrNull()
                        if (bytes != null) {
                            val computed = wingSha256Hex(bytes)
                            if (envelope.sha256Hex.isEmpty() || envelope.sha256Hex.equals(computed, ignoreCase = true)) {
                                onClipboardImageSynced?.invoke(envelope.mimeType, bytes, computed)
                            }
                        }
                    }
                }
            }
            is WingControlEnvelope.PaneThrow -> {
                onPaneThrow?.invoke(
                    envelope.paneId,
                    envelope.targetMonitor,
                    envelope.targetWorkspace?.toInt(),
                    envelope.payload,
                    envelope.startDrag,
                    envelope.dropNormY,
                )
            }
            is WingControlEnvelope.PtyFrame -> {
                val bytes = envelope.dataBase64?.let { b64 ->
                    runCatching { wingBase64Decode(b64) }.getOrNull()
                }
                onPtyFrame?.invoke(
                    envelope.streamId,
                    envelope.kind,
                    bytes,
                    envelope.cols?.toInt(),
                    envelope.rows?.toInt(),
                )
            }
            is WingControlEnvelope.Heartbeat -> {
                envelope.rttMs?.let { onHeartbeatRtt(it) }
                onHeartbeatReceived?.invoke(
                    envelope.seq.toLong(),
                    envelope.sentAtMs.toLong(),
                    envelope.rttMs,
                )
            }
            is WingControlEnvelope.ReleaseAll -> onReleaseAll(envelope.reason)
            is WingControlEnvelope.Disconnect -> onDisconnect(envelope.reason)
            is WingControlEnvelope.AutoPairRequest -> Unit
            is WingControlEnvelope.AutoPairGrant -> onAutoPairGrant?.invoke(envelope)
            is WingControlEnvelope.PairPending -> onPairPending?.invoke(
                envelope.hostName,
                envelope.peerIp,
                envelope.expiresInSecs.toInt(),
            )
            is WingControlEnvelope.AutoPairDenied -> onAutoPairDenied?.invoke(envelope.reason)
            is WingControlEnvelope.WorkspaceSwitch -> onWorkspaceSwitch?.invoke(
                envelope.targetMonitor,
                envelope.workspace.toInt(),
            )
            is WingControlEnvelope.ThrowFocusedRequest -> onThrowFocusedRequest?.invoke(
                envelope.targetMonitor,
                envelope.targetWorkspace?.toInt(),
            )
            is WingControlEnvelope.LayoutSync -> onLayoutSync?.invoke(
                WingLayoutSyncPayload(
                    arrangement = envelope.arrangement,
                    verticalAlign = envelope.verticalAlign,
                ),
            )
            is WingControlEnvelope.ScreensaverSync -> onScreensaverSync?.invoke(
                WingScreensaverSyncPayload(
                    active = envelope.active,
                    effect = envelope.effect,
                    seed = envelope.seed.toLong(),
                    startedAtMs = envelope.startedAtMs.toLong(),
                ),
            )
            is WingControlEnvelope.AppearanceSync -> onAppearanceSync?.invoke(
                WingAppearanceSyncPayload(
                    themeSlug = envelope.themeSlug,
                    themeName = envelope.themeName,
                    isDark = envelope.isDark,
                    paletteHex = envelope.paletteHex,
                    wallpaperId = envelope.wallpaperId,
                    barStyle = envelope.barStyle,
                    animationsEnabled = envelope.animationsEnabled,
                    locked = envelope.locked,
                ),
            )
            is WingControlEnvelope.CursorShape -> onCursorShape?.invoke(
                WingCursorShape.fromWire(envelope.shape),
            )
        }
    }
}

@Stable
class WingController(
    private val context: Context,
    private val shell: ShellState,
    private val scope: CoroutineScope,
    inputSink: WingNativeInputSink? = null,
) {
    private val defaults = wingProtocolDefaults()
    private val displayModeStore = DisplayModeStore(context)
    private val prefs = context.getSharedPreferences(DisplayMode.PREFS_NAME, Context.MODE_PRIVATE)
    private val fsm = WingSessionFsm(defaults.watchdogTimeoutMs)
    private val replayWindow = WingReplayWindow(defaults.replayWindowWidth)

    var displayMode by mutableStateOf(displayModeStore.load())
        private set
    var sessionState by mutableStateOf(WingSessionState.IDLE)
        private set
    var activeMonitor by mutableStateOf(WingMonitor.HOST)
        private set
    var arrangement by mutableStateOf(
        if (prefs.getString("wing_arrangement", "right") == "left") {
            WingArrangement.WING_ON_LEFT
        } else {
            WingArrangement.WING_ON_RIGHT
        },
    )
        private set
    var verticalAlign by mutableStateOf(
        WingVerticalAlign.fromPref(prefs.getString("wing_vertical_align", "center")),
    )
        private set

    var localInterfaces by mutableStateOf<List<WingInterfaceCandidate>>(emptyList())
        private set
    val discoveredPeers = mutableStateListOf<DiscoveredWingPeer>()
    var connectedPeerName by mutableStateOf<String?>(null)
        private set
    var connectedHostIp by mutableStateOf<String?>(null)
        private set
    var activeTransportKind by mutableStateOf<WingTransportKind?>(null)
        private set
    var rttMs by mutableDoubleStateOf(-1.0)
        private set
    var lastError by mutableStateOf<String?>(null)
        private set
    var connectingPeerName by mutableStateOf<String?>(null)
        private set
    var awaitingApprovalOnHost by mutableStateOf<String?>(null)
        private set
    var pairingConfirmCode by mutableStateOf<String?>(null)
        private set
    var lastSyncedThemeSlug by mutableStateOf<String?>(null)
        private set
    var unifiedWorkspaces by mutableStateOf(WingUnifiedWorkspaceState())
        private set
    var toastTitle by mutableStateOf<String?>(null)
        private set
    var toastDetail by mutableStateOf<String?>(null)
        private set
    var liveWorkspaceActive by mutableStateOf(true)
    var reconnecting by mutableStateOf(false)
        private set
    var reconnectTimedOut by mutableStateOf(false)
        private set
    var reconnectAttempt by mutableIntStateOf(0)
        private set
    var wakeSignalEpoch by mutableIntStateOf(0)
        private set

    private val reconnectStateMachine = WingReconnectStateMachine()
    val clipboardLoopGuard = WingClipboardLoopGuard()
    private var clipboardListener: ClipboardManager.OnPrimaryClipChangedListener? = null
    private var lastKnownHostIps: List<String> = emptyList()
    private var reconnectJob: Job? = null

    private var hostDisplayRect = WingDisplayRect("iPad Pro", 1366.0, 1024.0, 2.0)

    val inputBridge: WingInputBridge = WingInputBridge(
        initialLayout = WingDeskLayout(
            hostDisplay = hostDisplayRect,
            wingDisplay = currentDisplayRect(),
            arrangement = arrangement,
            verticalOffset = verticalAlign.offset,
        ),
        sink = inputSink,
        onSlideBackToHost = { crossing -> handleLocalSlideBack(crossing) },
        onRemotePointerMove = { xPx, yPx, _ ->
            val density = context.resources.displayMetrics.density.coerceAtLeast(1f)
            val xDp = (xPx / density).toDouble()
            val yDp = (yPx / density).toDouble()
            val resolvedShape = WingCursorShapeResolver.resolve(
                xDp = xDp,
                yDp = yDp,
                placements = shell.placements,
                dividers = shell.dividers,
                stageArea = shell.stageArea,
                barHeightDp = shell.waybarHeightDp.toDouble(),
                barHidden = shell.barHidden || shell.activeWorkspace.fullscreen,
                modalOpen = shell.activeModal != org.omarchypad.shell.ShellModal.NONE ||
                    shell.activeBarPanel != null,
            )
            inputBridge.updateLocalCursorShape(resolvedShape)
            if (shell.isPointerDragging) {
                scope.launch(Dispatchers.Main) {
                    if (shell.isPointerDragging) {
                        shell.updatePointerDrag(xDp, yDp)
                    }
                }
            }
        },
        onRemoteButtonRelease = { cancelled ->
            if (shell.isPointerDragging) {
                scope.launch(Dispatchers.Main) {
                    if (shell.isPointerDragging) {
                        shell.endPointerDrag(cancelled = cancelled)
                    }
                }
            }
        },
    )

    private var nsdManager: NsdManager? = null
    private var nsdDiscoveryListener: NsdManager.DiscoveryListener? = null
    private var beaconJob: Job? = null
    private var tcpJob: Job? = null
    private var udpJob: Job? = null
    private var pingJob: Job? = null
    private var watchdogJob: Job? = null
    private var toastJob: Job? = null
    private var autoProbeJob: Job? = null
    @Volatile private var autoConnectInFlight: Boolean = false
    @Volatile private var manuallyDisconnected: Boolean = false
    @Volatile private var lastPongMs: Long = 0L
    @Volatile private var lastRecallReason: String = ""

    fun lastPongAgeMs(): Long {
        val lp = lastPongMs
        if (lp <= 0L) return -1L
        return (System.currentTimeMillis() - lp).coerceAtLeast(0L)
    }

    private var tcpSocket: Socket? = null
    private var tcpWriter: BufferedWriter? = null
    private var udpSocket: DatagramSocket? = null
    private var activeUdpHost: InetAddress? = null
    private var activeUdpPort: Int = defaults.udpPort.toInt()
    private var lanKeys: WingLanKeys? = null

    private val udpSeq = AtomicInteger(1)
    private val udpPacketsSent = AtomicInteger(0)
    private val udpPacketsRecv = AtomicInteger(0)
    private val edgeCrossings = AtomicInteger(0)
    private val dirtyGen = AtomicLong(1)
    private val frameEpoch = AtomicLong(1)
    private val pingNonce = AtomicLong(1)

    private fun bumpWingDirty() {
        dirtyGen.incrementAndGet()
        frameEpoch.incrementAndGet()
    }
    private val pendingPingsNanos = ConcurrentHashMap<Long, Long>()
    private val ptyStreamToTileId = ConcurrentHashMap<String, String>()
    var lastSyncedClipboardImage: Pair<String, ByteArray>? by mutableStateOf(null)
        private set

    val primaryInterface: WingInterfaceCandidate?
        get() = localInterfaces.firstOrNull()

    val isConnected: Boolean
        get() = sessionState == WingSessionState.CONNECTED ||
            sessionState == WingSessionState.ACTIVE_ON_HOST ||
            sessionState == WingSessionState.ACTIVE_ON_WING

    val keepWorkspaceVisible: Boolean
        get() = isConnected || reconnecting

    init {
        shell.onLocalScreensaverWake = {
            sendScreensaverWakeToHost()
        }
    }

    private val controlDispatcher = WingControlDispatcher(
        onHello = { name, width, height, scale ->
            if (name.isNotBlank()) {
                connectedPeerName = name
            }
            if (width > 0 && height > 0) {
                hostDisplayRect = WingDisplayRect(
                    name = name.ifBlank { "iPad Pro" },
                    width = width.toDouble(),
                    height = height.toDouble(),
                    scale = scale.coerceAtLeast(1.0),
                )
                syncLayoutToBridge()
            }
        },
        onThemeSlugSelected = { slug ->
            val matched = shell.themes.any {
                it.slug.equals(slug, ignoreCase = true) ||
                    it.id.equals(slug, ignoreCase = true) ||
                    it.name.equals(slug, ignoreCase = true)
            }
            if (matched) {
                shell.selectTheme(slug, animate = false)
            }
            matched
        },
        onThemeSyncedMetadata = { slug, _, _, _ ->
            lastSyncedThemeSlug = slug
        },
        onWorkspaceStripUpdated = { strip ->
            unifiedWorkspaces = strip
            activeMonitor = strip.activeMonitor
            bumpWingDirty()
            if (strip.activeMonitor == WingMonitor.WING) {
                liveWorkspaceActive = true
                if (strip.activeWorkspace in 4..5) {
                    shell.switchWorkspace(WingWorkspaceMapper.wingWorkspaceToShellIndex(strip.activeWorkspace))
                }
            }
        },
        onClipboardSynced = { text, sha ->
            clipboardLoopGuard.recordRemoteReceived(text, sha)
            shell.clipboardHistory.record(text, source = "Wing")
            runCatching {
                val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
                cm?.setPrimaryClip(ClipData.newPlainText("OPad Wing", text))
            }
        },
        onClipboardImageSynced = { mime, bytes, _ ->
            lastSyncedClipboardImage = mime to bytes
            shell.postNotification("Wing Clipboard", "Synced $mime (${bytes.size} B)", "󰅌")
        },
        onPaneThrow = { paneId, targetMonitor, targetWorkspace, payload, startDrag, dropNormY ->
            if (targetMonitor == WingMonitor.WING) {
                bumpWingDirty()
                receiveThrownPane(paneId, targetWorkspace, payload, startDrag = startDrag, dropNormY = dropNormY)
            }
        },
        onPtyFrame = { streamId, kind, data, _, _ ->
            val tileId = ptyStreamToTileId[streamId]
            val term = tileId?.let { shell.terminalControllers[it] }
            when (kind) {
                WingPtyFrameKind.STDOUT -> {
                    if (term != null && data != null) {
                        term.feedWingPtyOutput(data)
                    }
                }
                WingPtyFrameKind.CLOSE -> {
                    ptyStreamToTileId.remove(streamId)
                    term?.feedWingPtyOutput("\r\n\u001b[33m[wing-pty closed]\u001b[0m\r\n".toByteArray(Charsets.UTF_8))
                }
                else -> Unit
            }
        },
        onHeartbeatRtt = { measured ->
            if (measured >= 0.0 && measured.isFinite()) {
                rttMs = measured
            }
        },
        onHeartbeatReceived = { seq, sentAtMs, _ ->
            val nowMs = System.currentTimeMillis()
            fsm.onPong(nowMs.toULong())
            lastPongMs = nowMs
            // Echo TCP Heartbeat reply back so host watchdog stays green over Tailscale even if a UDP packet drops
            sendControlEnvelope(
                WingControlEnvelope.Heartbeat(
                    seq = seq.toULong(),
                    sentAtMs = sentAtMs.toULong(),
                    rttMs = if (rttMs >= 0.0) rttMs else null,
                ),
            )
        },
        onReleaseAll = { reason ->
            inputBridge.releaseAll()
            val act = fsm.onEscape(WingEscapeReason.REMOTE_LEAVE)
            sessionState = act.state
            activeMonitor = act.activeMonitor
            lastRecallReason = reason
            bumpWingDirty()
            val lower = reason.lowercase(Locale.US)
            val abnormal = lower.contains("watchdog") ||
                lower.contains("timeout") ||
                lower.contains("panic") ||
                lower.contains("background") ||
                lower.contains("disconnect") ||
                lower.contains("error")
            if (abnormal) {
                showToast("Cursor returned to iPad", reason.replace('_', ' '))
            }
        },
        onDisconnect = { reason ->
            disconnectInternal(WingEscapeReason.MANUAL_DISCONNECT, reason, showDisconnectToast = true)
        },
        onAutoPairGrant = { grant ->
            handleAutoPairGrant(grant)
        },
        onPairPending = { hostName, _, _ ->
            awaitingApprovalOnHost = hostName
            connectingPeerName = hostName
            lastError = null
        },
        onAutoPairDenied = { reason ->
            autoConnectInFlight = false
            connectingPeerName = null
            awaitingApprovalOnHost = null
            lastError = reason.ifBlank { "Declined on iPad" }
        },
        onWorkspaceSwitch = { targetMonitor, workspace ->
            if (targetMonitor == WingMonitor.WING) {
                liveWorkspaceActive = true
                activeMonitor = WingMonitor.WING
                shell.switchWorkspace(WingWorkspaceMapper.wingWorkspaceToShellIndex(workspace))
                unifiedWorkspaces = unifiedWorkspaces.copy(
                    activeWorkspace = workspace,
                    activeMonitor = WingMonitor.WING,
                )
                bumpWingDirty()
            }
        },
        onThrowFocusedRequest = { targetMonitor, targetWorkspace ->
            if (targetMonitor == WingMonitor.HOST) {
                bumpWingDirty()
                throwFocusedPaneToHost(targetWorkspace)
            }
        },
        onLayoutSync = { payload ->
            selectArrangement(payload.arrangement, notifyPeer = false)
            val align = when {
                payload.verticalAlign <= -0.25 -> WingVerticalAlign.TOP
                payload.verticalAlign >= 0.25 -> WingVerticalAlign.BOTTOM
                else -> WingVerticalAlign.CENTER
            }
            selectVerticalAlign(align, notifyPeer = false)
            inputBridge.updateArrangement(payload.arrangement, payload.verticalAlign)
            bumpWingDirty()
        },
        onScreensaverSync = { payload ->
            shell.applyRemoteScreensaverSync(
                active = payload.active,
                effectName = payload.effect,
                seed = payload.seed,
                startedAtMs = payload.startedAtMs,
            )
            if (!payload.active) {
                wakeSignalEpoch += 1
            }
            bumpWingDirty()
        },
        onAppearanceSync = { payload ->
            shell.applyAppearanceSync(
                themeSlug = payload.themeSlug,
                themeName = payload.themeName,
                isDark = payload.isDark,
                paletteHex = payload.paletteHex,
                wallpaperId = payload.wallpaperId,
                barStyle = payload.barStyle,
                animationsEnabled = payload.animationsEnabled,
                locked = payload.locked,
            )
            if (payload.themeSlug.isNotBlank()) {
                lastSyncedThemeSlug = payload.themeSlug
            }
            bumpWingDirty()
        },
        onCursorShape = { shape ->
            inputBridge.setRemoteCursorShape(shape)
        },
    )

    private fun currentDisplayRect(): WingDisplayRect {
        val dm = context.resources.displayMetrics
        return WingDisplayRect(
            name = Build.MODEL ?: "Android Wing",
            width = dm.widthPixels.coerceAtLeast(1).toDouble(),
            height = dm.heightPixels.coerceAtLeast(1).toDouble(),
            scale = dm.density.toDouble().coerceAtLeast(1.0),
        )
    }

    private fun syncLayoutToBridge() {
        inputBridge.updateLayout(
            WingDeskLayout(
                hostDisplay = hostDisplayRect,
                wingDisplay = currentDisplayRect(),
                arrangement = arrangement,
                verticalOffset = verticalAlign.offset,
            ),
        )
    }

    private var lastReportedWidthPx: Int = 0
    private var lastReportedHeightPx: Int = 0

    fun updateDisplayGeometry(widthPx: Int, heightPx: Int, density: Float) {
        if (widthPx <= 0 || heightPx <= 0) return
        val changed = widthPx != lastReportedWidthPx || heightPx != lastReportedHeightPx
        lastReportedWidthPx = widthPx
        lastReportedHeightPx = heightPx
        inputBridge.updateWingDisplaySize(widthPx.toDouble(), heightPx.toDouble(), density.toDouble())
        // Rotation / Unfolded <-> Cover resilience: preserve live TCP+UDP link and notify host of new bounds
        if (changed && isConnected) {
            sendControlEnvelope(
                WingControlEnvelope.Hello(
                    deviceName = Build.MODEL ?: "Android Wing",
                    os = "android",
                    width = widthPx.toUInt(),
                    height = heightPx.toUInt(),
                    scale = density.toDouble().coerceAtLeast(1.0),
                    mode = "wing",
                ),
            )
        }
    }

    fun showToast(title: String, detail: String? = null, durationMs: Long = 2600L) {
        toastJob?.cancel()
        toastTitle = title
        toastDetail = detail
        toastJob = scope.launch {
            delay(durationMs)
            toastTitle = null
            toastDetail = null
        }
    }

    fun refreshLocalInterfaces() {
        localInterfaces = WingLinkDetector.detectRankedInterfaces()
        if (activeTransportKind == null) {
            activeTransportKind = primaryInterface?.kind
        }
    }

    fun switchDisplayMode(mode: DisplayMode) {
        displayMode = mode
        displayModeStore.save(mode)
        if (mode == DisplayMode.STANDALONE) {
            inputBridge.releaseAll()
            stopDiscovery()
        } else {
            manuallyDisconnected = false
            if (!isConnected) {
                startDiscovery()
                probeSavedHostIfAvailable()
            }
        }
    }

    /**
     * Seamless resume reconnect: when returning to OPad Wing from another app (e.g., messaging)
     * after Android paused background sockets, immediately reconnect to the last paired iPad
     * in <300ms without requiring any tap (unless user explicitly tapped Disconnect).
     */
    fun onAppResumed() {
        if (displayMode != DisplayMode.WING || isConnected || manuallyDisconnected) return
        refreshLocalInterfaces()
        startDiscovery()
        probeSavedHostIfAvailable()
    }

    fun toggleDisplayMode() {
        switchDisplayMode(displayMode.toggled())
    }

    fun selectArrangement(next: WingArrangement, notifyPeer: Boolean = true) {
        arrangement = next
        prefs.edit().putString(
            "wing_arrangement",
            if (next == WingArrangement.WING_ON_LEFT) "left" else "right",
        ).apply()
        inputBridge.updateArrangement(arrangement, verticalAlign.offset)
        if (notifyPeer && isConnected) {
            sendLayoutSync()
        }
    }

    fun selectVerticalAlign(next: WingVerticalAlign, notifyPeer: Boolean = true) {
        verticalAlign = next
        prefs.edit().putString("wing_vertical_align", next.prefValue).apply()
        inputBridge.updateArrangement(arrangement, verticalAlign.offset)
        if (notifyPeer && isConnected) {
            sendLayoutSync()
        }
    }

    fun sendLayoutSync() {
        if (!isConnected) return
        sendControlEnvelope(WingControlEnvelope.LayoutSync(arrangement, verticalAlign.offset))
    }

    fun sendScreensaverWakeToHost() {
        if (!isConnected) return
        sendControlEnvelope(
            WingControlEnvelope.ScreensaverSync(
                active = false,
                effect = "",
                seed = 0UL,
                startedAtMs = 0UL,
            ),
        )
    }

    fun retryReconnect() {
        manuallyDisconnected = false
        reconnectTimedOut = false
        lastError = null
        refreshLocalInterfaces()
        startDiscovery()
        probeSavedHostIfAvailable()
    }

    private fun startClipboardObserver() {
        if (clipboardListener != null) return
        runCatching {
            val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return
            val listener = ClipboardManager.OnPrimaryClipChangedListener {
                if (!isConnected) return@OnPrimaryClipChangedListener
                val text = runCatching {
                    cm.primaryClip?.getItemAt(0)?.coerceToText(context)?.toString()
                }.getOrNull().orEmpty()
                if (text.isNotEmpty() && clipboardLoopGuard.shouldSendLocal(text) != null) {
                    sendClipboardText(text)
                }
            }
            cm.addPrimaryClipChangedListener(listener)
            clipboardListener = listener
        }
    }

    private fun stopClipboardObserver() {
        val listener = clipboardListener ?: return
        clipboardListener = null
        runCatching {
            val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
            cm?.removePrimaryClipChangedListener(listener)
        }
    }

    fun startDiscovery() {
        refreshLocalInterfaces()
        if (isConnected) return
        val act = fsm.startDiscovery()
        sessionState = act.state
        activeMonitor = act.activeMonitor
        lastError = null
        startMdnsDiscovery()
        startUdpBeaconListener()
        probeSavedHostIfAvailable()
    }

    fun stopDiscovery() {
        stopMdnsDiscovery()
        beaconJob?.cancel()
        beaconJob = null
        autoProbeJob?.cancel()
        autoProbeJob = null
    }

    private fun isKnownPairedHost(ip: String): Boolean {
        val lastIp = prefs.getString("wing_last_host_ip", null)
        if (!lastIp.isNullOrBlank() && lastIp == ip) return true
        val savedIps = savedHostIps()
        return savedIps.contains(ip)
    }

    private fun savedHostIps(): List<String> {
        val csv = prefs.getString("wing_last_host_ips", null).orEmpty()
        val fromCsv = csv.split(',').map { it.trim() }.filter { it.isNotEmpty() }
        val single = prefs.getString("wing_last_host_ip", null)?.trim().orEmpty()
        val combined = buildList {
            addAll(lastKnownHostIps)
            addAll(fromCsv)
            if (single.isNotEmpty()) add(single)
        }
        return WingTransportPriority.rankLanFirst(combined)
    }

    private fun rememberPairedHost(
        ip: String,
        tcpPort: Int,
        udpPort: Int,
        secret: String,
        peerName: String,
        allCandidateIps: List<String> = emptyList(),
    ) {
        val mergedIps = WingTransportPriority.rankLanFirst(allCandidateIps + lastKnownHostIps + savedHostIps() + ip)
        lastKnownHostIps = mergedIps
        prefs.edit()
            .putString("wing_last_host_ip", ip)
            .putString("wing_last_host_ips", mergedIps.joinToString(","))
            .putInt("wing_last_tcp_port", tcpPort)
            .putInt("wing_last_udp_port", udpPort)
            .putString("wing_last_secret", secret)
            .putString("wing_last_peer_name", peerName)
            .apply()
    }

    private fun probeSavedHostIfAvailable() {
        val candidateIps = savedHostIps()
        if (candidateIps.isEmpty() || isConnected || autoConnectInFlight) return
        val lastTcp = prefs.getInt("wing_last_tcp_port", defaults.tcpPort.toInt())
        val lastUdp = prefs.getInt("wing_last_udp_port", defaults.udpPort.toInt())
        val lastSecret = prefs.getString("wing_last_secret", null).orEmpty()
        val lastName = prefs.getString("wing_last_peer_name", "OPad Host") ?: "OPad Host"
        autoProbeJob?.cancel()
        autoProbeJob = scope.launch(Dispatchers.IO) {
            val reachableIp = candidateIps.firstOrNull { ip ->
                runCatching {
                    Socket().use { s ->
                        s.connect(InetSocketAddress(ip, lastTcp), 600)
                    }
                    true
                }.getOrDefault(false)
            } ?: return@launch
            val orderedWithReachableFirst = WingTransportPriority.rankLanFirst(listOf(reachableIp) + candidateIps)
            withContext(Dispatchers.Main) {
                if (isConnected || autoConnectInFlight) return@withContext
                if (lastSecret.isNotBlank()) {
                    connectToHost(
                        hostIps = orderedWithReachableFirst,
                        tcpPort = lastTcp,
                        udpPort = lastUdp,
                        secret = lastSecret,
                        peerName = lastName,
                    )
                } else {
                    val kind = classifyPeerIpKind(reachableIp, WingTransportKind.SHARED_LAN)
                    autoPairWithHosts(orderedWithReachableFirst, lastTcp, lastUdp, lastName, kind)
                }
            }
        }
    }

    /**
     * Zero-ceremony auto-pairing over trusted transports (USB-C, Hotspot, LAN, Tailscale, or previously paired host).
     * Ranks LAN/USB-C transports first (`USB-C > Hotspot > LAN > Tailscale`), opens TCP, sends `AutoPairRequest`,
     * receives `AutoPairGrant` with ephemeral session secret & theme, and immediately starts AEAD-encrypted `OGC1` UDP.
     */
    fun connectToDiscoveredPeer(peer: DiscoveredWingPeer) {
        val rankedIps = WingTransportPriority.rankLanFirst(peer.hostIps + peer.hostIp)
            .ifEmpty { listOf(peer.hostIp) }
        val primaryIp = rankedIps.first()
        val bestKind = classifyPeerIpKind(primaryIp, fallback = peer.transportKind)
        autoPairWithHosts(
            hostIps = rankedIps,
            tcpPort = peer.tcpPort,
            udpPort = peer.udpPort,
            peerName = peer.name,
            transportKind = bestKind,
        )
    }

    fun autoPairWithHost(
        hostIp: String,
        tcpPort: Int = defaults.tcpPort.toInt(),
        udpPort: Int = defaults.udpPort.toInt(),
        peerName: String = "iPad Pro",
        transportKind: WingTransportKind = WingTransportKind.TAILSCALE,
    ) {
        autoPairWithHosts(
            hostIps = listOf(hostIp),
            tcpPort = tcpPort,
            udpPort = udpPort,
            peerName = peerName,
            transportKind = transportKind,
        )
    }

    /**
     * Direct wire pair/connect over LAN-first ranked addresses (`USB-C > Hotspot > LAN > Tailscale`).
     * Opens TCP, sends `AutoPairRequest`, and keeps the socket open cleanly up to 30s if the host
     * replies `PairPending` while showing its 1-tap `[ Allow ] [ Decline ]` banner.
     */
    fun autoPairWithHosts(
        hostIps: List<String>,
        tcpPort: Int = defaults.tcpPort.toInt(),
        udpPort: Int = defaults.udpPort.toInt(),
        peerName: String = "iPad Pro",
        transportKind: WingTransportKind = WingTransportKind.TAILSCALE,
        preserveWorkspaceForReconnect: Boolean = false,
    ) {
        val orderedIps = WingTransportPriority.rankLanFirst(hostIps).ifEmpty { hostIps.filter { it.isNotBlank() } }
        if (orderedIps.isEmpty() || autoConnectInFlight || isConnected) return
        autoConnectInFlight = true
        lastKnownHostIps = WingTransportPriority.rankLanFirst(orderedIps + lastKnownHostIps)
        if (!preserveWorkspaceForReconnect) {
            disconnectInternal(WingEscapeReason.MANUAL_DISCONNECT, null, showDisconnectToast = false)
            lastError = null
            connectingPeerName = peerName
            awaitingApprovalOnHost = null
            val pairingAct = fsm.beginPairing()
            sessionState = pairingAct.state
            activeMonitor = pairingAct.activeMonitor
        } else {
            teardownSocketsOnly()
            connectingPeerName = peerName
        }

        tcpJob = scope.launch(Dispatchers.IO) {
            var connectedSock: Socket? = null
            var chosenIp: String? = null
            for (ip in orderedIps) {
                val attempt = runCatching {
                    Socket().apply {
                        tcpNoDelay = true
                        connect(InetSocketAddress(ip, tcpPort), 1200)
                    }
                }.getOrNull()
                if (attempt != null) {
                    connectedSock = attempt
                    chosenIp = ip
                    break
                }
            }
            if (connectedSock == null || chosenIp == null) {
                autoConnectInFlight = false
                withContext(Dispatchers.Main) {
                    connectingPeerName = null
                    awaitingApprovalOnHost = null
                    if (!preserveWorkspaceForReconnect && !reconnecting) {
                        lastError = "Unable to reach $peerName (${orderedIps.joinToString()})"
                        val act = fsm.onDisconnected(WingEscapeReason.SOCKET_ERROR)
                        sessionState = act.state
                        activeMonitor = act.activeMonitor
                    }
                }
                return@launch
            }

            val sock = connectedSock
            val targetIp = chosenIp
            val effectiveKind = classifyPeerIpKind(targetIp, fallback = transportKind)
            tcpSocket = sock
            val writer = BufferedWriter(OutputStreamWriter(sock.getOutputStream(), Charsets.UTF_8))
            tcpWriter = writer
            val reader = BufferedReader(InputStreamReader(sock.getInputStream(), Charsets.UTF_8))
            withContext(Dispatchers.Main) {
                connectedHostIp = targetIp
                connectedPeerName = peerName
                activeTransportKind = effectiveKind
                activeUdpPort = udpPort
            }

            val dm = context.resources.displayMetrics
            sendControlEnvelope(
                WingControlEnvelope.AutoPairRequest(
                    deviceName = Build.MODEL ?: "Android Wing",
                    os = "android",
                    width = dm.widthPixels.toUInt(),
                    height = dm.heightPixels.toUInt(),
                    scale = dm.density.toDouble().coerceAtLeast(1.0),
                    transport = effectiveKind,
                ),
            )

            try {
                while (isActive && !sock.isClosed) {
                    val line = reader.readLine() ?: break
                    withContext(Dispatchers.Main) {
                        controlDispatcher.applyJson(line)
                    }
                }
            } catch (_: Exception) {
                // Socket closed
            } finally {
                autoConnectInFlight = false
                withContext(Dispatchers.Main) {
                    connectingPeerName = null
                    awaitingApprovalOnHost = null
                    handleTransientSocketError("link lost")
                }
            }
        }
    }

    private fun classifyPeerIpKind(ip: String, fallback: WingTransportKind): WingTransportKind {
        val kind = WingTransportPriority.classifyIp(ip)
        return if (kind != WingTransportKind.OTHER) kind else fallback
    }

    private fun handleAutoPairGrant(grant: WingControlEnvelope.AutoPairGrant) {
        val hostIp = connectedHostIp ?: return
        val keys = runCatching { wingDeriveLanKeys(grant.secretB64) }.getOrElse { err ->
            autoConnectInFlight = false
            lastError = err.message ?: "Invalid auto-pair grant secret"
            return
        }
        lanKeys = keys
        replayWindow.reset()
        pairingConfirmCode = wingPairingConfirmCode(grant.secretB64)
        selectArrangement(grant.side, notifyPeer = false)
        val align = when {
            grant.verticalAlign <= -0.25 -> WingVerticalAlign.TOP
            grant.verticalAlign >= 0.25 -> WingVerticalAlign.BOTTOM
            else -> WingVerticalAlign.CENTER
        }
        selectVerticalAlign(align, notifyPeer = false)
        rememberPairedHost(
            ip = hostIp,
            tcpPort = defaults.tcpPort.toInt(),
            udpPort = grant.udpPort.toInt(),
            secret = grant.secretB64,
            peerName = grant.hostName,
            allCandidateIps = lastKnownHostIps,
        )

        val nowMs = System.currentTimeMillis()
        manuallyDisconnected = false
        reconnectJob?.cancel()
        reconnectJob = null
        reconnectStateMachine.onConnected()
        reconnecting = false
        reconnectTimedOut = false
        reconnectAttempt = 0
        liveWorkspaceActive = true

        val act = fsm.onConnected(nowMs.toULong())
        fsm.onPong(nowMs.toULong())
        lastPongMs = nowMs
        sessionState = act.state
        activeMonitor = act.activeMonitor
        connectedPeerName = grant.hostName
        lastError = null
        autoConnectInFlight = false
        connectingPeerName = null
        awaitingApprovalOnHost = null
        syncLayoutToBridge()
        stopDiscovery()
        startClipboardObserver()
        WingKeepaliveService.start(context, grant.hostName.ifBlank { "iPad" }) {
            scope.launch(Dispatchers.Main) { disconnect("notification_disconnect") }
        }

        val slug = grant.themeSlug
        if (!slug.isNullOrBlank()) {
            val matched = shell.themes.any {
                it.slug.equals(slug, ignoreCase = true) ||
                    it.id.equals(slug, ignoreCase = true) ||
                    it.name.equals(slug, ignoreCase = true)
            }
            if (matched) shell.selectTheme(slug, animate = false)
            lastSyncedThemeSlug = slug
        }

        startUdpLoop(hostIp, grant.udpPort.toInt(), keys)
        startWatchdogLoop()
        showToast("Connected · ${grant.hostName}", WingLinkDetector.badgeLabel(activeTransportKind))
    }

    fun pairWithUri(rawUri: String): Result<WingPairingPayload> {
        return runCatching {
            val payload = wingDecodePairingUri(rawUri)
            pairingConfirmCode = payload.confirmCode.ifBlank { wingPairingConfirmCode(payload.secret) }
            selectArrangement(payload.arrangement)
            val act = fsm.beginPairing()
            sessionState = act.state
            activeMonitor = act.activeMonitor
            lastError = null
            connectToHost(
                hostIps = payload.hostIps,
                tcpPort = payload.tcpPort.toInt(),
                udpPort = payload.udpPort.toInt(),
                secret = payload.secret,
                peerName = payload.deviceName,
            )
            payload
        }.onFailure { err ->
            lastError = err.message ?: "Invalid pairing URI"
        }
    }

    fun connectToHost(
        hostIps: List<String>,
        tcpPort: Int = defaults.tcpPort.toInt(),
        udpPort: Int = defaults.udpPort.toInt(),
        secret: String,
        peerName: String = "OPad Host",
        preserveWorkspaceForReconnect: Boolean = false,
    ) {
        if (!preserveWorkspaceForReconnect) {
            disconnectInternal(WingEscapeReason.MANUAL_DISCONNECT, null, showDisconnectToast = false)
        } else {
            teardownSocketsOnly()
        }
        val keys = runCatching { wingDeriveLanKeys(secret) }.getOrElse { err ->
            lastError = err.message ?: "Invalid pairing secret"
            return
        }
        lanKeys = keys
        replayWindow.reset()
        pairingConfirmCode = wingPairingConfirmCode(secret)
        lastError = null

        val orderedIps = WingTransportPriority.rankLanFirst(hostIps).ifEmpty { hostIps.filter { it.isNotBlank() } }
        lastKnownHostIps = WingTransportPriority.rankLanFirst(orderedIps + lastKnownHostIps)

        tcpJob = scope.launch(Dispatchers.IO) {
            var connectedSocket: Socket? = null
            var chosenIp: String? = null
            for (ip in orderedIps) {
                val attempt = runCatching {
                    Socket().apply {
                        tcpNoDelay = true
                        connect(InetSocketAddress(ip, tcpPort), 1500)
                    }
                }.getOrNull()
                if (attempt != null) {
                    connectedSocket = attempt
                    chosenIp = ip
                    break
                }
            }

            if (connectedSocket == null || chosenIp == null) {
                withContext(Dispatchers.Main) {
                    if (!preserveWorkspaceForReconnect && !reconnecting) {
                        lastError = "Unable to reach host (${orderedIps.joinToString()})"
                        val act = fsm.onDisconnected(WingEscapeReason.SOCKET_ERROR)
                        sessionState = act.state
                        activeMonitor = act.activeMonitor
                    }
                }
                return@launch
            }

            tcpSocket = connectedSocket
            val writer = BufferedWriter(OutputStreamWriter(connectedSocket.getOutputStream(), Charsets.UTF_8))
            tcpWriter = writer
            val reader = BufferedReader(InputStreamReader(connectedSocket.getInputStream(), Charsets.UTF_8))

            val chosenKind = classifyPeerIpKind(
                chosenIp,
                fallback = primaryInterface?.kind ?: WingTransportKind.SHARED_LAN,
            )

            val nowMs = System.currentTimeMillis()
            withContext(Dispatchers.Main) {
                manuallyDisconnected = false
                reconnectJob?.cancel()
                reconnectJob = null
                reconnectStateMachine.onConnected()
                reconnecting = false
                reconnectTimedOut = false
                reconnectAttempt = 0
                liveWorkspaceActive = true

                val act = fsm.onConnected(nowMs.toULong())
                fsm.onPong(nowMs.toULong())
                lastPongMs = nowMs
                sessionState = act.state
                activeMonitor = act.activeMonitor
                connectedPeerName = peerName
                connectedHostIp = chosenIp
                activeTransportKind = chosenKind
                rememberPairedHost(chosenIp, tcpPort, udpPort, secret, peerName, allCandidateIps = orderedIps)
                syncLayoutToBridge()
                stopDiscovery()
                startClipboardObserver()
                WingKeepaliveService.start(context, peerName.ifBlank { "iPad" }) {
                    scope.launch(Dispatchers.Main) { disconnect("notification_disconnect") }
                }
            }

            val dm = context.resources.displayMetrics
            sendControlEnvelope(
                WingControlEnvelope.Hello(
                    deviceName = Build.MODEL ?: "Android Wing",
                    os = "android",
                    width = dm.widthPixels.toUInt(),
                    height = dm.heightPixels.toUInt(),
                    scale = dm.density.toDouble(),
                    mode = "wing",
                ),
            )

            startUdpLoop(chosenIp, udpPort, keys)
            startWatchdogLoop()

            try {
                while (isActive && !connectedSocket.isClosed) {
                    val line = reader.readLine() ?: break
                    withContext(Dispatchers.Main) {
                        controlDispatcher.applyJson(line)
                    }
                }
            } catch (_: Exception) {
                // Socket closed or reset
            } finally {
                withContext(Dispatchers.Main) {
                    handleTransientSocketError("link lost")
                }
            }
        }
    }

    fun sendControlEnvelope(envelope: WingControlEnvelope) {
        val json = runCatching { wingEncodeControlJson(envelope) }.getOrNull() ?: return
        sendRawControlJson(json)
    }

    fun sendRawControlJson(json: String) {
        scope.launch(Dispatchers.IO) {
            runCatching {
                tcpWriter?.apply {
                    write(json)
                    newLine()
                    flush()
                }
            }
        }
    }

    /**
     * Receives a live native pane thrown from iPad (`Super+Shift+→/←`) with zero video compression.
     * - Web: opens native Android WebView, applies desktopMode & shieldsEnabled, restores exact scrollX/scrollY.
     * - Terminal (SshAttach): attaches native `SshSession` directly.
     * - Terminal (PtyProxy): attaches native 120 Hz `xterm.js` tile to live Wing TCP PTY proxy frames.
     * - Note: writes markdown content and opens native Notes tile.
     */
    fun receiveThrownPane(
        paneId: String,
        targetWorkspace: Int?,
        payload: WingPanePayload,
        startDrag: Boolean = false,
        dropNormY: Double? = null,
    ) {
        liveWorkspaceActive = true
        val resolvedWs = when {
            targetWorkspace != null && targetWorkspace in 1..9 -> targetWorkspace
            shell.activeWorkspaceIndex in 3..4 -> shell.activeWorkspaceIndex + 1
            else -> 4
        }
        shell.switchWorkspace(WingWorkspaceMapper.wingWorkspaceToShellIndex(resolvedWs))
        unifiedWorkspaces = unifiedWorkspaces.copy(
            activeWorkspace = resolvedWs,
            activeMonitor = WingMonitor.WING,
        )
        when (payload) {
            is WingPanePayload.Web -> {
                shell.shieldsEnabled = payload.shieldsEnabled
                shell.openTile("web", payload.title.ifBlank { "Browser" }, payload.url)
                val newTileId = shell.activeWorkspace.focusedTileId
                if (newTileId != null) {
                    shell.webDesktopMode[newTileId] = payload.desktopMode
                    shell.pendingWebScroll[newTileId] =
                        payload.scrollX.toInt().coerceAtLeast(0) to payload.scrollY.toInt().coerceAtLeast(0)
                }
            }
            is WingPanePayload.Terminal -> {
                when (payload.mode) {
                    WingTerminalMode.SSH_ATTACH -> {
                        val target = buildString {
                            if (!payload.user.isNullOrBlank()) {
                                append(payload.user)
                                append("@")
                            }
                            append(payload.host.orEmpty())
                            if (payload.port != null && payload.port.toInt() != 22) {
                                append(":")
                                append(payload.port)
                            }
                        }.takeIf { it.isNotBlank() }
                        shell.openTile("terminal", payload.title.ifBlank { "Terminal" }, target)
                    }
                    WingTerminalMode.PTY_PROXY -> {
                        val streamId = payload.ptyStreamId?.takeIf { it.isNotBlank() } ?: paneId
                        shell.openTile("terminal", payload.title.ifBlank { "Linux Shell" }, null)
                        val newTileId = shell.activeWorkspace.focusedTileId
                        val term = newTileId?.let { shell.terminalControllers[it] }
                        if (newTileId != null && term != null) {
                            ptyStreamToTileId[streamId] = newTileId
                            term.attachWingPtyProxy(
                                streamId = streamId,
                                label = payload.title.ifBlank { "Wing Shell" },
                                onStdin = { bytes ->
                                    sendControlEnvelope(
                                        WingControlEnvelope.PtyFrame(
                                            streamId = streamId,
                                            kind = WingPtyFrameKind.STDIN,
                                            dataBase64 = wingBase64Encode(bytes),
                                            cols = null,
                                            rows = null,
                                        ),
                                    )
                                },
                                onResize = { c, r ->
                                    sendControlEnvelope(
                                        WingControlEnvelope.PtyFrame(
                                            streamId = streamId,
                                            kind = WingPtyFrameKind.RESIZE,
                                            dataBase64 = null,
                                            cols = c.toUShort(),
                                            rows = r.toUShort(),
                                        ),
                                    )
                                },
                            )
                        }
                    }
                }
            }
            is WingPanePayload.Note -> {
                shell.openTile("notes", payload.title.ifBlank { "Notes" }, null)
                val newTileId = shell.activeWorkspace.focusedTileId
                val noteFile = newTileId?.let { shell.noteFiles[it] }
                if (noteFile != null) {
                    runCatching { noteFile.writeText(payload.content) }
                }
            }
        }
        if (startDrag) {
            val spawnedId = shell.activeWorkspace.focusedTileId
            if (spawnedId != null) {
                val edgeX = when (arrangement) {
                    WingArrangement.WING_ON_RIGHT -> shell.stageArea.x + 24.0
                    WingArrangement.WING_ON_LEFT -> (shell.stageArea.x + shell.stageArea.w - 24.0).coerceAtLeast(shell.stageArea.x)
                }
                val normY = (dropNormY ?: 0.5).coerceIn(0.05, 0.95)
                val startY = shell.stageArea.y + shell.stageArea.h * normY
                shell.beginExternalTileDrag(spawnedId, edgeX, startY)
            }
        }
    }

    /**
     * Throws the currently focused Wing tile back to the primary host (`Super+Shift+←/→`),
     * preserving real Web scroll offsets and active SSH terminal session metadata.
     */
    fun throwFocusedPaneToHost(
        targetWorkspace: Int? = null,
        startDrag: Boolean = false,
        dropNormY: Double? = null,
    ): Boolean {
        val focusedId = shell.activeWorkspace.focusedTileId ?: return false
        val tile = shell.activeWorkspace.tiles.firstOrNull { it.id == focusedId } ?: return false
        val payload = WingPaneThrowBuilder.buildPayload(tile, shell)
        sendControlEnvelope(
            WingControlEnvelope.PaneThrow(
                paneId = tile.id,
                targetMonitor = WingMonitor.HOST,
                targetWorkspace = targetWorkspace?.toUInt(),
                payload = payload,
                startDrag = startDrag,
                dropNormY = dropNormY,
            ),
        )
        shell.closeTile(tile.id)
        return true
    }

    fun recallCursorToHostAfterThrow() {
        if (!isConnected) return
        inputBridge.releaseAll()
        val act = fsm.onEscape(WingEscapeReason.REMOTE_LEAVE)
        sessionState = act.state
        activeMonitor = act.activeMonitor
        sendUdpEvent(
            WingControlEvent(
                msgType = WingMsgType.LEAVE,
                seq = udpSeq.getAndIncrement().toUInt(),
                tsMs = (System.currentTimeMillis() and 0xFFFF_FFFFL).toUInt(),
                edge = null,
                pos = 0.5f,
                dx = 0f,
                dy = 0f,
                nx = 0f,
                ny = 0f,
                button = 0u,
                keycode = 0u,
                state = 0u,
                modifiers = 0u,
                depressed = 0u,
                latched = 0u,
                locked = 0u,
                sessionId = 0uL,
                roleFlags = 0u,
                nonceVal = 0uL,
            ),
        )
    }

    fun requestHostWorkspaceSwitch(workspaceNum: Int) {
        if (!isConnected) return
        val clamped = workspaceNum.coerceIn(1, 9)
        inputBridge.releaseAll()
        val act = fsm.onEscape(WingEscapeReason.SUPER_MONITOR_SWITCH)
        sessionState = act.state
        activeMonitor = act.activeMonitor
        sendControlEnvelope(
            WingControlEnvelope.WorkspaceSwitch(
                targetMonitor = WingMonitor.HOST,
                workspace = clamped.toUInt(),
            ),
        )
    }

    /**
     * Handles Hyprland Dual-Monitor muscle memory pressed directly on Fold keyboard while connected as Wing:
     *  - Super+Shift+Left (Fold on right) or Super+Shift+Right (Fold on left) at inner boundary or 1 tile: throws to iPad
     *  - Super+Shift+1/2/3: throws focused Fold tile directly to iPad workspace 1/2/3
     *  - Super+1/2/3: switches iPad to workspace 1/2/3 and recalls cursor/focus to iPad
     *  - Super+4/5: switches Fold workspace 4/5 cleanly
     */
    fun handleLocalSuperShortcut(
        keyCode: Int,
        isShiftPressed: Boolean,
        isSuperPressed: Boolean,
    ): Boolean {
        if (!isConnected || displayMode != DisplayMode.WING || !isSuperPressed) return false
        val digit = when (keyCode) {
            android.view.KeyEvent.KEYCODE_1 -> 1
            android.view.KeyEvent.KEYCODE_2 -> 2
            android.view.KeyEvent.KEYCODE_3 -> 3
            android.view.KeyEvent.KEYCODE_4 -> 4
            android.view.KeyEvent.KEYCODE_5 -> 5
            else -> null
        }
        if (digit != null) {
            if (digit in 1..3) {
                if (isShiftPressed) {
                    return throwFocusedPaneToHost(targetWorkspace = digit)
                }
                requestHostWorkspaceSwitch(digit)
                return true
            }
            if (digit in 4..5 && !isShiftPressed) {
                liveWorkspaceActive = true
                shell.switchWorkspace(WingWorkspaceMapper.wingWorkspaceToShellIndex(digit))
                return true
            }
        }
        if (isShiftPressed) {
            val towardLeft = arrangement == WingArrangement.WING_ON_RIGHT && keyCode == android.view.KeyEvent.KEYCODE_DPAD_LEFT
            val towardRight = arrangement == WingArrangement.WING_ON_LEFT && keyCode == android.view.KeyEvent.KEYCODE_DPAD_RIGHT
            if (towardLeft || towardRight) {
                val tiles = shell.activeWorkspace.tiles
                if (tiles.size <= 1) {
                    return throwFocusedPaneToHost(targetWorkspace = null)
                }
                val focused = shell.placements.firstOrNull { it.focused && !it.minimized }
                val visible = shell.placements.filter { !it.minimized }
                val atInnerBoundary = if (focused != null && visible.isNotEmpty()) {
                    if (towardLeft) {
                        val minX = visible.minOf { it.rect.x }
                        focused.rect.x <= minX + 12f
                    } else {
                        val maxRight = visible.maxOf { it.rect.x + it.rect.w }
                        (focused.rect.x + focused.rect.w) >= maxRight - 12f
                    }
                } else {
                    true
                }
                if (atInnerBoundary) {
                    return throwFocusedPaneToHost(targetWorkspace = null)
                }
            }
        }
        return false
    }

    fun sendClipboardText(text: String) {
        val hash = wingSha256Hex(text.toByteArray(Charsets.UTF_8))
        sendControlEnvelope(
            WingControlEnvelope.ClipboardSync(
                mimeType = "text/plain",
                text = text,
                bytesBase64 = null,
                sha256Hex = hash,
                timestampMs = System.currentTimeMillis().toULong(),
            ),
        )
    }

    fun sendClipboardImage(mimeType: String, bytes: ByteArray) {
        val hash = wingSha256Hex(bytes)
        sendControlEnvelope(
            WingControlEnvelope.ClipboardSync(
                mimeType = mimeType,
                text = null,
                bytesBase64 = wingBase64Encode(bytes),
                sha256Hex = hash,
                timestampMs = System.currentTimeMillis().toULong(),
            ),
        )
    }

    fun sendUdpEvent(event: WingControlEvent) {
        val sock = udpSocket ?: return
        val addr = activeUdpHost ?: return
        val keys = lanKeys ?: return
        val port = activeUdpPort
        scope.launch(Dispatchers.IO) {
            runCatching {
                val bytes = wingEncodePacket(event, keys, 0u)
                sock.send(DatagramPacket(bytes, bytes.size, addr, port))
                udpPacketsSent.incrementAndGet()
            }
        }
    }

    private fun handleLocalSlideBack(crossing: WingEdgeCrossing) {
        val act = fsm.onEscape(WingEscapeReason.REMOTE_LEAVE)
        sessionState = act.state
        activeMonitor = act.activeMonitor
        val leave = emptyEvent(
            msgType = WingMsgType.LEAVE,
            seq = udpSeq.getAndIncrement().toUInt(),
            tsMs = (System.currentTimeMillis() and 0xFFFFFFFFL).toUInt(),
        ).copy(
            edge = crossing.exitEdge,
            pos = crossing.normalizedPos.toFloat(),
        )
        sendUdpEvent(leave)
    }

    fun disconnect(reason: String = "user_disconnect") {
        manuallyDisconnected = true
        reconnectJob?.cancel()
        reconnectJob = null
        reconnectStateMachine.onManualDisconnect()
        reconnecting = false
        reconnectTimedOut = false
        reconnectAttempt = 0
        if (isConnected) {
            sendControlEnvelope(WingControlEnvelope.Disconnect(reason))
        }
        disconnectInternal(WingEscapeReason.MANUAL_DISCONNECT, null, showDisconnectToast = true)
    }

    fun shutdown() {
        manuallyDisconnected = true
        reconnectJob?.cancel()
        reconnectJob = null
        reconnectStateMachine.onManualDisconnect()
        reconnecting = false
        reconnectTimedOut = false
        stopDiscovery()
        stopClipboardObserver()
        disconnectInternal(WingEscapeReason.MANUAL_DISCONNECT, null, showDisconnectToast = false)
    }

    private fun teardownSocketsOnly() {
        udpJob?.cancel()
        udpJob = null
        pingJob?.cancel()
        pingJob = null
        watchdogJob?.cancel()
        watchdogJob = null

        runCatching { tcpWriter?.close() }
        runCatching { tcpSocket?.close() }
        runCatching { udpSocket?.close() }
        tcpWriter = null
        tcpSocket = null
        udpSocket = null
        activeUdpHost = null
        pendingPingsNanos.clear()
        inputBridge.releaseAll()
    }

    private fun handleTransientSocketError(detailMsg: String) {
        val wasConnected = isConnected || reconnecting
        val shouldSilentReconnect = displayMode == DisplayMode.WING &&
            reconnectStateMachine.onTransientSocketLoss(
                wasConnected = wasConnected,
                manuallyDisconnected = manuallyDisconnected,
                nowMs = System.currentTimeMillis(),
            )
        if (!shouldSilentReconnect) {
            disconnectInternal(
                WingEscapeReason.SOCKET_ERROR,
                detailMsg,
                showDisconnectToast = true,
            )
            return
        }

        // Keep live Omarchy desktop workspace visible during silent background auto-reconnect!
        teardownSocketsOnly()
        val act = fsm.onDisconnected(WingEscapeReason.SOCKET_ERROR)
        sessionState = act.state
        activeMonitor = act.activeMonitor
        lastRecallReason = "reconnecting"
        rttMs = -1.0
        reconnecting = true
        reconnectTimedOut = false
        liveWorkspaceActive = true
        bumpWingDirty()
        startSilentReconnectLoop()
    }

    private fun startSilentReconnectLoop() {
        if (reconnectJob?.isActive == true) return
        reconnectJob = scope.launch(Dispatchers.IO) {
            withContext(Dispatchers.Main) {
                startMdnsDiscovery()
                startUdpBeaconListener()
            }
            while (isActive && reconnecting && !manuallyDisconnected && displayMode == DisplayMode.WING) {
                val delayMs = reconnectStateMachine.nextBackoffDelayMs(System.currentTimeMillis())
                if (delayMs == null) {
                    withContext(Dispatchers.Main) {
                        reconnecting = false
                        reconnectTimedOut = true
                        reconnectAttempt = reconnectStateMachine.attemptCount
                        stopClipboardObserver()
                        WingKeepaliveService.stop(context)
                        lastError = "Connection lost — tap Retry to reconnect"
                        bumpWingDirty()
                    }
                    return@launch
                }
                withContext(Dispatchers.Main) {
                    reconnectAttempt = reconnectStateMachine.attemptCount
                }
                delay(delayMs)
                if (!isActive || isConnected || manuallyDisconnected || displayMode != DisplayMode.WING) {
                    return@launch
                }

                val lastTcp = prefs.getInt("wing_last_tcp_port", defaults.tcpPort.toInt())
                val lastUdp = prefs.getInt("wing_last_udp_port", defaults.udpPort.toInt())
                val lastSecret = prefs.getString("wing_last_secret", null).orEmpty()
                val lastName = connectedPeerName
                    ?: prefs.getString("wing_last_peer_name", "OPad Host")
                    ?: "OPad Host"
                val discoveredIps = discoveredPeers
                    .filter { it.name.equals(lastName, ignoreCase = true) || discoveredPeers.size == 1 }
                    .flatMap { it.hostIps + it.hostIp }
                val rankedIps = WingTransportPriority.rankLanFirst(discoveredIps + savedHostIps())
                if (rankedIps.isEmpty()) continue

                val reachableIp = rankedIps.firstOrNull { ip ->
                    runCatching {
                        Socket().use { s ->
                            s.connect(InetSocketAddress(ip, lastTcp), 700)
                        }
                        true
                    }.getOrDefault(false)
                } ?: continue

                val orderedTry = WingTransportPriority.rankLanFirst(listOf(reachableIp) + rankedIps)
                withContext(Dispatchers.Main) {
                    if (isConnected || autoConnectInFlight || manuallyDisconnected) return@withContext
                    if (lastSecret.isNotBlank()) {
                        connectToHost(
                            hostIps = orderedTry,
                            tcpPort = lastTcp,
                            udpPort = lastUdp,
                            secret = lastSecret,
                            peerName = lastName,
                            preserveWorkspaceForReconnect = true,
                        )
                    } else {
                        val kind = classifyPeerIpKind(reachableIp, WingTransportKind.SHARED_LAN)
                        autoPairWithHosts(
                            hostIps = orderedTry,
                            tcpPort = lastTcp,
                            udpPort = lastUdp,
                            peerName = lastName,
                            transportKind = kind,
                            preserveWorkspaceForReconnect = true,
                        )
                    }
                }
                // Brief wait for handshake to complete before next attempt if it fails
                delay(800L)
            }
        }
    }

    private fun disconnectInternal(
        reason: WingEscapeReason,
        detailMsg: String?,
        showDisconnectToast: Boolean,
    ) {
        val wasConnected = isConnected
        reconnectJob?.cancel()
        reconnectJob = null
        reconnectStateMachine.onManualDisconnect()
        reconnecting = false
        reconnectTimedOut = false
        reconnectAttempt = 0
        tcpJob?.cancel()
        tcpJob = null
        teardownSocketsOnly()
        stopClipboardObserver()
        clipboardLoopGuard.reset()

        WingKeepaliveService.stop(context)
        val act = fsm.onDisconnected(reason)
        sessionState = act.state
        activeMonitor = act.activeMonitor
        lastRecallReason = reason.name.lowercase(Locale.US)
        connectedPeerName = null
        connectedHostIp = null
        connectingPeerName = null
        awaitingApprovalOnHost = null
        rttMs = -1.0
        if (detailMsg != null && reason == WingEscapeReason.SOCKET_ERROR) {
            lastError = "Wing disconnected ($detailMsg)"
        }
        if (showDisconnectToast && wasConnected) {
            showToast(
                title = "Cursor returned to host",
                detail = detailMsg ?: "Wing disconnected",
            )
        }
    }

    private fun startUdpLoop(hostIp: String, udpPort: Int, keys: WingLanKeys) {
        udpJob?.cancel()
        pingJob?.cancel()
        udpJob = scope.launch(Dispatchers.IO) {
            val sock = runCatching {
                DatagramSocket(null).apply {
                    reuseAddress = true
                    bind(InetSocketAddress("0.0.0.0", udpPort))
                }
            }.getOrElse {
                runCatching { DatagramSocket() }.getOrNull()
            } ?: return@launch
            sock.soTimeout = 250
            udpSocket = sock
            val hostAddr = runCatching { InetAddress.getByName(hostIp) }.getOrNull() ?: return@launch
            activeUdpHost = hostAddr
            activeUdpPort = udpPort

            replayWindow.reset()
            udpSeq.set(1)

            // Periodic OGC1 AEAD ping + TCP heartbeat to measure live RTT and keep watchdog green over Tailscale
            pingJob = scope.launch(Dispatchers.IO) {
                var tick = 0
                while (isActive && !sock.isClosed) {
                    val nonce = pingNonce.getAndIncrement()
                    pendingPingsNanos[nonce] = System.nanoTime()
                    val ev = emptyEvent(
                        msgType = WingMsgType.PING,
                        seq = udpSeq.getAndIncrement().toUInt(),
                        tsMs = (System.currentTimeMillis() and 0xFFFFFFFFL).toUInt(),
                    ).copy(nonceVal = nonce.toULong())
                    runCatching {
                        val bytes = wingEncodePacket(ev, keys, 0u)
                        sock.send(DatagramPacket(bytes, bytes.size, hostAddr, udpPort))
                        udpPacketsSent.incrementAndGet()
                    }
                    if (tick % 3 == 0) {
                        sendControlEnvelope(
                            WingControlEnvelope.Heartbeat(
                                seq = nonce.toULong(),
                                sentAtMs = System.currentTimeMillis().toULong(),
                                rttMs = if (rttMs >= 0.0) rttMs else null,
                            ),
                        )
                    }
                    tick += 1
                    delay(150L)
                }
            }

            val buf = ByteArray(1024)
            while (isActive && !sock.isClosed) {
                val pkt = DatagramPacket(buf, buf.size)
                val received = runCatching {
                    sock.receive(pkt)
                    pkt.data.copyOf(pkt.length)
                }.getOrNull() ?: continue

                val decoded = runCatching {
                    wingDecodePacket(received, keys, true, replayWindow)
                }.getOrNull() ?: continue

                udpPacketsRecv.incrementAndGet()
                val nowMs = System.currentTimeMillis().toULong()
                val ev = decoded.event
                when (ev.msgType) {
                    WingMsgType.PING -> {
                        val pong = emptyEvent(
                            msgType = WingMsgType.PONG,
                            seq = udpSeq.getAndIncrement().toUInt(),
                            tsMs = (System.currentTimeMillis() and 0xFFFFFFFFL).toUInt(),
                        ).copy(nonceVal = ev.nonceVal)
                        runCatching {
                            val bytes = wingEncodePacket(pong, keys, 0u)
                            sock.send(DatagramPacket(bytes, bytes.size, pkt.address, pkt.port))
                            udpPacketsSent.incrementAndGet()
                        }
                        fsm.onPong(nowMs)
                        lastPongMs = nowMs.toLong()
                    }
                    WingMsgType.PONG -> {
                        fsm.onPong(nowMs)
                        lastPongMs = nowMs.toLong()
                        val sentNanos = pendingPingsNanos.remove(ev.nonceVal.toLong())
                        if (sentNanos != null) {
                            val elapsedMs = (System.nanoTime() - sentNanos) / 1_000_000.0
                            withContext(Dispatchers.Main) {
                                rttMs = elapsedMs
                            }
                        }
                    }
                    WingMsgType.ENTER -> {
                        edgeCrossings.incrementAndGet()
                        fsm.onPong(nowMs)
                        lastPongMs = nowMs.toLong()
                        val act = fsm.onEnterWing(nowMs)
                        withContext(Dispatchers.Main) {
                            sessionState = act.state
                            activeMonitor = act.activeMonitor
                            liveWorkspaceActive = true
                            wakeSignalEpoch += 1
                            shell.recordUserActivity()
                            if (shell.activeModal == org.omarchypad.shell.ShellModal.SCREENSAVER) {
                                shell.wakeScreensaver(fromKey = false)
                            }
                            inputBridge.handleEvent(ev)
                        }
                    }
                    WingMsgType.LEAVE, WingMsgType.RELEASE_ALL -> {
                        val act = fsm.onEscape(WingEscapeReason.REMOTE_LEAVE)
                        lastRecallReason = if (ev.msgType == WingMsgType.LEAVE) "remote_leave" else "release_all"
                        withContext(Dispatchers.Main) {
                            sessionState = act.state
                            activeMonitor = act.activeMonitor
                            inputBridge.handleEvent(ev)
                        }
                    }
                    WingMsgType.POINTER_REL,
                    WingMsgType.POINTER_ABS,
                    WingMsgType.BUTTON,
                    WingMsgType.SCROLL,
                    WingMsgType.KEY,
                    WingMsgType.MODIFIERS -> {
                        fsm.onPong(nowMs)
                        lastPongMs = nowMs.toLong()
                        withContext(Dispatchers.Main) {
                            if (activeMonitor != WingMonitor.WING) {
                                val act = fsm.onEnterWing(nowMs)
                                sessionState = act.state
                                activeMonitor = act.activeMonitor
                            }
                            liveWorkspaceActive = true
                            inputBridge.handleEvent(ev)
                        }
                    }
                    WingMsgType.HELLO -> {
                        replayWindow.reset()
                        fsm.onPong(nowMs)
                        lastPongMs = nowMs.toLong()
                    }
                }
            }
        }
    }

    private fun startWatchdogLoop() {
        watchdogJob?.cancel()
        watchdogJob = scope.launch(Dispatchers.Default) {
            while (isActive) {
                delay(100L)
                val act = fsm.onWatchdogTick(System.currentTimeMillis().toULong())
                if (act.emitReleaseAll) {
                    withContext(Dispatchers.Main) {
                        inputBridge.releaseAll()
                        sessionState = act.state
                        activeMonitor = act.activeMonitor
                        showToast("Cursor returned to iPad", "link timeout")
                    }
                }
            }
        }
    }

    private fun startMdnsDiscovery() {
        if (Build.FINGERPRINT.equals("robolectric", ignoreCase = true)) return
        stopMdnsDiscovery()
        runCatching {
            val mgr = context.getSystemService(Context.NSD_SERVICE) as? NsdManager ?: return
            nsdManager = mgr
            val listener = object : NsdManager.DiscoveryListener {
                override fun onDiscoveryStarted(serviceType: String) = Unit
                override fun onDiscoveryStopped(serviceType: String) = Unit
                override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) = Unit
                override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) = Unit
                override fun onServiceLost(serviceInfo: NsdServiceInfo) {
                    scope.launch(Dispatchers.Main) {
                        discoveredPeers.removeAll { it.name == serviceInfo.serviceName && it.source == "mdns" }
                    }
                }

                @Suppress("DEPRECATION")
                override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                    mgr.resolveService(
                        serviceInfo,
                        object : NsdManager.ResolveListener {
                            override fun onResolveFailed(info: NsdServiceInfo, errorCode: Int) = Unit
                            override fun onServiceResolved(info: NsdServiceInfo) {
                                val host = info.host?.hostAddress ?: return
                                val port = info.port.takeIf { it > 0 } ?: defaults.tcpPort.toInt()
                                val txtAttrs = runCatching { info.attributes }.getOrNull().orEmpty()
                                val txtAddrs = txtAttrs["addrs"]?.let { String(it, Charsets.UTF_8) }
                                    ?.split(',')
                                    ?.map { it.trim() }
                                    ?.filter { it.isNotEmpty() }
                                    .orEmpty()
                                val txtUdp = txtAttrs["udp"]?.let { String(it, Charsets.UTF_8).trim().toIntOrNull() }
                                    ?: defaults.udpPort.toInt()
                                val rankedIps = WingTransportPriority.rankLanFirst(txtAddrs + host).ifEmpty { listOf(host) }
                                val primaryIp = rankedIps.first()
                                val kind = classifyPeerIpKind(primaryIp, WingTransportKind.SHARED_LAN)
                                upsertPeer(
                                    DiscoveredWingPeer(
                                        id = "mdns:${info.serviceName}",
                                        name = info.serviceName,
                                        hostIp = primaryIp,
                                        hostIps = rankedIps,
                                        tcpPort = port,
                                        udpPort = txtUdp,
                                        transportKind = kind,
                                        arrangement = arrangement,
                                        pairingActive = true,
                                        source = "mdns",
                                        lastSeenMs = System.currentTimeMillis(),
                                    ),
                                )
                            }
                        },
                    )
                }
            }
            nsdDiscoveryListener = listener
            mgr.discoverServices("${defaults.mdnsServiceType}.", NsdManager.PROTOCOL_DNS_SD, listener)
        }
    }

    private fun stopMdnsDiscovery() {
        val mgr = nsdManager
        val listener = nsdDiscoveryListener
        if (mgr != null && listener != null) {
            runCatching { mgr.stopServiceDiscovery(listener) }
        }
        nsdDiscoveryListener = null
    }

    private fun startUdpBeaconListener() {
        if (Build.FINGERPRINT.equals("robolectric", ignoreCase = true)) return
        beaconJob?.cancel()
        beaconJob = scope.launch(Dispatchers.IO) {
            val sock = runCatching {
                MulticastSocket(defaults.discoveryPort.toInt()).apply {
                    reuseAddress = true
                    soTimeout = 500
                    runCatching {
                        @Suppress("DEPRECATION")
                        joinGroup(InetAddress.getByName(defaults.discoveryGroup))
                    }
                }
            }.getOrNull() ?: return@launch

            val buf = ByteArray(2048)
            try {
                while (isActive && !sock.isClosed) {
                    val pkt = DatagramPacket(buf, buf.size)
                    val raw = runCatching {
                        sock.receive(pkt)
                        pkt.data.copyOf(pkt.length)
                    }.getOrNull() ?: continue
                    val senderIp = pkt.address?.hostAddress ?: continue
                    val beacon = runCatching { wingDecodeDiscoveryBeacon(raw) }.getOrNull() ?: continue
                    val rankedIps = WingTransportPriority.rankLanFirst(beacon.hosts + senderIp).ifEmpty { listOf(senderIp) }
                    val primaryIp = rankedIps.first()
                    val kind = classifyPeerIpKind(primaryIp, WingTransportKind.SHARED_LAN)
                    upsertPeer(
                        DiscoveredWingPeer(
                            id = beacon.nodeId,
                            name = beacon.deviceName,
                            hostIp = primaryIp,
                            hostIps = rankedIps,
                            tcpPort = beacon.tcpPort.toInt(),
                            udpPort = beacon.udpPort.toInt(),
                            transportKind = kind,
                            arrangement = beacon.arrangement,
                            pairingActive = beacon.pairingActive,
                            source = "udp-beacon",
                            lastSeenMs = System.currentTimeMillis(),
                        ),
                    )
                }
            } finally {
                runCatching { sock.close() }
            }
        }
    }

    private fun upsertPeer(peer: DiscoveredWingPeer) {
        scope.launch(Dispatchers.Main) {
            val idx = discoveredPeers.indexOfFirst {
                it.id == peer.id || it.name.equals(peer.name, ignoreCase = true) || it.hostIp == peer.hostIp
            }
            val mergedPeer = if (idx >= 0) {
                val prev = discoveredPeers[idx]
                val mergedIps = WingTransportPriority.rankLanFirst(peer.hostIps + prev.hostIps + peer.hostIp + prev.hostIp)
                    .ifEmpty { listOf(peer.hostIp) }
                val primaryIp = mergedIps.first()
                peer.copy(
                    hostIp = primaryIp,
                    hostIps = mergedIps,
                    transportKind = classifyPeerIpKind(primaryIp, peer.transportKind),
                )
            } else {
                peer
            }
            if (idx >= 0) {
                discoveredPeers[idx] = mergedPeer
            } else {
                discoveredPeers.add(mergedPeer)
            }
            if (displayMode == DisplayMode.WING && !isConnected && !autoConnectInFlight) {
                val trusted = mergedPeer.hostIps.any { ip ->
                    wingShouldAutoPair(
                        classifyPeerIpKind(ip, mergedPeer.transportKind),
                        ip,
                        isKnownPairedHost(ip),
                    )
                }
                if (trusted) {
                    connectToDiscoveredPeer(mergedPeer)
                }
            }
        }
    }

    // MARK: - Fold Control API (`/v1/wing/*`)

    fun wingStatusJson(): String {
        refreshLocalInterfaces()
        val obj = org.json.JSONObject()
        obj.put("ok", true)
        obj.put("role", "wing")
        obj.put("displayMode", if (displayMode == DisplayMode.WING) "wing" else "standalone")
        obj.put("connected", isConnected)
        obj.put("reconnecting", reconnecting)
        obj.put("reconnectTimedOut", reconnectTimedOut)
        obj.put("state", if (reconnecting) "reconnecting" else sessionState.name.lowercase())
        obj.put("activeTarget", if (activeMonitor == WingMonitor.WING) "wing" else "host")
        obj.put("pointerLocked", activeMonitor == WingMonitor.WING && inputBridge.cursorVisible)
        obj.put("edgeCrossings", edgeCrossings.get())
        obj.put("dirtyGen", dirtyGen.get())
        obj.put("frameEpoch", frameEpoch.get())
        obj.put("udpPacketsSent", udpPacketsSent.get())
        obj.put("udpPacketsRecv", udpPacketsRecv.get())
        obj.put("lastPongAgeMs", lastPongAgeMs())
        obj.put("lastRecallReason", lastRecallReason)
        obj.put("side", if (arrangement == WingArrangement.WING_ON_LEFT) "left" else "right")
        obj.put("verticalAlign", verticalAlign.offset)
        connectedPeerName?.let { obj.put("hostName", it) }
        connectedHostIp?.let {
            obj.put("hostIp", it)
            obj.put("peerIp", it)
        }
        obj.put("peerUdpPort", activeUdpPort)
        lastError?.let { obj.put("lastError", it) }
        activeTransportKind?.let { obj.put("transport", WingLinkDetector.badgeLabel(it).lowercase()) }
        if (rttMs >= 0.0) obj.put("rttMs", rttMs)
        val cands = org.json.JSONArray()
        for (c in localInterfaces) {
            val cObj = org.json.JSONObject()
            cObj.put("iface", c.ifaceName)
            cObj.put("ip", c.ip)
            cObj.put("kind", WingLinkDetector.badgeLabel(c.kind).lowercase())
            cObj.put("priority", c.priority.toInt())
            cands.put(cObj)
        }
        obj.put("candidates", cands)
        return obj.toString()
    }

    fun connectFromControlApi(bodyJson: String): String {
        val obj = runCatching { org.json.JSONObject(bodyJson.ifBlank { "{}" }) }.getOrNull()
            ?: return """{"ok":false,"error":"invalid JSON body"}"""
        val pairUri = obj.optString("pairUri").trim().takeIf { it.isNotEmpty() }
        val host = obj.optString("host").trim().takeIf { it.isNotEmpty() }
        val tcpPort = obj.optInt("tcpPort", defaults.tcpPort.toInt()).coerceIn(1, 65535)
        val udpPort = obj.optInt("udpPort", defaults.udpPort.toInt()).coerceIn(1, 65535)
        val secret = obj.optString("secret").trim().takeIf { it.isNotEmpty() }
        val side = obj.optString("side").trim().lowercase().takeIf { it.isNotEmpty() }
        val hasAlign = obj.has("verticalAlign") && !obj.isNull("verticalAlign")
        val vAlign = if (hasAlign) obj.optDouble("verticalAlign", 0.0) else null
        val autoPair = obj.optBoolean("autoPair", false)

        if (pairUri == null && host == null) {
            return """{"ok":false,"error":"pairUri or host is required"}"""
        }

        scope.launch(Dispatchers.Main) {
            switchDisplayMode(DisplayMode.WING)
            if (side == "left") selectArrangement(WingArrangement.WING_ON_LEFT)
            else if (side == "right") selectArrangement(WingArrangement.WING_ON_RIGHT)
            if (vAlign != null) {
                val chosen = when {
                    vAlign <= -0.25 -> WingVerticalAlign.TOP
                    vAlign >= 0.25 -> WingVerticalAlign.BOTTOM
                    else -> WingVerticalAlign.CENTER
                }
                selectVerticalAlign(chosen)
            }
            when {
                pairUri != null -> pairWithUri(pairUri)
                host != null && secret != null && !autoPair -> connectToHost(
                    hostIps = listOf(host),
                    tcpPort = tcpPort,
                    udpPort = udpPort,
                    secret = secret,
                    peerName = obj.optString("hostName", "iPad Pro").ifBlank { "iPad Pro" },
                )
                host != null -> {
                    val kind = if (wingIsTailscaleIpv4(host)) WingTransportKind.TAILSCALE else WingTransportKind.SHARED_LAN
                    autoPairWithHost(
                        hostIp = host,
                        tcpPort = tcpPort,
                        udpPort = udpPort,
                        peerName = obj.optString("hostName", "iPad Pro").ifBlank { "iPad Pro" },
                        transportKind = kind,
                    )
                }
            }
        }
        val out = org.json.JSONObject()
        out.put("ok", true)
        out.put("connected", isConnected)
        out.put("state", if (isConnected) sessionState.name.lowercase() else "pairing")
        connectedPeerName?.let { out.put("hostName", it) }
        activeTransportKind?.let { out.put("transport", WingLinkDetector.badgeLabel(it).lowercase()) }
        if (rttMs >= 0.0) out.put("rttMs", rttMs)
        return out.toString()
    }

    fun disconnectFromControlApi(): String {
        scope.launch(Dispatchers.Main) {
            disconnect("control_api_disconnect")
        }
        return """{"ok":true,"disconnected":true}"""
    }

    companion object {
        fun emptyEvent(msgType: WingMsgType, seq: UInt, tsMs: UInt): WingControlEvent =
            WingControlEvent(
                msgType = msgType,
                seq = seq,
                tsMs = tsMs,
                edge = null,
                pos = 0.5f,
                dx = 0f,
                dy = 0f,
                nx = 0.5f,
                ny = 0.5f,
                button = 0u,
                keycode = 0u,
                state = 0u,
                modifiers = 0u,
                depressed = 0u,
                latched = 0u,
                locked = 0u,
                sessionId = 0u,
                roleFlags = 0u,
                nonceVal = 0u,
            )
    }
}
