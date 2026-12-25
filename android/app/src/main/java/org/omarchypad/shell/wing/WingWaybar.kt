package org.omarchypad.shell.wing

import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import org.omarchypad.shell.LoadedTheme
import org.omarchypad.shell.NerdIcon
import org.omarchypad.shell.OPadGlyphs
import org.omarchypad.shell.OmarchyMark
import org.omarchypad.shell.ShellAction
import org.omarchypad.shell.ShellState
import uniffi.opad_core.WingArrangement
import uniffi.opad_core.WingMonitor
import uniffi.opad_core.WingTransportKind
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

object WingWorkspaceMapper {
    const val WING_MONITOR_GLYPH: String = "\uDB80\uDF79" // U+F0379 md-monitor

    fun wingWorkspaceToShellIndex(workspaceNum: Int): Int =
        (workspaceNum - 1).coerceIn(0, 8)

    fun formatPopoverSummary(
        transport: WingTransportKind?,
        rttMs: Double,
        connected: Boolean,
    ): String {
        if (!connected) return "Disconnected"
        val badge = WingLinkDetector.badgeLabel(transport)
        return if (rttMs >= 0.0 && rttMs.isFinite()) {
            String.format(Locale.US, "%s · %.1fms", badge, rttMs)
        } else {
            badge
        }
    }
}

/**
 * Unified Dual-Monitor Wing Waybar:
 *  - Sits cleanly below Android system status bar (`statusBarsPadding()`)
 *  - Left: Omarchy Mark + `[4 5]` on narrow Cover width or `[1 2 3] | [4 5]` on Unfolded width
 *  - Center: single-line `HH:mm` clock
 *  - Right: ONE crisp dual-display Wing status icon (green dot = connected, accent = cursor on Fold)
 *    + battery on far right. Tapping the Wing icon opens an Omarchy-themed `WingStatusPopover`.
 */
