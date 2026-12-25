package org.omarchypad.shell

import android.annotation.SuppressLint
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.JavascriptInterface
import android.webkit.WebChromeClient
import android.webkit.PermissionRequest
import android.webkit.ValueCallback
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import java.io.ByteArrayInputStream
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.platform.testTag
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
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
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import uniffi.opad_core.WmTilePlacement
import java.io.File

@Composable
fun TileContent(
    placement: WmTilePlacement,
    shell: ShellState,
    theme: LoadedTheme,
) {
    when (placement.kind) {
        "terminal" -> TerminalTile(placement = placement, shell = shell, theme = theme)
        "web" -> BrowserTile(placement = placement, shell = shell, theme = theme)
        "notes" -> NotesTile(placement = placement, shell = shell, theme = theme)
        "files" -> FilesTile(placement = placement, shell = shell, theme = theme)
        "games" -> GameVibesTile(shell = shell, theme = theme)
        "calculator" -> CalculatorTile(shell = shell, theme = theme)
        "pencil", "sketch" -> SketchTile(shell = shell, theme = theme)
        "viewer" -> ViewerTile(placement = placement, shell = shell, theme = theme)
        else -> TerminalTile(placement = placement, shell = shell, theme = theme)
    }
}

@Composable
private fun TerminalTile(
    placement: WmTilePlacement,
    shell: ShellState,
    theme: LoadedTheme,
) {
    if (shell.setupTuiActive) {
        SetupTuiTerminalView(shell = shell, theme = theme)
        return
    }
    val controller = remember(placement.id) { shell.terminalControllerFor(placement) }
    androidx.compose.runtime.LaunchedEffect(theme.id) {
        controller.applyTheme(theme.palette)
    }
    val installState = shell.rootfsInstallState

    Column(modifier = Modifier.fillMaxSize()) {
        if (installState is RootfsInstallState.Downloading || installState is RootfsInstallState.Extracting) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
                modifier = Modifier
                    .fillMaxWidth()
                    .height(24.dp)
                    .background(theme.surface)
                    .padding(horizontal = 8.dp),
            ) {
                val label = when (installState) {
                    is RootfsInstallState.Downloading ->
                        if (installState.percent >= 0) "Installing Arch Linux ARM: ${installState.percent}%"
                        else "Installing Arch Linux ARM: ${installState.bytesRead / (1024 * 1024)} MB"
                    is RootfsInstallState.Extracting ->
                        "Extracting Arch Linux ARM: ${installState.filesExtracted} files..."
                    else -> ""
                }
                Text(label, color = theme.accent, fontFamily = shell.fontFamily, fontSize = 10.sp)
                Text(
                    text = "Cancel",
                    color = theme.err,
                    fontFamily = shell.fontFamily,
                    fontSize = 10.sp,
                    fontWeight = FontWeight.Bold,
                    modifier = Modifier.clickable { shell.cancelArchInstall() },
                )
            }
        }
        AndroidView(
            factory = { ctx ->
                TerminalWebView(
                    context = ctx,
                    controller = controller,
                    onRequestFocusTile = { shell.focusTile(placement.id) },
                )
            },
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth(),
        )
    }
}

/**
 * Public JS bridge forwarding web `new Notification(title, { body })` calls to OPad `NotificationsDeck`
 * (mirroring `App/WebNotificationBridge.swift`).
 */
class OPadWebNotificationBridge(
    private val shell: ShellState,
    private val mainHandler: Handler = Handler(Looper.getMainLooper()),
) {
    @JavascriptInterface
    fun post(title: String, body: String) {
        mainHandler.post {
            shell.postNotification(
                title = title.ifBlank { "Web Notification" },
                detail = body.ifBlank { null },
                glyph = OPadGlyphs.tileGlyph("web"),
            )
        }
    }
}

