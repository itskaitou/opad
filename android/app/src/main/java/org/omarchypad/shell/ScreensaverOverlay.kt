package org.omarchypad.shell

import android.graphics.Paint
import android.graphics.Typeface
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * Exact Omarchy 4.6 `logo.txt` / `branding/screensaver.txt` verbatim from `Core/ScreensaverModel.swift:13-24`.
 */
val OMARCHY_SCREENSAVER_LOGO: List<String> = listOf(
    "                 ▄▄▄",
    " ▄█████▄    ▄███████████▄    ▄███████   ▄███████   ▄███████   ▄█   █▄    ▄█   █▄",
    "███   ███  ███   ███   ███  ███   ███  ███   ███  ███   ███  ███   ███  ███   ███",
    "███   ███  ███   ███   ███  ███   ███  ███   ███  ███   █▀   ███   ███  ███   ███",
    "███   ███  ███   ███   ███ ▄███▄▄▄███ ▄███▄▄▄██▀  ███       ▄███▄▄▄███▄ ███▄▄▄███",
    "███   ███  ███   ███   ███ ▀███▀▀▀███ ▀███▀▀▀▀    ███      ▀▀███▀▀▀███  ▀▀▀▀▀▀███",
    "███   ███  ███   ███   ███  ███   ███ ██████████  ███   █▄   ███   ███  ▄██   ███",
    "███   ███  ███   ███   ███  ███   ███  ███   ███  ███   ███  ███   ███  ███   ███",
    " ▀█████▀    ▀█   ███   █▀   ███   █▀   ███   ███  ███████▀   ███   █▀    ▀█████▀",
    "                                       ███   █▀",
)

val SCREENSAVER_IDLE_CHOICES: List<Pair<Int, String>> = listOf(
    0 to "Off",
    60 to "1 min",
    150 to "2.5 min",
    300 to "5 min",
    600 to "10 min",
    900 to "15 min",
)

enum class ScreensaverEffect(val durationSec: Double) {
    BEAMS(4.5),
    RAIN(4.2),
    MATRIX(4.5),
    DECRYPT(4.0),
    WAVES(4.0),
    SLIDE(3.5),
    VORTEX(4.0),
    PRINT(4.0);

    companion object {
        fun fromWireName(raw: String?): ScreensaverEffect {
            val clean = raw?.trim()?.lowercase() ?: return BEAMS
            return entries.firstOrNull { it.name.lowercase() == clean } ?: BEAMS
        }
    }
}

private enum class SaverInk(val ansiIndex: Int?) {
    ACCENT(null),
    FOREGROUND(null),
    MUTED(null),
    RED(1),
    GREEN(2),
    YELLOW(3),
    BLUE(4),
    MAGENTA(5),
    CYAN(6),
    BRIGHT_CYAN(14),
}

private data class LogoCell(val col: Int, val row: Int, val ch: Char)

private data class SaverSprite(
    val x: Float,
    val y: Float,
    val ch: Char,
    val ink: SaverInk,
    val level: Int, // 1..8
)

private class SplitMix64(private var state: Long) {
    fun nextLong(): Long {
        state += -7046029254386353131L // 0x9E3779B97F4A7C15
        var z = state
        z = (z xor (z ushr 30)) * -4658895280553007687L
        z = (z xor (z ushr 27)) * -7723592293110705685L
        return z xor (z ushr 31)
    }

    fun unit(): Float = ((nextLong() ushr 40).toFloat()) / (1 shl 24).toFloat()

    companion object {
        fun hash(seed: Long, a: Int, b: Int, c: Int = 0): Float {
            var x = seed xor (a.toLong() * -7046029254386353131L)
            x = x xor (b.toLong() * -4658895280553007687L)
            x = x xor (c.toLong() * -7723592293110705685L)
            x = (x xor (x ushr 30)) * -4658895280553007687L
            x = x xor (x ushr 31)
            return ((x ushr 40).toFloat()) / (1 shl 24).toFloat()
        }
    }
}

private const val HOLD_SECONDS = 3.0
private const val DISSOLVE_SECONDS = 0.6
private val MATRIX_GLYPHS = "01アイウエオカキクケコサシスセソタチツテトナニヌネノ"
private val DECRYPT_GLYPHS = "!@#\$%^&*()-_=+[]{}|;:<>,.?/~0123456789ABCDEF"
private val RAIN_GLYPHS = ".:|!¦"