@Composable
fun WingWaybar(
    shell: ShellState,
    theme: LoadedTheme,
    controller: WingController,
    barHeightDp: Float = 40f,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val font = shell.fontFamily
    val strip = controller.unifiedWorkspaces
    val activeOnWing = controller.activeMonitor == WingMonitor.WING
    val connected = controller.isConnected
    var clockText by remember { mutableStateOf(formatClock()) }
    var batteryPct by remember { mutableIntStateOf(readWingBatteryPercent(context)) }
    var batteryCharging by remember { mutableStateOf(isWingBatteryCharging(context)) }
    var showPopover by remember { mutableStateOf(false) }

    LaunchedEffect(Unit) {
        while (true) {
            clockText = formatClock()
            batteryPct = readWingBatteryPercent(context)
            batteryCharging = isWingBatteryCharging(context)
            delay(15_000L)
        }
    }

    Column(
        modifier = modifier
            .fillMaxWidth()
            .statusBarsPadding(),
        horizontalAlignment = Alignment.End,
    ) {
        BoxWithConstraints(
            modifier = Modifier
                .fillMaxWidth()
                .height(barHeightDp.dp)
                .background(theme.bg)
                .testTag("wing_waybar")
                .padding(horizontal = 8.dp),
        ) {
            val wideBar = maxWidth >= 560.dp

            // Left: Omarchy Mark + [4 5] (Cover) or [1 2 3] | [4 5] (Unfolded)
            Row(
                modifier = Modifier
                    .align(Alignment.CenterStart)
                    .fillMaxHeight(),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .width(28.dp)
                        .fillMaxHeight()
                        .clickable { shell.performAction(ShellAction.OpenOmarchyMenu) },
                ) {
                    OmarchyMark(color = theme.fg)
                }

                if (wideBar) {
                    MonitorWorkspaceGroup(
                        workspaces = strip.hostWorkspaces,
                        activeWorkspace = if (!activeOnWing) strip.activeWorkspace else strip.hostWorkspaces.firstOrNull() ?: 1,
                        isMonitorActive = !activeOnWing,
                        theme = theme,
                        font = font,
                        tagPrefix = "wing_ws_host",
                        onSelectWorkspace = { wsNum ->
                            controller.requestHostWorkspaceSwitch(wsNum)
                        },
                    )
                    Box(
                        modifier = Modifier
                            .padding(horizontal = 5.dp)
                            .width(1.dp)
                            .height(14.dp)
                            .background(theme.muted),
                    )
                }

                MonitorWorkspaceGroup(
                    workspaces = strip.wingWorkspaces,
                    activeWorkspace = (shell.activeWorkspaceIndex + 1).let { current ->
                        if (current in strip.wingWorkspaces) current else strip.wingWorkspaces.firstOrNull() ?: 4
                    },
                    isMonitorActive = activeOnWing,
                    theme = theme,
                    font = font,
                    tagPrefix = "wing_ws_fold",
                    onSelectWorkspace = { wsNum ->
                        shell.switchWorkspace(WingWorkspaceMapper.wingWorkspaceToShellIndex(wsNum))
                    },
                )
            }

            // Center: single-line clock
            Text(
                text = clockText,
                color = theme.fg,
                fontFamily = font,
                fontSize = 12.sp,
                fontWeight = FontWeight.Medium,
                maxLines = 1,
                softWrap = false,
                modifier = Modifier.align(Alignment.Center),
            )

            // Right: Optional Reconnecting pill + Wing dual-display status icon + battery on far right
            Row(
                modifier = Modifier
                    .align(Alignment.CenterEnd)
                    .fillMaxHeight(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                val isReconnecting = controller.reconnecting
                if (isReconnecting) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(5.dp),
                        modifier = Modifier
                            .testTag("wing_reconnecting_pill")
                            .background(theme.surface.copy(alpha = 0.85f), RoundedCornerShape(999.dp))
                            .border(1.dp, theme.warn.copy(alpha = 0.7f), RoundedCornerShape(999.dp))
                            .clickable { showPopover = !showPopover }
                            .padding(horizontal = 8.dp, vertical = 3.dp),
                    ) {
                        Box(
                            modifier = Modifier
                                .size(6.dp)
                                .background(theme.warn, CircleShape),
                        )
                        Text(
                            text = "Reconnecting…",
                            color = theme.warn,
                            fontFamily = font,
                            fontSize = 10.sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            softWrap = false,
                        )
                    }
                }
                val dotColor = when {
                    isReconnecting -> theme.warn
                    !connected -> theme.err
                    activeOnWing -> theme.accent
                    else -> theme.ok
                }
                val iconColor = when {
                    showPopover || activeOnWing -> theme.accent
                    isReconnecting -> theme.warn
                    connected -> theme.fg
                    else -> theme.fgMuted
                }

                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .width(30.dp)
                        .fillMaxHeight()
                        .testTag("wing_waybar_status_icon")
                        .clickable { showPopover = !showPopover },
                ) {
                    NerdIcon(
                        glyph = WingWorkspaceMapper.WING_MONITOR_GLYPH,
                        color = iconColor,
                        typeface = shell.assets.nerdTypeface,
                        boxSize = 26.dp,
                        inkSize = 15.dp,
                    )
                    Box(
                        modifier = Modifier
                            .align(Alignment.TopEnd)
                            .offset(x = (-3).dp, y = 7.dp)
                            .size(6.dp)
                            .background(dotColor, CircleShape),
                    )
                }

                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(2.dp),
                    modifier = Modifier
                        .fillMaxHeight()
                        .padding(end = 2.dp)
                        .testTag("wing_waybar_battery"),
                ) {
                    if (wideBar) {
                        Text(
                            text = "$batteryPct%",
                            color = if (batteryPct <= 15 && !batteryCharging) theme.err else theme.fgMuted,
                            fontFamily = font,
                            fontSize = 11.sp,
                            maxLines = 1,
                            softWrap = false,
                        )
                    }
                    NerdIcon(
                        glyph = OPadGlyphs.battery(batteryPct, batteryCharging),
                        color = if (batteryPct <= 15 && !batteryCharging) theme.err else theme.fg,
                        typeface = shell.assets.nerdTypeface,
                        boxSize = 26.dp,
                        inkSize = 14.dp,
                    )
                }
            }
        }

        if (showPopover) {
            WingStatusPopover(
                shell = shell,
                theme = theme,
                controller = controller,
                onDismiss = { showPopover = false },
                modifier = Modifier.padding(top = 6.dp, end = 8.dp),
            )
        }
    }
}

