package org.omarchypad.shell

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.zIndex
import uniffi.opad_core.WingArrangement
import uniffi.opad_core.WmCorner
import uniffi.opad_core.WmTilePlacement
import kotlin.math.abs

@Composable
fun WindowStage(
    shell: ShellState,
    theme: LoadedTheme,
    modifier: Modifier = Modifier,
) {
    val motion = rememberStockMotion(shell.animationsEnabled)
    val density = LocalDensity.current

    AnimatedContent(
        targetState = shell.activeWorkspaceIndex,
        transitionSpec = {
            val dir = if (targetState > initialState) 1 else -1
            if (motion.reduceMotion) {
                fadeIn(StockMotionCompose.fadeLayersIn(motion)) togetherWith
                    fadeOut(StockMotionCompose.fadeLayersOut(motion))
            } else {
                slideInHorizontally(
                    animationSpec = StockMotionCompose.workspaceSlide(motion),
                    initialOffsetX = { fullWidth -> dir * fullWidth },
                ) togetherWith slideOutHorizontally(
                    animationSpec = StockMotionCompose.workspaceSlide(motion),
                    targetOffsetX = { fullWidth -> -dir * fullWidth },
                )
            }
        },
        label = "workspace-slide",
        modifier = modifier.fillMaxSize(),
    ) { _ ->
        val visible = shell.placements
            .filter { !it.hidden && !it.minimized }
            .sortedBy { it.zIndex }

        Box(modifier = Modifier.fillMaxSize()) {
            for (placement in visible) {
                val ghost = shell.pointerDragGhost?.takeIf { it.tileId == placement.id }
                val effectiveRect = ghost?.rect ?: placement.rect
                val isGhost = ghost != null
                val borderColor = if (placement.focused || isGhost) theme.accent else theme.muted.copy(alpha = 0.72f)
                val borderWidth = 2.dp
                val titlebarH = if (placement.floatingChrome) 30.dp else 0.dp
                val targetTopY = if (placement.floatingChrome) {
                    (effectiveRect.y - 30.0).coerceAtLeast(0.0).dp
                } else {
                    effectiveRect.y.dp
                }
                val targetTotalH = effectiveRect.h.dp + titlebarH

                val animX by animateDpAsState(
                    targetValue = effectiveRect.x.dp,
                    animationSpec = StockMotionCompose.windows(motion),
                    label = "tile-x-${placement.id}",
                )
                val animY by animateDpAsState(
                    targetValue = targetTopY,
                    animationSpec = StockMotionCompose.windows(motion),
                    label = "tile-y-${placement.id}",
                )
                val animW by animateDpAsState(
                    targetValue = effectiveRect.w.dp,
                    animationSpec = StockMotionCompose.windows(motion),
                    label = "tile-w-${placement.id}",
                )
                val animH by animateDpAsState(
                    targetValue = targetTotalH,
                    animationSpec = StockMotionCompose.windows(motion),
                    label = "tile-h-${placement.id}",
                )
                val drawX = if (isGhost || shell.isPointerDragging) effectiveRect.x.dp else animX
                val drawY = if (isGhost || shell.isPointerDragging) targetTopY else animY
                val drawW = if (isGhost || shell.isPointerDragging) effectiveRect.w.dp else animW
                val drawH = if (isGhost || shell.isPointerDragging) targetTotalH else animH

                Box(
                    modifier = Modifier
                        .zIndex(if (isGhost) 60f else placement.zIndex.toFloat())
                        .offset(x = drawX, y = drawY)
                        .width(drawW)
                        .height(drawH)
                        .alpha(if (isGhost) 0.90f else 1f)
                        .background(theme.bg.copy(alpha = if (placement.kind == "terminal") 0.86f else 0.96f))
                        .border(borderWidth, borderColor)
                        .testTag("tile-${placement.id}")
                        .then(
                            if (placement.kind == "terminal" || isGhost) Modifier
                            else Modifier.clickable { shell.focusTile(placement.id) },
                        ),
                ) {
                    Column(modifier = Modifier.fillMaxSize()) {
                        if (placement.floatingChrome) {
                            FloatingTitlebar(
                                placement = placement,
                                shell = shell,
                                theme = theme,
                                onDragDp = { dxDp, dyDp ->
                                    shell.moveFloating(placement.id, dxDp, dyDp)
                                },
                            )
                        }
                        Box(modifier = Modifier.weight(1f).fillMaxWidth()) {
                            TileContent(placement = placement, shell = shell, theme = theme)
                        }
                    }

                    if (placement.floatingChrome) {
                        FloatingResizeHandles(placement = placement, shell = shell)
                    }
                }
            }

            // Tiled BSP divider drag handles (20 dp hit strips, snap to 0.5 within 12 dp)
            if (!shell.activeWorkspace.fullscreen && !shell.activeWorkspace.monocle && shell.pointerDragGhost == null) {
                for (div in shell.dividers) {
                    val splitX = if (div.isColumns) {
                        (div.bounds.x + div.bounds.w * div.ratio - 10.0).coerceAtLeast(0.0)
                    } else {
                        div.bounds.x
                    }
                    val splitY = if (div.isColumns) {
                        div.bounds.y
                    } else {
                        (div.bounds.y + div.bounds.h * div.ratio - 10.0).coerceAtLeast(0.0)
                    }
                    val handleW = if (div.isColumns) 20.0 else div.bounds.w.coerceAtLeast(20.0)
                    val handleH = if (div.isColumns) div.bounds.h.coerceAtLeast(20.0) else 20.0
                    Box(
                        modifier = Modifier
                            .zIndex(35f)
                            .offset(x = splitX.dp, y = splitY.dp)
                            .width(handleW.dp)
                            .height(handleH.dp)
                            .testTag("divider-${div.splitId}")
                            .pointerInput(div.splitId, div.bounds, div.isColumns) {
                                var startRatio = div.ratio
                                var cumPx = 0f
                                detectDragGestures(
                                    onDragStart = {
                                        startRatio = div.ratio
                                        cumPx = 0f
                                    },
                                    onDrag = { change, dragAmount ->
                                        change.consume()
                                        cumPx += if (div.isColumns) dragAmount.x else dragAmount.y
                                        val deltaDp = with(density) { cumPx.toDp().value }.toDouble()
                                        val span = (if (div.isColumns) div.bounds.w else div.bounds.h).coerceAtLeast(1.0)
                                        var next = (startRatio + deltaDp / span).coerceIn(0.15, 0.85)
                                        val midDeltaDp = abs((next - 0.5) * span)
                                        if (midDeltaDp <= 12.0) next = 0.5
                                        shell.setDividerRatio(div.splitId, next)
                                    },
                                )
                            },
                    )
                }
            }

            // 5-zone Hyprland drop preview overlay
            val drop = shell.tileDropPreview
            if (drop != null) {
                Box(
                    modifier = Modifier
                        .zIndex(55f)
                        .offset(x = drop.previewRect.x.dp, y = drop.previewRect.y.dp)
                        .width(drop.previewRect.w.coerceAtLeast(2.0).dp)
                        .height(drop.previewRect.h.coerceAtLeast(2.0).dp)
                        .background(theme.accent.copy(alpha = 0.14f))
                        .border(2.dp, theme.accent)
                        .testTag("tile-drop-preview"),
                )
            }

            // Shared Wing edge highlight during cross-monitor drag
            if (shell.wingDragEdgeHighlight) {
                val wing = shell.wingController
                val edgeX = if (wing?.arrangement == WingArrangement.WING_ON_LEFT) {
                    (shell.stageArea.x + shell.stageArea.w - 4.0).coerceAtLeast(0.0)
                } else {
                    shell.stageArea.x
                }
                Box(
                    modifier = Modifier
                        .zIndex(56f)
                        .offset(x = edgeX.dp, y = shell.stageArea.y.dp)
                        .width(4.dp)
                        .height(shell.stageArea.h.coerceAtLeast(1.0).dp)
                        .background(theme.accent)
                        .testTag("wing-drag-edge-highlight"),
                )
            }
        }
    }
}