private class ScreensaverEngine(
    lines: List<String>,
    val seed: Long,
) {
    val logoRows: Int = max(lines.size, 1)
    val logoCols: Int = max(lines.maxOfOrNull { it.length } ?: 1, 1)
    val cells: List<LogoCell> = buildList {
        lines.forEachIndexed { r, line ->
            line.forEachIndexed { c, ch ->
                if (!ch.isWhitespace()) add(LogoCell(c, r, ch))
            }
        }
    }

    private fun bag(bagIndex: Int): List<ScreensaverEffect> {
        val rng = SplitMix64(seed + bagIndex.toLong() * -6884287834966828305L)
        val arr = ScreensaverEffect.entries.toMutableList()
        for (i in arr.lastIndex downTo 1) {
            val j = ((rng.nextLong() ushr 1) % (i + 1)).toInt()
            val tmp = arr[i]
            arr[i] = arr[j]
            arr[j] = tmp
        }
        return arr
    }

    fun effectAt(
        elapsedSec: Double,
        initialEffectOverride: ScreensaverEffect? = null,
    ): Triple<ScreensaverEffect, Double, Int> {
        var t = elapsedSec.coerceAtLeast(0.0)
        var cycle = 0
        if (initialEffectOverride != null) {
            val firstLen = initialEffectOverride.durationSec + HOLD_SECONDS + DISSOLVE_SECONDS
            if (t < firstLen) return Triple(initialEffectOverride, t, 0)
            t -= firstLen
            cycle = 1
        }
        while (true) {
            val eff = bag(cycle / ScreensaverEffect.entries.size)[cycle % ScreensaverEffect.entries.size]
            val len = eff.durationSec + HOLD_SECONDS + DISSOLVE_SECONDS
            if (t < len) return Triple(eff, t, cycle)
            t -= len
            cycle += 1
            if (cycle > 10_000) return Triple(eff, 0.0, cycle)
        }
    }

    fun settledSprites(originX: Int, originY: Int): List<SaverSprite> =
        cells.map { SaverSprite((originX + it.col).toFloat(), (originY + it.row).toFloat(), it.ch, SaverInk.ACCENT, 8) }

    fun frameSprites(
        effect: ScreensaverEffect,
        localTime: Double,
        cycleSeed: Long,
        canvasCols: Int,
        canvasRows: Int,
        originX: Int,
        originY: Int,
    ): List<SaverSprite> {
        val dur = effect.durationSec
        // Hold phase: crisp settled accent logo
        if (localTime >= dur && localTime < dur + HOLD_SECONDS) {
            return settledSprites(originX, originY)
        }
        // Dissolve phase: fade out smoothly into next effect
        if (localTime >= dur + HOLD_SECONDS) {
            val frac = ((localTime - dur - HOLD_SECONDS) / DISSOLVE_SECONDS).coerceIn(0.0, 1.0)
            val lvl = max(1, (8.0 * (1.0 - frac)).toInt())
            return cells.mapNotNull { cell ->
                val h = SplitMix64.hash(cycleSeed, cell.col, cell.row, 99)
                if (h < frac) null
                else SaverSprite((originX + cell.col).toFloat(), (originY + cell.row).toFloat(), cell.ch, SaverInk.ACCENT, lvl)
            }
        }

        val p = (localTime / dur).coerceIn(0.0, 1.0).toFloat()
        val out = ArrayList<SaverSprite>(cells.size + 128)
        val cx = originX + logoCols / 2f
        val cy = originY + logoRows / 2f

        when (effect) {
            ScreensaverEffect.BEAMS -> {
                // Horizontal + vertical beam sweep illuminating logo cells with bright flash -> accent
                val sweep = p * 1.15f
                for (cell in cells) {
                    val diag = (cell.col.toFloat() / max(logoCols, 1) * 0.65f) + (cell.row.toFloat() / max(logoRows, 1) * 0.35f)
                    val dt = sweep - diag
                    if (dt > 0f) {
                        val ink = if (dt < 0.09f) SaverInk.FOREGROUND else SaverInk.ACCENT
                        val lvl = (dt * 18f).toInt().coerceIn(2, 8)
                        out.add(SaverSprite((originX + cell.col).toFloat(), (originY + cell.row).toFloat(), cell.ch, ink, lvl))
                    }
                }
                // Live beam streaks across canvas rows
                for (r in 0 until logoRows) {
                    val headX = (p * 1.25f * canvasCols).toInt()
                    for (tail in 0..5) {
                        val bx = headX - tail
                        if (bx in 0 until canvasCols) {
                            out.add(SaverSprite(bx.toFloat(), (originY + r).toFloat(), '\u2500', SaverInk.CYAN, (8 - tail).coerceAtLeast(1)))
                        }
                    }
                }
            }
            ScreensaverEffect.RAIN -> {
                for (cell in cells) {
                    val delay = SplitMix64.hash(cycleSeed, cell.col, cell.row, 1) * 0.55f
                    val u = ((p - delay) / 0.45f).coerceIn(0f, 1f)
                    if (u > 0f) {
                        val ease = 1f - (1f - u) * (1f - u)
                        val startY = -2f - SplitMix64.hash(cycleSeed, cell.col, cell.row, 2) * 8f
                        val y = startY + ((originY + cell.row) - startY) * ease
                        val ch = if (u < 0.85f) RAIN_GLYPHS[((u * 10).toInt() + cell.col) % RAIN_GLYPHS.length] else cell.ch
                        val ink = if (u < 0.85f) SaverInk.BLUE else SaverInk.ACCENT
                        out.add(SaverSprite((originX + cell.col).toFloat(), y, ch, ink, (2 + (u * 6).toInt()).coerceIn(2, 8)))
                    }
                }
            }
            ScreensaverEffect.MATRIX -> {
                for (cell in cells) {
                    val lockT = 0.25f + SplitMix64.hash(cycleSeed, cell.col, cell.row, 3) * 0.65f
                    if (p >= lockT) {
                        val dt = p - lockT
                        val ink = if (dt < 0.08f) SaverInk.FOREGROUND else SaverInk.ACCENT
                        out.add(SaverSprite((originX + cell.col).toFloat(), (originY + cell.row).toFloat(), cell.ch, ink, 8))
                    } else if (p > lockT - 0.22f) {
                        val gIdx = ((p * 24).toInt() + cell.col * 7 + cell.row * 13).let { abs(it) % MATRIX_GLYPHS.length }
                        out.add(SaverSprite((originX + cell.col).toFloat(), (originY + cell.row).toFloat(), MATRIX_GLYPHS[gIdx], SaverInk.GREEN, 6))
                    }
                }
                // Ambient falling matrix rain streams
                val streamStep = max(2, canvasCols / 28)
                var col = 0
                while (col < canvasCols) {
                    val offset = SplitMix64.hash(cycleSeed, col, 77)
                    val headRow = ((p * 1.4f + offset) * canvasRows).toInt() % (canvasRows + 8)
                    for (t in 0..6) {
                        val r = headRow - t
                        if (r in 0 until canvasRows) {
                            val ch = MATRIX_GLYPHS[abs(col * 3 + r * 5 + (p * 15).toInt()) % MATRIX_GLYPHS.length]
                            out.add(SaverSprite(col.toFloat(), r.toFloat(), ch, if (t == 0) SaverInk.FOREGROUND else SaverInk.GREEN, (8 - t).coerceAtLeast(1)))
                        }
                    }
                    col += streamStep
                }
            }
            ScreensaverEffect.DECRYPT -> {
                for (cell in cells) {
                    val settle = 0.35f + SplitMix64.hash(cycleSeed, cell.col, cell.row, 4) * 0.55f
                    if (p >= settle) {
                        val ink = if (p - settle < 0.08f) SaverInk.FOREGROUND else SaverInk.ACCENT
                        out.add(SaverSprite((originX + cell.col).toFloat(), (originY + cell.row).toFloat(), cell.ch, ink, 8))
                    } else {
                        val gIdx = abs((p * 30).toInt() + cell.col * 11 + cell.row * 17) % DECRYPT_GLYPHS.length
                        out.add(SaverSprite((originX + cell.col).toFloat(), (originY + cell.row).toFloat(), DECRYPT_GLYPHS[gIdx], SaverInk.MUTED, 5))
                    }
                }
            }
            ScreensaverEffect.WAVES -> {
                for (cell in cells) {
                    val colFrac = cell.col.toFloat() / max(logoCols, 1)
                    val u = ((p * 1.35f) - colFrac * 0.35f).coerceIn(0f, 1f)
                    val amp = (1f - u) * 3.5f
                    val dy = sin((colFrac * 4f * PI + p * 8f * PI).toDouble()).toFloat() * amp
                    val ink = if (u < 0.7f) SaverInk.CYAN else SaverInk.ACCENT
                    out.add(SaverSprite((originX + cell.col).toFloat(), (originY + cell.row) + dy, cell.ch, ink, (3 + (u * 5).toInt()).coerceIn(3, 8)))
                }
            }
            ScreensaverEffect.SLIDE -> {
                for (cell in cells) {
                    val fromLeft = cell.row % 2 == 0
                    val rowDelay = (cell.row.toFloat() / max(logoRows, 1)) * 0.30f
                    val u = ((p - rowDelay) / 0.70f).coerceIn(0f, 1f)
                    val ease = 1f - (1f - u) * (1f - u) * (1f - u)
                    val targetX = (originX + cell.col).toFloat()
                    val startX = if (fromLeft) targetX - canvasCols * 0.45f else targetX + canvasCols * 0.45f
                    val x = startX + (targetX - startX) * ease
                    if (u > 0f) {
                        out.add(SaverSprite(x, (originY + cell.row).toFloat(), cell.ch, SaverInk.ACCENT, (2 + (ease * 6).toInt()).coerceIn(2, 8)))
                    }
                }
            }
            ScreensaverEffect.VORTEX -> {
                for (cell in cells) {
                    val tx = (originX + cell.col).toFloat()
                    val ty = (originY + cell.row).toFloat()
                    val dx = tx - cx
                    val dy = ty - cy
                    val dist = sqrt(dx * dx + dy * dy)
                    val angle = kotlin.math.atan2(dy.toDouble(), dx.toDouble())
                    val spin = (1f - p) * (1f - p) * 3.2 * PI
                    val expand = 1f + (1f - p) * 0.85f
                    val x = cx + (cos(angle + spin) * dist * expand).toFloat()
                    val y = cy + (sin(angle + spin) * dist * expand).toFloat()
                    val ink = if (p < 0.7f) SaverInk.MAGENTA else SaverInk.ACCENT
                    out.add(SaverSprite(x, y, cell.ch, ink, (3 + (p * 5).toInt()).coerceIn(3, 8)))
                }
            }
            ScreensaverEffect.PRINT -> {
                val total = max(cells.size, 1)
                val lit = (p * total).toInt().coerceIn(0, total)
                for (i in 0 until lit) {
                    val cell = cells[i]
                    val isHead = i >= lit - 3
                    out.add(
                        SaverSprite(
                            (originX + cell.col).toFloat(),
                            (originY + cell.row).toFloat(),
                            cell.ch,
                            if (isHead) SaverInk.FOREGROUND else SaverInk.ACCENT,
                            8,
                        ),
                    )
                }
            }
        }
        return out
    }
}