@Composable
fun WingStatusPopover(
    shell: ShellState,
    theme: LoadedTheme,
    controller: WingController,
    onDismiss: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val font = shell.fontFamily
    val connected = controller.isConnected
    val reconnecting = controller.reconnecting
    val activeOnWing = connected && controller.activeMonitor == WingMonitor.WING
    val summary = if (reconnecting) {
        "Reconnecting…"
    } else {
        WingWorkspaceMapper.formatPopoverSummary(
            transport = controller.activeTransportKind,
            rttMs = controller.rttMs,
            connected = connected,
        )
    }
    val peerName = controller.connectedPeerName ?: "iPad"

    Column(
        modifier = modifier
            .width(296.dp)
            .testTag("wing_status_popover")
            .background(theme.bg)
            .border(2.dp, theme.accent)
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(7.dp),
            ) {
                Box(
                    modifier = Modifier
                        .size(7.dp)
                        .background(
                            when {
                                reconnecting -> theme.warn
                                !connected -> theme.err
                                activeOnWing -> theme.accent
                                else -> theme.ok
                            },
                            CircleShape,
                        ),
                )
                Text(
                    text = "OPad Wing",
                    color = theme.fg,
                    fontFamily = font,
                    fontSize = 13.sp,
                    fontWeight = FontWeight.Bold,
                    maxLines = 1,
                    softWrap = false,
                )
            }
            Text(
                text = summary,
                color = when {
                    reconnecting -> theme.warn
                    connected -> theme.ok
                    else -> theme.err
                },
                fontFamily = font,
                fontSize = 11.sp,
                maxLines = 1,
                softWrap = false,
            )
        }

        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
        ) {
            Text(
                text = peerName,
                color = theme.fg,
                fontFamily = font,
                fontSize = 11.sp,
                maxLines = 1,
                softWrap = false,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                text = if (activeOnWing) "Cursor on Fold" else "Cursor on iPad",
                color = if (activeOnWing) theme.accent else theme.fgMuted,
                fontFamily = font,
                fontSize = 10.sp,
                maxLines = 1,
                softWrap = false,
            )
        }

        // Left / Right placement toggle
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            val isLeft = controller.arrangement == WingArrangement.WING_ON_LEFT
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .weight(1f)
                    .background(if (isLeft) theme.accent.copy(alpha = 0.18f) else theme.surface)
                    .border(1.dp, if (isLeft) theme.accent else theme.muted)
                    .clickable { controller.selectArrangement(WingArrangement.WING_ON_LEFT) }
                    .padding(vertical = 6.dp),
            ) {
                Text(
                    text = "Fold Left",
                    color = if (isLeft) theme.accent else theme.fgMuted,
                    fontFamily = font,
                    fontSize = 11.sp,
                    fontWeight = FontWeight.Medium,
                    maxLines = 1,
                    softWrap = false,
                )
            }
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .weight(1f)
                    .background(if (!isLeft) theme.accent.copy(alpha = 0.18f) else theme.surface)
                    .border(1.dp, if (!isLeft) theme.accent else theme.muted)
                    .clickable { controller.selectArrangement(WingArrangement.WING_ON_RIGHT) }
                    .padding(vertical = 6.dp),
            ) {
                Text(
                    text = "Fold Right",
                    color = if (!isLeft) theme.accent else theme.fgMuted,
                    fontFamily = font,
                    fontSize = 11.sp,
                    fontWeight = FontWeight.Medium,
                    maxLines = 1,
                    softWrap = false,
                )
            }
        }

        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .weight(1f)
                    .testTag("wing_waybar_standalone")
                    .background(theme.surface)
                    .border(1.dp, theme.muted)
                    .clickable {
                        onDismiss()
                        controller.switchDisplayMode(DisplayMode.STANDALONE)
                    }
                    .padding(vertical = 7.dp, horizontal = 8.dp),
            ) {
                Text(
                    text = "Standalone OPad",
                    color = theme.fg,
                    fontFamily = font,
                    fontSize = 11.sp,
                    fontWeight = FontWeight.Medium,
                    maxLines = 1,
                    softWrap = false,
                )
            }
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .testTag("wing_popover_disconnect")
                    .background(if (connected) theme.surface else theme.accent)
                    .border(1.dp, if (connected) theme.muted else theme.accent)
                    .clickable {
                        onDismiss()
                        if (connected || reconnecting) {
                            controller.disconnect()
                        } else {
                            controller.retryReconnect()
                        }
                    }
                    .padding(vertical = 7.dp, horizontal = 10.dp),
            ) {
                Text(
                    text = if (connected || reconnecting) "Disconnect" else "Retry",
                    color = if (connected || reconnecting) theme.fgMuted else theme.bg,
                    fontFamily = font,
                    fontSize = 11.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    softWrap = false,
                )
            }
        }
    }
}

