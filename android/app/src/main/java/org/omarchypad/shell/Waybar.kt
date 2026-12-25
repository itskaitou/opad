package org.omarchypad.shell

import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.BatteryManager
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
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
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.Shadow
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.PlatformTextStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.LineHeightStyle
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import org.omarchypad.shell.wing.DisplayMode
import org.omarchypad.shell.wing.WingController
import org.omarchypad.shell.wing.WingStatusPopover
import org.omarchypad.shell.wing.WingWorkspaceMapper
import uniffi.opad_core.BarBackgroundMode
import uniffi.opad_core.WingMonitor
import uniffi.opad_core.WmLayoutMode
import uniffi.opad_core.WorkspacePreviewLayout
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Exact 1:1 Omarchy brand mark vector verbatim from
 * `Resources/Stock.xcassets/OmarchyMark.imageset/mark.svg`
 * (`viewBox="0 -1024 1024 1024"`, `transform="scale(1,-1)"`).
 */
@Composable
fun OmarchyMark(color: Color, modifier: Modifier = Modifier) {
    Canvas(modifier = modifier.size(14.dp)) {
        val sx = size.width / 1024f
        val sy = size.height / 1024f
        fun px(x: Float) = x * sx
        fun py(y: Float) = (1024f - y) * sy

        val path = Path().apply {
            fillType = PathFillType.NonZero
            // Outer square frame with bottom gap (549..626)
            moveTo(px(70f), py(70f))
            lineTo(px(549f), py(70f))
            lineTo(px(549f), py(0f))
            lineTo(px(0f), py(0f))
            lineTo(px(0f), py(1024f))
            lineTo(px(1024f), py(1024f))
            lineTo(px(1024f), py(0f))
            lineTo(px(626f), py(0f))
            lineTo(px(626f), py(70f))
            lineTo(px(954f), py(70f))
            lineTo(px(954f), py(954f))
            lineTo(px(70f), py(954f))
            close()

            // Inner square frame with top gap (551..736)
            moveTo(px(884f), py(140f))
            lineTo(px(140f), py(140f))
            lineTo(px(140f), py(884f))
            lineTo(px(551f), py(884f))
            lineTo(px(551f), py(814f))
            lineTo(px(210f), py(814f))
            lineTo(px(210f), py(210f))
            lineTo(px(814f), py(210f))
            lineTo(px(814f), py(814f))
            lineTo(px(736f), py(814f))
            lineTo(px(736f), py(884f))
            lineTo(px(884f), py(884f))
            close()

            // Bottom vertical latch
            moveTo(px(471f), py(140f))
            lineTo(px(549f), py(140f))
            lineTo(px(549f), py(70f))
            lineTo(px(471f), py(70f))
            close()

            // Top vertical latch
            moveTo(px(473f), py(954f))
            lineTo(px(551f), py(954f))
            lineTo(px(551f), py(884f))
            lineTo(px(473f), py(884f))
            close()

            // Left horizontal bridge
            moveTo(px(0f), py(551f))
            lineTo(px(210f), py(551f))
            lineTo(px(210f), py(473f))
            lineTo(px(0f), py(473f))
            close()
        }
        drawPath(path = path, color = color)
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun Waybar(
    shell: ShellState,
    theme: LoadedTheme,
    barHeightDp: Float = 40f,
    wingController: WingController? = null,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val motion = rememberStockMotion(shell.animationsEnabled)
    var clockAlt by remember { mutableStateOf(false) }
    var nowText by remember { mutableStateOf(formatClock(false)) }
    var compactClockText by remember { mutableStateOf(formatCompactClock()) }
    var batteryPct by remember { mutableIntStateOf(readBatteryPercent(context)) }
    var batteryCharging by remember { mutableStateOf(isBatteryCharging(context)) }
    var wifiConnected by remember { mutableStateOf(isWifiConnected(context)) }
    var showWingPopover by remember { mutableStateOf(false) }

    val inWingMode = wingController != null &&
        wingController.displayMode == DisplayMode.WING &&
        wingController.keepWorkspaceVisible

    LaunchedEffect(clockAlt) {
        while (true) {
            nowText = formatClock(clockAlt)
            compactClockText = formatCompactClock()
            batteryPct = readBatteryPercent(context)
            batteryCharging = isBatteryCharging(context)
            wifiConnected = isWifiConnected(context)
            delay(15_000)
        }
    }

    val slots = shell.workspaceSlots()
    val usesMist = shell.barBackground == BarBackgroundMode.NONE
    val legibilityShadow = if (usesMist) {
        Shadow(color = Color.Black.copy(alpha = 0.65f), offset = Offset(0f, 1f), blurRadius = 2.5f)
    } else null

    val barBgModifier = when (shell.barBackground) {
        BarBackgroundMode.OPAQUE -> Modifier.background(theme.bg)
        BarBackgroundMode.GLASSY -> Modifier.background(theme.bg.copy(alpha = 0.62f))
        BarBackgroundMode.NONE -> Modifier.background(
            Brush.verticalGradient(
                colors = listOf(
                    Color(0xFF0E0E14).copy(alpha = 0.58f),
                    Color(0xFF0E0E14).copy(alpha = 0.26f),
                    Color.Transparent,
                ),
            ),
        )
    }

    Column(
        modifier = modifier
            .fillMaxWidth()
            .then(if (inWingMode) Modifier.statusBarsPadding() else Modifier),
        horizontalAlignment = Alignment.End,
    ) {
        BoxWithConstraints(
            modifier = barBgModifier
                .fillMaxWidth()
                .height(barHeightDp.dp)
                .testTag(if (inWingMode) "wing_waybar" else "waybar")
                .pointerInput(Unit) {
                    var accum = 0f
                    detectHorizontalDragGestures(
                        onDragStart = { accum = 0f },
                        onHorizontalDrag = { _, dragAmount -> accum += dragAmount },
                        onDragEnd = {
                            if (accum <= -64f) {
                                shell.switchWorkspace((shell.activeWorkspaceIndex + 1).coerceAtMost(9))
                            } else if (accum >= 64f) {
                                shell.switchWorkspace((shell.activeWorkspaceIndex - 1).coerceAtLeast(0))
                            }
                            accum = 0f
                        },
                    )
                }
                .combinedClickable(
                    onClick = {},
                    onDoubleClick = { shell.cycleBarBackground() },
                )
                .padding(horizontal = 10.dp),
        ) {
            val wideBar = maxWidth >= 560.dp
            val compactClock = maxWidth < 480.dp
            val ultraNarrow = maxWidth < 360.dp

            // Zone 1 (Left): Exact iPad OmarchyMark (mark.svg) + Workspaces (Standalone 1–9 or Wing [1 2 3] | [4 5] / [4 5])
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .align(Alignment.CenterStart)
                    .fillMaxHeight(),
            ) {
                val markInteraction = remember { MutableInteractionSource() }
                val markPressed by markInteraction.collectIsPressedAsState()
                val markScale by animateFloatAsState(
                    targetValue = if (markPressed) motion.barPress.scaleTo.toFloat() else 1f,
                    animationSpec = StockMotionCompose.barPress(motion),
                    label = "mark-press",
                )
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .width(32.dp)
                        .fillMaxHeight()
                        .graphicsLayer(scaleX = markScale, scaleY = markScale)
                        .testTag("waybar-omarchy-mark")
                        .combinedClickable(
                            interactionSource = markInteraction,
                            indication = null,
                            onClick = { shell.performAction(ShellAction.OpenOmarchyMenu) },
                            onLongClick = { shell.performAction(ShellAction.OpenTerminal) },
                        ),
                ) {
                    OmarchyMark(color = theme.fg)
                }

                if (inWingMode && wingController != null) {
                    val strip = wingController.unifiedWorkspaces
                    val activeOnWing = wingController.activeMonitor == WingMonitor.WING
                    val foldActiveWs = (shell.activeWorkspaceIndex + 1).let { current ->
                        if (current in strip.wingWorkspaces) current else strip.wingWorkspaces.firstOrNull() ?: 4
                    }
                    if (wideBar) {
                        WaybarWingWorkspaceGroup(
                            workspaces = strip.hostWorkspaces,
                            activeWorkspace = if (!activeOnWing) strip.activeWorkspace else strip.hostWorkspaces.firstOrNull() ?: 1,
                            isMonitorActive = !activeOnWing,
                            activeLayoutGlyph = null,
                            shell = shell,
                            theme = theme,
                            legibilityShadow = legibilityShadow,
                            tagPrefix = "wing_ws_host",
                            onSelectWorkspace = { wsNum ->
                                wingController.requestHostWorkspaceSwitch(wsNum)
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
                    val activeLayoutGlyph = when (shell.activeWorkspace.layoutMode) {
                        WmLayoutMode.DWINDLE -> OPadGlyphs.layoutTiling
                        WmLayoutMode.FLOATING -> OPadGlyphs.layoutFloating
                        WmLayoutMode.SCROLLING -> OPadGlyphs.layoutScrolling
                    }
                    WaybarWingWorkspaceGroup(
                        workspaces = strip.wingWorkspaces,
                        activeWorkspace = foldActiveWs,
                        isMonitorActive = activeOnWing,
                        activeLayoutGlyph = activeLayoutGlyph,
                        shell = shell,
                        theme = theme,
                        legibilityShadow = legibilityShadow,
                        tagPrefix = "wing_ws_fold",
                        onSelectWorkspace = { wsNum ->
                            wingController.liveWorkspaceActive = true
                            shell.switchWorkspace(WingWorkspaceMapper.wingWorkspaceToShellIndex(wsNum))
                        },
                    )
                } else {
                    for (slot in slots) {
                        val idx = slot.index.toInt()
                        val wsInteraction = remember(idx) { MutableInteractionSource() }
                        val wsPressed by wsInteraction.collectIsPressedAsState()
                        val wsScale by animateFloatAsState(
                            targetValue = if (wsPressed) motion.barPress.scaleTo.toFloat() else 1f,
                            animationSpec = StockMotionCompose.barPress(motion),
                            label = "ws-press-$idx",
                        )
                        Box(
                            contentAlignment = Alignment.Center,
                            modifier = Modifier
                                .width(26.dp)
                                .fillMaxHeight()
                                .graphicsLayer(scaleX = wsScale, scaleY = wsScale)
                                .testTag("waybar-ws-${idx + 1}")
                                .pointerInput(idx) {
                                    awaitPointerEventScope {
                                        while (true) {
                                            val ev = awaitPointerEvent()
                                            if (ev.type == PointerEventType.Enter) {
                                                shell.onWorkspacePillHoverEnter(idx)
                                            } else if (ev.type == PointerEventType.Exit) {
                                                shell.onWorkspacePillHoverExit()
                                            }
                                        }
                                    }
                                }
                                .combinedClickable(
                                    interactionSource = wsInteraction,
                                    indication = null,
                                    onClick = {
                                        shell.dismissWorkspacePreview()
                                        if (slot.active) {
                                            shell.performAction(ShellAction.CycleLayout(false))
                                        } else {
                                            shell.switchWorkspace(idx)
                                        }
                                    },
                                    onLongClick = { shell.toggleWorkspacePreviewForPill(idx) },
                                ),
                        ) {
                            if (slot.active) {
                                val layoutGlyph = when (slot.layoutMode) {
                                    WmLayoutMode.DWINDLE -> OPadGlyphs.layoutTiling
                                    WmLayoutMode.FLOATING -> OPadGlyphs.layoutFloating
                                    WmLayoutMode.SCROLLING -> OPadGlyphs.layoutScrolling
                                }
                                // Exact 1:1 iPad App/BarControls.swift: crisp bare active layout glyph, ZERO selection box!
                                Box(
                                    contentAlignment = Alignment.Center,
                                    modifier = Modifier
                                        .size(22.dp)
                                        .testTag("waybar-active-layout"),
                                ) {
                                    NerdIcon(
                                        glyph = layoutGlyph,
                                        color = theme.fg,
                                        typeface = shell.assets.nerdTypeface,
                                        boxSize = 22.dp,
                                        inkSize = 13.dp,
                                    )
                                }
                            } else {
                                Text(
                                    text = slot.label,
                                    color = theme.fg.copy(alpha = if (slot.occupied) 0.94f else 0.56f),
                                    fontFamily = shell.fontFamily,
                                    fontSize = 12.sp,
                                    fontWeight = if (slot.occupied) FontWeight.SemiBold else FontWeight.Normal,
                                    style = TextStyle(
                                        platformStyle = PlatformTextStyle(includeFontPadding = false),
                                        lineHeightStyle = LineHeightStyle(
                                            alignment = LineHeightStyle.Alignment.Center,
                                            trim = LineHeightStyle.Trim.Both,
                                        ),
                                        shadow = legibilityShadow,
                                    ),
                                    maxLines = 1,
                                    softWrap = false,
                                )
                            }
                        }
                    }
                }
            }

            // Zone 3 (Center): Omarchy 4.6 Clock -> opens CalendarPopup on tap, alt format on long-press
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .align(Alignment.Center)
                    .fillMaxHeight()
                    .testTag("waybar-clock")
                    .combinedClickable(
                        onClick = { shell.toggleBarPanel(BarPanelKind.CALENDAR) },
                        onLongClick = { clockAlt = !clockAlt },
                    )
                    .padding(horizontal = 10.dp),
            ) {
                Text(
                    text = if (compactClock) compactClockText else nowText,
                    color = if (shell.activeBarPanel == BarPanelKind.CALENDAR) theme.accent else theme.fg,
                    fontFamily = shell.fontFamily,
                    fontSize = 12.sp,
                    fontWeight = FontWeight.Medium,
                    style = TextStyle(
                        platformStyle = PlatformTextStyle(includeFontPadding = false),
                        lineHeightStyle = LineHeightStyle(
                            alignment = LineHeightStyle.Alignment.Center,
                            trim = LineHeightStyle.Trim.Both,
                        ),
                        shadow = legibilityShadow,
                    ),
                    maxLines = 1,
                    softWrap = false,
                )
            }

            // Zone 5 (Right): Identical iPad Omarchy status tray (Wing status icon + Wi-Fi + Audio + Battery)
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(if (compactClock) 2.dp else 4.dp),
                modifier = Modifier
                    .align(Alignment.CenterEnd)
                    .fillMaxHeight()
                    .testTag("waybar-right-status")
                    .padding(end = 2.dp),
            ) {
                if (!compactClock) {
                    for (widget in shell.customWaybarWidgets) {
                        Text(
                            text = widget.text,
                            color = theme.fg,
                            fontFamily = shell.fontFamily,
                            fontSize = 10.sp,
                            maxLines = 1,
                            softWrap = false,
                            modifier = Modifier.padding(horizontal = 4.dp),
                        )
                    }
                }
                if (shell.voiceDictationActive) {
                    Text(
                        text = "● MIC",
                        color = theme.err,
                        fontFamily = shell.fontFamily,
                        fontSize = 10.sp,
                        fontWeight = FontWeight.Bold,
                        maxLines = 1,
                        softWrap = false,
                        modifier = Modifier.padding(end = 4.dp),
                    )
                }

                if (inWingMode && wingController != null) {
                    val activeOnWing = wingController.isConnected && wingController.activeMonitor == WingMonitor.WING
                    val isReconnecting = wingController.reconnecting
                    if (isReconnecting) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(5.dp),
                            modifier = Modifier
                                .testTag("wing_reconnecting_pill")
                                .background(theme.surface.copy(alpha = 0.85f), RoundedCornerShape(999.dp))
                                .border(1.dp, theme.warn.copy(alpha = 0.7f), RoundedCornerShape(999.dp))
                                .clickable {
                                    shell.dismissBarPanel()
                                    showWingPopover = !showWingPopover
                                }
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
                                fontFamily = shell.fontFamily,
                                fontSize = 10.sp,
                                fontWeight = FontWeight.SemiBold,
                                maxLines = 1,
                                softWrap = false,
                            )
                        }
                    }
                    val dotColor = when {
                        isReconnecting -> theme.warn
                        !wingController.isConnected -> theme.err
                        activeOnWing -> theme.accent
                        else -> theme.ok
                    }
                    val iconColor = when {
                        showWingPopover || activeOnWing -> theme.accent
                        isReconnecting -> theme.warn
                        wingController.isConnected -> theme.fg
                        else -> theme.fgMuted
                    }
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .width(28.dp)
                            .fillMaxHeight()
                            .testTag("wing_waybar_status_icon")
                            .clickable {
                                shell.dismissBarPanel()
                                showWingPopover = !showWingPopover
                            },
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
                                .offset(x = (-2).dp, y = 7.dp)
                                .size(6.dp)
                                .background(dotColor, CircleShape),
                        )
                    }
                }

                val wifiGlyph = if (wifiConnected) OPadGlyphs.wifi else OPadGlyphs.wifiOff
                val batteryGlyph = OPadGlyphs.battery(batteryPct, batteryCharging)

                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .width(28.dp)
                        .fillMaxHeight()
                        .testTag("waybar-wifi")
                        .clickable {
                            showWingPopover = false
                            shell.toggleBarPanel(BarPanelKind.NETWORK)
                        },
                ) {
                    NerdIcon(
                        glyph = wifiGlyph,
                        color = when {
                            shell.activeBarPanel == BarPanelKind.NETWORK -> theme.accent
                            wifiConnected -> theme.fg
                            else -> theme.warn
                        },
                        typeface = shell.assets.nerdTypeface,
                        boxSize = 26.dp,
                        inkSize = 14.dp,
                    )
                }
                if (!ultraNarrow) {
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier
                            .width(28.dp)
                            .fillMaxHeight()
                            .testTag("waybar-audio")
                            .clickable {
                                showWingPopover = false
                                shell.toggleBarPanel(BarPanelKind.AUDIO)
                            },
                    ) {
                        NerdIcon(
                            glyph = OPadGlyphs.bar.volumeHigh,
                            color = if (shell.activeBarPanel == BarPanelKind.AUDIO) theme.accent else theme.fg,
                            typeface = shell.assets.nerdTypeface,
                            boxSize = 26.dp,
                            inkSize = 14.dp,
                        )
                    }
                }
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .width(28.dp)
                        .fillMaxHeight()
                        .testTag("waybar-power")
                        .clickable {
                            showWingPopover = false
                            shell.toggleBarPanel(BarPanelKind.POWER)
                        },
                ) {
                    NerdIcon(
                        glyph = batteryGlyph,
                        color = when {
                            shell.activeBarPanel == BarPanelKind.POWER -> theme.accent
                            batteryPct <= 15 && !batteryCharging -> theme.err
                            else -> theme.fg
                        },
                        typeface = shell.assets.nerdTypeface,
                        boxSize = 26.dp,
                        inkSize = 14.dp,
                    )
                }
            }
        }

        if (inWingMode && showWingPopover && wingController != null) {
            WingStatusPopover(
                shell = shell,
                theme = theme,
                controller = wingController,
                onDismiss = { showWingPopover = false },
                modifier = Modifier.padding(top = 6.dp, end = 8.dp),
            )
        }
    }
}

