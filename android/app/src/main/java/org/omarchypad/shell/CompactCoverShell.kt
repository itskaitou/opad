package org.omarchypad.shell

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

object CompactCoverPolicy {
    const val COVER_THRESHOLD_DP = 520f
    fun isCompactCover(widthDp: Float): Boolean = widthDp < COVER_THRESHOLD_DP
}

/**
 * Fold narrow cover-screen single-pane shell (`App/CompactShellView.swift`) when width < 520 dp:
 * compact Omarchy top bar, focused tile or 1-tap Open Terminal launch card, and QuickKeys footer.
 */
@Composable
fun CompactCoverShell(
    shell: ShellState,
    theme: LoadedTheme,
    barHeightDp: Float,
) {
    val focused = shell.placements.firstOrNull { it.focused && !it.minimized }
        ?: shell.placements.firstOrNull { !it.minimized }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .testTag("compact-cover-shell"),
    ) {
        Waybar(
            shell = shell,
            theme = theme,
            barHeightDp = barHeightDp,
            wingController = shell.wingController,
        )

        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .padding(6.dp),
        ) {
            if (focused != null) {
                Box(
                    modifier = Modifier
                        .fillMaxSize()
                        .background(theme.bg.copy(alpha = if (focused.kind == "terminal") 0.86f else 0.96f))
                        .border(2.dp, theme.accent),
                ) {
                    TileContent(placement = focused, shell = shell, theme = theme)
                }
            } else {
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                    modifier = Modifier
                        .background(theme.bg.copy(alpha = 0.90f))
                        .border(2.dp, theme.accent)
                        .padding(20.dp),
                ) {
                    Text(
                        text = "OPad · Cover Screen",
                        color = theme.fg,
                        fontFamily = shell.fontFamily,
                        fontSize = 14.sp,
                        fontWeight = FontWeight.Bold,
                    )
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Box(
                            modifier = Modifier
                                .background(theme.accent)
                                .clickable { shell.openTile("terminal", "Terminal") }
                                .padding(horizontal = 14.dp, vertical = 8.dp),
                        ) {
                            Text(
                                text = "Open Terminal",
                                color = theme.bg,
                                fontFamily = shell.fontFamily,
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Bold,
                            )
                        }
                        Box(
                            modifier = Modifier
                                .background(theme.surface)
                                .border(1.dp, theme.fg.copy(alpha = 0.3f))
                                .clickable { shell.performAction(ShellAction.OpenAppGrid) }
                                .padding(horizontal = 12.dp, vertical = 8.dp),
                        ) {
                            Text(
                                text = "Apps",
                                color = theme.fg,
                                fontFamily = shell.fontFamily,
                                fontSize = 12.sp,
                            )
                        }
                    }
                }
            }
        }

        if (focused?.kind == "terminal") {
            QuickKeysBar(shell = shell, theme = theme, visible = true)
        } else {
            Spacer(Modifier.height(4.dp))
        }
    }
}