@Composable
private fun MonitorWorkspaceGroup(
    workspaces: List<Int>,
    activeWorkspace: Int,
    isMonitorActive: Boolean,
    theme: LoadedTheme,
    font: androidx.compose.ui.text.font.FontFamily,
    tagPrefix: String,
    onSelectWorkspace: (Int) -> Unit,
) {
    Box(modifier = Modifier.fillMaxHeight()) {
        Row(
            modifier = Modifier.fillMaxHeight(),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            workspaces.forEach { wsNum ->
                val isSelected = wsNum == activeWorkspace
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .width(24.dp)
                        .fillMaxHeight()
                        .testTag("${tagPrefix}_$wsNum")
                        .clickable { onSelectWorkspace(wsNum) },
                ) {
                    if (isSelected && isMonitorActive) {
                        Box(
                            modifier = Modifier
                                .size(11.dp)
                                .background(theme.accent, RoundedCornerShape(2.5.dp)),
                        )
                    } else {
                        Text(
                            text = wsNum.toString(),
                            color = if (isSelected) theme.fg else if (isMonitorActive) theme.fg.copy(alpha = 0.85f) else theme.fgMuted,
                            fontFamily = font,
                            fontSize = 12.sp,
                            fontWeight = FontWeight.SemiBold,
                            maxLines = 1,
                            softWrap = false,
                        )
                    }
                }
            }
        }
        if (isMonitorActive) {
            Box(
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .padding(horizontal = 4.dp, vertical = 5.dp)
                    .width((workspaces.size * 24 - 8).coerceAtLeast(18).dp)
                    .height(2.dp)
                    .background(theme.accent),
            )
        }
    }
}

private fun formatClock(): String = SimpleDateFormat("HH:mm", Locale.US).format(Date())

private fun readWingBatteryPercent(context: Context): Int {
    val intent = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
    val level = intent?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
    val scale = intent?.getIntExtra(BatteryManager.EXTRA_SCALE, 100) ?: 100
    return if (level >= 0 && scale > 0) (level * 100 / scale).coerceIn(0, 100) else 100
}

private fun isWingBatteryCharging(context: Context): Boolean {
    val intent = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
    val status = intent?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
    return status == BatteryManager.BATTERY_STATUS_CHARGING || status == BatteryManager.BATTERY_STATUS_FULL
}
