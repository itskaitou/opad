package org.omarchypad.shell

import android.annotation.SuppressLint
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Color as AndroidColor
import android.os.Handler
import android.os.Looper
import android.text.InputType
import android.util.Base64
import android.view.KeyCharacterMap
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputMethodManager
import android.util.Log
import android.view.ViewGroup
import android.webkit.ConsoleMessage
import android.webkit.JavascriptInterface
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.webkit.WebViewAssetLoader
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import uniffi.opad_core.ThemePalette
import java.io.InputStream
import java.util.concurrent.CopyOnWriteArrayList

enum class TerminalMode(val label: String) {
    DEMO_SHELL("local"),
    PROOT_ARCH("arch-proot"),
    ANDROID_SH("sh"),
    SSH_CONNECTING("ssh…"),
    SSH_CONNECTED("ssh"),
    WING_PTY_PROXY("wing-pty"),
}

/**
 * Owns one real VT100/24-bit xterm.js terminal tile with seamless switching between:
 *  1. Local Arch Linux (`proot`) when rootfs is installed
 *  2. Live SSH2 PTY (`SshSession`) for saved hosts or `ssh user@host[:port]`
 *  3. Local Android `/system/bin/sh` (`sh`)
 *  4. Interactive OPad DemoShell inside `xterm.js` (ANSI truecolor)
 */
