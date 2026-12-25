package org.omarchypad.shell

import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

interface ControlApiDelegate {
    fun statusJson(): String
    fun switchWorkspace(index: Int): Boolean
    fun selectTheme(slug: String): Boolean
    fun openTile(kind: String, title: String?, address: String?): Boolean
    fun closeFocused(): Boolean
    fun openModal(name: String): Boolean
    fun sendTextToTerminal(text: String): Boolean
    fun recentLogJson(): String
    fun wingStatusJson(): String = "{\"ok\":true,\"role\":\"wing\",\"connected\":false,\"state\":\"idle\"}"
    fun wingConnectPeerJson(body: String): String = "{\"ok\":false,\"error\":\"wing controller unavailable\"}"
    fun wingDisconnectJson(): String = "{\"ok\":true,\"disconnected\":true}"
}

/**
 * Loopback-only (`127.0.0.1:8491`) local HTTP JSON Control API mirroring `App/ControlController.swift`.
 * Enables `adb forward tcp:8491 tcp:8491 && curl http://127.0.0.1:8491/...` automation on Fold.
 */
class ControlApiServer(
    private val delegate: ControlApiDelegate,
    private val port: Int = 8491,
    private val onLog: (String) -> Unit = {},
) : AutoCloseable {
    private val running = AtomicBoolean(false)
    @Volatile private var serverSocket: ServerSocket? = null
    @Volatile var boundPort: Int = port
        private set
    private val executor = Executors.newCachedThreadPool()

    fun start(): Int {
        if (running.get()) return boundPort
        val loopback = InetAddress.getByName("127.0.0.1")
        val sock = runCatching { ServerSocket(port, 16, loopback) }
            .getOrElse { ServerSocket(0, 16, loopback) }
        sock.reuseAddress = true
        serverSocket = sock
        boundPort = sock.localPort
        running.set(true)
        onLog("Control API listening on 127.0.0.1:$boundPort")
        executor.execute { acceptLoop(sock) }
        return boundPort
    }

    fun stop() {
        running.set(false)
        runCatching { serverSocket?.close() }
        serverSocket = null
    }

    override fun close() {
        stop()
        executor.shutdownNow()
    }

    private fun acceptLoop(sock: ServerSocket) {
        while (running.get() && !sock.isClosed) {
            val client = runCatching { sock.accept() }.getOrNull() ?: break
            executor.execute { handleClient(client) }
        }
    }

    private fun handleClient(socket: Socket) {
        socket.use { s ->
            s.soTimeout = 5_000
            val req = readRequest(s)
            val resp = if (req == null) {
                RawHttpResponse.jsonError(400, "malformed request")
            } else {
                route(req)
            }
            s.getOutputStream().write(resp.serialize())
            s.getOutputStream().flush()
        }
    }

    private fun route(req: RawHttpRequest): RawHttpResponse {
        val m = req.method.uppercase()
        return when {
            m == "GET" && (req.path == "/status" || req.path == "/") -> {
                RawHttpResponse(200, "application/json; charset=utf-8", delegate.statusJson())
            }
            m == "GET" && req.path == "/log" -> {
                RawHttpResponse(200, "application/json; charset=utf-8", delegate.recentLogJson())
            }
            m == "POST" && req.path == "/workspace" -> {
                val idx = extractInt(req.body, "index") ?: extractInt(req.body, "workspace")?.minus(1)
                if (idx == null || idx !in 0..8) {
                    RawHttpResponse.jsonError(400, "workspace index 0..8 required")
                } else {
                    delegate.switchWorkspace(idx)
                    onLog("POST /workspace -> ${idx + 1}")
                    RawHttpResponse.jsonOk("workspace_${idx + 1}")
                }
            }
            m == "POST" && req.path == "/theme" -> {
                val slug = extractStr(req.body, "slug") ?: extractStr(req.body, "theme")
                if (slug.isNullOrBlank()) {
                    RawHttpResponse.jsonError(400, "theme slug required")
                } else if (delegate.selectTheme(slug)) {
                    onLog("POST /theme -> $slug")
                    RawHttpResponse.jsonOk(slug)
                } else {
                    RawHttpResponse.jsonError(404, "unknown theme")
                }
            }
            m == "POST" && req.path == "/open" -> {
                val kind = extractStr(req.body, "kind") ?: "terminal"
                val title = extractStr(req.body, "title")
                val address = extractStr(req.body, "address")
                delegate.openTile(kind, title, address)
                onLog("POST /open -> $kind")
                RawHttpResponse.jsonOk("opened_$kind")
            }
            m == "POST" && req.path == "/close" -> {
                delegate.closeFocused()
                onLog("POST /close")
                RawHttpResponse.jsonOk("closed")
            }
            m == "POST" && (req.path == "/menu" || req.path == "/modal") -> {
                val name = extractStr(req.body, "name") ?: extractStr(req.body, "modal") ?: "menu"
                delegate.openModal(name)
                onLog("POST ${req.path} -> $name")
                RawHttpResponse.jsonOk("modal_$name")
            }
            m == "POST" && req.path == "/keys" -> {
                val text = extractStr(req.body, "text").orEmpty()
                delegate.sendTextToTerminal(text)
                onLog("POST /keys (${text.length} chars)")
                RawHttpResponse.jsonOk("sent")
            }
            m == "GET" && req.path == "/v1/wing/status" -> {
                RawHttpResponse(200, "application/json; charset=utf-8", delegate.wingStatusJson())
            }
            m == "POST" && req.path == "/v1/wing/connect-peer" -> {
                val json = delegate.wingConnectPeerJson(req.body)
                val status = if (json.contains("\"ok\":false")) 400 else 200
                onLog("POST /v1/wing/connect-peer -> $status")
                RawHttpResponse(status, "application/json; charset=utf-8", json)
            }
            m == "POST" && req.path == "/v1/wing/disconnect" -> {
                onLog("POST /v1/wing/disconnect")
                RawHttpResponse(200, "application/json; charset=utf-8", delegate.wingDisconnectJson())
            }
            else -> RawHttpResponse.jsonError(404, "unknown route ${req.path}")
        }
    }

    private fun extractStr(body: String, key: String): String? {
        val m = Regex("\"" + Regex.escape(key) + "\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\"").find(body) ?: return null
        return m.groupValues[1]
            .replace("\\r", "\r")
            .replace("\\n", "\n")
            .replace("\\t", "\t")
            .replace("\\\"", "\"")
            .replace("\\\\", "\\")
    }

    private fun extractInt(body: String, key: String): Int? {
        val m = Regex("\"" + Regex.escape(key) + "\"\\s*:\\s*(-?\\d+)").find(body) ?: return null
        return m.groupValues[1].toIntOrNull()
    }

    private fun readRequest(socket: Socket): RawHttpRequest? {
        return runCatching {
            val input = BufferedInputStream(socket.getInputStream())
            val headerBytes = ByteArrayOutputStream()
            var state = 0
            while (headerBytes.size() < 32 * 1024) {
                val b = input.read()
                if (b == -1) break
                headerBytes.write(b)
                state = when {
                    b == 13 && (state == 0 || state == 2) -> state + 1
                    b == 10 && (state == 1 || state == 3) -> state + 1
                    else -> 0
                }
                if (state == 4) break
            }
            val lines = headerBytes.toString(Charsets.US_ASCII.name()).split("\r\n").filter { it.isNotEmpty() }
            if (lines.isEmpty()) return null
            val parts = lines[0].split(" ")
            if (parts.size < 2) return null
            val target = parts[1]
            val qIdx = target.indexOf("?")
            val path = if (qIdx >= 0) target.substring(0, qIdx) else target
            val query = if (qIdx >= 0) target.substring(qIdx + 1) else ""
            var contentLength = 0
            for (line in lines.drop(1)) {
                val colon = line.indexOf(":")
                if (colon > 0 && line.substring(0, colon).trim().equals("content-length", ignoreCase = true)) {
                    contentLength = line.substring(colon + 1).trim().toIntOrNull()?.coerceIn(0, 65536) ?: 0
                }
            }
            val buf = ByteArray(contentLength)
            var read = 0
            while (read < contentLength) {
                val n = input.read(buf, read, contentLength - read)
                if (n <= 0) break
                read += n
            }
            RawHttpRequest(parts[0], path, query, String(buf, 0, read, Charsets.UTF_8), socket.inetAddress?.hostAddress)
        }.getOrNull()
    }
}
