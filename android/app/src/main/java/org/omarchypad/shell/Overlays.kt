package org.omarchypad.shell

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.offset
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Outline
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.zIndex
import androidx.compose.foundation.Image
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
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.text.BasicTextField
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import uniffi.opad_core.BarBackgroundMode
import uniffi.opad_core.BarPositionMode
import uniffi.opad_core.DockBackgroundMode
import uniffi.opad_core.DockPositionMode
import uniffi.opad_core.DockVisibilityMode
import uniffi.opad_core.PluginKind
import uniffi.opad_core.PluginManifest
import uniffi.opad_core.uiOmarchyMenuTree

@Composable
fun ShellModalOverlay(
    shell: ShellState,
    theme: LoadedTheme,
) {
    val motion = rememberStockMotion(shell.animationsEnabled)

    AnimatedContent(
        targetState = shell.activeModal,
        modifier = Modifier.fillMaxSize(),
        transitionSpec = {
            (StockMotionCompose.modalEnter(motion) togetherWith StockMotionCompose.modalExit(motion))
                .using(null)
        },
        label = "shell-modal-overlay",
    ) { modal ->
        when (modal) {
            ShellModal.NONE -> Unit
            ShellModal.APP_GRID -> AppGridOverlay(shell = shell, theme = theme)
            ShellModal.LOCK_SCREEN -> LockScreenOverlay(
                shell = shell,
                theme = theme,
                wallpaper = shell.currentWallpaper,
            )
            ShellModal.SCREENSAVER -> ScreensaverOverlay(shell = shell, theme = theme)
            ShellModal.THEME_SWITCHER -> ThemeSwitcherCarouselOverlay(shell = shell, theme = theme)
            ShellModal.CLIPBOARD -> ClipboardModalOverlay(shell = shell, theme = theme)
            ShellModal.EMOJI_PICKER -> EmojiPickerModalOverlay(shell = shell, theme = theme)
            else -> {
                val topAligned = modal == ShellModal.OMARCHY_MENU || modal == ShellModal.KEYBINDINGS
                val modalTag = when (modal) {
                    ShellModal.OMARCHY_MENU -> "omarchy-menu-overlay"
                    ShellModal.SETTINGS, ShellModal.HOSTS_AND_LINUX -> "settings-overlay"
                    ShellModal.PLUGIN_STORE -> "plugin-store-overlay"
                    ShellModal.KEYBINDINGS -> "keybindings-overlay"
                    else -> "modal-overlay"
                }
                Box(
                    contentAlignment = if (topAligned) Alignment.TopCenter else Alignment.Center,
                    modifier = Modifier
                        .fillMaxSize()
                        .background(theme.bg.copy(alpha = 0.48f))
                        .testTag(modalTag)
                        .clickable { shell.activeModal = ShellModal.NONE },
                ) {
                    Box(
                        modifier = Modifier
                            .clickable(interactionSource = remember { androidx.compose.foundation.interaction.MutableInteractionSource() }, indication = null) {}
                            .padding(
                                top = if (topAligned) 44.dp else 16.dp,
                                start = 16.dp,
                                end = 16.dp,
                                bottom = 16.dp,
                            ),
                    ) {
                        when (modal) {
                            ShellModal.OMARCHY_MENU -> OmarchyMenuModal(shell, theme)
                            ShellModal.SETTINGS, ShellModal.HOSTS_AND_LINUX -> SettingsModal(shell, theme)
                            ShellModal.PLUGIN_STORE -> PluginStoreModal(shell, theme)
                            ShellModal.KEYBINDINGS -> KeybindingsModal(shell, theme)
                            else -> Unit
                        }
                    }
                }
            }
        }
    }
}

private data class MenuNode(
    val id: String,
    val icon: String,
    val title: String,
    val subtitle: String,
    val section: String,
    val children: List<MenuNode> = emptyList(),
    val onClick: (() -> Unit)? = null,
)

/**
 * Exact 1:1 iPad Walker-style Omarchy Menu (~300 dp wide, borderless top `Go…` search,
 * 9 canonical single-line rows from Rust `ui_omarchy_menu_tree`, sharp 0 dp corners, 1 dp border).
 */
