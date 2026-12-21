package org.omarchypad.shell

import android.content.Context
import android.graphics.Bitmap
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.text.font.FontFamily
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.opad_core.BarBackgroundMode
import uniffi.opad_core.BarPositionMode
import uniffi.opad_core.BarWorkspaceSlot
import uniffi.opad_core.DockBackgroundMode
import uniffi.opad_core.DockEntry
import uniffi.opad_core.DockGeometry
import uniffi.opad_core.DockPositionMode
import uniffi.opad_core.DockVisibilityMode
import uniffi.opad_core.PluginKind
import uniffi.opad_core.PluginManifest
import uniffi.opad_core.ShellJsonSettings
import uniffi.opad_core.WmDesktopSnapshot
import uniffi.opad_core.WmDirection
import uniffi.opad_core.WmEngine
import uniffi.opad_core.WmLayoutMode
import uniffi.opad_core.WmRect
import uniffi.opad_core.WmTilePlacement
import uniffi.opad_core.WorkspacePreviewLayout
import uniffi.opad_core.barCycleBackground
import uniffi.opad_core.barParseBackground
import uniffi.opad_core.barParsePosition
import uniffi.opad_core.barWorkspaceSlots
import uniffi.opad_core.computeWorkspacePreviewLayout
import uniffi.opad_core.dockBuildEntries
import uniffi.opad_core.dockComputeGeometry
import uniffi.opad_core.dockDefaultPinned
import uniffi.opad_core.dockParseBackground
import uniffi.opad_core.dockParsePosition
import uniffi.opad_core.dockParseVisibility
import uniffi.opad_core.installPluginManifestIntoConfig
import uniffi.opad_core.installedPluginSlugsFromConfig
import uniffi.opad_core.mergeShellJson
import uniffi.opad_core.parsePluginCatalog
import uniffi.opad_core.parsePluginManifest
import uniffi.opad_core.parseShellJson
import uniffi.opad_core.removePluginFromConfig
import uniffi.opad_core.validatePluginSlug
import java.io.File
import java.net.HttpURLConnection
import java.net.URL

enum class ShellModal {
    NONE,
    OMARCHY_MENU,
    APP_GRID,
    LOCK_SCREEN,
    SCREENSAVER,
    SETTINGS,
    THEME_SWITCHER,
    PLUGIN_STORE,
    KEYBINDINGS,
    CLIPBOARD,
    EMOJI_PICKER,
    HOSTS_AND_LINUX,
}

enum class SettingsTab(val id: String, val label: String) {
    HOSTS("hosts", "Hosts"),
    APPEARANCE("appearance", "Appearance"),
    INPUT("input", "Input"),
    LOCK("lock", "Lock"),
    LOCAL_LINUX("local_linux", "Local Linux");

    companion object {
        fun fromId(id: String): SettingsTab = entries.firstOrNull { it.id == id } ?: HOSTS
    }
}

data class ShellNotification(
    val id: Long,
    val title: String,
    val detail: String? = null,
    val glyph: String = "󰍡",
    val action: String? = null,
    val persistent: Boolean = false,
)