/**
 * Exact 1:1 port of iPad `ScreensaverView` (`App/ScreensaverView.swift`, `Core/ScreensaverEffects.swift`):
 * Full-screen `theme.bg`, centered pixel-snapped Omarchy ASCII logo looping through all 8 `tte`-inspired
 * effects driven by active `ThemePalette`. Tap, drag, or any keypress wakes immediately.
 * Reduce Motion / Animations Off shows the settled accent logo still.
 */
@Composable
fun ScreensaverOverlay(
    shell: ShellState,
    theme: LoadedTheme,
    modifier: Modifier = Modifier,
) {
    val motion = remember(shell.animationsEnabled) { StockMotionCompose.spec(shell.animationsEnabled) }
    val animated = !motion.reduceMotion && shell.screensaverStillTimeSec == null
    val syncedSeed = shell.screensaverSyncedSeed
    val syncedEffect = shell.screensaverSyncedEffect
    val syncedStartedAtMs = shell.screensaverSyncedStartedAtMs
    val seed = remember(shell.screensaverStartNanos, syncedSeed) {
        syncedSeed ?: (if (shell.screensaverStartNanos != 0L) shell.screensaverStartNanos else 42L)
    }
    val engine = remember(seed) { ScreensaverEngine(OMARCHY_SCREENSAVER_LOGO, seed) }
    var elapsedSec by remember(shell.screensaverStartNanos, syncedSeed, syncedStartedAtMs, animated) {
        val initialElapsed = if (shell.screensaverStillTimeSec != null) {
            shell.screensaverStillTimeSec!!
        } else if (syncedStartedAtMs > 0L) {
            ((System.currentTimeMillis() - syncedStartedAtMs).coerceIn(0L, 60_000L)) / 1000.0
        } else {
            0.0
        }
        mutableDoubleStateOf(initialElapsed)
    }

    LaunchedEffect(animated, shell.screensaverStartNanos, syncedSeed, syncedStartedAtMs) {
        if (!animated) {
            elapsedSec = shell.screensaverStillTimeSec ?: 0.0
            return@LaunchedEffect
        }
        val baseOffsetSec = if (syncedStartedAtMs > 0L) {
            ((System.currentTimeMillis() - syncedStartedAtMs).coerceIn(0L, 60_000L)) / 1000.0
        } else {
            0.0
        }
        val startNanos = withFrameNanos { it }
        while (true) {
            val now = withFrameNanos { it }
            elapsedSec = baseOffsetSec + (now - startNanos) / 1_000_000_000.0
        }
    }

    val colorTable = remember(theme.id) { buildSaverColorTable(theme) }
    val density = LocalDensity.current

    Box(
        modifier = modifier
            .fillMaxSize()
            .background(theme.bg)
            .testTag("opad-screensaver")
            .clickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = null,
            ) { shell.wakeScreensaver(fromKey = false) }
            .pointerInput(Unit) {
                detectDragGestures { _, _ -> shell.wakeScreensaver(fromKey = false) }
            },
    ) {
        Canvas(modifier = Modifier.fillMaxSize()) {
            val maxUnitPx = with(density) { 14.dp.toPx() }
            val fit = min(
                size.width * 0.82f / engine.logoCols.toFloat(),
                min(size.height * 0.82f / (engine.logoRows * 2f), maxUnitPx),
            )
            val unit = max(1f, floor(fit))
            val cellH = unit * 2f
            val cols = max(floor(size.width / unit).toInt(), engine.logoCols)
            val rows = max(floor(size.height / cellH).toInt(), engine.logoRows)
            val ox = floor((size.width - cols * unit) / 2f)
            val oy = floor((size.height - rows * cellH) / 2f)
            val logoOriginX = (cols - engine.logoCols) / 2
            val logoOriginY = (rows - engine.logoRows) / 2

            val sprites = when {
                motion.reduceMotion -> engine.settledSprites(logoOriginX, logoOriginY)
                shell.screensaverStillEffect != null -> {
                    engine.frameSprites(
                        effect = shell.screensaverStillEffect!!,
                        localTime = shell.screensaverStillTimeSec ?: 2.4,
                        cycleSeed = 42L,
                        canvasCols = cols,
                        canvasRows = rows,
                        originX = logoOriginX,
                        originY = logoOriginY,
                    )
                }
                else -> {
                    val (eff, localT, cycle) = engine.effectAt(elapsedSec, initialEffectOverride = syncedEffect)
                    engine.frameSprites(
                        effect = eff,
                        localTime = localT,
                        cycleSeed = seed xor (cycle.toLong() * -1800456947873691429L),
                        canvasCols = cols,
                        canvasRows = rows,
                        originX = logoOriginX,
                        originY = logoOriginY,
                    )
                }
            }

            val textPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                typeface = shell.assets.nerdTypeface ?: Typeface.MONOSPACE
                textSize = unit / 0.62f
                textAlign = Paint.Align.CENTER
            }
            val fm = textPaint.fontMetrics
            val baselineOffset = cellH / 2f - (fm.ascent + fm.descent) / 2f

            for (sp in sprites) {
                val color = colorTable[sp.ink.ordinal * 9 + sp.level.coerceIn(0, 8)]
                val px = floor(ox + sp.x * unit)
                val py = floor(oy + sp.y * cellH)
                when (sp.ch) {
                    '\u2588' -> drawRect(color = color, topLeft = Offset(px, py), size = Size(unit, cellH))
                    '\u2580' -> drawRect(color = color, topLeft = Offset(px, py), size = Size(unit, unit))
                    '\u2584' -> drawRect(color = color, topLeft = Offset(px, py + unit), size = Size(unit, unit))
                    else -> {
                        drawIntoCanvas { canvas ->
                            textPaint.color = color.toArgb()
                            canvas.nativeCanvas.drawText(
                                sp.ch.toString(),
                                px + unit / 2f,
                                py + baselineOffset,
                                textPaint,
                            )
                        }
                    }
                }
            }
        }
    }
}

private fun buildSaverColorTable(theme: LoadedTheme): List<Color> {
    val bg = theme.bg
    val out = ArrayList<Color>(SaverInk.entries.size * 9)
    for (ink in SaverInk.entries) {
        val base = when (ink) {
            SaverInk.ACCENT -> theme.accent
            SaverInk.FOREGROUND -> theme.fg
            SaverInk.MUTED -> theme.fgMuted
            else -> theme.ansiColor(ink.ansiIndex ?: 7)
        }
        for (level in 0..8) {
            val f = level / 8f
            out.add(
                Color(
                    red = bg.red + (base.red - bg.red) * f,
                    green = bg.green + (base.green - bg.green) * f,
                    blue = bg.blue + (base.blue - bg.blue) * f,
                    alpha = 1f,
                ),
            )
        }
    }
    return out
}