@SuppressLint("SetJavaScriptEnabled")
@Composable
private fun BrowserTile(
    placement: WmTilePlacement,
    shell: ShellState,
    theme: LoadedTheme,
) {
    val isWebApp = !placement.title.equals("Browser", ignoreCase = true) && !placement.address.isNullOrBlank()
    var urlText by remember(placement.id) {
        mutableStateOf(shell.browserUrls[placement.id] ?: placement.address ?: "https://omarchy.org")
    }
    var webViewRef by remember(placement.id) { mutableStateOf<WebView?>(null) }
    var canGoBack by remember(placement.id) { mutableStateOf(false) }
    var canGoForward by remember(placement.id) { mutableStateOf(false) }
    var isLoading by remember(placement.id) { mutableStateOf(false) }
    var fullscreenView by remember(placement.id) { mutableStateOf<View?>(null) }
    var fullscreenCallback by remember(placement.id) { mutableStateOf<WebChromeClient.CustomViewCallback?>(null) }

    DisposableEffect(placement.id) {
        onDispose {
            shell.webViewRefs.remove(placement.id)
        }
    }

    fun navigate(raw: String) {
        val trimmed = raw.trim()
        val normalized = when {
            trimmed.startsWith("http://") || trimmed.startsWith("https://") -> trimmed
            trimmed.contains(".") && !trimmed.contains(" ") -> "https://$trimmed"
            else -> "https://duckduckgo.com/?q=${Uri.encode(trimmed)}"
        }
        urlText = normalized
        shell.browserUrls[placement.id] = normalized
        webViewRef?.loadUrl(normalized)
    }

    Column(modifier = Modifier.fillMaxSize().background(theme.bg).testTag("browser-tile")) {
        if (!isWebApp) {
            // Crisp 1:1 Omarchy BrowserChrome (back / forward / reload / URL bar / copy URL)
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .height(36.dp)
                    .background(theme.surface)
                    .border(1.dp, theme.fg.copy(alpha = 0.14f))
                    .testTag("browser-chrome")
                    .padding(horizontal = 8.dp),
            ) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .width(26.dp)
                        .height(24.dp)
                        .background(theme.bg)
                        .border(1.dp, theme.fg.copy(alpha = 0.16f))
                        .testTag("browser-back")
                        .clickable(enabled = canGoBack) { webViewRef?.goBack() },
                ) {
                    Text(
                        text = "‹",
                        color = if (canGoBack) theme.fg else theme.fgMuted.copy(alpha = 0.45f),
                        fontFamily = shell.fontFamily,
                        fontSize = 14.sp,
                        fontWeight = FontWeight.Bold,
                    )
                }
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .width(26.dp)
                        .height(24.dp)
                        .background(theme.bg)
                        .border(1.dp, theme.fg.copy(alpha = 0.16f))
                        .testTag("browser-forward")
                        .clickable(enabled = canGoForward) { webViewRef?.goForward() },
                ) {
                    Text(
                        text = "›",
                        color = if (canGoForward) theme.fg else theme.fgMuted.copy(alpha = 0.45f),
                        fontFamily = shell.fontFamily,
                        fontSize = 14.sp,
                        fontWeight = FontWeight.Bold,
                    )
                }
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .width(26.dp)
                        .height(24.dp)
                        .background(theme.bg)
                        .border(1.dp, theme.fg.copy(alpha = 0.16f))
                        .testTag("browser-reload")
                        .clickable {
                            if (isLoading) webViewRef?.stopLoading() else webViewRef?.reload()
                        },
                ) {
                    Text(
                        text = if (isLoading) "✕" else "↻",
                        color = theme.fg,
                        fontFamily = shell.fontFamily,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Bold,
                    )
                }
                BasicTextField(
                    value = urlText,
                    onValueChange = { urlText = it },
                    singleLine = true,
                    cursorBrush = SolidColor(theme.accent),
                    textStyle = TextStyle(
                        color = theme.fg,
                        fontFamily = shell.fontFamily,
                        fontSize = 11.sp,
                    ),
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Go),
                    keyboardActions = KeyboardActions(onGo = { navigate(urlText) }),
                    modifier = Modifier
                        .weight(1f)
                        .background(theme.bg)
                        .border(1.dp, theme.accent.copy(alpha = 0.45f))
                        .testTag("browser-url-bar")
                        .padding(horizontal = 8.dp, vertical = 5.dp),
                )
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .height(24.dp)
                        .background(theme.bg)
                        .border(1.dp, theme.fg.copy(alpha = 0.16f))
                        .clickable { shell.copyTextToClipboard(urlText, source = "Browser") }
                        .padding(horizontal = 8.dp),
                ) {
                    Text(
                        text = "Copy",
                        color = theme.fgMuted,
                        fontFamily = shell.fontFamily,
                        fontSize = 10.sp,
                    )
                }
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier
                        .height(24.dp)
                        .background(if (shell.shieldsEnabled) theme.accent.copy(alpha = 0.22f) else theme.bg)
                        .border(1.dp, if (shell.shieldsEnabled) theme.accent else theme.fg.copy(alpha = 0.16f))
                        .testTag("browser-shields")
                        .clickable {
                            shell.shieldsEnabled = !shell.shieldsEnabled
                            shell.serviceLog.write("shields", if (shell.shieldsEnabled) "Shields ON" else "Shields OFF")
                        }
                        .padding(horizontal = 7.dp),
                ) {
                    Text(
                        text = if (shell.shieldsEnabled) "Shield ${shell.shieldsBlockedCount}" else "Off",
                        color = if (shell.shieldsEnabled) theme.accent else theme.fgMuted,
                        fontFamily = shell.fontFamily,
                        fontSize = 10.sp,
                        fontWeight = FontWeight.Bold,
                    )
                }
            }
        }

        if (fullscreenView != null) {
            Box(modifier = Modifier.weight(1f).fillMaxWidth().background(theme.bg)) {
                AndroidView(
                    factory = { fullscreenView!! },
                    modifier = Modifier.fillMaxSize(),
                )
                Box(
                    modifier = Modifier
                        .align(Alignment.TopEnd)
                        .padding(10.dp)
                        .background(theme.bg.copy(alpha = 0.9f))
                        .border(1.dp, theme.accent)
                        .clickable {
                            fullscreenCallback?.onCustomViewHidden()
                            fullscreenView = null
                            fullscreenCallback = null
                        }
                        .padding(horizontal = 10.dp, vertical = 6.dp),
                ) {
                    Text(
                        text = "Exit Fullscreen (Esc)",
                        color = theme.fg,
                        fontFamily = shell.fontFamily,
                        fontSize = 11.sp,
                    )
                }
            }
        } else {
            AndroidView(
                factory = { ctx ->
                    WebView(ctx).apply {
                        layoutParams = ViewGroup.LayoutParams(
                            ViewGroup.LayoutParams.MATCH_PARENT,
                            ViewGroup.LayoutParams.MATCH_PARENT,
                        )
                        settings.javaScriptEnabled = true
                        settings.domStorageEnabled = true
                        settings.mixedContentMode = WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
                        CookieManager.getInstance().setAcceptCookie(true)
                        CookieManager.getInstance().setAcceptThirdPartyCookies(this, true)
                        addJavascriptInterface(OPadWebNotificationBridge(shell), "OPadWebNotif")
                        setOnLongClickListener { v ->
                            val hit = (v as? WebView)?.hitTestResult
                            val extra = hit?.extra
                            if (!extra.isNullOrBlank()) {
                                shell.copyTextToClipboard(extra, source = "Browser Link")
                                true
                            } else false
                        }
                        webChromeClient = object : WebChromeClient() {
                            override fun onShowCustomView(view: View?, callback: CustomViewCallback?) {
                                fullscreenView = view
                                fullscreenCallback = callback
                            }

                            override fun onHideCustomView() {
                                fullscreenView = null
                                fullscreenCallback = null
                            }

                            override fun onPermissionRequest(request: PermissionRequest?) {
                                if (request == null) return
                                shell.serviceLog.write("web", "Media permission requested: ${request.resources.joinToString()}")
                                request.deny()
                            }

                            override fun onShowFileChooser(
                                webView: WebView?,
                                filePathCallback: ValueCallback<Array<Uri>>?,
                                fileChooserParams: FileChooserParams?,
                            ): Boolean {
                                shell.serviceLog.write("web", "File picker requested")
                                filePathCallback?.onReceiveValue(null)
                                return true
                            }
                        }
                        webViewClient = object : WebViewClient() {
                            override fun shouldInterceptRequest(
                                view: WebView?,
                                request: WebResourceRequest?,
                            ): WebResourceResponse? {
                                val u = request?.url?.toString()
                                if (ShieldsBlocker.shouldBlock(u, shell.shieldsEnabled)) {
                                    if (u != null) shell.recordShieldsBlock(u)
                                    return WebResourceResponse("text/plain", "utf-8", 204, "Blocked", emptyMap(), ByteArrayInputStream(ByteArray(0)))
                                }
                                return super.shouldInterceptRequest(view, request)
                            }

                            override fun shouldOverrideUrlLoading(
                                view: WebView?,
                                request: WebResourceRequest?,
                            ): Boolean = false

                            override fun onPageStarted(view: WebView?, url: String?, favicon: android.graphics.Bitmap?) {
                                isLoading = true
                                canGoBack = view?.canGoBack() == true
                                canGoForward = view?.canGoForward() == true
                            }

                            override fun onPageFinished(view: WebView?, url: String?) {
                                isLoading = false
                                canGoBack = view?.canGoBack() == true
                                canGoForward = view?.canGoForward() == true
                                if (!url.isNullOrBlank()) {
                                    urlText = url
                                    shell.browserUrls[placement.id] = url
                                }
                                shell.pendingWebScroll.remove(placement.id)?.let { (sx, sy) ->
                                    if (sx > 0 || sy > 0) {
                                        shell.webScrollOffsets[placement.id] = sx.toDouble() to sy.toDouble()
                                        view?.evaluateJavascript("window.scrollTo($sx, $sy);", null)
                                    }
                                }
                                // Bridge browser window.Notification API to OPad NotificationsDeck
                                view?.evaluateJavascript(
                                    "if (window.OPadWebNotif && !window.__opadNotifPatched) { window.__opadNotifPatched = true; window.Notification = function(t, o){ window.OPadWebNotif.post(String(t||), String((o&&o.body)||)); }; window.Notification.permission = granted; window.Notification.requestPermission = function(){ return Promise.resolve(granted); }; }",
                                    null,
                                )
                            }
                        }
                        setOnScrollChangeListener { _, scrollX, scrollY, _, _ ->
                            shell.webScrollOffsets[placement.id] = scrollX.toDouble() to scrollY.toDouble()
                        }
                        if (shell.webDesktopMode[placement.id] == true) {
                            settings.userAgentString =
                                "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
                            settings.useWideViewPort = true
                            settings.loadWithOverviewMode = true
                        }
                        loadUrl(urlText)
                        shell.webViewRefs[placement.id] = this
                        webViewRef = this
                    }
                },
                modifier = Modifier.weight(1f).fillMaxWidth(),
            )
        }
    }
}