@Composable
private fun OmarchyMenuModal(shell: ShellState, theme: LoadedTheme) {
    var query by remember { mutableStateOf("") }
    var activeSectionId by remember { mutableStateOf<String?>(null) }
    var selectedIndex by remember { mutableIntStateOf(0) }

    val sections = remember(shell.leaderMode, shell.workspacePreviewEnabled) {
        fun dispatchAction(key: String) {
            when (key) {
                "apps.grid" -> shell.performAction(ShellAction.OpenAppGrid)
                "apps.terminal" -> shell.performAction(ShellAction.OpenTerminal)
                "apps.browser" -> shell.performAction(ShellAction.OpenBrowser)
                "apps.files" -> shell.performAction(ShellAction.OpenFiles)
                "apps.notes" -> shell.performAction(ShellAction.OpenNotes)
                "apps.pencil" -> shell.openTile("pencil", "Sketch")
                "apps.games" -> shell.performAction(ShellAction.OpenGameVibes)
                "apps.calculator" -> shell.performAction(ShellAction.OpenCalculator)
                "apps.clipboard" -> shell.performAction(ShellAction.OpenClipboard)
                "style.theme" -> shell.activeModal = ShellModal.THEME_SWITCHER
                "style.wallpaper" -> shell.cycleWallpaper()
                "style.barbg" -> shell.cycleBarBackground()
                "style.dockbg" -> shell.cycleDockBackground()
                "style.dockvis" -> shell.cycleDockVisibility()
                "style.appearance" -> shell.openSettings(SettingsTab.APPEARANCE)
                "setup.settings" -> shell.openSettings(SettingsTab.HOSTS)
                "setup.tui" -> shell.openSetupTui()
                "setup.hosts" -> shell.openSettings(SettingsTab.HOSTS)
                "setup.input" -> shell.openSettings(SettingsTab.INPUT)
                "setup.linux" -> shell.openSettings(SettingsTab.LOCAL_LINUX)
                "setup.plugins" -> shell.activeModal = ShellModal.PLUGIN_STORE
                "setup.preview" -> shell.workspacePreviewEnabled = !shell.workspacePreviewEnabled
                "install.store" -> shell.activeModal = ShellModal.PLUGIN_STORE
                "learn.keys" -> shell.activeModal = ShellModal.KEYBINDINGS
                "sys.layout" -> shell.performAction(ShellAction.CycleLayout(false))
                "sys.float" -> shell.performAction(ShellAction.TogglePopout)
                "sys.pin" -> shell.performAction(ShellAction.TogglePin)
                "sys.fullscreen" -> shell.performAction(ShellAction.ToggleFullscreen)
                "sys.lock" -> shell.performAction(ShellAction.OpenLockScreen)
                "trigger.screensaver", "sys.screensaver" -> shell.startScreensaver()
            }
        }
        uiOmarchyMenuTree(shell.leaderMode.glyph).map { sec ->
            MenuNode(
                id = sec.id,
                icon = sec.icon,
                title = sec.label,
                subtitle = sec.description,
                section = "Go",
                children = sec.items.map { item ->
                    MenuNode(
                        id = item.id,
                        icon = item.icon,
                        title = item.label,
                        subtitle = item.description,
                        section = sec.label,
                        onClick = { dispatchAction(item.actionKey) },
                    )
                },
            )
        }
    }

    val activeSection = sections.firstOrNull { it.id == activeSectionId }
    val allLeaves = remember(sections) { sections.flatMap { it.children } }
    val visible = remember(query, activeSectionId, sections) {
        val q = query.trim().lowercase()
        if (q.isNotEmpty()) {
            allLeaves.filter {
                it.title.lowercase().contains(q) ||
                    it.subtitle.lowercase().contains(q) ||
                    it.section.lowercase().contains(q)
            }
        } else {
            activeSection?.children ?: sections
        }
    }

    LaunchedEffect(visible.size, activeSectionId, query) {
        selectedIndex = selectedIndex.coerceIn(0, (visible.size - 1).coerceAtLeast(0))
    }

    fun activate(node: MenuNode) {
        if (node.children.isNotEmpty() && node.onClick == null) {
            activeSectionId = node.id
            selectedIndex = 0
        } else {
            node.onClick?.invoke()
        }
    }

    LaunchedEffect(shell.menuNavSignal) {
        val cmd = shell.menuNavSignal?.second ?: return@LaunchedEffect
        when (cmd) {
            "up" -> if (visible.isNotEmpty()) selectedIndex = (selectedIndex - 1).coerceAtLeast(0)
            "down" -> if (visible.isNotEmpty()) selectedIndex = (selectedIndex + 1).coerceAtMost(visible.lastIndex)
            "enter" -> visible.getOrNull(selectedIndex)?.let { activate(it) }
            "back" -> {
                if (query.isNotEmpty()) {
                    query = ""
                } else if (activeSectionId != null) {
                    activeSectionId = null
                    selectedIndex = 0
                } else {
                    shell.activeModal = ShellModal.NONE
                }
            }
        }
    }

    val placeholder = if (activeSection != null && query.isBlank()) "${activeSection.title}…" else "Go…"

    Column(
        modifier = Modifier
            .width(300.dp)
            .background(theme.bg)
            .border(1.dp, theme.accent.copy(alpha = 0.85f)),
    ) {
        // Borderless Walker-style top search input
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 10.dp),
        ) {
            if (activeSection != null && query.isBlank()) {
                NerdIcon(
                    glyph = OPadGlyphs.chevronLeft,
                    color = theme.fgMuted,
                    typeface = shell.assets.nerdTypeface,
                    boxSize = 14.dp,
                    inkSize = 10.dp,
                    modifier = Modifier.clickable {
                        activeSectionId = null
                        selectedIndex = 0
                    },
                )
            }
            Box(modifier = Modifier.weight(1f)) {
                if (query.isEmpty()) {
                    CenteredMonoText(placeholder, theme.fgMuted, shell.fontFamily, 12.sp)
                }
                BasicTextField(
                    value = query,
                    onValueChange = { query = it },
                    singleLine = true,
                    cursorBrush = SolidColor(theme.accent),
                    textStyle = TextStyle(color = theme.fg, fontFamily = shell.fontFamily, fontSize = 12.sp),
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        }
        Box(modifier = Modifier.fillMaxWidth().height(1.dp).background(theme.muted.copy(alpha = 0.35f)))

        // Single-line compact menu rows
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(vertical = 4.dp),
        ) {
            visible.forEachIndexed { idx, item ->
                val isSelected = idx == selectedIndex
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(34.dp)
                        .background(if (isSelected) theme.surface else Color.Transparent)
                        .testTag("menu-row-${item.id}")
                        .clickable {
                            selectedIndex = idx
                            activate(item)
                        }
                        .padding(horizontal = 12.dp),
                ) {
                    NerdIcon(
                        glyph = item.icon,
                        color = if (isSelected) theme.accent else theme.fg.copy(alpha = 0.88f),
                        typeface = shell.assets.nerdTypeface,
                        boxSize = 16.dp,
                        inkSize = 12.dp,
                    )
                    CenteredMonoText(
                        text = item.title,
                        color = if (isSelected) theme.accent else theme.fg,
                        fontFamily = shell.fontFamily,
                        fontSize = 12.sp,
                        fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Normal,
                        modifier = Modifier.weight(1f),
                    )
                    if (item.children.isNotEmpty() && query.isBlank()) {
                        NerdIcon(
                            glyph = OPadGlyphs.chevronRight,
                            color = theme.fgMuted,
                            typeface = shell.assets.nerdTypeface,
                            boxSize = 14.dp,
                            inkSize = 9.dp,
                        )
                    } else if (query.isNotBlank()) {
                        CenteredMonoText(
                            text = item.section,
                            color = theme.fgMuted,
                            fontFamily = shell.fontFamily,
                            fontSize = 10.sp,
                        )
                    }
                }
            }
        }
    }
}

/**
 * Exact 1:1 port of iPad `SkewedCard` (`App/Pickers.swift:545-559`):
 * Parallelogram clipped with `skew` on top-left and bottom-right.
 */
private class SkewedCardShape(private val skewPx: Float) : Shape {
    override fun createOutline(
        size: Size,
        layoutDirection: LayoutDirection,
        density: Density,
    ): Outline {
        val sk = skewPx.coerceAtMost(size.width * 0.45f)
        val p = Path().apply {
            moveTo(sk, 0f)
            lineTo(size.width, 0f)
            lineTo(size.width - sk, size.height)
            lineTo(0f, size.height)
            close()
        }
        return Outline.Generic(p)
    }
}

/**
 * Exact 1:1 port of iPad `ImagePickerView` (`App/Pickers.swift:603-752`, `Core/PickerModels.swift:79-156`):
 * Full-screen `bg @ 0.5` scrim + compact `"Search themes…"` bar + skewed parallelogram wallpaper carousel
 * (`expanded = 768x475`, `slice = 108x432`, `sliceSpacing = -30`, `skew = 28`, `dimAlpha = 0.42`,
 * `3 dp` accent stroke on selected, `1 dp` `fg @ 0.4` on side slices) + `24 sp semibold` label below.
 */