@Composable
private fun androidx.compose.foundation.layout.BoxScope.FloatingResizeHandles(
    placement: WmTilePlacement,
    shell: ShellState,
) {
    val density = LocalDensity.current
    val cornerSize = 18.dp
    val edgeThickness = 8.dp

    @Composable
    fun cornerHandle(alignment: Alignment, corner: WmCorner, horizontalOnly: Boolean = false, verticalOnly: Boolean = false, modifier: Modifier) {
        Box(
            modifier = modifier
                .align(alignment)
                .pointerInput(placement.id, corner, horizontalOnly, verticalOnly) {
                    var cumX = 0.0
                    var cumY = 0.0
                    detectDragGestures(
                        onDragStart = {
                            cumX = 0.0
                            cumY = 0.0
                            shell.focusTile(placement.id)
                            shell.beginCornerResize(placement.id, placement.rect.x, placement.rect.y)
                        },
                        onDragEnd = { shell.endCornerResize() },
                        onDragCancel = { shell.endCornerResize() },
                        onDrag = { change, dragAmount ->
                            change.consume()
                            val dx = if (verticalOnly) 0.0 else with(density) { dragAmount.x.toDp().value }.toDouble()
                            val dy = if (horizontalOnly) 0.0 else with(density) { dragAmount.y.toDp().value }.toDouble()
                            cumX += dx
                            cumY += dy
                            shell.updateCornerResize(placement.id, corner, cumX, cumY)
                        },
                    )
                },
        )
    }

    // 4 edges
    cornerHandle(Alignment.TopCenter, WmCorner.TOP_RIGHT, verticalOnly = true, modifier = Modifier.fillMaxWidth().padding(horizontal = cornerSize).height(edgeThickness))
    cornerHandle(Alignment.BottomCenter, WmCorner.BOTTOM_RIGHT, verticalOnly = true, modifier = Modifier.fillMaxWidth().padding(horizontal = cornerSize).height(edgeThickness))
    cornerHandle(Alignment.CenterStart, WmCorner.BOTTOM_LEFT, horizontalOnly = true, modifier = Modifier.width(edgeThickness).fillMaxSize().padding(vertical = cornerSize))
    cornerHandle(Alignment.CenterEnd, WmCorner.BOTTOM_RIGHT, horizontalOnly = true, modifier = Modifier.width(edgeThickness).fillMaxSize().padding(vertical = cornerSize))

    // 4 corners
    cornerHandle(Alignment.TopStart, WmCorner.TOP_LEFT, modifier = Modifier.size(cornerSize))
    cornerHandle(Alignment.TopEnd, WmCorner.TOP_RIGHT, modifier = Modifier.size(cornerSize))
    cornerHandle(Alignment.BottomStart, WmCorner.BOTTOM_LEFT, modifier = Modifier.size(cornerSize))
    cornerHandle(Alignment.BottomEnd, WmCorner.BOTTOM_RIGHT, modifier = Modifier.size(cornerSize))
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun FloatingTitlebar(
    placement: WmTilePlacement,
    shell: ShellState,
    theme: LoadedTheme,
    onDragDp: (Float, Float) -> Unit,
) {
    val density = LocalDensity.current
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
        modifier = Modifier
            .fillMaxWidth()
            .height(30.dp)
            .background(theme.surface)
            .padding(horizontal = 8.dp),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier
                .weight(1f)
                .combinedClickable(
                    onClick = { shell.focusTile(placement.id) },
                    onDoubleClick = {
                        shell.focusTile(placement.id)
                        shell.performAction(ShellAction.ToggleMaximized)
                    },
                )
                .pointerInput(placement.id) {
                    detectDragGestures { change, dragAmount ->
                        change.consume()
                        val dx = with(density) { dragAmount.x.toDp().value }
                        val dy = with(density) { dragAmount.y.toDp().value }
                        onDragDp(dx, dy)
                    }
                },
        ) {
            NerdIcon(
                glyph = OPadGlyphs.tileGlyph(placement.kind),
                color = if (placement.focused) theme.accent else theme.fgMuted,
                typeface = shell.assets.nerdTypeface,
                boxSize = 18.dp,
                inkSize = 12.dp,
            )
            CenteredMonoText(
                text = placement.title,
                color = theme.fg,
                fontFamily = shell.fontFamily,
                fontSize = 11.sp,
                fontWeight = if (placement.focused) FontWeight.Bold else FontWeight.Normal,
            )
        }

        // Exact 1:1 iPad monochrome right-side titlebar controls (Minimize / Tile / Pop-out-Pin / Close)
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            val iconColor = if (placement.focused) theme.fg.copy(alpha = 0.78f) else theme.fgMuted
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(24.dp)
                    .testTag("titlebar-min-${placement.id}")
                    .clickable {
                        shell.focusTile(placement.id)
                        shell.performAction(ShellAction.MinimizeFocused)
                    },
            ) {
                NerdIcon(glyph = OPadGlyphs.minus, color = iconColor, typeface = shell.assets.nerdTypeface, boxSize = 18.dp, inkSize = 10.dp)
            }
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(24.dp)
                    .testTag("titlebar-tile-${placement.id}")
                    .clickable {
                        shell.focusTile(placement.id)
                        shell.performAction(ShellAction.TogglePopout)
                    },
            ) {
                NerdIcon(glyph = OPadGlyphs.layoutTiling, color = iconColor, typeface = shell.assets.nerdTypeface, boxSize = 18.dp, inkSize = 10.dp)
            }
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(24.dp)
                    .testTag("titlebar-pin-${placement.id}")
                    .clickable {
                        shell.focusTile(placement.id)
                        shell.performAction(ShellAction.TogglePin)
                    },
            ) {
                NerdIcon(glyph = OPadGlyphs.layoutFloating, color = if (placement.pinned) theme.accent else iconColor, typeface = shell.assets.nerdTypeface, boxSize = 18.dp, inkSize = 10.dp)
            }
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(24.dp)
                    .testTag("titlebar-close-${placement.id}")
                    .clickable { shell.closeTile(placement.id) },
            ) {
                NerdIcon(glyph = OPadGlyphs.close, color = iconColor, typeface = shell.assets.nerdTypeface, boxSize = 18.dp, inkSize = 10.dp)
            }
        }
    }
}