@Composable
private fun WaybarWingWorkspaceGroup(
    workspaces: List<Int>,
    activeWorkspace: Int,
    isMonitorActive: Boolean,
    activeLayoutGlyph: String?,
    shell: ShellState,
    theme: LoadedTheme,
    legibilityShadow: Shadow?,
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
                    if (isSelected && isMonitorActive && activeLayoutGlyph != null) {
                        NerdIcon(
                            glyph = activeLayoutGlyph,
                            color = theme.fg,
                            typeface = shell.assets.nerdTypeface,
                            boxSize = 22.dp,
                            inkSize = 13.dp,
                        )
                    } else if (isSelected && isMonitorActive) {
                        Box(
                            modifier = Modifier
                                .size(10.dp)
                                .background(theme.accent, RoundedCornerShape(2.dp)),
                        )
                    } else {
                        Text(
                            text = wsNum.toString(),
                            color = if (isSelected) theme.fg else if (isMonitorActive) theme.fg.copy(alpha = 0.85f) else theme.fgMuted,
                            fontFamily = shell.fontFamily,
                            fontSize = 12.sp,
                            fontWeight = FontWeight.SemiBold,
                            style = TextStyle(
                                platformStyle = PlatformTextStyle(includeFontPadding = false),
                                lineHeightStyle = LineHeightStyle(
                                    alignment = LineHeightStyle.Alignment.Center,
                                    trim = LineHeightStyle.Trim.Both,
                                ),
                                shadow = legibilityShadow,
                            ),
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
                    .padding(horizontal = 4.dp, vertical = 4.dp)
                    .width((workspaces.size * 24 - 8).coerceAtLeast(18).dp)
                    .height(2.dp)
                    .background(theme.accent),
            )
        }
    }
}