@Composable
private fun ThemeSwitcherCarouselOverlay(shell: ShellState, theme: LoadedTheme) {
    var query by remember { mutableStateOf("") }
    val filtered = remember(query, shell.themes) {
        val q = query.trim().lowercase()
        if (q.isEmpty()) shell.themes else shell.themes.filter {
            it.name.lowercase().contains(q) || it.slug.lowercase().contains(q)
        }
    }
    var index by remember(filtered) {
        mutableIntStateOf(filtered.indexOfFirst { it.id == theme.id }.coerceAtLeast(0))
    }
    val focused = filtered.getOrNull(index) ?: theme

    fun selectAt(targetIdx: Int) {
        if (filtered.isEmpty()) return
        val wrapped = ((targetIdx % filtered.size) + filtered.size) % filtered.size
        index = wrapped
        shell.selectTheme(filtered[wrapped].id)
    }

    LaunchedEffect(shell.menuNavSignal) {
        val sig = shell.menuNavSignal ?: return@LaunchedEffect
        if (shell.activeModal != ShellModal.THEME_SWITCHER) return@LaunchedEffect
        when (sig.second) {
            "left", "up" -> selectAt(index - 1)
            "right", "down" -> selectAt(index + 1)
            "enter" -> {
                shell.selectTheme(focused.id)
                shell.activeModal = ShellModal.NONE
            }
            "back" -> {
                if (query.isNotEmpty()) query = "" else shell.activeModal = ShellModal.NONE
            }
        }
    }

    BoxWithConstraints(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .fillMaxSize()
            .background(theme.bg.copy(alpha = 0.50f))
            .testTag("theme-switcher-overlay")
            .clickable { shell.activeModal = ShellModal.NONE },
    ) {
        val availW = maxWidth.value
        val availH = maxHeight.value
        val scale = minOf((availW * 0.54f) / 768f, (availH * 0.56f) / 475f, 1f).coerceAtLeast(0.35f)
        val expW = 768f * scale
        val expH = 475f * scale
        val sliceW = 108f * scale
        val sliceH = 432f * scale
        val sliceSpacing = -30f * scale
        val skewDp = 28f * scale
        val step = sliceW + sliceSpacing
        val previewX = (availW - expW) / 2f
        val density = LocalDensity.current
        val skewPx = with(density) { skewDp.dp.toPx() }

        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(16.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            // Top sharp search bar (matches App/Pickers.swift:618-634)
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .width(340.dp)
                    .height(36.dp)
                    .background(theme.bg)
                    .border(2.dp, theme.fg)
                    .clickable(interactionSource = remember { androidx.compose.foundation.interaction.MutableInteractionSource() }, indication = null) {}
                    .padding(horizontal = 10.dp),
            ) {
                NerdIcon(
                    glyph = OPadGlyphs.magnify,
                    color = theme.fgMuted,
                    typeface = shell.assets.nerdTypeface,
                    boxSize = 14.dp,
                    inkSize = 11.dp,
                )
                Box(modifier = Modifier.weight(1f)) {
                    if (query.isEmpty()) {
                        CenteredMonoText("Search themes…", theme.fg.copy(alpha = 0.58f), shell.fontFamily, 13.sp)
                    }
                    BasicTextField(
                        value = query,
                        onValueChange = { query = it; index = 0 },
                        singleLine = true,
                        cursorBrush = SolidColor(theme.accent),
                        textStyle = TextStyle(color = theme.fg, fontFamily = shell.fontFamily, fontSize = 13.sp),
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
                CenteredMonoText(
                    text = "${index + 1}/${filtered.size.coerceAtLeast(1)}",
                    color = theme.fgMuted,
                    fontFamily = shell.fontFamily,
                    fontSize = 10.sp,
                )
            }

            // Skewed parallelogram wallpaper carousel (center expanded + 3 overlapping dimmed slices each side)
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(expH.dp),
            ) {
                val radius = 3
                val cards = (-radius..radius).mapNotNull { rel ->
                    val targetIdx = index + rel
                    if (targetIdx in filtered.indices) Pair(filtered[targetIdx], rel) else null
                }
                for ((item, rel) in cards.sortedByDescending { kotlin.math.abs(it.second) }) {
                    val selected = rel == 0
                    val w = if (selected) expW else sliceW
                    val h = if (selected) expH else sliceH
                    val x = when {
                        selected -> previewX
                        rel < 0 -> previewX + rel * step
                        else -> previewX + expW + sliceSpacing + (rel - 1) * step
                    }
                    val y = (expH - h) / 2f
                    val bmp = remember(item.slug) { shell.assets.loadWallpaper(item.slug) }
                    val shape = remember(skewPx) { SkewedCardShape(skewPx) }

                    Box(
                        modifier = Modifier
                            .zIndex(if (selected) 10f else (5 - kotlin.math.abs(rel)).toFloat())
                            .offset(x = x.dp, y = y.dp)
                            .width(w.dp)
                            .height(h.dp)
                            .clip(shape)
                            .background(item.bg)
                            .border(
                                width = if (selected) 3.dp else 1.dp,
                                color = if (selected) theme.accent else theme.fg.copy(alpha = 0.40f),
                                shape = shape,
                            )
                            .clickable {
                                if (selected) {
                                    shell.selectTheme(item.id)
                                    shell.activeModal = ShellModal.NONE
                                } else {
                                    selectAt(index + rel)
                                }
                            },
                    ) {
                        if (bmp != null) {
                            Image(
                                bitmap = bmp.asImageBitmap(),
                                contentDescription = item.name,
                                contentScale = ContentScale.Crop,
                                modifier = Modifier.fillMaxSize(),
                            )
                        }
                        if (!selected) {
                            Box(
                                modifier = Modifier
                                    .fillMaxSize()
                                    .background(theme.bg.copy(alpha = 0.42f)),
                            )
                        }
                    }
                }
            }

            // Large centered theme name label (`ImagePickerModel.labelSize = 24`)
            Text(
                text = focused.name,
                color = theme.fg,
                fontFamily = shell.fontFamily,
                fontSize = 22.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
            )
        }
    }
}

private enum class StoreTab(val label: String) {
    ALL("All"),
    THEMES("Themes"),
    WIDGETS("Widgets"),
    WEB_APPS("Web Apps"),
    BUILT_IN("Built-in"),
}

/**
 * Exact 1:1 iPad Plugin Store:
 * - Header: title left; `Install from URL` + `Refresh` + `Esc` top-right
 * - Category tab bar + inline `Filter themes, widgets, web apps...` on the SAME row
 * - Subtle charcoal rows with `v1.0.0 · @opad-community` metadata and zero clipping across all 8 plugins
 */