@Composable
private fun NotesTile(
    placement: WmTilePlacement,
    shell: ShellState,
    theme: LoadedTheme,
) {
    val file = remember(placement.id) {
        shell.noteFiles.getOrPut(placement.id) {
            File(shell.notesDir, "${placement.id}.md").apply {
                if (!exists()) writeText("# Notes\n\n")
            }
        }
    }
    var text by remember(placement.id) {
        mutableStateOf(runCatching { file.readText() }.getOrDefault(""))
    }

    Column(modifier = Modifier.fillMaxSize().background(theme.bg)) {
        if (!placement.floatingChrome)
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
            modifier = Modifier
                .fillMaxWidth()
                .height(26.dp)
                .background(theme.surface)
                .padding(horizontal = 10.dp),
        ) {
            Text(
                text = "󰠮 ${file.name}",
                color = theme.accent,
                fontFamily = shell.fontFamily,
                fontSize = 11.sp,
                fontWeight = FontWeight.SemiBold,
            )
            Text(
                text = "${text.length} chars · saved",
                color = theme.fgMuted,
                fontFamily = shell.fontFamily,
                fontSize = 10.sp,
            )
        }
        BasicTextField(
            value = text,
            onValueChange = { updated ->
                text = updated
                runCatching { file.writeText(updated) }
            },
            cursorBrush = SolidColor(theme.accent),
            textStyle = TextStyle(
                color = theme.fg,
                fontFamily = shell.fontFamily,
                fontSize = 13.sp,
                lineHeight = 19.sp,
            ),
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .padding(12.dp),
        )
    }
}