class TerminalController(
    val tileId: String,
    private val context: Context,
    private val shell: ShellState,
    private val scope: CoroutineScope,
    private val initialHostAddress: String? = null,
) : AutoCloseable {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val pendingOutput = CopyOnWriteArrayList<ByteArray>()
    private var webView: WebView? = null
    private var webReady = false
    private var currentPalette: ThemePalette? = shell.currentTheme?.palette

    var mode by mutableStateOf(TerminalMode.DEMO_SHELL)
        private set
    var statusLabel by mutableStateOf("Terminal")
        private set

    @Volatile private var cols = 80
    @Volatile private var rows = 24
    @Volatile private var sshSession: SshSession? = null
    @Volatile var activeSshTarget: SshTarget? = null
        private set
    @Volatile private var localProcess: LocalProcessSession? = null
    @Volatile private var wingPtyStreamId: String? = null
    val activeWingPtyStreamId: String? get() = wingPtyStreamId
    @Volatile private var wingPtyStdinSender: ((ByteArray) -> Unit)? = null
    @Volatile private var wingPtyResizeSender: ((Int, Int) -> Unit)? = null

    /**
     * Resolves the SSH target profile for bidirectional Wing pane-throw fidelity:
     * prefers active SSH session target, then explicit tile address/alias, then default saved host if in SSH mode.
     */
    fun resolveSshTargetForThrow(): SshTarget? {
        activeSshTarget?.let { return it }
        if (!initialHostAddress.isNullOrBlank()) {
            val saved = SshHostsBridge.resolveHostAlias(initialHostAddress, shell.savedHosts)
                ?: shell.savedHosts.firstOrNull {
                    it.id == initialHostAddress || it.name.equals(initialHostAddress, ignoreCase = true)
                }
            if (saved != null) return saved
            SshTargetParser.parse(initialHostAddress)?.let { return it }
        }
        if (mode == TerminalMode.SSH_CONNECTED || mode == TerminalMode.SSH_CONNECTING) {
            return SshHostsBridge.resolveDefaultTarget(shell.savedHosts)
        }
        return null
    }
    private var readerJob: Job? = null
    private var started = false

    // DemoShell & inline password / interactive host picker state
    private val lineBuffer = StringBuilder()
    private var pendingPasswordTarget: SshTarget? = null
    private val passwordBuffer = StringBuilder()
    private var pendingHostPicker: List<SshTarget>? = null

    fun attachWebView(view: WebView) {
        webView = view
    }

    fun applyTheme(palette: ThemePalette) {
        currentPalette = palette
        if (!webReady) return
        val json = TerminalThemeBridge.toXtermThemeJson(palette, transparentBackground = true)
        val escaped = json.replace("\\", "\\\\").replace("'", "\\'")
        mainHandler.post {
            webView?.evaluateJavascript("window.opadTerminal && window.opadTerminal.setThemeJson('$escaped');", null)
        }
    }

    val isWebReady: Boolean get() = webReady

    fun handleHardwareKey(event: KeyEvent): Boolean {
        val view = webView as? TerminalWebView ?: return false
        return view.handleTerminalKey(event.keyCode, event)
    }

    fun onWebViewReady(initialCols: Int, initialRows: Int) {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post { onWebViewReady(initialCols, initialRows) }
            return
        }
        cols = initialCols.coerceIn(20, 400)
        rows = initialRows.coerceIn(6, 200)
        val firstReady = !webReady
        webReady = true
        currentPalette?.let { applyTheme(it) }
        flushPendingOutput()
        if (!started) {
            started = true
            startDefaultBackend()
        } else if (firstReady) {
            flushPendingOutput()
        }
    }

    fun onResize(newCols: Int, newRows: Int) {
        cols = newCols.coerceIn(10, 400)
        rows = newRows.coerceIn(4, 200)
        sshSession?.resize(cols, rows)
        if (mode == TerminalMode.WING_PTY_PROXY) {
            wingPtyResizeSender?.invoke(cols, rows)
        }
    }

    /**
     * Attaches this terminal tile directly to an offline Wing TCP PTY proxy stream
     * (e.g., iPad TinyEMU `opad-pty-mux`), rendering crisp 120 Hz vector text in xterm.js.
     */
    fun attachWingPtyProxy(
        streamId: String,
        label: String,
        onStdin: (ByteArray) -> Unit,
        onResize: (Int, Int) -> Unit,
    ) {
        teardownBackend()
        started = true
        wingPtyStreamId = streamId
        wingPtyStdinSender = onStdin
        wingPtyResizeSender = onResize
        mode = TerminalMode.WING_PTY_PROXY
        statusLabel = label.ifBlank { "Wing PTY" }
        writeAnsi("\u001b[1;34m[wing-pty]\u001b[0m \u001b[90mAttached to $statusLabel ($streamId)\u001b[0m\r\n")
        onResize(cols, rows)
    }

    fun feedWingPtyOutput(bytes: ByteArray) {
        if (bytes.isEmpty()) return
        emitBytes(bytes)
    }

    fun pasteFromClipboard() {
        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return
        val clip = cm.primaryClip?.getItemAt(0)?.coerceToText(context)?.toString().orEmpty()
        if (clip.isNotEmpty()) {
            onUserInput(clip.replace("\r\n", "\r").replace("\n", "\r").toByteArray(Charsets.UTF_8))
        }
    }

    private fun startDefaultBackend() {
        // Explicit host address requested?
        if (!initialHostAddress.isNullOrBlank()) {
            val saved = SshHostsBridge.resolveHostAlias(initialHostAddress, shell.savedHosts)
                ?: shell.savedHosts.firstOrNull {
                    it.id == initialHostAddress || it.name.equals(initialHostAddress, ignoreCase = true)
                }
            val parsed = saved ?: SshTargetParser.parse(initialHostAddress)
            if (parsed != null) {
                connectSsh(parsed)
                return
            }
        }
        // 1. Local Arch Linux rootfs installed -> launch straight into real local Arch Linux (proot)!
        if (shell.proot.isArchRootfsInstalled() && shell.proot.hasProotBinary()) {
            startProotArch()
            return
        }
        // 2. Saved SSH host configured -> connect straight to default host!
        val defaultHost = SshHostsBridge.resolveDefaultTarget(shell.savedHosts)
        if (defaultHost != null) {
            connectSsh(defaultHost)
            return
        }
        // 3. Interactive OPad DemoShell inside xterm.js
        enterDemoShell(showWelcome = true)
    }

    fun startProotArch() {
        teardownBackend()
        if (!shell.proot.hasProotBinary()) {
            writeAnsi("\r\n\u001b[31mproot binary missing in APK jniLibs.\u001b[0m\r\n")
            enterDemoShell(showWelcome = false)
            return
        }
        if (!shell.proot.isArchRootfsInstalled()) {
            writeAnsi("\r\n\u001b[33mLocal Arch Linux rootfs is not installed yet.\u001b[0m\r\n")
            writeAnsi("Run \u001b[1;36minstall-linux\u001b[0m to download Arch Linux ARM (aarch64) or \u001b[1;36msh\u001b[0m for Android shell.\r\n")
            enterDemoShell(showWelcome = false)
            return
        }
        mode = TerminalMode.PROOT_ARCH
        statusLabel = "Terminal · arch-proot"
        writeAnsi("\u001b[1;32m[proot]\u001b[0m Starting local Arch Linux ARM (aarch64)...\r\n")
        try {
            val proc = shell.proot.startArchSession(
                cols = cols,
                rows = rows,
                hosts = shell.savedHosts,
                remoteCommands = shell.effectiveRemoteCommands(),
            )
            localProcess = proc
            startStreamReader(proc.inputStream) {
                writeAnsi("\r\n\u001b[33m[proot exited]\u001b[0m Returning to OPad shell.\r\n")
                enterDemoShell(showWelcome = false)
            }
        } catch (t: Throwable) {
            writeAnsi("\r\n\u001b[31m[proot error]\u001b[0m ${t.message}\r\n")
            enterDemoShell(showWelcome = false)
        }
    }

    fun startAndroidShell() {
        teardownBackend()
        mode = TerminalMode.ANDROID_SH
        statusLabel = "Terminal · sh"
        writeAnsi("\u001b[1;36m[local]\u001b[0m Starting /system/bin/sh...\r\n")
        try {
            val proc = shell.proot.startAndroidShellSession(cols, rows)
            localProcess = proc
            startStreamReader(proc.inputStream) {
                writeAnsi("\r\n\u001b[33m[sh exited]\u001b[0m\r\n")
                enterDemoShell(showWelcome = false)
            }
        } catch (t: Throwable) {
            writeAnsi("\r\n\u001b[31m[sh error]\u001b[0m ${t.message}\r\n")
            enterDemoShell(showWelcome = false)
        }
    }

    fun connectSsh(target: SshTarget, explicitPassword: String? = null) {
        teardownBackend()
        activeSshTarget = target
        val storedPassword = explicitPassword ?: shell.credentials.readPassword(target.id)
        val storedKey = shell.credentials.readPrivateKey(target.id)
        if (storedPassword == null && storedKey == null) {
            mode = TerminalMode.DEMO_SHELL
            pendingPasswordTarget = target
            passwordBuffer.clear()
            writeAnsi("\r\n\u001b[1;34m[ssh]\u001b[0m ${target.username}@${target.hostname}:${target.port} password (Enter to connect, Esc to cancel): ")
            return
        }

        mode = TerminalMode.SSH_CONNECTING
        statusLabel = "SSH · ${target.hostname}…"
        writeAnsi("\r\n\u001b[1;34m[ssh]\u001b[0m Connecting to ${target.username}@${target.hostname}:${target.port}...\r\n")

        readerJob = scope.launch(Dispatchers.IO) {
            try {
                val sess = SshSession(
                    target = target,
                    password = storedPassword,
                    privateKeyPem = storedKey,
                    initialCols = cols,
                    initialRows = rows,
                )
                sshSession = sess
                val stream = sess.connect()
                mainHandler.post {
                    mode = TerminalMode.SSH_CONNECTED
                    statusLabel = "SSH · ${target.name}"
                }
                if (explicitPassword != null) {
                    shell.credentials.savePassword(target.id, explicitPassword)
                }
                pumpStream(stream)
                mainHandler.post {
                    writeAnsi("\r\n\u001b[33m[ssh disconnected from ${target.hostname}]\u001b[0m\r\n")
                    enterDemoShell(showWelcome = false)
                }
            } catch (t: Throwable) {
                mainHandler.post {
                    writeAnsi("\r\n\u001b[31m[ssh error]\u001b[0m ${t.message ?: "Connection failed"}\r\n")
                    enterDemoShell(showWelcome = false)
                }
            }
        }
    }

    private fun startStreamReader(stream: InputStream, onClosed: () -> Unit) {
        readerJob?.cancel()
        readerJob = scope.launch(Dispatchers.IO) {
            pumpStream(stream)
            mainHandler.post { onClosed() }
        }
    }

    private fun pumpStream(stream: InputStream) {
        val buf = ByteArray(8192)
        try {
            while (true) {
                val n = stream.read(buf)
                if (n <= 0) break
                val copy = buf.copyOf(n)
                emitBytes(copy)
            }
        } catch (_: Throwable) {
        }
    }

    private fun enterDemoShell(showWelcome: Boolean) {
        teardownBackend()
        mode = TerminalMode.DEMO_SHELL
        statusLabel = "Terminal"
        pendingPasswordTarget = null
        pendingHostPicker = null
        lineBuffer.clear()
        if (showWelcome) {
            writeAnsi("\u001b[1;34mOPad · Omarchy 4.6\u001b[0m \u001b[90m(opad-core ${uniffi.opad_core.coreVersion()} · xterm.js)\u001b[0m\r\n")
            writeAnsi("\u001b[90mSuper+Space Menu · Super+Ctrl+T Themes · Super+L Layout · Super+K Keys\u001b[0m\r\n\r\n")
            writeAnsi("  \u001b[1;32m1\u001b[0m \u001b[1march\u001b[0m / \u001b[1minstall-linux\u001b[0m  Bootstrap local Arch Linux ARM (proot)\r\n")
            writeAnsi("  \u001b[1;32m2\u001b[0m \u001b[1mssh user@host\u001b[0m        Connect live to any Mac / Linux / Tailscale host\r\n")
            writeAnsi("  \u001b[1;32m3\u001b[0m \u001b[1msh\u001b[0m                   Open local Android shell\r\n")
            writeAnsi("  \u001b[1;32m4\u001b[0m \u001b[1mtheme\u001b[0m · \u001b[1mplugins\u001b[0m · \u001b[1mhosts\u001b[0m · \u001b[1mkeys\u001b[0m · \u001b[1mtour\u001b[0m\r\n\r\n")
        }
        writePrompt()
    }

    private fun writePrompt() {
        writeAnsi("\u001b[1;34mopad\u001b[0m \u001b[1;32m❯\u001b[0m ")
    }

    fun onUserInput(bytes: ByteArray) {
        val effective = if (shell.stickyCtrl || shell.stickyOpt) {
            val out = QuickKeysEncoder.applyStickyModifiers(bytes, shell.stickyCtrl, shell.stickyOpt)
            mainHandler.post { shell.clearStickyQuickModifiers() }
            out
        } else {
            bytes
        }
        when (mode) {
            TerminalMode.SSH_CONNECTED, TerminalMode.SSH_CONNECTING -> {
                scope.launch(Dispatchers.IO) { sshSession?.write(effective) }
                return
            }
            TerminalMode.PROOT_ARCH, TerminalMode.ANDROID_SH -> {
                scope.launch(Dispatchers.IO) { localProcess?.write(effective) }
                return
            }
            TerminalMode.WING_PTY_PROXY -> {
                wingPtyStdinSender?.invoke(effective)
                return
            }
            TerminalMode.DEMO_SHELL -> handleDemoShellBytes(effective)
        }
    }

    private fun handleDemoShellBytes(bytes: ByteArray) {
        val text = String(bytes, Charsets.UTF_8)
        for (ch in text) {
            val hostPicker = pendingHostPicker
            if (hostPicker != null) {
                when (ch) {
                    '\u001b', '\u0003', 'q', 'Q' -> {
                        pendingHostPicker = null
                        lineBuffer.clear()
                        writeAnsi("\r\n")
                        writePrompt()
                    }
                    '\r', '\n' -> {
                        val choice = lineBuffer.toString().trim().toIntOrNull()
                        lineBuffer.clear()
                        pendingHostPicker = null
                        writeAnsi("\r\n")
                        if (choice != null && choice in 1..hostPicker.size) {
                            connectSsh(hostPicker[choice - 1])
                        } else {
                            writePrompt()
                        }
                    }
                    in '1'..'9' -> {
                        if (lineBuffer.isEmpty() && hostPicker.size <= 9) {
                            val idx = ch - '1'
                            pendingHostPicker = null
                            writeAnsi("$ch\r\n")
                            if (idx in hostPicker.indices) {
                                connectSsh(hostPicker[idx])
                            } else {
                                writePrompt()
                            }
                        } else {
                            lineBuffer.append(ch)
                            writeAnsi(ch.toString())
                        }
                    }
                    '\u007f', '\b' -> {
                        if (lineBuffer.isNotEmpty()) {
                            lineBuffer.deleteCharAt(lineBuffer.length - 1)
                            writeAnsi("\b \b")
                        }
                    }
                    else -> if (ch.isDigit()) {
                        lineBuffer.append(ch)
                        writeAnsi(ch.toString())
                    }
                }
                continue
            }

            val pwTarget = pendingPasswordTarget
            if (pwTarget != null) {
                when (ch) {
                    '\r', '\n' -> {
                        val pw = passwordBuffer.toString()
                        passwordBuffer.clear()
                        pendingPasswordTarget = null
                        writeAnsi("\r\n")
                        connectSsh(pwTarget, explicitPassword = pw)
                    }
                    '\u001b', '\u0003' -> {
                        passwordBuffer.clear()
                        pendingPasswordTarget = null
                        writeAnsi("^C\r\n")
                        writePrompt()
                    }
                    '\u007f', '\b' -> {
                        if (passwordBuffer.isNotEmpty()) passwordBuffer.deleteCharAt(passwordBuffer.length - 1)
                    }
                    else -> if (!ch.isISOControl()) passwordBuffer.append(ch)
                }
                continue
            }

            when (ch) {
                '\r', '\n' -> {
                    val cmd = lineBuffer.toString().trim()
                    lineBuffer.clear()
                    writeAnsi("\r\n")
                    executeDemoCommand(cmd)
                }
                '\u0003' -> {
                    lineBuffer.clear()
                    if (shell.rootfsInstallState is RootfsInstallState.Downloading ||
                        shell.rootfsInstallState is RootfsInstallState.Extracting
                    ) {
                        shell.cancelArchInstall()
                        writeAnsi("^C (cancelled Arch rootfs install)\r\n")
                    } else {
                        writeAnsi("^C\r\n")
                    }
                    writePrompt()
                }
                '\u007f', '\b' -> {
                    if (lineBuffer.isNotEmpty()) {
                        lineBuffer.deleteCharAt(lineBuffer.length - 1)
                        writeAnsi("\b \b")
                    }
                }
                else -> if (!ch.isISOControl()) {
                    lineBuffer.append(ch)
                    writeAnsi(ch.toString())
                }
            }
        }
    }

    private fun executeDemoCommand(cmd: String) {
        if (cmd.isEmpty()) {
            writePrompt()
            return
        }
        val parts = cmd.split(Regex("\\s+")).filter { it.isNotEmpty() }
        when (parts[0].lowercase()) {
            "/setup", "setup", "/opad", "pair" -> {
                val sess = shell.startPairingServer()
                renderLiveSetupAndPairingInXterm(sess)
                writePrompt()
            }
            "help", "?" -> {
                writeAnsi("  \u001b[1march\u001b[0m | \u001b[1minstall-linux\u001b[0m  Local Arch Linux ARM (proot)\r\n")
                writeAnsi("  \u001b[1mssh <alias|user@host>\u001b[0m Live SSH2 PTY session\r\n")
                writeAnsi("  \u001b[1mhosts [--plain|--ui]\u001b[0m  List & connect saved SSH hosts (alias: ssh-help)\r\n")
                writeAnsi("  \u001b[1msh\u001b[0m                     Local Android /system/bin/sh\r\n")
                writeAnsi("  \u001b[1mtheme [slug]\u001b[0m           Roll or select Omarchy theme\r\n")
                writeAnsi("  \u001b[1mlayout\u001b[0m                 Cycle Dwindle / Floating / Scrolling\r\n")
                writeAnsi("  \u001b[1mplugins\u001b[0m                Open PR-backed Plugin Store\r\n")
                writeAnsi("  \u001b[1mkeys\u001b[0m | \u001b[1mtour\u001b[0m | \u001b[1mclear\u001b[0m    Cheat sheet / overview / clear\r\n")
                val cmds = shell.effectiveRemoteCommands()
                if (cmds.isNotEmpty()) {
                    writeAnsi("  \u001b[1mQuick remote:\u001b[0m          ${cmds.joinToString(", ")} [alias] [args...]\r\n")
                }
                writePrompt()
            }
            "clear" -> {
                mainHandler.post { webView?.evaluateJavascript("window.opadTerminal && window.opadTerminal.clear();", null) }
                writePrompt()
            }
            "sh", "local" -> startAndroidShell()
            "arch" -> {
                if (shell.proot.isArchRootfsInstalled()) {
                    startProotArch()
                } else {
                    triggerArchInstall()
                }
            }
            "install-linux" -> triggerArchInstall()
            "ssh" -> {
                val parsedDirect = SshTargetParser.parse(cmd)
                if (parsedDirect != null) {
                    connectSsh(parsedDirect)
                } else if (parts.size >= 2 && !parts[1].startsWith("-")) {
                    val resolvedAlias = SshHostsBridge.resolveHostAlias(parts[1], shell.savedHosts)
                    if (resolvedAlias != null) {
                        val remoteTail = parts.drop(2).joinToString(" ").trim().ifEmpty { null }
                        connectSsh(if (remoteTail != null) resolvedAlias.copy(attachCommand = remoteTail) else resolvedAlias)
                    } else {
                        writeAnsi("\u001b[31mssh:\u001b[0m unknown host alias '${parts[1]}' (run \u001b[1mhosts\u001b[0m or \u001b[1mssh user@host\u001b[0m)\r\n")
                        writePrompt()
                    }
                } else {
                    writeAnsi("\u001b[31mUsage:\u001b[0m ssh <alias> | ssh [-p port] user@host[:port]\r\n")
                    writePrompt()
                }
            }
            "hosts", "ssh-help" -> {
                val flags = parts.drop(1)
                if ("--ui" in flags) {
                    mainHandler.post { shell.activeModal = ShellModal.HOSTS_AND_LINUX }
                    writeAnsi("Opened Hosts & Local Linux setup.\r\n")
                    writePrompt()
                } else {
                    val table = SshHostsBridge.formatHostsPlainTable(shell.savedHosts, shell.effectiveRemoteCommands())
                    writeAnsi(table.replace("\n", "\r\n") + "\r\n")
                    val plain = "--plain" in flags
                    if (!plain && shell.savedHosts.isNotEmpty()) {
                        pendingHostPicker = shell.savedHosts
                        writeAnsi("\u001b[90mSelect 1-${shell.savedHosts.size} to connect (q/Enter to cancel):\u001b[0m ")
                    } else {
                        writePrompt()
                    }
                }
            }
            "connect" -> {
                mainHandler.post { shell.activeModal = ShellModal.HOSTS_AND_LINUX }
                writeAnsi("Opened Hosts & Local Linux setup.\r\n")
                writePrompt()
            }
            "theme" -> {
                mainHandler.post {
                    if (parts.size >= 2) {
                        shell.selectTheme(parts[1])
                    } else {
                        val dark = shell.themes.filter { it.palette.isDark }
                        val idx = dark.indexOfFirst { it.id == shell.currentTheme?.id }
                        dark.getOrNull((idx + 1) % dark.size.coerceAtLeast(1))?.let { shell.selectTheme(it.id) }
                    }
                }
                writeAnsi("Theme updated.\r\n")
                writePrompt()
            }
            "layout" -> {
                mainHandler.post { shell.performAction(ShellAction.CycleLayout(false)) }
                writeAnsi("Cycled workspace layout.\r\n")
                writePrompt()
            }
            "plugins" -> {
                mainHandler.post { shell.performAction(ShellAction.OpenPluginStore) }
                writeAnsi("Opened Plugin Store.\r\n")
                writePrompt()
            }
            "keys" -> {
                mainHandler.post { shell.performAction(ShellAction.OpenKeybindings) }
                writeAnsi("Opened Keybindings.\r\n")
                writePrompt()
            }
            "tour" -> {
                writeAnsi("\u001b[1;36mOPad Tour:\u001b[0m 24 Omarchy 4.6 themes · BSP/Floating/Scrolling · Workspace Hover Preview · Plugin Store · Local Arch Linux (proot) + Live SSH.\r\n")
                writePrompt()
            }
            else -> {
                val configuredRemoteCmds = shell.effectiveRemoteCommands()
                if (parts[0] in configuredRemoteCmds) {
                    val (resolution, target) = SshHostsBridge.resolveRemoteCommandForTargets(
                        command = parts[0],
                        args = parts.drop(1),
                        hosts = shell.savedHosts,
                    )
                    if (resolution.ok && target != null) {
                        connectSsh(target)
                    } else {
                        writeAnsi("\u001b[33m${resolution.guidance ?: "No SSH host available."}\u001b[0m\r\n")
                        writePrompt()
                    }
                } else {
                    writeAnsi("\u001b[31mopad:\u001b[0m unknown command '${parts[0]}' (try \u001b[1mhelp\u001b[0m, \u001b[1mhosts\u001b[0m, \u001b[1march\u001b[0m, \u001b[1mssh <alias>\u001b[0m, or \u001b[1msh\u001b[0m)\r\n")
                    writePrompt()
                }
            }
        }
    }

    private fun renderLiveSetupAndPairingInXterm(sess: PairingSession) {
        val leader = "${shell.leaderMode.glyph} ${shell.leaderMode.label}"
        val hostCount = shell.savedHosts.size
        val archStatus = if (shell.proot.isArchRootfsInstalled()) "INSTALLED" else "READY (run: arch)"
        val out = buildString {
            append("\u001b[1;36m")
            append("  ██████╗ ██████╗  █████╗ ██████╗ \r\n")
            append(" ██╔═══██╗██╔══██╗██╔══██╗██╔══██╗\r\n")
            append("  ██████╔╝██║     ██║  ██║██████╔╝\r\n")
            append("\u001b[0m")
            append("\u001b[90mOPad · Omarchy 4.6 for Fold   (Super = $leader)\u001b[0m\r\n\r\n")
            append("\u001b[1;34m── Zero-Form Agent Pairing (LIVE) ──────────────────────────\u001b[0m\r\n")
            append("  \u001b[1;32m● LISTENING\u001b[0m   \u001b[1m${sess.displayIp}:${sess.listenPort}\u001b[0m   Code: \u001b[1;33m${sess.code}\u001b[0m\r\n")
            append("  \u001b[90mEndpoints: GET /pubkey?code=${sess.code}  ·  POST /pair\u001b[0m\r\n")
            append("  \u001b[36m${sess.curlCommand}\u001b[0m\r\n\r\n")
            append("\u001b[1;34m── Environment & Keyboard ──────────────────────────────────\u001b[0m\r\n")
            append("  [✓] Super Key         $leader (Meta+Space stays free)\r\n")
            append("  [${if (shell.graveAsEscape) "✓" else " "}] Backtick ` -> Esc  ${if (shell.graveAsEscape) "ON" else "OFF"}\r\n")
            append("  [${if (hostCount > 0) "✓" else " "}] SSH Hosts         ${if (hostCount > 0) "$hostCount paired" else "Waiting on :${sess.listenPort}"}\r\n")
            append("  [${if (shell.proot.isArchRootfsInstalled()) "✓" else " "}] Local Arch Linux  $archStatus\r\n\r\n")
            append("\u001b[90mCommands: ssh user@host · arch · sh · theme · keys · help\u001b[0m\r\n")
        }
        writeAnsi(out)
    }

    private fun triggerArchInstall() {
        writeAnsi("\u001b[1;36m[arch]\u001b[0m Bootstrapping Arch Linux ARM (aarch64) into app storage (Ctrl+C to cancel)...\r\n")
        shell.startArchInstall { state ->
            when (state) {
                is RootfsInstallState.Downloading -> {
                    val mb = state.bytesRead / (1024 * 1024)
                    val pct = if (state.percent >= 0) "${state.percent}%" else "${mb} MB"
                    writeAnsi("\r\u001b[K\u001b[36mDownloading ArchLinuxARM-aarch64-latest.tar.gz: $pct\u001b[0m")
                }
                is RootfsInstallState.Extracting -> {
                    writeAnsi("\r\u001b[K\u001b[36mExtracting rootfs: ${state.filesExtracted} entries...\u001b[0m")
                }
                RootfsInstallState.Ready -> {
                    writeAnsi("\r\n\u001b[1;32m[arch]\u001b[0m Rootfs ready! Launching proot...\r\n")
                    startProotArch()
                }
                RootfsInstallState.Cancelled -> {
                    writeAnsi("\r\n\u001b[33m[arch]\u001b[0m Installation cancelled.\r\n")
                    writePrompt()
                }
                is RootfsInstallState.Failed -> {
                    writeAnsi("\r\n\u001b[31m[arch]\u001b[0m Install failed: ${state.reason}\r\n")
                    writePrompt()
                }
                RootfsInstallState.Idle -> Unit
            }
        }
    }

    fun writeAnsi(text: String) {
        emitBytes(text.toByteArray(Charsets.UTF_8))
    }

    private fun emitBytes(bytes: ByteArray) {
        if (!webReady) {
            pendingOutput += bytes
            return
        }
        val b64 = Base64.encodeToString(bytes, Base64.NO_WRAP)
        mainHandler.post {
            webView?.evaluateJavascript("window.opadTerminal && window.opadTerminal.writeBase64('$b64');", null)
        }
    }

    private fun flushPendingOutput() {
        val batch = pendingOutput.toList()
        pendingOutput.clear()
        for (chunk in batch) {
            emitBytes(chunk)
        }
    }

    private fun teardownBackend() {
        readerJob?.cancel()
        readerJob = null
        sshSession?.close()
        sshSession = null
        activeSshTarget = null
        wingPtyStreamId = null
        localProcess?.close()
        localProcess = null
    }

    override fun close() {
        teardownBackend()
        webView = null
    }
}