@Composable
private fun PluginStoreModal(shell: ShellState, theme: LoadedTheme) {
    var tab by remember { mutableStateOf(StoreTab.ALL) }
    var query by remember { mutableStateOf("") }
    var showUrlInput by remember { mutableStateOf(false) }
    var customUrl by remember { mutableStateOf("") }

    LaunchedEffect(Unit) {
        shell.refreshRemotePluginCatalog()
    }

    val filtered = remember(tab, query, shell.pluginCatalog) {
        val q = query.trim().lowercase()
        shell.pluginCatalog.filter { p ->
            val tabOk = when (tab) {
                StoreTab.ALL -> true
                StoreTab.THEMES -> p.kind == PluginKind.THEME
                StoreTab.WIDGETS -> p.kind == PluginKind.WIDGET
                StoreTab.WEB_APPS -> p.kind == PluginKind.WEB_APP
                StoreTab.BUILT_IN -> false
            }
            val queryOk = q.isEmpty() ||
                p.name.lowercase().contains(q) ||
                p.summary.lowercase().contains(q) ||
                p.slug.lowercase().contains(q)
            tabOk && queryOk
        }
    }

    Column(
        modifier = Modifier
            .widthIn(min = 380.dp, max = 720.dp)
            .fillMaxWidth()
            .height(520.dp)
            .background(theme.bg)
            .border(1.dp, theme.accent.copy(alpha = 0.85f)),
    ) {
        // Header with Install from URL + Refresh + Esc in top-right
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
            modifier = Modifier
                .fillMaxWidth()
                .background(theme.bg)
                .padding(horizontal = 12.dp, vertical = 9.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                NerdIcon(OPadGlyphs.plugin, theme.accent, shell.assets.nerdTypeface, boxSize = 16.dp, inkSize = 12.dp)
                CenteredMonoText("Plugin Store", theme.fg, shell.fontFamily, 13.sp, fontWeight = FontWeight.Bold)
            }
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                CenteredMonoText(
                    text = "Install from URL",
                    color = if (showUrlInput) theme.bg else theme.fg,
                    fontFamily = shell.fontFamily,
                    fontSize = 10.sp,
                    modifier = Modifier
                        .background(if (showUrlInput) theme.accent else theme.surface)
                        .border(1.dp, theme.muted.copy(alpha = 0.55f))
                        .clickable { showUrlInput = !showUrlInput }
                        .padding(horizontal = 8.dp, vertical = 4.dp),
                )
                CenteredMonoText(
                    text = "Refresh",
                    color = theme.fg,
                    fontFamily = shell.fontFamily,
                    fontSize = 10.sp,
                    modifier = Modifier
                        .background(theme.surface)
                        .border(1.dp, theme.muted.copy(alpha = 0.55f))
                        .clickable { shell.refreshRemotePluginCatalog() }
                        .padding(horizontal = 8.dp, vertical = 4.dp),
                )
                CenteredMonoText(
                    text = "Esc",
                    color = theme.fgMuted,
                    fontFamily = shell.fontFamily,
                    fontSize = 10.sp,
                    modifier = Modifier
                        .border(1.dp, theme.muted.copy(alpha = 0.55f))
                        .clickable { shell.activeModal = ShellModal.NONE }
                        .padding(horizontal = 7.dp, vertical = 4.dp),
                )
            }
        }

        if (showUrlInput) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .background(theme.surface)
                    .padding(horizontal = 12.dp, vertical = 6.dp),
            ) {
                Box(modifier = Modifier.weight(1f)) {
                    if (customUrl.isEmpty()) {
                        CenteredMonoText("Paste raw plugin manifest JSON URL…", theme.fgMuted, shell.fontFamily, 10.sp)
                    }
                    BasicTextField(
                        value = customUrl,
                        onValueChange = { customUrl = it },
                        singleLine = true,
                        cursorBrush = SolidColor(theme.accent),
                        textStyle = TextStyle(color = theme.fg, fontFamily = shell.fontFamily, fontSize = 10.sp),
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
                CenteredMonoText(
                    text = "Install",
                    color = theme.bg,
                    fontFamily = shell.fontFamily,
                    fontSize = 10.sp,
                    fontWeight = FontWeight.Bold,
                    modifier = Modifier
                        .background(theme.accent)
                        .clickable { shell.installPluginFromUrl(customUrl) }
                        .padding(horizontal = 10.dp, vertical = 4.dp),
                )
            }
        }

        // Category tabs + inline Filter input on the SAME row (exact iPad layout)
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp),
            modifier = Modifier
                .fillMaxWidth()
                .background(theme.surface)
                .padding(horizontal = 12.dp, vertical = 6.dp),
        ) {
            for (t in StoreTab.entries) {
                val selected = tab == t
                CenteredMonoText(
                    text = t.label,
                    color = if (selected) theme.bg else theme.fg,
                    fontFamily = shell.fontFamily,
                    fontSize = 10.sp,
                    fontWeight = if (selected) FontWeight.Bold else FontWeight.Normal,
                    modifier = Modifier
                        .background(if (selected) theme.accent else theme.bg)
                        .border(1.dp, if (selected) theme.accent else theme.muted.copy(alpha = 0.5f))
                        .clickable { tab = t }
                        .padding(horizontal = 8.dp, vertical = 4.dp),
                )
            }
            Spacer(Modifier.width(6.dp))
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp),
                modifier = Modifier
                    .weight(1f)
                    .background(theme.bg)
                    .border(1.dp, theme.muted.copy(alpha = 0.45f))
                    .padding(horizontal = 7.dp, vertical = 4.dp),
            ) {
                NerdIcon(OPadGlyphs.magnify, theme.fgMuted, shell.assets.nerdTypeface, boxSize = 12.dp, inkSize = 9.dp)
                Box(modifier = Modifier.weight(1f)) {
                    if (query.isEmpty()) {
                        CenteredMonoText("Filter themes, widgets, web apps…", theme.fgMuted, shell.fontFamily, 10.sp)
                    }
                    BasicTextField(
                        value = query,
                        onValueChange = { query = it },
                        singleLine = true,
                        cursorBrush = SolidColor(theme.accent),
                        textStyle = TextStyle(color = theme.fg, fontFamily = shell.fontFamily, fontSize = 10.sp),
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
            }
        }

        shell.pluginErrorMessage?.let { err ->
            CenteredMonoText(
                text = err,
                color = theme.err,
                fontFamily = shell.fontFamily,
                fontSize = 10.sp,
                modifier = Modifier.padding(horizontal = 12.dp, vertical = 3.dp),
            )
        }

        if (tab == StoreTab.BUILT_IN) {
            Column(
                verticalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier.weight(1f).fillMaxWidth().padding(12.dp),
            ) {
                OmarchyToggleRow("Workspace Hover Preview", shell.workspacePreviewEnabled, shell, theme) {
                    shell.workspacePreviewEnabled = it
                }
                OmarchyToggleRow(":shortcode: Emoji Picker", shell.emojiShortcodesEnabled, shell, theme) {
                    shell.emojiShortcodesEnabled = it
                }
                OmarchyToggleRow("Host Stats", shell.hostStatsEnabled, shell, theme) {
                    shell.hostStatsEnabled = it
                }
                OmarchyToggleRow("Import Host Waybar", shell.waybarImportEnabled, shell, theme) {
                    shell.waybarImportEnabled = it
                }
            }
        } else {
            LazyColumn(
                modifier = Modifier.weight(1f).fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp),
                verticalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                items(filtered, key = { it.slug }) { plugin ->
                    val installed = shell.installedPlugins.contains(plugin.slug)
                    PluginRow(
                        plugin = plugin,
                        installed = installed,
                        shell = shell,
                        theme = theme,
                        onToggle = {
                            if (installed) shell.removePlugin(plugin) else shell.installPlugin(plugin)
                        },
                    )
                }
            }
        }

        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
            modifier = Modifier
                .fillMaxWidth()
                .background(theme.surface)
                .padding(horizontal = 12.dp, vertical = 6.dp),
        ) {
            CenteredMonoText(
                text = "Submit your plugin via PR → github.com/itskaitou/opad",
                color = theme.fgMuted,
                fontFamily = shell.fontFamily,
                fontSize = 10.sp,
            )
            CenteredMonoText(
                text = "${shell.pluginCatalog.size} plugins",
                color = theme.fgMuted,
                fontFamily = shell.fontFamily,
                fontSize = 10.sp,
            )
        }
    }
}

@Composable
private fun PluginRow(
    plugin: PluginManifest,
    installed: Boolean,
    shell: ShellState,
    theme: LoadedTheme,
    onToggle: () -> Unit,
) {
    val kindLabel = when (plugin.kind) {
        PluginKind.THEME -> "Theme"
        PluginKind.WIDGET -> "Widget"
        PluginKind.WEB_APP -> "Web App"
    }
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        modifier = Modifier
            .fillMaxWidth()
            .background(theme.surface)
            .border(1.dp, theme.muted.copy(alpha = 0.35f))
            .padding(horizontal = 10.dp, vertical = 6.dp),
    ) {
        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                CenteredMonoText(plugin.name, theme.fg, shell.fontFamily, 11.sp, fontWeight = FontWeight.Bold)
                CenteredMonoText(
                    text = kindLabel,
                    color = theme.accent,
                    fontFamily = shell.fontFamily,
                    fontSize = 9.sp,
                    modifier = Modifier
                        .border(1.dp, theme.accent.copy(alpha = 0.55f))
                        .padding(horizontal = 4.dp, vertical = 1.dp),
                )
                CenteredMonoText(
                    text = "v${plugin.version} · @${plugin.author}",
                    color = theme.fgMuted,
                    fontFamily = shell.fontFamily,
                    fontSize = 9.sp,
                )
            }
            CenteredMonoText(
                text = plugin.summary,
                color = theme.fgMuted,
                fontFamily = shell.fontFamily,
                fontSize = 10.sp,
            )
        }
        CenteredMonoText(
            text = if (installed) "Remove" else "Install",
            color = if (installed) theme.err else theme.bg,
            fontFamily = shell.fontFamily,
            fontSize = 10.sp,
            fontWeight = FontWeight.Bold,
            modifier = Modifier
                .background(if (installed) theme.bg else theme.accent)
                .border(1.dp, if (installed) theme.err else theme.accent)
                .clickable { onToggle() }
                .padding(horizontal = 9.dp, vertical = 4.dp),
        )
    }
}