@Stable
class ShellState(
    private val context: Context,
    private val scope: CoroutineScope,
) {
    val assets = ThemeAssetLoader(context)
    val fontFamily: FontFamily get() = assets.nerdFontFamily
    val engine = WmEngine()

    private val shellJsonFile = File(context.filesDir, "shell.json")
    private val configFile = File(context.filesDir, "omarchy-pad.json")
    val notesDir = File(context.filesDir, "Notes").apply { mkdirs() }

    var themes by mutableStateOf<List<LoadedTheme>>(emptyList())
        private set
    var currentTheme by mutableStateOf<LoadedTheme?>(null)
        private set
    var previousTheme by mutableStateOf<LoadedTheme?>(null)
        private set
    var currentWallpaper by mutableStateOf<Bitmap?>(null)
        private set
    var previousWallpaper by mutableStateOf<Bitmap?>(null)
        private set
    var themeTransitionEpoch by mutableIntStateOf(0)
        private set

    var stageArea by mutableStateOf(WmRect(0.0, 26.0, 960.0, 980.0))
        private set
    var desktop by mutableStateOf(engine.snapshot())
        private set
    var placements by mutableStateOf<List<WmTilePlacement>>(emptyList())
        private set

    var barPosition by mutableStateOf(BarPositionMode.TOP)
        private set
    var barBackground by mutableStateOf(BarBackgroundMode.NONE)
        private set
    var barHidden by mutableStateOf(false)
        private set

    var dockPosition by mutableStateOf(DockPositionMode.BOTTOM)
        private set
    var dockVisibility by mutableStateOf(DockVisibilityMode.FIRST_APP)
        private set
    var dockBackground by mutableStateOf(DockBackgroundMode.AUTO)
        private set
    var dockPinned by mutableStateOf(dockDefaultPinned())
        private set
    var dockRevealed by mutableStateOf(false)

    private val prefs = context.getSharedPreferences("opad_prefs", Context.MODE_PRIVATE)
    var activeModal by mutableStateOf(ShellModal.NONE)
    var activeBarPanel by mutableStateOf<BarPanelKind?>(null)
    var stayAwake by mutableStateOf(false)
        private set
    var waybarHeightDp by mutableStateOf(40f)
    var settingsTab by mutableStateOf(SettingsTab.HOSTS)
    val clipboardHistory = ClipboardHistoryStore()
    var stickyCtrl by mutableStateOf(false)
    var stickyOpt by mutableStateOf(false)
    var osdContent by mutableStateOf<OsdContent?>(null)
        private set
    private var osdClearJob: Job? = null
    private var pairingServer: AgentPairingServer? = null
    var pairingSession by mutableStateOf<PairingSession?>(null)
        private set
    var pendingPairedHost by mutableStateOf<Pair<ResolvedPairedHost, String>?>(null)
        private set
    val activeForwarders = mutableMapOf<String, LoopbackForwarder>()
    val serviceLog = ServiceLogStore(File(context.filesDir, "services.log"))
    val snapshotCache = WorkspaceSnapshotCache()
    var snapshotCaptureHook: ((Int) -> Unit)? = null
    var emojiInitialQuery by mutableStateOf("")
    var shieldsEnabled by mutableStateOf(true)
    var shieldsBlockedCount by mutableIntStateOf(0)
    var voiceDictationActive by mutableStateOf(false)
    val customWaybarWidgets = mutableStateListOf<WaybarCustomWidget>()
    private var controlApiServer: ControlApiServer? = null
    var controlApiPort by mutableIntStateOf(0)
        private set
    private val voiceDictation by lazy {
        VoiceDictationController(
            context = context,
            onStateChanged = { active ->
                voiceDictationActive = active
                serviceLog.write("dictation", if (active) "Listening..." else "Stopped")
            },
            onTranscript = { text ->
                serviceLog.write("dictation", "Recognized ${text.length} chars")
                sendBytesToFocusedTerminal(text.toByteArray(Charsets.UTF_8))
                showOsd("", text.take(28))
            },
            onError = { err ->
                serviceLog.write("dictation", err)
                showOsd("", err, isError = true)
            },
        )
    }
    var settingsScrollIndex by mutableIntStateOf(0)
    var showTileHeaders by mutableStateOf(false)
    var animationsEnabled by mutableStateOf(true)
    var setupTuiActive by mutableStateOf(false)
    var showDockTerminalArrow by mutableStateOf(false)
    var lockPin by mutableStateOf<String?>(null)
    var wallpaperTransitionOverrideProgress by mutableStateOf<Float?>(null)
    var screensaverIdleSeconds by mutableIntStateOf(prefs.getInt("screensaver_idle_seconds", 150))
        private set
    var screensaverStartNanos by mutableLongStateOf(0L)
        private set
    var screensaverStillEffect by mutableStateOf<ScreensaverEffect?>(null)
    var screensaverStillTimeSec by mutableStateOf<Double?>(null)
    private var screensaverStartedWallMs: Long = 0L
    private var lastActivityWallMs: Long = System.currentTimeMillis()
    private val wallpaperIndexByTheme = mutableMapOf<String, Int>()
    var leaderMode by mutableStateOf(LeaderKeyMode.fromPref(prefs.getString("leader_mode", "alt")))
        private set
    var graveAsEscape by mutableStateOf(prefs.getBoolean("grave_as_escape", false))
        private set
    var notesAutocorrect by mutableStateOf(prefs.getBoolean("notes_autocorrect", false))
        private set
    var biometricLockEnabled by mutableStateOf(prefs.getBoolean("biometric_lock", false))
        private set
    private var menuNavSeq = 0
    var menuNavSignal by mutableStateOf<Pair<Int, String>?>(null)
        private set
    var workspacePreviewEnabled by mutableStateOf(true)
    var emojiShortcodesEnabled by mutableStateOf(true)
    var hostStatsEnabled by mutableStateOf(false)
    var waybarImportEnabled by mutableStateOf(false)

    var hoveredWorkspace by mutableStateOf<Int?>(null)
        private set
    private var hoverIntentJob: Job? = null
    private var hoverDismissJob: Job? = null

    var pluginCatalog by mutableStateOf<List<PluginManifest>>(emptyList())
        private set
    var installedPlugins by mutableStateOf<Set<String>>(emptySet())
        private set
    var pluginCatalogSource by mutableStateOf("bundled")
        private set
    var pluginStatusMessage by mutableStateOf<String?>(null)
    var pluginErrorMessage by mutableStateOf<String?>(null)

    val notifications = mutableStateListOf<ShellNotification>()
    private var nextNotificationId = 1L

    // Slice B3: Real Terminal (xterm.js + proot Arch Linux + live SSH)
    val proot = ProotLinuxBackend(context)
    val credentials = HostCredentialStore(context)
    val terminalControllers = mutableMapOf<String, TerminalController>()
    var savedHosts by mutableStateOf<List<SshTarget>>(emptyList())
        private set
    var rootfsInstallState by mutableStateOf<RootfsInstallState>(
        if (proot.isArchRootfsInstalled()) RootfsInstallState.Ready else RootfsInstallState.Idle,
    )
        private set
    private var archInstallJob: Job? = null

    val browserUrls = mutableMapOf<String, String>()
    val noteFiles = mutableMapOf<String, File>()

    init {
        reloadThemes()
        loadShellJsonSettings()
        loadPluginStore()
        loadSavedHostsFromConfig()
        val chosen = currentTheme
            ?: themes.firstOrNull { it.slug == "tokyo-night" }
            ?: themes.firstOrNull()
        if (chosen != null) {
            currentTheme = chosen
            currentWallpaper = assets.loadWallpaper(chosen.slug)
        }
        seedSampleFiles()
        serviceLog.write("shell", "OPad v0.2.0 booted (theme=${currentTheme?.slug ?: "tokyo-night"})")
        refreshWmState()
    }

    val activeWorkspaceIndex: Int get() = desktop.activeWorkspace.toInt()
    val activeWorkspace get() = desktop.workspaces[activeWorkspaceIndex]

    fun updateStageSize(widthDp: Float, heightDp: Float, barHeightDp: Float = waybarHeightDp) {
        waybarHeightDp = barHeightDp
        val barH = if (barHidden || activeWorkspace.fullscreen) 0.0 else barHeightDp.toDouble()
        val newArea = WmRect(
            x = 4.0,
            y = if (barPosition == BarPositionMode.TOP) barH + 4.0 else 4.0,
            w = (widthDp - 8f).coerceAtLeast(320f).toDouble(),
            h = (heightDp - barH.toFloat() - 8f).coerceAtLeast(240f).toDouble(),
        )
        if (newArea != stageArea) {
            stageArea = newArea
            refreshWmState()
        }
    }

    fun toggleBarPanel(kind: BarPanelKind) {
        dismissWorkspacePreview()
        activeModal = ShellModal.NONE
        activeBarPanel = if (activeBarPanel == kind) null else kind
    }

    fun dismissBarPanel() {
        activeBarPanel = null
    }

    fun toggleStayAwake() {
        stayAwake = !stayAwake
    }

    fun refreshWmState() {
        desktop = engine.snapshot()
        placements = engine.layoutPlacements(stageArea)
    }

    fun workspaceSlots(): List<BarWorkspaceSlot> {
        var occupiedMask = 0u
        for (ws in desktop.workspaces) {
            if (ws.tileCount > 0u) {
                occupiedMask = occupiedMask or (1u shl ws.index.toInt())
            }
        }
        return barWorkspaceSlots(
            activeWorkspace = desktop.activeWorkspace,
            occupiedMask = occupiedMask,
            urgentMask = 0u,
            activeMode = activeWorkspace.layoutMode,
        )
    }

    fun dockEntries(): List<DockEntry> {
        return dockBuildEntries(dockPinned, activeWorkspace.tiles)
    }

    fun dockGeometry(bounds: WmRect): DockGeometry {
        val entries = dockEntries()
        return dockComputeGeometry(
            position = dockPosition,
            visibility = dockVisibility,
            background = dockBackground,
            itemCount = entries.size.toUInt(),
            occupied = activeWorkspace.tileCount > 0u,
            fullscreen = activeWorkspace.fullscreen,
            revealed = dockRevealed,
            bounds = bounds,
        )
    }

    fun previewLayoutForWorkspace(index: Int): WorkspacePreviewLayout? {
        val ws = desktop.workspaces.getOrNull(index) ?: return null
        if (ws.tileCount == 0u) return null
        val input = engine.workspacePreviewInput(index.toUInt(), stageArea)
        return computeWorkspacePreviewLayout(input)
    }

    fun onWorkspacePillHoverEnter(index: Int) {
        if (!workspacePreviewEnabled) return
        val ws = desktop.workspaces.getOrNull(index) ?: return
        if (ws.tileCount == 0u) {
            onWorkspacePillHoverExit()
            return
        }
        hoverDismissJob?.cancel()
        if (hoveredWorkspace != null) {
            // Instant 0 ms switch between occupied pills once popup is already open.
            hoverIntentJob?.cancel()
            hoveredWorkspace = index
            return
        }
        hoverIntentJob?.cancel()
        hoverIntentJob = scope.launch {
            delay(180)
            hoveredWorkspace = index
        }
    }

    fun onWorkspacePillHoverExit() {
        hoverIntentJob?.cancel()
        hoverDismissJob?.cancel()
        hoverDismissJob = scope.launch {
            delay(160)
            hoveredWorkspace = null
        }
    }

    fun onPreviewCardHoverEnter() {
        hoverDismissJob?.cancel()
    }

    fun onPreviewCardHoverExit() {
        onWorkspacePillHoverExit()
    }

    fun toggleWorkspacePreviewForPill(index: Int) {
        if (!workspacePreviewEnabled) return
        val ws = desktop.workspaces.getOrNull(index) ?: return
        if (ws.tileCount == 0u) return
        hoveredWorkspace = if (hoveredWorkspace == index) null else index
    }

    fun dismissWorkspacePreview() {
        hoverIntentJob?.cancel()
        hoverDismissJob?.cancel()
        hoveredWorkspace = null
    }

    fun switchWorkspace(index: Int, focusingTileId: String? = null) {
        val prevIdx = activeWorkspaceIndex
        if (prevIdx != index && activeWorkspace.tiles.isNotEmpty()) {
            snapshotCaptureHook?.invoke(prevIdx)
        }
        dismissWorkspacePreview()
        if (engine.switchWorkspace(index.toUInt())) {
            if (focusingTileId != null) {
                engine.focusTile(focusingTileId)
            }
            activeModal = ShellModal.NONE
            refreshWmState()
        }
    }

    fun openTile(kind: String, title: String, address: String? = null) {
        activeModal = ShellModal.NONE
        dismissWorkspacePreview()
        val id = engine.openTile(kind, title, address, stageArea)
        if (id == null) {
            postNotification("Workspace full", "Maximum 8 windows per workspace.", "󰀨")
            return
        }
        if (kind == "web") {
            browserUrls[id] = address ?: "https://omarchy.org"
        } else if (kind == "notes") {
            val file = File(notesDir, "note-${System.currentTimeMillis()}.md")
            if (!file.exists()) {
                file.writeText("# OPad Notes\n\nOmarchy 4.6 on Fold — shared Rust core (`opad-core`).\n")
            }
            noteFiles[id] = file
        } else if (kind == "terminal") {
            showDockTerminalArrow = false
            terminalControllers[id] = TerminalController(
                tileId = id,
                context = context,
                shell = this,
                scope = scope,
                initialHostAddress = address,
            )
        }
        refreshWmState()
    }

    fun focusTile(tileId: String) {
        engine.focusTile(tileId)
        refreshWmState()
    }

    fun closeTile(tileId: String) {
        engine.closeTile(tileId, stageArea)
        terminalControllers.remove(tileId)?.close()
        browserUrls.remove(tileId)
        noteFiles.remove(tileId)
        refreshWmState()
    }

    fun moveFloating(tileId: String, dx: Float, dy: Float) {
        engine.moveFloating(tileId, dx.toDouble(), dy.toDouble(), stageArea)
        refreshWmState()
    }

    fun resizeFloating(tileId: String, dw: Float, dh: Float) {
        engine.resizeFloating(tileId, dw.toDouble(), dh.toDouble(), stageArea)
        refreshWmState()
    }

    fun cycleBarBackground() {
        barBackground = barCycleBackground(barBackground)
        persistShellJson()
        postNotification("Waybar Background", barBackground.name.lowercase().replaceFirstChar { it.uppercase() }, "󰒓")
    }

    fun cycleDockBackground() {
        dockBackground = when (dockBackground) {
            DockBackgroundMode.AUTO -> DockBackgroundMode.GLASSY
            DockBackgroundMode.GLASSY -> DockBackgroundMode.NONE
            DockBackgroundMode.NONE -> DockBackgroundMode.AUTO
        }
        persistShellJson()
    }

    fun updateBarBackground(mode: BarBackgroundMode) {
        barBackground = mode
        persistShellJson()
    }

    fun updateBarPosition(mode: BarPositionMode) {
        barPosition = mode
        persistShellJson()
    }

    fun updateDockPosition(mode: DockPositionMode) {
        dockPosition = mode
        persistShellJson()
    }

    fun updateDockBackground(mode: DockBackgroundMode) {
        dockBackground = mode
        persistShellJson()
    }

    fun updateDockVisibility(mode: DockVisibilityMode) {
        dockVisibility = mode
        persistShellJson()
    }

    fun updateLeaderMode(mode: LeaderKeyMode) {
        leaderMode = mode
        prefs.edit().putString("leader_mode", mode.prefValue).apply()
    }

    fun updateGraveAsEscape(enabled: Boolean) {
        graveAsEscape = enabled
        prefs.edit().putBoolean("grave_as_escape", enabled).apply()
    }

    fun updateNotesAutocorrect(enabled: Boolean) {
        notesAutocorrect = enabled
        prefs.edit().putBoolean("notes_autocorrect", enabled).apply()
    }

    fun updateBiometricLock(enabled: Boolean) {
        biometricLockEnabled = enabled
        prefs.edit().putBoolean("biometric_lock", enabled).apply()
    }

    fun openSettings(tab: SettingsTab = SettingsTab.HOSTS) {
        dismissWorkspacePreview()
        activeBarPanel = null
        settingsTab = tab
        settingsScrollIndex = when (tab) {
            SettingsTab.HOSTS -> 0
            SettingsTab.APPEARANCE -> 1
            SettingsTab.INPUT -> 2
            SettingsTab.LOCK -> 2
            SettingsTab.LOCAL_LINUX -> 3
        }
        activeModal = ShellModal.SETTINGS
    }

    fun emitMenuNav(command: String) {
        menuNavSeq += 1
        menuNavSignal = menuNavSeq to command
    }

    fun cycleDockVisibility() {
        dockVisibility = when (dockVisibility) {
            DockVisibilityMode.FIRST_APP -> DockVisibilityMode.ALWAYS
            DockVisibilityMode.ALWAYS -> DockVisibilityMode.HIDDEN
            DockVisibilityMode.HIDDEN -> DockVisibilityMode.OFF
            DockVisibilityMode.OFF -> DockVisibilityMode.FIRST_APP
        }
        persistShellJson()
    }

    fun selectTheme(themeId: String, animate: Boolean = true) {
        val normalized = themeId.removePrefix("stock:")
        val next = themes.firstOrNull { it.id == themeId || it.slug == normalized || it.id == normalized || it.name.equals(normalized, ignoreCase = true) }
            ?: return
        if (currentTheme?.id == next.id) return
        previousTheme = currentTheme
        previousWallpaper = currentWallpaper
        currentTheme = next
        currentWallpaper = assets.loadWallpaper(next.slug)
        terminalControllers.values.forEach { it.applyTheme(next.palette) }
        if (animate) {
            themeTransitionEpoch += 1
        }
        persistShellJson()
    }

    fun reloadThemes() {
        themes = assets.loadAllThemes()
    }

    fun performAction(action: ShellAction) {
        when (action) {
            ShellAction.OpenOmarchyMenu -> toggleModal(ShellModal.OMARCHY_MENU)
            ShellAction.OpenAppGrid -> toggleModal(ShellModal.APP_GRID)
            ShellAction.OpenLockScreen -> {
                dismissWorkspacePreview()
                activeModal = ShellModal.LOCK_SCREEN
            }
            ShellAction.OpenSetupTUI -> openSetupTui()
            ShellAction.StartScreensaver -> startScreensaver()
            ShellAction.CycleWallpaper -> cycleWallpaper()
            ShellAction.OpenSettings -> toggleModal(ShellModal.SETTINGS)
            ShellAction.OpenThemeSwitcher -> toggleModal(ShellModal.THEME_SWITCHER)
            ShellAction.OpenPluginStore -> toggleModal(ShellModal.PLUGIN_STORE)
            ShellAction.OpenKeybindings -> toggleModal(ShellModal.KEYBINDINGS)
            ShellAction.OpenTerminal -> openTile("terminal", "Terminal")
            ShellAction.OpenBrowser -> openTile("web", "Browser", "https://omarchy.org")
            ShellAction.OpenFiles -> openTile("files", "Files")
            ShellAction.OpenNotes -> openTile("notes", "Notes")
            ShellAction.OpenGameVibes -> openTile("games", "Game Vibes")
            ShellAction.OpenCalculator -> openTile("calculator", "Calculator")
            ShellAction.OpenSketch -> openTile("pencil", "Sketch")
            ShellAction.OpenClipboard -> toggleModal(ShellModal.CLIPBOARD)
            ShellAction.OpenEmojiPicker -> {
                emojiInitialQuery = ""
                toggleModal(ShellModal.EMOJI_PICKER)
            }
            ShellAction.ToggleVoiceDictation -> toggleVoiceDictation()
            ShellAction.TogglePopout -> {
                val popped = engine.togglePopout(stageArea)
                refreshWmState()
                postNotification("Window", if (popped) "Floating pop-out" else "Tucked back to BSP", "󰖲")
            }
            ShellAction.TogglePin -> {
                val pinned = engine.togglePin(stageArea)
                refreshWmState()
                postNotification("Window", if (pinned) "Pinned across workspaces" else "Unpinned", "󰐃")
            }
            is ShellAction.CycleLayout -> {
                val mode = engine.cycleLayout(action.backwards, stageArea)
                refreshWmState()
                val icon = when (mode) {
                    WmLayoutMode.DWINDLE -> OPadGlyphs.layoutTiling
                    WmLayoutMode.FLOATING -> OPadGlyphs.layoutFloating
                    WmLayoutMode.SCROLLING -> OPadGlyphs.layoutScrolling
                }
                postNotification("Workspace Layout", mode.name.lowercase().replaceFirstChar { it.uppercase() }, icon)
            }
            ShellAction.ToggleSplit -> {
                engine.toggleSplit()
                refreshWmState()
            }
            ShellAction.MinimizeFocused -> {
                if (engine.toggleMinimize()) {
                    refreshWmState()
                } else {
                    postNotification("Minimize", "Available in Floating layout (Super + L)", "󰖰")
                }
            }
            ShellAction.UnminimizeLast -> {
                engine.unminimizeLast()
                refreshWmState()
            }
            ShellAction.CloseFocused -> {
                engine.closeFocused(stageArea)?.let { id ->
                    terminalControllers.remove(id)?.close()
                    browserUrls.remove(id)
                    noteFiles.remove(id)
                }
                refreshWmState()
            }
            ShellAction.ToggleFullscreen -> {
                engine.toggleFullscreen()
                refreshWmState()
            }
            ShellAction.ToggleMonocle -> {
                engine.toggleMonocle()
                refreshWmState()
            }
            is ShellAction.SwitchWorkspace -> switchWorkspace(action.index)
            is ShellAction.MoveToWorkspace -> {
                if (engine.moveFocusedToWorkspace(action.index.toUInt(), stageArea)) {
                    refreshWmState()
                    postNotification("Moved Window", "Sent to Workspace ${action.index + 1}", "󰁔")
                }
            }
            is ShellAction.FocusDirection -> {
                engine.focusDirection(action.direction, stageArea)
                refreshWmState()
            }
            is ShellAction.SwapDirection -> {
                engine.swapDirection(action.direction, stageArea)
                refreshWmState()
            }
            is ShellAction.ResizeDirection -> {
                engine.resizeFocused(action.direction, 0.08, stageArea)
                refreshWmState()
            }
            ShellAction.DismissOverlay -> {
                activeModal = ShellModal.NONE
                activeBarPanel = null
                dismissWorkspacePreview()
            }
        }
    }

    fun toggleModal(modal: ShellModal) {
        dismissWorkspacePreview()
        activeBarPanel = null
        activeModal = if (activeModal == modal) ShellModal.NONE else modal
    }

    fun openSetupTui() {
        activeModal = ShellModal.NONE
        activeBarPanel = null
        dismissWorkspacePreview()
        setupTuiActive = true
        val existing = activeWorkspace.tiles.firstOrNull { it.kind == "terminal" }
        if (existing != null) {
            focusTile(existing.id)
        } else {
            openTile("terminal", "Terminal")
        }
    }

    fun unlockScreen() {
        if (activeModal == ShellModal.LOCK_SCREEN) activeModal = ShellModal.NONE
        recordUserActivity()
    }

    fun updateScreensaverIdleSeconds(seconds: Int) {
        screensaverIdleSeconds = seconds.coerceAtLeast(0)
        prefs.edit().putInt("screensaver_idle_seconds", screensaverIdleSeconds).apply()
    }

    fun startScreensaver(stillEffect: ScreensaverEffect? = null, stillTimeSec: Double? = null) {
        dismissWorkspacePreview()
        screensaverStillEffect = stillEffect
        screensaverStillTimeSec = stillTimeSec
        screensaverStartNanos = System.nanoTime()
        screensaverStartedWallMs = System.currentTimeMillis()
        activeModal = ShellModal.SCREENSAVER
    }

    fun wakeScreensaver(fromKey: Boolean = false): Boolean {
        if (activeModal != ShellModal.SCREENSAVER) return false
        val now = System.currentTimeMillis()
        // Match Core/ScreensaverModel.swift startGrace (500 ms) so Return opening Trigger->Screensaver never wakes it.
        if (fromKey && now - screensaverStartedWallMs < 500L) {
            lastActivityWallMs = now
            return false
        }
        lastActivityWallMs = now
        screensaverStillEffect = null
        screensaverStillTimeSec = null
        activeModal = ShellModal.NONE
        return true
    }

    fun recordUserActivity() {
        lastActivityWallMs = System.currentTimeMillis()
    }

    fun checkScreensaverIdleTick(nowMs: Long = System.currentTimeMillis()) {
        if (screensaverIdleSeconds <= 0) return
        if (activeModal == ShellModal.SCREENSAVER || activeModal == ShellModal.LOCK_SCREEN) return
        if (nowMs - lastActivityWallMs >= screensaverIdleSeconds * 1000L) {
            startScreensaver()
        }
    }

    fun cycleWallpaper() {
        val theme = currentTheme ?: return
        val list = assets.listWallpapers(theme.slug)
        if (list.size <= 1) {
            postNotification("Wallpaper", "${theme.name} has 1 wallpaper", OPadGlyphs.palette)
            return
        }
        val nextIdx = ((wallpaperIndexByTheme[theme.slug] ?: 0) + 1) % list.size
        wallpaperIndexByTheme[theme.slug] = nextIdx
        previousTheme = theme
        previousWallpaper = currentWallpaper
        currentWallpaper = assets.loadWallpaper(theme.slug, nextIdx)
        themeTransitionEpoch += 1
        postNotification("Wallpaper", "${theme.name} (${nextIdx + 1}/${list.size})", OPadGlyphs.palette)
    }

    fun unminimizeTile(id: String) {
        val tile = activeWorkspace.tiles.firstOrNull { it.id == id }
        if (tile != null && tile.minimized) {
            engine.restoreMinimized(id)
            engine.focusTile(id)
            refreshWmState()
        }
    }

    fun showWelcomeToastsAndArrow(staggered: Boolean = false) {
        notifications.clear()
        val g = leaderMode.glyph
        val postAll = {
            postNotification(
                title = "Try a different theme",
                detail = "Change it any time with Super ($g) + Ctrl + T",
                glyph = "\uDB83\uDE0C",
                action = "Themes",
                persistent = true,
            )
            postNotification(
                title = "Learn Keybindings",
                detail = "Super ($g) + K for cheatsheet.\nSuper ($g) + Space for Omarchy Menu.",
                glyph = OPadGlyphs.keyboard,
                action = "Keybindings",
                persistent = true,
            )
            showDockTerminalArrow = true
        }
        if (!staggered) {
            postAll()
        } else {
            val staggerMs = StockMotionCompose.spec(animationsEnabled).welcomeToastStaggerMs.toLong()
            scope.launch {
                postNotification(
                    title = "Try a different theme",
                    detail = "Change it any time with Super ($g) + Ctrl + T",
                    glyph = "\uDB83\uDE0C",
                    action = "Themes",
                    persistent = true,
                )
                if (staggerMs > 0) delay(staggerMs)
                postNotification(
                    title = "Learn Keybindings",
                    detail = "Super ($g) + K for cheatsheet.\nSuper ($g) + Space for Omarchy Menu.",
                    glyph = OPadGlyphs.keyboard,
                    action = "Keybindings",
                    persistent = true,
                )
                if (animationsEnabled) delay(2200)
                showDockTerminalArrow = true
            }
        }
    }

    fun handleNotificationTap(note: ShellNotification) {
        notifications.removeAll { it.id == note.id }
        when (note.action) {
            "Themes" -> activeModal = ShellModal.THEME_SWITCHER
            "Keybindings" -> activeModal = ShellModal.KEYBINDINGS
            "Settings" -> openSettings(SettingsTab.HOSTS)
        }
    }

    fun postNotification(
        title: String,
        detail: String? = null,
        glyph: String = "󰍡",
        action: String? = null,
        persistent: Boolean = false,
    ) {
        val id = nextNotificationId++
        notifications.add(0, ShellNotification(id, title, detail, glyph, action, persistent))
        if (notifications.size > 4) {
            notifications.removeAt(notifications.lastIndex)
        }
        if (!persistent) {
            scope.launch {
                delay(3200)
                notifications.removeAll { it.id == id }
            }
        }
    }

    fun loadPluginStore() {
        val bundled = assets.loadBundledPluginCatalogJson()
        if (bundled != null) {
            runCatching { parsePluginCatalog(bundled) }.onSuccess { cat ->
                pluginCatalog = cat.plugins
                pluginCatalogSource = "bundled"
            }
        }
        syncInstalledPluginsFromDisk()
    }

    fun refreshRemotePluginCatalog() {
        scope.launch {
            val remote = withContext(Dispatchers.IO) {
                runCatching {
                    val conn = URL("https://raw.githubusercontent.com/itskaitou/opad/main/catalog/plugins.json")
                        .openConnection() as HttpURLConnection
                    conn.connectTimeout = 5000
                    conn.readTimeout = 8000
                    if (conn.responseCode in 200..299) {
                        conn.inputStream.bufferedReader().use { it.readText() }
                    } else null
                }.getOrNull()
            }
            if (remote != null) {
                runCatching { parsePluginCatalog(remote) }.onSuccess { cat ->
                    pluginCatalog = cat.plugins
                    pluginCatalogSource = "live"
                }
            }
        }
    }

    private fun syncInstalledPluginsFromDisk() {
        val raw = if (configFile.isFile) configFile.readText() else "{}"
        installedPlugins = runCatching { installedPluginSlugsFromConfig(raw).toSet() }.getOrDefault(emptySet())
    }

    fun installPlugin(manifest: PluginManifest) {
        pluginErrorMessage = null
        runCatching {
            val raw = if (configFile.isFile) configFile.readText() else "{}"
            val res = installPluginManifestIntoConfig(raw, manifest)
            if (res.themeSlug != null && res.themeColorsToml != null) {
                val safeSlug = validatePluginSlug(res.themeSlug!!)
                val dir = File(File(context.filesDir, "Themes"), safeSlug).apply { mkdirs() }
                File(dir, "colors.toml").writeText(res.themeColorsToml!!)
                reloadThemes()
                selectTheme("user:$safeSlug")
            }
            configFile.writeText(res.updatedConfigJson)
            installedPlugins = res.installedSlugs.toSet()
            if (pluginCatalog.none { it.slug == manifest.slug }) {
                pluginCatalog = pluginCatalog + manifest
            }
            pluginStatusMessage = "Installed ${manifest.name}"
            postNotification("Plugin Installed", manifest.name, "󰏗")
        }.onFailure { err ->
            pluginErrorMessage = err.message ?: "Failed to install plugin"
        }
    }

    fun removePlugin(manifest: PluginManifest) {
        pluginErrorMessage = null
        runCatching {
            val raw = if (configFile.isFile) configFile.readText() else "{}"
            val res = removePluginFromConfig(
                configJson = raw,
                slug = manifest.slug,
                kind = manifest.kind,
                widgetName = manifest.widget?.name,
                webAppName = manifest.webApp?.name,
            )
            if (res.removeThemeSlug != null) {
                val safeSlug = validatePluginSlug(res.removeThemeSlug!!)
                File(File(context.filesDir, "Themes"), safeSlug).deleteRecursively()
                reloadThemes()
                if (currentTheme?.id == "user:$safeSlug") {
                    selectTheme("builtin:tokyo-night")
                }
            }
            configFile.writeText(res.updatedConfigJson)
            installedPlugins = res.installedSlugs.toSet()
            pluginStatusMessage = "Removed ${manifest.name}"
            postNotification("Plugin Removed", manifest.name, "󰆴")
        }.onFailure { err ->
            pluginErrorMessage = err.message ?: "Failed to remove plugin"
        }
    }

    fun installPluginFromUrl(rawUrl: String) {
        val trimmed = rawUrl.trim()
        if (!trimmed.startsWith("https://") && !trimmed.startsWith("http://")) {
            pluginErrorMessage = "Enter an http:// or https:// plugin manifest JSON URL."
            return
        }
        pluginErrorMessage = null
        pluginStatusMessage = "Fetching manifest..."
        scope.launch {
            val fetched = withContext(Dispatchers.IO) {
                runCatching {
                    val conn = URL(trimmed).openConnection() as HttpURLConnection
                    conn.connectTimeout = 6000
                    conn.readTimeout = 10000
                    if (conn.responseCode !in 200..299) {
                        throw IllegalStateException("HTTP ${conn.responseCode}")
                    }
                    conn.inputStream.bufferedReader().use { it.readText() }
                }
            }
            fetched.onSuccess { body ->
                runCatching { parsePluginManifest(body) }.onSuccess { manifest ->
                    installPlugin(manifest)
                }.onFailure { err ->
                    pluginStatusMessage = null
                    pluginErrorMessage = err.message ?: "Invalid plugin manifest"
                }
            }.onFailure { err ->
                pluginStatusMessage = null
                pluginErrorMessage = err.message ?: "Download failed"
            }
        }
    }

    private fun loadShellJsonSettings() {
        if (!shellJsonFile.isFile) return
        val raw = runCatching { shellJsonFile.readText() }.getOrNull() ?: return
        val parsed = runCatching { parseShellJson(raw) }.getOrNull() ?: return
        barPosition = barParsePosition(parsed.barPosition)
        barBackground = barParseBackground(parsed.barBackground)
        barHidden = parsed.barHidden ?: false
        dockPosition = dockParsePosition(parsed.dockPosition)
        dockVisibility = dockParseVisibility(parsed.dockVisibility, null)
        dockBackground = dockParseBackground(parsed.dockBackground, null)
        parsed.dockPinned?.let { if (it.isNotEmpty()) dockPinned = it }
        parsed.theme?.let { saved ->
            themes.firstOrNull { it.id == saved || it.slug == saved || it.name.equals(saved, ignoreCase = true) }
                ?.let {
                    currentTheme = it
                    currentWallpaper = assets.loadWallpaper(it.slug)
                }
        }
    }

    private fun persistShellJson() {
        val existing = if (shellJsonFile.isFile) shellJsonFile.readText() else ""
        val updates = ShellJsonSettings(
            barPosition = barPosition.name.lowercase(),
            barBackground = barBackground.name.lowercase(),
            barHidden = barHidden,
            dockPosition = dockPosition.name.lowercase(),
            dockVisibility = when (dockVisibility) {
                DockVisibilityMode.ALWAYS -> "always"
                DockVisibilityMode.FIRST_APP -> "first-app"
                DockVisibilityMode.HIDDEN -> "hidden"
                DockVisibilityMode.OFF -> "off"
            },
            dockBackground = dockBackground.name.lowercase(),
            dockPinned = dockPinned,
            theme = currentTheme?.id,
            workspaceLayout = activeWorkspace.layoutMode.name.lowercase(),
            windowOpacity = null,
            animationsEnabled = true,
        )
        runCatching {
            val merged = mergeShellJson(existing, updates)
            shellJsonFile.writeText(merged)
        }
    }

    fun terminalControllerFor(placement: WmTilePlacement): TerminalController {
        return terminalControllers.getOrPut(placement.id) {
            TerminalController(
                tileId = placement.id,
                context = context,
                shell = this,
                scope = scope,
                initialHostAddress = placement.address,
            )
        }
    }

    fun startArchInstall(onExtraCallback: ((RootfsInstallState) -> Unit)? = null) {
        if (archInstallJob?.isActive == true) return
        archInstallJob = scope.launch {
            RootfsInstaller.install(
                rootfsDir = proot.rootfsDir,
                cacheDir = context.cacheDir,
            ) { state ->
                rootfsInstallState = state
                onExtraCallback?.invoke(state)
                if (state == RootfsInstallState.Ready) {
                    postNotification("Arch Linux Ready", "Local proot Arch ARM64 installed", "󰣇")
                }
            }
        }
    }

    fun cancelArchInstall() {
        archInstallJob?.cancel()
        archInstallJob = null
        rootfsInstallState = RootfsInstallState.Cancelled
    }

    fun loadSavedHostsFromConfig() {
        if (!configFile.isFile) {
            savedHosts = emptyList()
            return
        }
        runCatching {
            val root = org.json.JSONObject(configFile.readText())
            val arr = root.optJSONArray("hosts") ?: return@runCatching
            val parsed = mutableListOf<SshTarget>()
            for (i in 0 until arr.length()) {
                val obj = arr.optJSONObject(i) ?: continue
                val hostname = obj.optString("hostname").trim()
                val username = obj.optString("username").trim()
                if (hostname.isEmpty() || username.isEmpty()) continue
                val port = obj.optInt("port", 22).coerceIn(1, 65535)
                val name = obj.optString("name").trim().ifEmpty { "$username@$hostname" }
                val attach = obj.optString("attachCommand").trim().ifEmpty { null }
                parsed += SshTarget(username = username, hostname = hostname, port = port, name = name, attachCommand = attach)
            }
            savedHosts = parsed
        }
    }

    fun saveSshHost(target: SshTarget, password: String? = null, privateKeyPem: String? = null) {
        if (!password.isNullOrEmpty()) credentials.savePassword(target.id, password)
        if (!privateKeyPem.isNullOrBlank()) credentials.savePrivateKey(target.id, privateKeyPem)
        val updated = savedHosts.filterNot { it.id == target.id } + target
        savedHosts = updated
        persistHostsToConfig(updated)
        postNotification("Saved SSH Host", target.name, "󰣀")
    }

    fun removeSshHost(hostId: String) {
        credentials.remove(hostId)
        val updated = savedHosts.filterNot { it.id == hostId }
        savedHosts = updated
        persistHostsToConfig(updated)
    }

    private fun persistHostsToConfig(hosts: List<SshTarget>) {
        runCatching {
            val root = if (configFile.isFile) {
                runCatching { org.json.JSONObject(configFile.readText()) }.getOrDefault(org.json.JSONObject())
            } else {
                org.json.JSONObject()
            }
            val arr = org.json.JSONArray()
            for (h in hosts) {
                val obj = org.json.JSONObject()
                obj.put("name", h.name)
                obj.put("hostname", h.hostname)
                obj.put("username", h.username)
                if (h.port != 22) obj.put("port", h.port)
                if (!h.attachCommand.isNullOrBlank()) obj.put("attachCommand", h.attachCommand)
                arr.put(obj)
            }
            root.put("hosts", arr)
            configFile.writeText(root.toString(2))
        }
    }

    fun clearStickyQuickModifiers() {
        stickyCtrl = false
        stickyOpt = false
    }

    fun sendBytesToFocusedTerminal(bytes: ByteArray) {
        val focused = activeWorkspace.tiles.firstOrNull { it.id == activeWorkspace.focusedTileId }
            ?: activeWorkspace.tiles.firstOrNull { it.kind == "terminal" }
            ?: return
        terminalControllers[focused.id]?.onUserInput(bytes)
    }

    fun copyTextToClipboard(text: String, source: String = "OPad") {
        val clean = text.trim()
        if (clean.isEmpty()) return
        clipboardHistory.record(clean, source = source)
        runCatching {
            val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? android.content.ClipboardManager
            cm?.setPrimaryClip(android.content.ClipData.newPlainText(source, clean))
        }
        showOsd("", "Copied · ${clean.take(28)}")
    }

    fun showOsd(glyph: String, label: String, progress: Float? = null, isError: Boolean = false) {
        osdContent = OsdContent(glyph = glyph, label = label, progress = progress, isError = isError)
        osdClearJob?.cancel()
        osdClearJob = scope.launch {
            delay(1_600)
            osdContent = null
        }
    }

    fun startPairingServer(): PairingSession {
        val existing = pairingServer
        if (existing != null && existing.isRunning) {
            pairingSession = existing.session
            return existing.session
        }
        val srv = AgentPairingServer(
            preferredPort = AgentPairingProtocol.DEFAULT_PORT,
            onHostResolved = { host, privKeyPem ->
                scope.launch(Dispatchers.Main) {
                    pendingPairedHost = host to privKeyPem
                    postNotification(
                        title = "Pairing Request · ${host.name}",
                        detail = "${host.username}@${host.hostname}:${host.port} — open Hosts to accept",
                        glyph = OPadGlyphs.linuxTux,
                    )
                }
            },
        )
        val started = srv.start()
        pairingServer = srv
        pairingSession = started
        return started
    }

    fun stopPairingServer() {
        pairingServer?.close()
        pairingServer = null
        pairingSession = null
    }

    fun acceptPendingPairedHost() {
        val pair = pendingPairedHost ?: return
        val (resolved, privKeyPem) = pair
        val target = resolved.toSshTarget()
        credentials.savePrivateKey(target.id, privKeyPem)
        saveSshHost(target)
        pendingPairedHost = null
        stopPairingServer()
        postNotification("Paired ${target.name}", "${target.username}@${target.hostname}:${target.port}", OPadGlyphs.linuxTux)
    }

    fun syncOmarchyFromHost(target: SshTarget) {
        scope.launch(Dispatchers.IO) {
            runCatching {
                val res = OmarchySyncClient.pull(
                    target = target,
                    password = credentials.readPassword(target.id),
                    privateKeyPem = credentials.readPrivateKey(target.id),
                )
                withContext(Dispatchers.Main) {
                    val count = listOfNotNull(res.colorsToml, res.shellJson).size
                    if (count > 0) {
                        postNotification("Omarchy Sync", "Pulled $count config file(s) from ${target.name}", OPadGlyphs.palette)
                    } else {
                        postNotification("Omarchy Sync", "No ~/.config/omarchy files found on ${target.name}", OPadGlyphs.palette)
                    }
                }
            }.onFailure { err ->
                withContext(Dispatchers.Main) {
                    postNotification("Omarchy Sync Failed", err.message ?: "SSH error", OPadGlyphs.close)
                }
            }
        }
    }


    fun toggleVoiceDictation() {
        voiceDictation.toggle()
    }

    fun recordShieldsBlock(url: String) {
        shieldsBlockedCount += 1
        serviceLog.write("shields", "Blocked ${ShieldsBlocker.extractHost(url) ?: url}")
    }

    private fun seedSampleFiles() {
        runCatching {
            val sampleImg = File(notesDir, "kanagawa-preview.png")
            if (!sampleImg.exists()) {
                val assetName = listOf(
                    "Wallpapers/kanagawa/1-kanagawa.jpg",
                    "AppIcons/appicon-opad-pistachio.png",
                ).firstOrNull { path -> runCatching { context.assets.open(path).close(); true }.getOrDefault(false) }
                if (assetName != null) {
                    val outFile = if (assetName.endsWith(".jpg")) File(notesDir, "kanagawa-preview.jpg") else sampleImg
                    if (!outFile.exists()) {
                        context.assets.open(assetName).use { inp -> outFile.outputStream().use { inp.copyTo(it) } }
                    }
                }
            }
            val readme = File(notesDir, "welcome.md")
            if (!readme.exists()) {
                readme.writeText("# OPad Fold\n\n- Super = Option/Alt\n- Run `/setup` in Terminal for Zero-Form Agent Pairing (:8492)\n- Control API listens on `127.0.0.1:8491`\n")
            }
        }
    }

    fun startControlApi() {
        if (controlApiServer != null) return
        val delegate = object : ControlApiDelegate {
            override fun statusJson(): String {
                val themeSlug = currentTheme?.slug ?: "none"
                val ws = activeWorkspaceIndex + 1
                val tiles = activeWorkspace.tiles.size
                val modal = activeModal.name.lowercase()
                val pairPort = pairingSession?.listenPort ?: 0
                val tsIp = AgentPairingProtocol.detectLocalAddresses().tailscaleIp ?: ""
                return "{\"ok\":true,\"version\":\"0.2.0\",\"workspace\":$ws,\"tiles\":$tiles,\"theme\":\"$themeSlug\",\"modal\":\"$modal\",\"pairingPort\":$pairPort,\"tailscaleIp\":\"$tsIp\",\"shieldsBlocked\":$shieldsBlockedCount}"
            }

            override fun switchWorkspace(index: Int): Boolean {
                scope.launch(Dispatchers.Main) { this@ShellState.switchWorkspace(index) }
                return true
            }

            override fun selectTheme(slug: String): Boolean {
                val match = themes.any { it.slug.equals(slug, ignoreCase = true) || it.id.equals(slug, ignoreCase = true) }
                if (!match) return false
                scope.launch(Dispatchers.Main) { this@ShellState.selectTheme(slug) }
                return true
            }

            override fun openTile(kind: String, title: String?, address: String?): Boolean {
                scope.launch(Dispatchers.Main) {
                    this@ShellState.openTile(kind, title ?: kind.replaceFirstChar { it.uppercase() }, address)
                }
                return true
            }

            override fun closeFocused(): Boolean {
                scope.launch(Dispatchers.Main) { performAction(ShellAction.CloseFocused) }
                return true
            }

            override fun openModal(name: String): Boolean {
                scope.launch(Dispatchers.Main) {
                    when (name.lowercase()) {
                        "none", "dismiss" -> performAction(ShellAction.DismissOverlay)
                        "menu" -> activeModal = ShellModal.OMARCHY_MENU
                        "apps", "appgrid" -> activeModal = ShellModal.APP_GRID
                        "themes" -> activeModal = ShellModal.THEME_SWITCHER
                        "plugins" -> activeModal = ShellModal.PLUGIN_STORE
                        "clipboard" -> activeModal = ShellModal.CLIPBOARD
                        "emoji" -> {
                            emojiInitialQuery = ""
                            activeModal = ShellModal.EMOJI_PICKER
                        }
                        "settings", "hosts" -> openSettings(SettingsTab.HOSTS)
                        "keys", "keybindings" -> activeModal = ShellModal.KEYBINDINGS
                        "calendar" -> toggleBarPanel(BarPanelKind.CALENDAR)
                        "network" -> toggleBarPanel(BarPanelKind.NETWORK)
                        "preview1" -> toggleWorkspacePreviewForPill(0)
                        "preview2" -> toggleWorkspacePreviewForPill(1)
                        else -> activeModal = ShellModal.OMARCHY_MENU
                    }
                }
                return true
            }

            override fun sendTextToTerminal(text: String): Boolean {
                scope.launch(Dispatchers.Main) {
                    sendBytesToFocusedTerminal(text.toByteArray(Charsets.UTF_8))
                }
                return true
            }

            override fun recentLogJson(): String {
                val escaped = serviceLog.recent(20).joinToString(",") { line ->
                    "\"" + line.replace("\\", "\\\\").replace("\"", "\\\"") + "\""
                }
                return "{\"ok\":true,\"entries\":[$escaped]}"
            }
        }
        val srv = ControlApiServer(
            delegate = delegate,
            port = 8491,
            onLog = { msg -> scope.launch(Dispatchers.Main) { serviceLog.write("control", msg) } },
        )
        controlApiPort = srv.start()
        controlApiServer = srv
    }

    fun stopControlApi() {
        controlApiServer?.close()
        controlApiServer = null
        controlApiPort = 0
    }

}