@Composable
fun WorkspaceHoverPreviewPopup(
    workspaceIndex: Int,
    layout: WorkspacePreviewLayout,
    shell: ShellState,
    theme: LoadedTheme,
    modifier: Modifier = Modifier,
) {
    val motion = rememberStockMotion(shell.animationsEnabled)
    val anchorX = (42f + workspaceIndex * 26f).coerceAtLeast(8f)
    val scale = 0.84f
    val cardW = (layout.cardWidth * scale).dp
    val cardH = (layout.cardHeight * scale).dp

    AnimatedVisibility(
        visible = true,
        enter = StockMotionCompose.barPanelEnter(motion),
        exit = StockMotionCompose.barPanelExit(motion),
        modifier = modifier
            .offset(x = anchorX.dp, y = (shell.waybarHeightDp + 4f).dp)
            .testTag("workspace-hover-preview"),
    ) {
        Column(
            modifier = Modifier
                .width(cardW + 12.dp)
                .background(theme.bg.copy(alpha = 0.96f))
                .border(1.dp, theme.fg.copy(alpha = 0.45f))
                .pointerInput(workspaceIndex) {
                    awaitPointerEventScope {
                        while (true) {
                            val ev = awaitPointerEvent()
                            if (ev.type == PointerEventType.Enter) {
                                shell.onPreviewCardHoverEnter()
                            } else if (ev.type == PointerEventType.Exit) {
                                shell.onPreviewCardHoverExit()
                            }
                        }
                    }
                }
                .clickable { shell.switchWorkspace(workspaceIndex) }
                .padding(6.dp),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(bottom = 5.dp),
            ) {
                Text(
                    text = "Workspace ${layout.workspaceId}",
                    color = theme.fg,
                    fontFamily = shell.fontFamily,
                    fontSize = 10.sp,
                    fontWeight = FontWeight.Bold,
                )
                Text(
                    text = layout.layoutMode,
                    color = theme.fgMuted,
                    fontFamily = shell.fontFamily,
                    fontSize = 9.sp,
                )
            }

            val liveSnapshot = shell.snapshotCache.get(workspaceIndex)
            Box(
                modifier = Modifier
                    .width(cardW)
                    .height(cardH)
                    .background(theme.surface)
                    .border(1.dp, if (liveSnapshot != null) theme.accent else theme.muted.copy(alpha = 0.5f)),
            ) {
                if (liveSnapshot != null) {
                    Image(
                        bitmap = liveSnapshot.asImageBitmap(),
                        contentDescription = "Workspace ${layout.workspaceId} live snapshot",
                        contentScale = ContentScale.Crop,
                        modifier = Modifier.matchParentSize(),
                    )
                    Text(
                        text = "LIVE",
                        color = theme.bg,
                        fontFamily = shell.fontFamily,
                        fontSize = 8.sp,
                        fontWeight = FontWeight.Bold,
                        modifier = Modifier
                            .align(Alignment.BottomEnd)
                            .background(theme.accent)
                            .padding(horizontal = 4.dp, vertical = 1.dp),
                    )
                } else for (tile in layout.tiles) {
                    Box(
                        modifier = Modifier
                            .offset(x = (tile.x * scale).dp, y = (tile.y * scale).dp)
                            .width((tile.width * scale).dp)
                            .height((tile.height * scale).dp)
                            .background(if (tile.focused) theme.bg else theme.surface)
                            .border(1.dp, if (tile.focused) theme.accent else theme.muted.copy(alpha = 0.65f))
                            .clickable {
                                shell.switchWorkspace(workspaceIndex, focusingTileId = tile.id)
                            }
                            .padding(horizontal = 4.dp, vertical = 3.dp),
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(3.dp),
                            modifier = Modifier.align(Alignment.CenterStart),
                        ) {
                            NerdIcon(
                                glyph = OPadGlyphs.tileGlyph(tile.kind),
                                color = if (tile.focused) theme.accent else theme.fgMuted,
                                typeface = shell.assets.nerdTypeface,
                                boxSize = 14.dp,
                                inkSize = 9.dp,
                            )
                            Text(
                                text = tile.title,
                                color = if (tile.focused) theme.fg else theme.fgMuted,
                                fontFamily = shell.fontFamily,
                                fontSize = 8.sp,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                }
            }
        }
    }
}

private fun formatClock(alt: Boolean): String {
    val pattern = if (alt) "d MMM Www yyyy" else "EEEE HH:mm"
    return SimpleDateFormat(pattern, Locale.US).format(Date())
}

private fun formatCompactClock(): String = SimpleDateFormat("HH:mm", Locale.US).format(Date())

private fun readBatteryPercent(context: Context): Int {
    val intent = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED)) ?: return 100
    val level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
    val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
    if (level < 0 || scale <= 0) return 100
    return ((level * 100f) / scale).toInt().coerceIn(0, 100)
}

private fun isBatteryCharging(context: Context): Boolean {
    val intent = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED)) ?: return false
    val status = intent.getIntExtra(BatteryManager.EXTRA_STATUS, -1)
    return status == BatteryManager.BATTERY_STATUS_CHARGING || status == BatteryManager.BATTERY_STATUS_FULL
}

private fun isWifiConnected(context: Context): Boolean {
    return runCatching {
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return true
        val net = cm.activeNetwork ?: return false
        val caps = cm.getNetworkCapabilities(net) ?: return false
        caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) ||
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)
    }.getOrDefault(true)
}