@Composable
private fun FilesTile(
    placement: WmTilePlacement,
    shell: ShellState,
    theme: LoadedTheme,
) {
    val context = LocalContext.current
    val rootDir = remember { context.filesDir }
    var currentDir by remember(placement.id) { mutableStateOf(rootDir) }
    var selectedFile by remember(placement.id) { mutableStateOf<File?>(null) }

    val entries = remember(currentDir) {
        currentDir.listFiles()
            ?.sortedWith(compareBy<File>({ !it.isDirectory }, { it.name.lowercase() }))
            .orEmpty()
    }

    Column(modifier = Modifier.fillMaxSize().background(theme.bg)) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier
                .fillMaxWidth()
                .height(28.dp)
                .background(theme.surface)
                .padding(horizontal = 10.dp),
        ) {
            if (currentDir != rootDir && currentDir.parentFile != null) {
                Text(
                    text = "󰁍 Up",
                    color = theme.accent,
                    fontFamily = shell.fontFamily,
                    fontSize = 11.sp,
                    modifier = Modifier.clickable {
                        selectedFile = null
                        currentDir = currentDir.parentFile ?: rootDir
                    },
                )
            }
            val relPath = currentDir.relativeToOrSelf(rootDir).path.ifEmpty { "~" }
            Text(
                text = "󰉋 $relPath",
                color = theme.fg,
                fontFamily = shell.fontFamily,
                fontSize = 11.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Spacer(modifier = Modifier.weight(1f))
            val defaultSftpHost = SshHostsBridge.resolveDefaultTarget(shell.savedHosts)
            if (defaultSftpHost != null) {
                val host = defaultSftpHost
                var sftpStatus by remember(host.id) { mutableStateOf("SFTP: ${host.name}") }
                Text(
                    text = sftpStatus,
                    color = theme.accent,
                    fontFamily = shell.fontFamily,
                    fontSize = 10.sp,
                    fontWeight = FontWeight.Bold,
                    modifier = Modifier
                        .clickable {
                            sftpStatus = "SFTP connecting…"
                            shell.postNotification("Folio SFTP", "Browsing ${host.username}@${host.hostname}", OPadGlyphs.tileGlyph("files"))
                        }
                        .padding(end = 10.dp),
                )
            }
            Text(
                text = "${entries.size} items",
                color = theme.fgMuted,
                fontFamily = shell.fontFamily,
                fontSize = 10.sp,
            )
        }

        Row(modifier = Modifier.weight(1f).fillMaxWidth()) {
            LazyColumn(
                modifier = Modifier
                    .weight(0.48f)
                    .fillMaxSize()
                    .padding(6.dp),
                verticalArrangement = Arrangement.spacedBy(2.dp),
            ) {
                items(entries, key = { it.absolutePath }) { entry ->
                    val isSelected = selectedFile?.absolutePath == entry.absolutePath
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .background(if (isSelected) theme.surface else theme.bg)
                            .clickable {
                                if (entry.isDirectory) {
                                    selectedFile = null
                                    currentDir = entry
                                } else {
                                    val n = entry.name.lowercase()
                                    if (n.endsWith(".png") || n.endsWith(".jpg") || n.endsWith(".jpeg") || n.endsWith(".webp") || n.endsWith(".pdf")) {
                                        shell.openTile("viewer", entry.name, entry.absolutePath)
                                    } else {
                                        selectedFile = entry
                                    }
                                }
                            }
                            .padding(horizontal = 8.dp, vertical = 6.dp),
                    ) {
                        Text(
                            text = if (entry.isDirectory) "󰉋" else "󰈙",
                            color = if (entry.isDirectory) theme.accent else theme.fgMuted,
                            fontFamily = shell.fontFamily,
                            fontSize = 12.sp,
                        )
                        Text(
                            text = entry.name,
                            color = if (isSelected) theme.accent else theme.fg,
                            fontFamily = shell.fontFamily,
                            fontSize = 11.sp,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
            }

            Box(
                modifier = Modifier
                    .width(1.dp)
                    .fillMaxSize()
                    .background(theme.muted.copy(alpha = 0.4f)),
            )

            Box(
                modifier = Modifier
                    .weight(0.52f)
                    .fillMaxSize()
                    .padding(10.dp),
            ) {
                val preview = selectedFile?.let { f ->
                    runCatching { f.readText().take(4096) }.getOrDefault("(binary file)")
                }
                Text(
                    text = preview ?: "Select a file to preview.",
                    color = if (preview != null) theme.fg else theme.fgMuted,
                    fontFamily = shell.fontFamily,
                    fontSize = 11.sp,
                )
            }
        }
    }
}

@SuppressLint("SetJavaScriptEnabled")
@Composable
private fun GameVibesTile(
    shell: ShellState,
    theme: LoadedTheme,
) {
    val paletteJson = remember(theme.id) {
        val hex = { c: UInt -> String.format("#%06x", c.toInt() and 0xFFFFFF) }
        val mode = if (theme.palette.isDark) "dark" else "light"
        """{"mode":"$mode","background":"${hex(theme.palette.bg)}","foreground":"${hex(theme.palette.fg)}","accent":"${hex(theme.palette.accent)}","muted":"${hex(theme.palette.muted)}"}"""
    }
    val url = "file:///android_asset/Games/vibes/vibes.html#palette=${Uri.encode(paletteJson)}"

    AndroidView(
        factory = { ctx ->
            WebView(ctx).apply {
                settings.javaScriptEnabled = true
                settings.domStorageEnabled = true
                settings.allowFileAccess = true
                @Suppress("DEPRECATION")
                settings.allowFileAccessFromFileURLs = true
                webViewClient = WebViewClient()
                loadUrl(url)
            }
        },
        modifier = Modifier.fillMaxSize(),
    )
}


@Composable
private fun SetupTuiTerminalView(
    shell: ShellState,
    theme: LoadedTheme,
) {
    val g = shell.leaderMode.glyph
    val hostText = shell.savedHosts.firstOrNull()?.let { "PAIRED: ${it.hostname}" } ?: "PAIR"
    val linuxText = if (shell.rootfsInstallState is RootfsInstallState.Ready) "READY" else "INSTALL"
    Column(
        verticalArrangement = Arrangement.spacedBy(2.dp),
        modifier = Modifier
            .fillMaxSize()
            .background(theme.bg.copy(alpha = 0.86f))
            .padding(horizontal = 14.dp, vertical = 10.dp),
    ) {
        Text("~ > /setup", color = theme.fgMuted, fontFamily = shell.fontFamily, fontSize = 11.sp)
        Spacer(Modifier.height(4.dp))
        Text("█▀█ █▀█ ▄▀█ █▀▄", color = theme.accent, fontFamily = shell.fontFamily, fontSize = 14.sp, fontWeight = FontWeight.Bold)
        Text("█▄█ █▀▀ █▀█ █▄▀", color = theme.accent, fontFamily = shell.fontFamily, fontSize = 14.sp, fontWeight = FontWeight.Bold)
        Text("OPad · Omarchy 4.6 for Fold   (Super = $g ${shell.leaderMode.label})", color = theme.fgMuted, fontFamily = shell.fontFamily, fontSize = 11.sp)
        Spacer(Modifier.height(6.dp))

        Text("── Permissions & Access ────────────────────────────────────", color = theme.fgMuted, fontFamily = shell.fontFamily, fontSize = 11.sp)
        SetupTuiRow(selected = true, checked = shell.biometricLockEnabled, title = "Biometric Lock", desc = "$g+⌃+L instant lock", badge = if (shell.biometricLockEnabled) "ENABLED" else "ALLOW", shell = shell, theme = theme) {
            shell.updateBiometricLock(!shell.biometricLockEnabled)
        }
        SetupTuiRow(selected = false, checked = true, title = "Local Network", desc = "LAN & Tailscale SSH hosts", badge = "READY", shell = shell, theme = theme) {}
        SetupTuiRow(selected = false, checked = shell.rootfsInstallState is RootfsInstallState.Ready, title = "Local Arch Linux", desc = "On-device proot rootfs", badge = linuxText, shell = shell, theme = theme) {
            shell.openSettings(SettingsTab.LOCAL_LINUX)
        }

        Spacer(Modifier.height(4.dp))
        Text("── Keyboard & Feel ─────────────────────────────────────────", color = theme.fgMuted, fontFamily = shell.fontFamily, fontSize = 11.sp)
        SetupTuiRow(selected = false, checked = shell.graveAsEscape, title = "Backtick ` -> Esc", desc = "Toggle right here", badge = if (shell.graveAsEscape) "ON" else "OFF", shell = shell, theme = theme) {
            shell.updateGraveAsEscape(!shell.graveAsEscape)
        }
        SetupTuiRow(selected = false, checked = shell.notesAutocorrect, title = "Notes Autocorrect", desc = "Off keeps code/markdown clean", badge = if (shell.notesAutocorrect) "ON" else "OFF", shell = shell, theme = theme) {
            shell.updateNotesAutocorrect(!shell.notesAutocorrect)
        }
        SetupTuiRow(selected = false, checked = true, title = "Super Key", desc = "Option/Alt avoids global search", badge = "${shell.leaderMode.glyph} ${shell.leaderMode.label.uppercase()}", shell = shell, theme = theme) {
            shell.openSettings(SettingsTab.INPUT)
        }

        Spacer(Modifier.height(4.dp))
        Text("── Launch ──────────────────────────────────────────────────", color = theme.fgMuted, fontFamily = shell.fontFamily, fontSize = 11.sp)
        SetupTuiRow(selected = false, checked = shell.savedHosts.isNotEmpty(), title = "SSH Host & Agent", desc = "Connect your Linux/Mac box", badge = hostText, shell = shell, theme = theme) {
            shell.openSettings(SettingsTab.HOSTS)
        }

        Spacer(Modifier.height(6.dp))
        Text("› Theme -> ${theme.name}  ·  Reopen anytime: /setup", color = theme.fgMuted, fontFamily = shell.fontFamily, fontSize = 10.sp)
        Spacer(Modifier.height(4.dp))
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("~ > ", color = theme.accent, fontFamily = shell.fontFamily, fontSize = 12.sp, fontWeight = FontWeight.Bold)
            Text("█", color = theme.fg, fontFamily = shell.fontFamily, fontSize = 12.sp)
        }
    }
}