/**
 * Exact 1:1 iPad Walker-style Keybindings Sheet (`Super + K`):
 * - Top `Keybindings...` search input
 * - Chords on the LEFT (`⌥+1–9`, `⌥+T`, `⌥+O`, `⌥+J / ⌥+\`, `⌥+← ↓ ↑ →`), `→ Description` on the RIGHT
 * - Dark charcoal `theme.bg` surface with subtle `theme.surface` active-row highlight
 */
@Composable
private fun KeybindingsModal(shell: ShellState, theme: LoadedTheme) {
    var query by remember { mutableStateOf("") }
    var selectedIdx by remember { mutableIntStateOf(0) }
    val all = remember(shell.leaderMode) { HardwareKeyRouter.catalog(shell.leaderMode) }
    val filtered = remember(query, all) {
        val q = query.trim().lowercase()
        if (q.isEmpty()) all else all.filter {
            it.label.lowercase().contains(q) ||
                it.shortcut.lowercase().contains(q) ||
                it.category.lowercase().contains(q)
        }
    }

    Column(
        modifier = Modifier
            .widthIn(min = 380.dp, max = 560.dp)
            .fillMaxWidth()
            .height(480.dp)
            .testTag("keybindings-overlay")
            .background(theme.bg)
            .border(1.dp, theme.accent.copy(alpha = 0.85f)),
    ) {
        // Walker-style top search input
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 10.dp),
        ) {
            Box(modifier = Modifier.weight(1f)) {
                if (query.isEmpty()) {
                    CenteredMonoText("Keybindings…", theme.fgMuted, shell.fontFamily, 12.sp)
                }
                BasicTextField(
                    value = query,
                    onValueChange = { query = it; selectedIdx = 0 },
                    singleLine = true,
                    cursorBrush = SolidColor(theme.accent),
                    textStyle = TextStyle(color = theme.fg, fontFamily = shell.fontFamily, fontSize = 12.sp),
                    modifier = Modifier.fillMaxWidth(),
                )
            }
            CenteredMonoText(
                text = "Esc",
                color = theme.fgMuted,
                fontFamily = shell.fontFamily,
                fontSize = 10.sp,
                modifier = Modifier
                    .border(1.dp, theme.muted.copy(alpha = 0.45f))
                    .clickable { shell.activeModal = ShellModal.NONE }
                    .padding(horizontal = 6.dp, vertical = 2.dp),
            )
        }
        Box(modifier = Modifier.fillMaxWidth().height(1.dp).background(theme.muted.copy(alpha = 0.35f)))

        LazyColumn(
            modifier = Modifier.weight(1f).fillMaxWidth().padding(vertical = 4.dp),
        ) {
            itemsIndexed(filtered) { idx, kb ->
                val active = idx == selectedIdx
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(30.dp)
                        .background(if (active) theme.surface else Color.Transparent)
                        .clickable { selectedIdx = idx }
                        .padding(horizontal = 14.dp),
                ) {
                    CenteredMonoText(
                        text = kb.shortcut,
                        color = if (active) theme.accent else theme.fg,
                        fontFamily = shell.fontFamily,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.SemiBold,
                        modifier = Modifier.width(142.dp),
                    )
                    CenteredMonoText(
                        text = "→ ${kb.label}",
                        color = if (active) theme.fg else theme.fgMuted,
                        fontFamily = shell.fontFamily,
                        fontSize = 11.sp,
                        modifier = Modifier.weight(1f),
                    )
                }
            }
        }
    }
}

/**
 * Exact 1:1 Omarchy 4.6 notification stack (`App/NotificationStackView.swift`, `notifications/Service.qml:469-474`):
 * Drops `24 dp` in over `250 ms` (`StockMotionCompose.notificationIn`) and rises `24 dp` out over `200 ms`
 * (`StockMotionCompose.notificationOut`). Sharp `0 dp` card with `2 dp` accent border.
 */
@Composable
fun NotificationsDeck(
    shell: ShellState,
    theme: LoadedTheme,
    modifier: Modifier = Modifier,
) {
    val motion = rememberStockMotion(shell.animationsEnabled)
    val density = LocalDensity.current

    Column(
        verticalArrangement = Arrangement.spacedBy(6.dp),
        horizontalAlignment = Alignment.End,
        modifier = modifier
            .padding(top = (shell.waybarHeightDp + 8f).dp, end = 12.dp)
            .width(292.dp),
    ) {
        for (note in shell.notifications) {
            AnimatedVisibility(
                visible = true,
                enter = StockMotionCompose.notificationEnter(motion, density),
                exit = StockMotionCompose.notificationExit(motion, density),
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .background(theme.bg)
                        .border(2.dp, theme.accent)
                        .testTag("notification-card-${note.id}")
                        .clickable { shell.handleNotificationTap(note) }
                        .padding(horizontal = 12.dp, vertical = 9.dp),
                ) {
                    NerdIcon(
                        glyph = note.glyph,
                        color = theme.accent,
                        typeface = shell.assets.nerdTypeface,
                        boxSize = 18.dp,
                        inkSize = 13.dp,
                    )
                    Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(
                            text = note.title,
                            color = theme.fg,
                            fontSize = 13.sp,
                            fontWeight = FontWeight.Bold,
                            maxLines = 2,
                        )
                        if (!note.detail.isNullOrBlank()) {
                            Text(
                                text = note.detail,
                                color = theme.fgMuted,
                                fontSize = 11.sp,
                                maxLines = 3,
                            )
                        }
                    }
                }
            }
        }
    }
}

/**
 * Exact 1:1 iPad Settings Panel (`Super + ,` or Menu -> Setup -> Settings):
 * Single-column scrollable Omarchy panel with uppercase section headers, sharp Omarchy
 * square-thumb toggles, full-width flush segmented bars, and Zero-Form Agent Pairing.
 */
