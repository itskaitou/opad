package org.omarchypad.shell.wing

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import org.omarchypad.shell.LoadedTheme
import org.omarchypad.shell.OPadDesktopRoot
import org.omarchypad.shell.OmarchyMark
import org.omarchypad.shell.ShellState
import uniffi.opad_core.WingArrangement
import uniffi.opad_core.WingMonitor

/**
 * Top-level Wing Mode wrapper:
 *  - Pairing & Desk Arrangement (`Wing · Pair`) when not yet paired or after explicit disconnect / timeout
 *  - Direct Live Dual-Monitor Workspace (`OPadDesktopRoot` + `WingCursorOverlay` + `WingToastOverlay`)
 *    immediately on connect and preserved across silent background auto-reconnect
 *  - Standalone: Full standalone `OPadDesktopRoot` + compact `Return to Wing` chip.
 */
@Composable
fun WingModeShell(
    shell: ShellState,
    controller: WingController,
) {
    val theme = shell.currentTheme
    val density = LocalDensity.current

    val showWingLive = controller.displayMode == DisplayMode.WING && controller.keepWorkspaceVisible

    LaunchedEffect(showWingLive) {
        shell.wingModeOverlayBar = false
    }

    LaunchedEffect(controller.displayMode) {
        controller.refreshLocalInterfaces()
        if (controller.displayMode == DisplayMode.WING && !controller.keepWorkspaceVisible) {
            controller.startDiscovery()
        }
    }

    BoxWithConstraints(modifier = Modifier.fillMaxSize()) {
        val widthPx = with(density) { maxWidth.roundToPx() }
        val heightPx = with(density) { maxHeight.roundToPx() }
        LaunchedEffect(widthPx, heightPx, density.density) {
            controller.updateDisplayGeometry(widthPx, heightPx, density.density)
        }

        when {
            controller.displayMode == DisplayMode.STANDALONE -> {
                Box(modifier = Modifier.fillMaxSize()) {
                    OPadDesktopRoot(shell = shell)
                    if (theme != null) {
                        Box(
                            modifier = Modifier
                                .align(Alignment.BottomEnd)
                                .padding(end = 12.dp, bottom = 12.dp)
                                .testTag("wing_return_chip")
                                .background(theme.surface.copy(alpha = 0.92f), RoundedCornerShape(8.dp))
                                .border(1.dp, theme.muted.copy(alpha = 0.8f), RoundedCornerShape(8.dp))
                                .clickable { controller.switchDisplayMode(DisplayMode.WING) }
                                .padding(horizontal = 12.dp, vertical = 7.dp),
                        ) {
                            Text(
                                text = "Return to Wing",
                                color = theme.fg,
                                fontFamily = shell.fontFamily,
                                fontSize = 11.sp,
                                fontWeight = FontWeight.SemiBold,
                            )
                        }
                    }
                }
            }

            controller.keepWorkspaceVisible -> {
                val activeOnWing = controller.isConnected && controller.activeMonitor == WingMonitor.WING
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .then(
                            if (activeOnWing && theme != null) {
                                Modifier.border(2.dp, theme.accent)
                            } else {
                                Modifier
                            },
                        ),
                ) {
                    // Land directly on the live Omarchy desktop canvas with zero idle splash ceremony
                    OPadDesktopRoot(shell = shell)

                    // 120 Hz native vector cursor driven by OGC1 UDP
                    WingCursorOverlay(inputBridge = controller.inputBridge)
                }
            }

            else -> {
                if (theme != null) {
                    WingPairingScreen(
                        shell = shell,
                        theme = theme,
                        controller = controller,
                        wideLayout = maxWidth >= 820.dp,
                    )
                } else {
                    OPadDesktopRoot(shell = shell)
                }
            }
        }

        // Bottom-centered disconnect / auto-release toast (visible across Wing states)
        if (theme != null && controller.displayMode == DisplayMode.WING) {
            WingToastOverlay(
                title = controller.toastTitle,
                detail = controller.toastDetail,
                theme = theme,
                fontFamily = shell.fontFamily,
                modifier = Modifier.align(Alignment.BottomCenter),
            )
        }
    }
}

/**
 * Screen 01 — Pairing & Left/Right + Top/Center/Bottom Arrangement (matches Fable's approved mockup).
 */