/**
 * Custom WebView hosting `xterm.js` with clean Android IME & hardware keyboard routing
 * (zero Chromium double-echo; lets Super/Meta WM chords bubble to MainActivity).
 */
/**
 * Public top-level JS bridge class so Android ART / Chromium WebView reflection
 * reliably exposes `@JavascriptInterface` methods and dispatches onto the main looper.
 */
class OPadTerminalJsBridge(
    private val controller: TerminalController,
    private val mainHandler: Handler = Handler(Looper.getMainLooper()),
) {
    @JavascriptInterface
    fun onReady(cols: Int, rows: Int) {
        Log.d("OPadTerminal", "JS bridge onReady cols=$cols rows=$rows")
        mainHandler.post { controller.onWebViewReady(cols, rows) }
    }

    @JavascriptInterface
    fun onResize(cols: Int, rows: Int) {
        mainHandler.post { controller.onResize(cols, rows) }
    }
}

@SuppressLint("SetJavaScriptEnabled", "ViewConstructor")
class TerminalWebView(
    context: Context,
    private val controller: TerminalController,
    private val onRequestFocusTile: () -> Unit,
) : WebView(context) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val assetLoader = WebViewAssetLoader.Builder()
        .addPathHandler("/assets/", WebViewAssetLoader.AssetsPathHandler(context))
        .build()

    init {
        layoutParams = ViewGroup.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.MATCH_PARENT,
        )
        setBackgroundColor(AndroidColor.TRANSPARENT)
        isFocusable = true
        isFocusableInTouchMode = true
        settings.javaScriptEnabled = true
        settings.domStorageEnabled = true
        settings.allowFileAccess = true
        @Suppress("DEPRECATION")
        settings.allowFileAccessFromFileURLs = true
        runCatching { WebView.setWebContentsDebuggingEnabled(true) }

        webChromeClient = object : WebChromeClient() {
            override fun onConsoleMessage(msg: ConsoleMessage): Boolean {
                Log.d("OPadTerminal", "JS [${msg.messageLevel()}] ${msg.sourceId()}:${msg.lineNumber()} ${msg.message()}")
                return true
            }
        }

        webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(
                view: WebView,
                request: WebResourceRequest,
            ): WebResourceResponse? {
                return assetLoader.shouldInterceptRequest(request.url)
            }

            override fun onPageFinished(view: WebView, url: String?) {
                super.onPageFinished(view, url)
                Log.d("OPadTerminal", "onPageFinished url=$url ready=${controller.isWebReady}")
                if (!controller.isWebReady) {
                    view.evaluateJavascript(
                        "window.opadTerminal && window.opadTerminal.notifyReady && window.opadTerminal.notifyReady();",
                        null,
                    )
                    mainHandler.postDelayed({
                        if (!controller.isWebReady) {
                            Log.w("OPadTerminal", "Fallback onWebViewReady after page load")
                            controller.onWebViewReady(80, 24)
                        }
                    }, 250L)
                }
            }
        }

        addJavascriptInterface(OPadTerminalJsBridge(controller, mainHandler), "OPadTerminalBridge")
        controller.attachWebView(this)
        loadUrl("https://appassets.androidplatform.net/assets/terminal/index.html")
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        post { requestFocus() }
    }

    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (event.actionMasked == MotionEvent.ACTION_DOWN) {
            onRequestFocusTile()
            requestFocus()
        }
        val handled = super.onTouchEvent(event)
        if (event.actionMasked == MotionEvent.ACTION_UP) {
            onRequestFocusTile()
            requestFocus()
            post {
                context.getSystemService(InputMethodManager::class.java)
                    ?.showSoftInput(this, InputMethodManager.SHOW_IMPLICIT)
            }
        }
        return handled
    }

    override fun onCheckIsTextEditor(): Boolean = true

    override fun onCreateInputConnection(outAttrs: EditorInfo): InputConnection {
        outAttrs.inputType = InputType.TYPE_CLASS_TEXT or
            InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD or
            InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
        outAttrs.imeOptions = EditorInfo.IME_ACTION_NONE or
            EditorInfo.IME_FLAG_NO_EXTRACT_UI or
            EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
        return object : BaseInputConnection(this, false) {
            private var composing = ""

            override fun commitText(text: CharSequence?, newCursorPosition: Int): Boolean {
                composing = ""
                val clean = text?.toString().orEmpty().replace("\r\n", "\r").replace("\n", "\r")
                if (clean.isNotEmpty()) controller.onUserInput(clean.toByteArray(Charsets.UTF_8))
                return true
            }

            override fun setComposingText(text: CharSequence?, newCursorPosition: Int): Boolean {
                composing = text?.toString().orEmpty()
                return true
            }

            override fun finishComposingText(): Boolean {
                val t = composing
                composing = ""
                if (t.isNotEmpty()) controller.onUserInput(t.toByteArray(Charsets.UTF_8))
                return true
            }

            override fun deleteSurroundingText(beforeLength: Int, afterLength: Int): Boolean {
                if (composing.isNotEmpty()) {
                    composing = composing.dropLast(beforeLength.coerceAtLeast(0))
                } else if (beforeLength in 1..256) {
                    controller.onUserInput(ByteArray(beforeLength) { 0x7F })
                }
                if (afterLength in 1..256) {
                    controller.onUserInput("\u001b[3~".repeat(afterLength).toByteArray(Charsets.UTF_8))
                }
                return true
            }

            override fun sendKeyEvent(event: KeyEvent): Boolean {
                if (event.action == KeyEvent.ACTION_DOWN) {
                    finishComposingText()
                    return handleTerminalKey(event.keyCode, event)
                }
                return true
            }

            override fun performEditorAction(editorAction: Int): Boolean {
                finishComposingText()
                controller.onUserInput(byteArrayOf(0x0D))
                return true
            }
        }
    }

    internal fun handleTerminalKey(keyCode: Int, event: KeyEvent): Boolean {
        // Let Super/Meta WM chords propagate untouched.
        if (event.isMetaPressed) return false

        // Ctrl+Shift+V paste
        if (event.isCtrlPressed && event.isShiftPressed && keyCode == KeyEvent.KEYCODE_V) {
            controller.pasteFromClipboard()
            return true
        }

        val seq = when (keyCode) {
            KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> "\r"
            KeyEvent.KEYCODE_DEL -> "\u007f"
            KeyEvent.KEYCODE_FORWARD_DEL -> "\u001b[3~"
            KeyEvent.KEYCODE_TAB -> if (event.isShiftPressed) "\u001b[Z" else "\t"
            KeyEvent.KEYCODE_ESCAPE -> "\u001b"
            KeyEvent.KEYCODE_DPAD_UP -> "\u001b[A"
            KeyEvent.KEYCODE_DPAD_DOWN -> "\u001b[B"
            KeyEvent.KEYCODE_DPAD_RIGHT -> "\u001b[C"
            KeyEvent.KEYCODE_DPAD_LEFT -> "\u001b[D"
            KeyEvent.KEYCODE_MOVE_HOME -> "\u001b[H"
            KeyEvent.KEYCODE_MOVE_END -> "\u001b[F"
            KeyEvent.KEYCODE_PAGE_UP -> "\u001b[5~"
            KeyEvent.KEYCODE_PAGE_DOWN -> "\u001b[6~"
            else -> {
                val cp = event.getUnicodeChar(
                    event.metaState and KeyEvent.META_CTRL_MASK.inv() and KeyEvent.META_ALT_MASK.inv(),
                )
                if (cp <= 0 || (cp and KeyCharacterMap.COMBINING_ACCENT) != 0) return false
                if (!event.isCtrlPressed && !event.isAltPressed) {
                    String(Character.toChars(cp))
                } else {
                    val word = if (event.isCtrlPressed && cp in 64..127) {
                        (cp and 31).toChar().toString()
                    } else {
                        String(Character.toChars(cp))
                    }
                    if (event.isAltPressed) "\u001b$word" else word
                }
            }
        }
        controller.onUserInput(seq.toByteArray(Charsets.UTF_8))
        return true
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        return handleTerminalKey(keyCode, event) || super.onKeyDown(keyCode, event)
    }
}