@Composable
private fun SettingsModal(shell: ShellState, theme: LoadedTheme) {
    val listState = rememberLazyListState()
    LaunchedEffect(shell.settingsScrollIndex) {
        listState.scrollToItem(shell.settingsScrollIndex.coerceIn(0, 3))
    }

    Column(
        modifier = Modifier
            .widthIn(min = 380.dp, max = 660.dp)
            .fillMaxWidth()
            .height(540.dp)
            .background(theme.bg)
            .border(1.dp, theme.accent.copy(alpha = 0.85f)),
    ) {
        LazyColumn(
            state = listState,
            modifier = Modifier.weight(1f).fillMaxWidth().padding(horizontal = 18.dp, vertical = 14.dp),
            verticalArrangement = Arrangement.spacedBy(18.dp),
        ) {
            // Item 0: SETUP (matches iPad top section)
            item(key = "setup") {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    SettingsSectionHeading("SETUP", shell, theme)
                    for ((label, status) in listOf(
                        "Welcome and theme" to theme.name,
                        "Hardware keyboard" to "${shell.leaderMode.glyph} ${shell.leaderMode.label}",
                        "SSH host & agent" to (SshHostsBridge.resolveDefaultTarget(shell.savedHosts)?.name ?: "Not paired"),
                        "Local Arch Linux" to if (shell.proot.isArchRootfsInstalled()) "Installed" else "Optional",
                    )) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween,
                            modifier = Modifier.fillMaxWidth().padding(vertical = 2.dp),
                        ) {
                            CenteredMonoText(label, theme.fg, shell.fontFamily, 11.sp)
                            CenteredMonoText(status, theme.fgMuted, shell.fontFamily, 11.sp)
                        }
                    }
                    Spacer(Modifier.height(4.dp))
                    CenteredMonoText(
                        text = "Run setup again",
                        color = theme.fg,
                        fontFamily = shell.fontFamily,
                        fontSize = 11.sp,
                        modifier = Modifier
                            .border(1.dp, theme.fg.copy(alpha = 0.7f))
                            .clickable { shell.performAction(ShellAction.OpenTerminal) }
                            .padding(horizontal = 10.dp, vertical = 5.dp),
                    )
                }
            }

            // Item 1: APPEARANCE (Kanagawa swatches + sharp square-thumb toggles + full-width flush segmented bars)
            item(key = "appearance") {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Box(modifier = Modifier.fillMaxWidth().height(1.dp).background(theme.muted.copy(alpha = 0.35f)))
                    SettingsSectionHeading("APPEARANCE", shell, theme)

                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable { shell.activeModal = ShellModal.THEME_SWITCHER }
                            .padding(vertical = 2.dp),
                    ) {
                        CenteredMonoText(theme.name, theme.fg, shell.fontFamily, 12.sp)
                        Row(horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                            for (slot in listOf(0, 4, 6, 2, 3, 1, 5)) {
                                Box(
                                    modifier = Modifier
                                        .size(11.dp)
                                        .background(theme.ansiColor(slot))
                                        .border(1.dp, theme.muted.copy(alpha = 0.5f)),
                                )
                            }
                        }
                    }

                    OmarchyToggleRow("Animations", shell.animationsEnabled, shell, theme) {
                        shell.animationsEnabled = it
                    }
                    OmarchyToggleRow("Show tile headers", shell.showTileHeaders, shell, theme) {
                        shell.showTileHeaders = it
                    }
                    OmarchyToggleRow("Workspace hover preview", shell.workspacePreviewEnabled, shell, theme) {
                        shell.workspacePreviewEnabled = it
                    }

                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        CenteredMonoText(
                            text = "Cycle wallpaper",
                            color = theme.fg,
                            fontFamily = shell.fontFamily,
                            fontSize = 11.sp,
                            modifier = Modifier
                                .border(1.dp, theme.fg.copy(alpha = 0.7f))
                                .testTag("settings-cycle-wallpaper")
                                .clickable { shell.cycleWallpaper() }
                                .padding(horizontal = 10.dp, vertical = 5.dp),
                        )
                        CenteredMonoText(
                            text = "Start screensaver",
                            color = theme.fg,
                            fontFamily = shell.fontFamily,
                            fontSize = 11.sp,
                            modifier = Modifier
                                .border(1.dp, theme.fg.copy(alpha = 0.7f))
                                .testTag("settings-start-screensaver")
                                .clickable { shell.startScreensaver() }
                                .padding(horizontal = 10.dp, vertical = 5.dp),
                        )
                    }

                    FlushSegmentedBar(
                        label = "Idle screensaver",
                        options = SCREENSAVER_IDLE_CHOICES,
                        selected = shell.screensaverIdleSeconds,
                        shell = shell,
                        theme = theme,
                        onSelect = { shell.updateScreensaverIdleSeconds(it) },
                    )

                    FlushSegmentedBar(
                        label = "Waybar background",
                        options = listOf(
                            BarBackgroundMode.NONE to "None",
                            BarBackgroundMode.GLASSY to "Glassy",
                            BarBackgroundMode.OPAQUE to "Opaque",
                        ),
                        selected = shell.barBackground,
                        shell = shell,
                        theme = theme,
                        onSelect = { shell.updateBarBackground(it) },
                    )
                    FlushSegmentedBar(
                        label = "Waybar position",
                        options = listOf(
                            BarPositionMode.TOP to "Top",
                            BarPositionMode.BOTTOM to "Bottom",
                        ),
                        selected = shell.barPosition,
                        shell = shell,
                        theme = theme,
                        onSelect = { shell.updateBarPosition(it) },
                    )
                    FlushSegmentedBar(
                        label = "Dock position",
                        options = listOf(
                            DockPositionMode.BOTTOM to "Bottom",
                            DockPositionMode.LEFT to "Left",
                            DockPositionMode.RIGHT to "Right",
                        ),
                        selected = shell.dockPosition,
                        shell = shell,
                        theme = theme,
                        onSelect = { shell.updateDockPosition(it) },
                    )
                    FlushSegmentedBar(
                        label = "Dock visibility",
                        options = listOf(
                            DockVisibilityMode.FIRST_APP to "First App",
                            DockVisibilityMode.ALWAYS to "Always",
                            DockVisibilityMode.HIDDEN to "Hidden",
                            DockVisibilityMode.OFF to "Off",
                        ),
                        selected = shell.dockVisibility,
                        shell = shell,
                        theme = theme,
                        onSelect = { shell.updateDockVisibility(it) },
                    )
                    FlushSegmentedBar(
                        label = "Dock background",
                        options = listOf(
                            DockBackgroundMode.AUTO to "Auto",
                            DockBackgroundMode.GLASSY to "Glassy",
                            DockBackgroundMode.NONE to "None",
                        ),
                        selected = shell.dockBackground,
                        shell = shell,
                        theme = theme,
                        onSelect = { shell.updateDockBackground(it) },
                    )
                }
            }

            // Item 2: KEYBOARD AND TERMINAL (full-width flush Super key bar + square-thumb toggles)
            item(key = "input") {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Box(modifier = Modifier.fillMaxWidth().height(1.dp).background(theme.muted.copy(alpha = 0.35f)))
                    SettingsSectionHeading("KEYBOARD AND TERMINAL", shell, theme)

                    FlushSegmentedBar(
                        label = "Super key",
                        options = listOf(
                            LeaderKeyMode.ALT to "Option",
                            LeaderKeyMode.RIGHT_ALT to "Right Option",
                            LeaderKeyMode.META to "Meta",
                        ),
                        selected = shell.leaderMode,
                        shell = shell,
                        theme = theme,
                        onSelect = { shell.updateLeaderMode(it) },
                    )
                    OmarchyToggleRow("Backtick (`) as Escape (Option+` for literal `)", shell.graveAsEscape, shell, theme) {
                        shell.updateGraveAsEscape(it)
                    }
                    OmarchyToggleRow("Notes autocorrect (off keeps markdown clean)", shell.notesAutocorrect, shell, theme) {
                        shell.updateNotesAutocorrect(it)
                    }
                    OmarchyToggleRow("Biometric lock screen", shell.biometricLockEnabled, shell, theme) {
                        shell.updateBiometricLock(it)
                    }
                }
            }

            // Item 3: HOSTS & LOCAL ARCH LINUX (Zero-Form Agent Pairing + Saved Hosts + Local Arch proot)
            item(key = "hosts_linux") {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Box(modifier = Modifier.fillMaxWidth().height(1.dp).background(theme.muted.copy(alpha = 0.35f)))
                    SettingsSectionHeading("HOSTS & AGENT PAIRING", shell, theme)

                    Column(
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .background(theme.surface)
                            .border(1.dp, theme.muted.copy(alpha = 0.45f))
                            .padding(12.dp),
                    ) {
                        CenteredMonoText(
                            text = "Zero-Form Agent Pairing",
                            color = theme.fg,
                            fontFamily = shell.fontFamily,
                            fontSize = 11.sp,
                            fontWeight = FontWeight.Bold,
                        )
                        val pairSess = shell.pairingSession
                        val pendingPair = shell.pendingPairedHost
                        if (pairSess == null) {
                            CenteredMonoText(
                                text = "Start the ephemeral :8492 pairing listener or run `/setup` in Terminal to pair any Mac/Linux box with zero forms.",
                                color = theme.fgMuted,
                                fontFamily = shell.fontFamily,
                                fontSize = 10.sp,
                                maxLines = 3,
                            )
                            Box(
                                modifier = Modifier
                                    .background(theme.accent)
                                    .testTag("start-pairing-btn")
                                    .clickable { shell.startPairingServer() }
                                    .padding(horizontal = 10.dp, vertical = 5.dp),
                            ) {
                                CenteredMonoText("Start Zero-Form Pairing (:8492)", theme.bg, shell.fontFamily, 10.sp, fontWeight = FontWeight.Bold)
                            }
                        } else {
                            CenteredMonoText(
                                text = "LISTENING on ${pairSess.displayIp}:${pairSess.listenPort}  ·  Code ${pairSess.code}",
                                color = theme.ok,
                                fontFamily = shell.fontFamily,
                                fontSize = 10.sp,
                                fontWeight = FontWeight.Bold,
                            )
                            CenteredMonoText(
                                text = pairSess.curlCommand,
                                color = theme.fg,
                                fontFamily = shell.fontFamily,
                                fontSize = 9.sp,
                                maxLines = 2,
                            )
                            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                Box(
                                    modifier = Modifier
                                        .background(theme.accent)
                                        .clickable { shell.copyTextToClipboard(pairSess.curlCommand, source = "Pairing") }
                                        .padding(horizontal = 8.dp, vertical = 4.dp),
                                ) {
                                    CenteredMonoText("Copy Command", theme.bg, shell.fontFamily, 10.sp, fontWeight = FontWeight.Bold)
                                }
                                Box(
                                    modifier = Modifier
                                        .background(theme.bg)
                                        .border(1.dp, theme.fg.copy(alpha = 0.25f))
                                        .clickable { shell.stopPairingServer() }
                                        .padding(horizontal = 8.dp, vertical = 4.dp),
                                ) {
                                    CenteredMonoText("Stop", theme.fgMuted, shell.fontFamily, 10.sp)
                                }
                            }
                        }
                        if (pendingPair != null) {
                            val reqHost = pendingPair.first
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.SpaceBetween,
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .background(theme.bg)
                                    .border(1.dp, theme.accent)
                                    .padding(horizontal = 10.dp, vertical = 6.dp),
                            ) {
                                CenteredMonoText("Pair ${reqHost.name} (${reqHost.username}@${reqHost.hostname})?", theme.fg, shell.fontFamily, 10.sp)
                                CenteredMonoText(
                                    text = "Accept",
                                    color = theme.bg,
                                    fontFamily = shell.fontFamily,
                                    fontSize = 10.sp,
                                    fontWeight = FontWeight.Bold,
                                    modifier = Modifier
                                        .background(theme.ok)
                                        .clickable { shell.acceptPendingPairedHost() }
                                        .padding(horizontal = 8.dp, vertical = 3.dp),
                                )
                            }
                        }
                        if (shell.savedHosts.isNotEmpty()) {
                            Spacer(Modifier.height(4.dp))
                            val normalizedById = remember(shell.savedHosts) {
                                SshHostsBridge.normalizeHosts(shell.savedHosts).associateBy { it.id }
                            }
                            for (host in shell.savedHosts) {
                                val normalized = normalizedById[host.id]
                                val isDefault = normalized?.isDefault ?: host.isDefault
                                val aliasLabel = normalized?.primaryAlias?.let { " · $it" } ?: ""
                                Row(
                                    verticalAlignment = Alignment.CenterVertically,
                                    horizontalArrangement = Arrangement.SpaceBetween,
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .background(theme.bg)
                                        .border(1.dp, if (isDefault) theme.accent.copy(alpha = 0.7f) else theme.muted.copy(alpha = 0.4f))
                                        .padding(horizontal = 10.dp, vertical = 6.dp),
                                ) {
                                    Row(
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                                        modifier = Modifier.weight(1f),
                                    ) {
                                        CenteredMonoText(
                                            text = if (isDefault) "★" else "☆",
                                            color = if (isDefault) theme.accent else theme.fgMuted,
                                            fontFamily = shell.fontFamily,
                                            fontSize = 12.sp,
                                            fontWeight = FontWeight.Bold,
                                            modifier = Modifier
                                                .testTag("ssh-default-star-${host.id}")
                                                .clickable { shell.setDefaultSshHost(host.id) }
                                                .padding(horizontal = 4.dp, vertical = 2.dp),
                                        )
                                        CenteredMonoText(
                                            text = "${host.name}$aliasLabel (${host.id})",
                                            color = theme.fg,
                                            fontFamily = shell.fontFamily,
                                            fontSize = 10.sp,
                                            maxLines = 1,
                                        )
                                    }
                                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                        CenteredMonoText(
                                            text = "Sync",
                                            color = theme.fg,
                                            fontFamily = shell.fontFamily,
                                            fontSize = 10.sp,
                                            modifier = Modifier
                                                .border(1.dp, theme.fg.copy(alpha = 0.3f))
                                                .clickable { shell.syncOmarchyFromHost(host) }
                                                .padding(horizontal = 6.dp, vertical = 3.dp),
                                        )
                                        CenteredMonoText(
                                            text = "Connect",
                                            color = theme.bg,
                                            fontFamily = shell.fontFamily,
                                            fontSize = 10.sp,
                                            fontWeight = FontWeight.Bold,
                                            modifier = Modifier
                                                .background(theme.accent)
                                                .clickable { shell.openTile("terminal", "SSH · ${host.name}", host.id) }
                                                .padding(horizontal = 8.dp, vertical = 3.dp),
                                        )
                                    }
                                }
                            }
                        }

                        Spacer(Modifier.height(6.dp))
                        var remoteCmdDraft by remember(shell.remoteCommands) {
                            mutableStateOf(shell.remoteCommands.joinToString(", "))
                        }
                        Column(
                            verticalArrangement = Arrangement.spacedBy(4.dp),
                            modifier = Modifier
                                .fillMaxWidth()
                                .background(theme.bg)
                                .border(1.dp, theme.muted.copy(alpha = 0.4f))
                                .padding(horizontal = 10.dp, vertical = 8.dp),
                        ) {
                            CenteredMonoText(
                                text = "Quick Remote Commands (e.g. tmux, btop)",
                                color = theme.fg,
                                fontFamily = shell.fontFamily,
                                fontSize = 10.sp,
                                fontWeight = FontWeight.Bold,
                            )
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                modifier = Modifier.fillMaxWidth(),
                            ) {
                                Box(
                                    modifier = Modifier
                                        .weight(1f)
                                        .background(theme.surface)
                                        .border(1.dp, theme.muted.copy(alpha = 0.45f))
                                        .padding(horizontal = 8.dp, vertical = 5.dp),
                                ) {
                                    if (remoteCmdDraft.isEmpty()) {
                                        CenteredMonoText(
                                            text = "tmux, btop",
                                            color = theme.fgMuted.copy(alpha = 0.6f),
                                            fontFamily = shell.fontFamily,
                                            fontSize = 10.sp,
                                        )
                                    }
                                    BasicTextField(
                                        value = remoteCmdDraft,
                                        onValueChange = { remoteCmdDraft = it },
                                        singleLine = true,
                                        cursorBrush = SolidColor(theme.accent),
                                        textStyle = TextStyle(
                                            color = theme.fg,
                                            fontFamily = shell.fontFamily,
                                            fontSize = 10.sp,
                                        ),
                                        modifier = Modifier
                                            .fillMaxWidth()
                                            .testTag("settings-remote-commands-input"),
                                    )
                                }
                                CenteredMonoText(
                                    text = "Save",
                                    color = theme.bg,
                                    fontFamily = shell.fontFamily,
                                    fontSize = 10.sp,
                                    fontWeight = FontWeight.Bold,
                                    modifier = Modifier
                                        .background(theme.accent)
                                        .testTag("settings-remote-commands-save")
                                        .clickable {
                                            shell.updateRemoteCommands(SshHostsBridge.parseRemoteCommandsCsv(remoteCmdDraft))
                                        }
                                        .padding(horizontal = 8.dp, vertical = 5.dp),
                                )
                            }
                            CenteredMonoText(
                                text = "Bare commands route to the ★ default host (or `<cmd> <alias>`). Also reads ~/.config/opad/remote-commands.",
                                color = theme.fgMuted,
                                fontFamily = shell.fontFamily,
                                fontSize = 9.sp,
                                maxLines = 2,
                            )
                        }
                    }

                    SettingsSectionHeading("TAILSCALE & CONTROL API", shell, theme)
                    val netAddrs = remember { AgentPairingProtocol.detectLocalAddresses() }
                    Column(
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .background(theme.surface)
                            .border(1.dp, theme.muted.copy(alpha = 0.45f))
                            .testTag("settings-tailscale-card")
                            .padding(10.dp),
                    ) {
                        CenteredMonoText(
                            text = "Tailscale VPN: ${netAddrs.tailscaleIp ?: "Not detected (100.64.0.0/10)"}",
                            color = if (netAddrs.tailscaleIp != null) theme.ok else theme.fg,
                            fontFamily = shell.fontFamily,
                            fontSize = 10.sp,
                            fontWeight = FontWeight.Bold,
                        )
                        CenteredMonoText(
                            text = "LAN IP: ${netAddrs.lanIp ?: "—"}  ·  Control API: 127.0.0.1:${shell.controlApiPort}",
                            color = theme.fgMuted,
                            fontFamily = shell.fontFamily,
                            fontSize = 10.sp,
                        )
                    }

                    SettingsSectionHeading("SERVICE LOG", shell, theme)
                    Column(
                        verticalArrangement = Arrangement.spacedBy(3.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .background(theme.bg)
                            .border(1.dp, theme.accent.copy(alpha = 0.45f))
                            .testTag("settings-servicelog-card")
                            .padding(10.dp),
                    ) {
                        Row(
                            horizontalArrangement = Arrangement.SpaceBetween,
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            CenteredMonoText("services.log (${shell.serviceLog.entries.size} entries)", theme.accent, shell.fontFamily, 10.sp, fontWeight = FontWeight.Bold)
                            CenteredMonoText(
                                text = "Clear",
                                color = theme.fgMuted,
                                fontFamily = shell.fontFamily,
                                fontSize = 10.sp,
                                modifier = Modifier.clickable { shell.serviceLog.clear() },
                            )
                        }
                        for (line in shell.serviceLog.recent(8)) {
                            CenteredMonoText(line, theme.fgMuted, shell.fontFamily, 9.sp)
                        }
                    }

                    SettingsSectionHeading("LOCAL ARCH LINUX (PROOT)", shell, theme)
                    val ready = shell.proot.isArchRootfsInstalled()
                    val installState = shell.rootfsInstallState
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                        modifier = Modifier
                            .fillMaxWidth()
                            .background(theme.surface)
                            .border(1.dp, theme.muted.copy(alpha = 0.45f))
                            .padding(12.dp),
                    ) {
                        val statusText = when {
                            ready -> "Arch Linux ARM64 installed"
                            installState is RootfsInstallState.Downloading -> "Downloading… ${installState.percent}%"
                            installState is RootfsInstallState.Extracting -> "Extracting… (${installState.filesExtracted} files)"
                            installState is RootfsInstallState.Failed -> "Failed: ${installState.reason}"
                            else -> "On-device Arch Linux ARM64 (proot)"
                        }
                        CenteredMonoText(statusText, if (ready) theme.ok else theme.fg, shell.fontFamily, 11.sp)
                        CenteredMonoText(
                            text = if (ready) "Open Terminal" else "Install",
                            color = theme.bg,
                            fontFamily = shell.fontFamily,
                            fontSize = 10.sp,
                            fontWeight = FontWeight.Bold,
                            modifier = Modifier
                                .background(theme.accent)
                                .clickable {
                                    if (ready) shell.openTile("terminal", "Arch Linux") else shell.startArchInstall()
                                }
                                .padding(horizontal = 10.dp, vertical = 5.dp),
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun SettingsSectionHeading(title: String, shell: ShellState, theme: LoadedTheme) {
    CenteredMonoText(
        text = title,
        color = theme.fgMuted,
        fontFamily = shell.fontFamily,
        fontSize = 10.sp,
        fontWeight = FontWeight.SemiBold,
    )
}

/**
 * Exact 1:1 iPad sharp Omarchy square-thumb toggle switch inside a bordered row.
 */
@Composable
private fun OmarchyToggleRow(
    label: String,
    checked: Boolean,
    shell: ShellState,
    theme: LoadedTheme,
    onToggle: (Boolean) -> Unit,
) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween,
        modifier = Modifier
            .fillMaxWidth()
            .background(theme.surface)
            .border(1.dp, theme.muted.copy(alpha = 0.45f))
            .clickable { onToggle(!checked) }
            .padding(horizontal = 12.dp, vertical = 10.dp),
    ) {
        CenteredMonoText(
            text = label,
            color = theme.fg,
            fontFamily = shell.fontFamily,
            fontSize = 11.sp,
            modifier = Modifier.weight(1f),
        )
        // Sharp 0 dp Omarchy square-thumb toggle switch
        Box(
            modifier = Modifier
                .width(34.dp)
                .height(18.dp)
                .background(theme.bg)
                .border(1.dp, theme.fg.copy(alpha = 0.7f))
                .padding(2.dp),
        ) {
            Box(
                modifier = Modifier
                    .align(if (checked) Alignment.CenterEnd else Alignment.CenterStart)
                    .size(14.dp)
                    .background(if (checked) theme.accent else theme.fgMuted),
            )
        }
    }
}

/**
 * Exact 1:1 iPad full-width flush segmented `SharpChoice` bar (`Option | Right Option | Meta`).
 */
@Composable
private fun <T> FlushSegmentedBar(
    label: String,
    options: List<Pair<T, String>>,
    selected: T,
    shell: ShellState,
    theme: LoadedTheme,
    onSelect: (T) -> Unit,
) {
    Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
        CenteredMonoText(label, theme.fgMuted, shell.fontFamily, 10.sp)
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .border(1.dp, theme.muted.copy(alpha = 0.55f)),
        ) {
            options.forEachIndexed { idx, (value, text) ->
                val active = value == selected
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .weight(1f)
                        .height(28.dp)
                        .background(if (active) theme.accent else theme.surface)
                        .clickable { onSelect(value) },
                ) {
                    CenteredMonoText(
                        text = text,
                        color = if (active) theme.bg else theme.fg,
                        fontFamily = shell.fontFamily,
                        fontSize = 10.sp,
                        fontWeight = if (active) FontWeight.SemiBold else FontWeight.Normal,
                    )
                }
                if (idx < options.lastIndex) {
                    Box(modifier = Modifier.width(1.dp).height(28.dp).background(theme.muted.copy(alpha = 0.55f)))
                }
            }
        }
    }
}