@Composable
private fun SetupTuiRow(
    selected: Boolean,
    checked: Boolean,
    title: String,
    desc: String,
    badge: String,
    shell: ShellState,
    theme: LoadedTheme,
    onClick: () -> Unit,
) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .clickable { onClick() }
            .padding(vertical = 1.dp),
    ) {
        Text(
            text = if (selected) "  ▸ " else "    ",
            color = theme.accent,
            fontFamily = shell.fontFamily,
            fontSize = 11.sp,
            fontWeight = FontWeight.Bold,
        )
        Text(
            text = if (checked) "[✓] " else "[ ] ",
            color = if (checked) theme.ok else theme.fgMuted,
            fontFamily = shell.fontFamily,
            fontSize = 11.sp,
        )
        Text(
            text = title.padEnd(20),
            color = if (selected) theme.fg else theme.fg.copy(alpha = 0.90f),
            fontFamily = shell.fontFamily,
            fontSize = 11.sp,
            fontWeight = if (selected) FontWeight.Bold else FontWeight.Normal,
        )
        Text(
            text = desc,
            color = theme.fgMuted,
            fontFamily = shell.fontFamily,
            fontSize = 10.sp,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        Text(
            text = badge,
            color = if (checked) theme.ok else theme.accent,
            fontFamily = shell.fontFamily,
            fontSize = 10.sp,
            fontWeight = FontWeight.SemiBold,
        )
    }
}