/** Pure Cover/Unfolded header formatting helpers so WingPairingScreen NEVER wraps vertically on Cover width. */
object WingTopBarFormatter {
    fun headerTitle(wideLayout: Boolean): String = if (wideLayout) "Wing · Pair" else "Wing"

    fun standaloneLabel(wideLayout: Boolean): String = if (wideLayout) "Standalone OPad" else "Standalone"

    fun linkPillLabel(linkLabel: String, ip: String?, wideLayout: Boolean): String {
        if (ip.isNullOrBlank()) return "Offline"
        return if (wideLayout) "$linkLabel · $ip" else linkLabel
    }
}

@Composable
private fun WingPairingScreen(
    shell: ShellState,
    theme: LoadedTheme,
    controller: WingController,
    wideLayout: Boolean,
) {
    var uriInput by remember { mutableStateOf("") }
    var showQrPanel by remember { mutableStateOf(false) }
    val primary = controller.primaryInterface
    val linkLabel = WingLinkDetector.badgeLabel(primary?.kind)
    val font = shell.fontFamily
    val scroll = rememberScrollState()

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(theme.bg)
            .statusBarsPadding()
            .verticalScroll(scroll)
            .padding(horizontal = if (wideLayout) 28.dp else 16.dp, vertical = 14.dp),
        verticalArrangement = Arrangement.spacedBy(18.dp),
    ) {
        // Strictly single-line top header bar (zero vertical wrapping at Cover ~360-416 dp or Unfolded width)
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            OmarchyMark(color = theme.fg, modifier = Modifier.size(16.dp))
            Text(
                text = WingTopBarFormatter.headerTitle(wideLayout),
                color = theme.fg,
                fontFamily = font,
                fontSize = 15.sp,
                fontWeight = FontWeight.Bold,
                maxLines = 1,
                softWrap = false,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            // Compact link status dot pill
            Row(
                modifier = Modifier
                    .background(theme.surface, RoundedCornerShape(999.dp))
                    .border(1.dp, theme.muted, RoundedCornerShape(999.dp))
                    .clickable { controller.refreshLocalInterfaces() }
                    .padding(horizontal = 10.dp, vertical = 5.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(
                    modifier = Modifier
                        .size(7.dp)
                        .background(if (primary != null) theme.ok else theme.warn, CircleShape),
                )
                Text(
                    text = WingTopBarFormatter.linkPillLabel(linkLabel, primary?.ip, wideLayout),
                    color = theme.fg,
                    fontFamily = font,
                    fontSize = 11.sp,
                    fontWeight = FontWeight.Medium,
                    maxLines = 1,
                    softWrap = false,
                )
            }
            Box(
                modifier = Modifier
                    .testTag("wing_standalone_toggle")
                    .background(theme.surface, RoundedCornerShape(8.dp))
                    .border(1.dp, theme.muted, RoundedCornerShape(8.dp))
                    .clickable { controller.switchDisplayMode(DisplayMode.STANDALONE) }
                    .padding(horizontal = 10.dp, vertical = 6.dp),
            ) {
                Text(
                    text = WingTopBarFormatter.standaloneLabel(wideLayout),
                    color = theme.fgMuted,
                    fontFamily = font,
                    fontSize = 11.sp,
                    fontWeight = FontWeight.Medium,
                    maxLines = 1,
                    softWrap = false,
                )
            }
        }

        // Main two-column (unfolded) or stacked (cover) layout
        if (wideLayout) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(24.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                DeskArrangementPanel(
                    theme = theme,
                    font = font,
                    controller = controller,
                    modifier = Modifier.weight(1.3f),
                )
                PairingCardColumn(
                    theme = theme,
                    font = font,
                    controller = controller,
                    uriInput = uriInput,
                    onUriChange = { uriInput = it },
                    showQrPanel = showQrPanel,
                    onToggleQrPanel = { showQrPanel = !showQrPanel },
                    modifier = Modifier.weight(1f),
                )
            }
        } else {
            DeskArrangementPanel(
                theme = theme,
                font = font,
                controller = controller,
                modifier = Modifier.fillMaxWidth(),
            )
            PairingCardColumn(
                theme = theme,
                font = font,
                controller = controller,
                uriInput = uriInput,
                onUriChange = { uriInput = it },
                showQrPanel = showQrPanel,
                onToggleQrPanel = { showQrPanel = !showQrPanel },
                modifier = Modifier.fillMaxWidth(),
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun DeskArrangementPanel(
    theme: LoadedTheme,
    font: FontFamily,
    controller: WingController,
    modifier: Modifier = Modifier,
) {
    val foldOnLeft = controller.arrangement == WingArrangement.WING_ON_LEFT
    val vAlign = when (controller.verticalAlign) {
        WingVerticalAlign.TOP -> Alignment.Top
        WingVerticalAlign.CENTER -> Alignment.CenterVertically
        WingVerticalAlign.BOTTOM -> Alignment.Bottom
    }

    Column(
        modifier = modifier,
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        // Desk preview container with two proportionate Monitor 1 (iPad) + Monitor 2 (Fold) cards
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .background(theme.surface, RoundedCornerShape(10.dp))
                .border(1.dp, theme.muted.copy(alpha = 0.6f), RoundedCornerShape(10.dp))
                .padding(horizontal = 16.dp, vertical = 28.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
            verticalAlignment = vAlign,
        ) {
            if (foldOnLeft) {
                FoldPreviewCard(theme = theme, font = font, modifier = Modifier.weight(0.38f))
                IpadPreviewCard(theme = theme, font = font, modifier = Modifier.weight(0.62f))
            } else {
                IpadPreviewCard(theme = theme, font = font, modifier = Modifier.weight(0.62f))
                FoldPreviewCard(theme = theme, font = font, modifier = Modifier.weight(0.38f))
            }
        }

        // Segmented controls: wraps cleanly like CSS flex-wrap (never squeezes or clips Center/Bottom!)
        FlowRow(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(14.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(
                    text = "FOLD SITS",
                    color = theme.fgMuted,
                    fontFamily = font,
                    fontSize = 10.sp,
                    letterSpacing = 0.8.sp,
                )
                SegmentedRow(theme = theme) {
                    SegmentOption(
                        label = "Left of iPad",
                        selected = foldOnLeft,
                        theme = theme,
                        font = font,
                        onClick = { controller.selectArrangement(WingArrangement.WING_ON_LEFT) },
                    )
                    SegmentDivider(theme)
                    SegmentOption(
                        label = "Right of iPad",
                        selected = !foldOnLeft,
                        theme = theme,
                        font = font,
                        onClick = { controller.selectArrangement(WingArrangement.WING_ON_RIGHT) },
                    )
                }
            }

            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(
                    text = "ALIGN",
                    color = theme.fgMuted,
                    fontFamily = font,
                    fontSize = 10.sp,
                    letterSpacing = 0.8.sp,
                )
                SegmentedRow(theme = theme) {
                    WingVerticalAlign.entries.forEachIndexed { idx, alignOpt ->
                        if (idx > 0) SegmentDivider(theme)
                        SegmentOption(
                            label = alignOpt.label,
                            selected = controller.verticalAlign == alignOpt,
                            theme = theme,
                            font = font,
                            onClick = { controller.selectVerticalAlign(alignOpt) },
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun IpadPreviewCard(theme: LoadedTheme, font: FontFamily, modifier: Modifier) {
    Column(
        modifier = modifier
            .aspectRatio(1.43f)
            .background(theme.bg, RoundedCornerShape(9.dp))
            .border(2.dp, theme.muted, RoundedCornerShape(9.dp))
            .clip(RoundedCornerShape(9.dp)),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .border(0.5.dp, theme.muted.copy(alpha = 0.4f))
                .padding(horizontal = 8.dp, vertical = 4.dp),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            listOf("1", "2", "3").forEach { ws ->
                Text(text = ws, color = theme.fgMuted, fontFamily = font, fontSize = 10.sp)
            }
        }
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(6.dp),
            verticalArrangement = Arrangement.Center,
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Text(text = "iPad Pro", color = theme.fg, fontFamily = font, fontSize = 12.sp, fontWeight = FontWeight.Bold)
            Text(text = "Monitor 1", color = theme.fgMuted, fontFamily = font, fontSize = 10.sp)
        }
    }
}

@Composable
private fun FoldPreviewCard(theme: LoadedTheme, font: FontFamily, modifier: Modifier) {
    Box(
        modifier = modifier
            .aspectRatio(1.32f)
            .background(theme.bg, RoundedCornerShape(6.dp))
            .border(2.dp, theme.accent, RoundedCornerShape(6.dp))
            .clip(RoundedCornerShape(6.dp)),
    ) {
        // Subtle center crease line matching Fable's Fold card
        Box(
            modifier = Modifier
                .align(Alignment.Center)
                .width(1.dp)
                .fillMaxHeight()
                .background(theme.muted.copy(alpha = 0.35f)),
        )
        Column(modifier = Modifier.fillMaxSize()) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .border(0.5.dp, theme.muted.copy(alpha = 0.4f))
                    .padding(horizontal = 8.dp, vertical = 4.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                listOf("4", "5").forEach { ws ->
                    Text(text = ws, color = theme.fg, fontFamily = font, fontSize = 10.sp)
                }
            }
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(6.dp),
                verticalArrangement = Arrangement.Center,
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Text(text = "This Fold", color = theme.fg, fontFamily = font, fontSize = 12.sp, fontWeight = FontWeight.Bold)
                Text(text = "Monitor 2", color = theme.fgMuted, fontFamily = font, fontSize = 10.sp)
            }
        }
    }
}

@Composable
private fun PairingCardColumn(
    theme: LoadedTheme,
    font: FontFamily,
    controller: WingController,
    uriInput: String,
    onUriChange: (String) -> Unit,
    showQrPanel: Boolean,
    onToggleQrPanel: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val firstPeer = controller.discoveredPeers.firstOrNull()
    val formattedCode = controller.pairingConfirmCode?.let { raw ->
        if (raw.length == 6) "${raw.substring(0, 3)} ${raw.substring(3)}" else raw
    }

    Column(
        modifier = modifier,
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .background(theme.surface, RoundedCornerShape(10.dp))
                .border(1.dp, theme.muted, RoundedCornerShape(10.dp))
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = if (showQrPanel) "MANUAL URI (RESTRICTED NETWORK)" else "NEARBY IPAD",
                    color = theme.fgMuted,
                    fontFamily = font,
                    fontSize = 10.sp,
                    letterSpacing = 0.8.sp,
                )
                Text(
                    text = if (showQrPanel) "Back" else "Manual",
                    color = theme.fgMuted.copy(alpha = 0.7f),
                    fontFamily = font,
                    fontSize = 10.sp,
                    modifier = Modifier
                        .testTag("wing_manual_link")
                        .clickable(onClick = onToggleQrPanel)
                        .padding(horizontal = 4.dp, vertical = 2.dp),
                )
            }

            if (!showQrPanel) {
                if (firstPeer != null) {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Box(
                            modifier = Modifier
                                .size(width = 42.dp, height = 30.dp)
                                .border(2.dp, theme.fg, RoundedCornerShape(5.dp)),
                        )
                        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                            Text(
                                text = firstPeer.name,
                                color = theme.fg,
                                fontFamily = font,
                                fontSize = 14.sp,
                                fontWeight = FontWeight.Bold,
                            )
                            Text(
                                text = "found over ${WingLinkDetector.badgeLabel(firstPeer.transportKind)} · ${firstPeer.hostIp}",
                                color = theme.fgMuted,
                                fontFamily = font,
                                fontSize = 11.sp,
                            )
                        }
                    }
                } else {
                    Text(
                        text = "Auto-pairing on USB-C & Tailscale · Looking for iPad (_opad-wing._tcp)…",
                        color = theme.fgMuted,
                        fontFamily = font,
                        fontSize = 12.sp,
                    )
                }



                val awaitingHost = controller.awaitingApprovalOnHost
                val connectingHost = controller.connectingPeerName
                if (awaitingHost != null) {
                    Text(
                        text = "Waiting for approval on $awaitingHost… (tap Allow on iPad)",
                        color = theme.accent,
                        fontFamily = font,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                } else if (connectingHost != null) {
                    Text(
                        text = "Connecting to $connectingHost…",
                        color = theme.accent,
                        fontFamily = font,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                }

                if (controller.reconnectTimedOut) {
                    Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .testTag("wing_retry_btn")
                            .background(theme.accent, RoundedCornerShape(8.dp))
                            .clickable { controller.retryReconnect() }
                            .padding(vertical = 12.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            text = "Retry Reconnect",
                            color = theme.bg,
                            fontFamily = font,
                            fontSize = 13.sp,
                            fontWeight = FontWeight.Bold,
                        )
                    }
                }

                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .testTag("wing_primary_connect_btn")
                        .background(
                            if (firstPeer != null) theme.accent else theme.muted.copy(alpha = 0.5f),
                            RoundedCornerShape(8.dp),
                        )
                        .clickable {
                            if (firstPeer != null) {
                                controller.connectToDiscoveredPeer(firstPeer)
                            } else {
                                controller.startDiscovery()
                            }
                        }
                        .padding(vertical = 12.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    val label = when {
                        awaitingHost != null -> "Waiting for $awaitingHost…"
                        connectingHost != null -> "Connecting to $connectingHost…"
                        firstPeer != null -> "Connect"
                        else -> "Scan for iPad"
                    }
                    Text(
                        text = label,
                        color = if (firstPeer != null) theme.bg else theme.fg,
                        fontFamily = font,
                        fontSize = 13.sp,
                        fontWeight = FontWeight.Bold,
                    )
                }
            } else {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .background(theme.bg, RoundedCornerShape(8.dp))
                        .border(1.dp, theme.muted, RoundedCornerShape(8.dp))
                        .padding(horizontal = 10.dp, vertical = 10.dp),
                ) {
                    if (uriInput.isEmpty()) {
                        Text(
                            text = "opad-wing://v1?d=...",
                            color = theme.fgMuted.copy(alpha = 0.6f),
                            fontFamily = font,
                            fontSize = 12.sp,
                        )
                    }
                    BasicTextField(
                        value = uriInput,
                        onValueChange = onUriChange,
                        singleLine = true,
                        cursorBrush = SolidColor(theme.accent),
                        textStyle = TextStyle(
                            color = theme.fg,
                            fontFamily = font,
                            fontSize = 12.sp,
                        ),
                        modifier = Modifier.fillMaxWidth(),
                    )
                }

                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Box(
                        modifier = Modifier
                            .weight(1f)
                            .background(theme.accent, RoundedCornerShape(8.dp))
                            .clickable {
                                if (uriInput.isNotBlank()) {
                                    controller.pairWithUri(uriInput)
                                }
                            }
                            .padding(vertical = 11.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            text = "Connect",
                            color = theme.bg,
                            fontFamily = font,
                            fontSize = 13.sp,
                            fontWeight = FontWeight.Bold,
                        )
                    }
                    Box(
                        modifier = Modifier
                            .weight(1f)
                            .border(1.dp, theme.muted, RoundedCornerShape(8.dp))
                            .clickable(onClick = onToggleQrPanel)
                            .padding(vertical = 11.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            text = "Back",
                            color = theme.fg,
                            fontFamily = font,
                            fontSize = 12.sp,
                        )
                    }
                }
            }

            controller.lastError?.let { err ->
                Text(
                    text = err,
                    color = theme.err,
                    fontFamily = font,
                    fontSize = 11.sp,
                )
            }
        }

        Text(
            text = "Fastest link is picked automatically: USB-C, then Hotspot, then LAN. Zero internet required.",
            color = theme.fgMuted,
            fontFamily = font,
            fontSize = 11.sp,
            lineHeight = 16.sp,
        )
    }
}

@Composable
private fun SegmentedRow(
    theme: LoadedTheme,
    content: @Composable () -> Unit,
) {
    Row(
        modifier = Modifier
            .background(theme.surface, RoundedCornerShape(8.dp))
            .border(1.dp, theme.muted, RoundedCornerShape(8.dp))
            .clip(RoundedCornerShape(8.dp)),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        content()
    }
}

@Composable
private fun SegmentDivider(theme: LoadedTheme) {
    Box(
        modifier = Modifier
            .width(1.dp)
            .height(36.dp)
            .background(theme.muted),
    )
}

@Composable
private fun SegmentOption(
    label: String,
    selected: Boolean,
    theme: LoadedTheme,
    font: FontFamily,
    onClick: () -> Unit,
) {
    Box(
        modifier = Modifier
            .background(if (selected) theme.accent else Color.Transparent)
            .clickable(onClick = onClick)
            .padding(horizontal = 13.dp, vertical = 10.dp),
    ) {
        Text(
            text = label,
            color = if (selected) theme.bg else theme.fg,
            fontFamily = font,
            fontSize = 12.sp,
            fontWeight = if (selected) FontWeight.Bold else FontWeight.Normal,
            maxLines = 1,
            softWrap = false,
        )
    }
}
