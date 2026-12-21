package org.omarchypad.shell

import com.jcraft.jsch.JSch
import com.jcraft.jsch.KeyPair
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.net.Inet4Address
import java.net.InetAddress
import java.net.NetworkInterface
import java.net.ServerSocket
import java.net.Socket
import java.net.URLDecoder
import java.security.SecureRandom
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

data class PairingLocalAddresses(
    val lanIp: String? = null,
    val tailscaleIp: String? = null,
) {
    val preferredDisplayIp: String
        get() = lanIp ?: tailscaleIp ?: "127.0.0.1"
}

data class PairingSession(
    val code: String,
    val listenPort: Int,
    val localAddresses: PairingLocalAddresses,
) {
    val displayIp: String get() = localAddresses.preferredDisplayIp
    val curlCommand: String get() = AgentPairingProtocol.curlCommand(displayIp, listenPort, code)
    val agentPrompt: String get() = AgentPairingProtocol.agentPrompt(displayIp, listenPort, code)
}

data class PairingRequestPayload(
    val code: String,
    val name: String,
    val hostname: String,
    val lanIp: String?,
    val tailscaleIp: String?,
    val username: String,
    val port: Int?,
)

data class ResolvedPairedHost(
    val name: String,
    val hostname: String,
    val username: String,
    val port: Int,
    val viaTailscale: Boolean,
) {
    fun toSshTarget(): SshTarget = SshTarget(
        username = username,
        hostname = hostname,
        port = port,
        name = name,
    )
}

data class RawHttpRequest(
    val method: String,
    val path: String,
    val query: String,
    val body: String,
    val peerIp: String?,
)

data class RawHttpResponse(
    val status: Int,
    val contentType: String,
    val body: String,
) {
    fun serialize(): ByteArray {
        val reason = when (status) {
            200 -> "OK"
            400 -> "Bad Request"
            403 -> "Forbidden"
            404 -> "Not Found"
            405 -> "Method Not Allowed"
            503 -> "Service Unavailable"
            else -> "Error"
        }
        val bodyBytes = body.toByteArray(Charsets.UTF_8)
        val header = buildString {
            append("HTTP/1.1 $status $reason\r\n")
            append("Content-Type: $contentType\r\n")
            append("Content-Length: ${bodyBytes.size}\r\n")
            append("Connection: close\r\n")
            append("\r\n")
        }
        return header.toByteArray(Charsets.US_ASCII) + bodyBytes
    }

    companion object {
        private fun esc(s: String): String = s.replace("\\", "\\\\").replace("\"", "\\\"")

        fun jsonOk(statusName: String): RawHttpResponse =
            RawHttpResponse(200, "application/json; charset=utf-8", "{\"ok\":true,\"status\":\"${esc(statusName)}\"}")

        fun jsonError(status: Int, message: String): RawHttpResponse =
            RawHttpResponse(status, "application/json; charset=utf-8", "{\"ok\":false,\"error\":\"${esc(message)}\"}")

        fun text(status: Int, text: String): RawHttpResponse =
            RawHttpResponse(status, "text/plain; charset=utf-8", text)
    }
}

object AgentPairingProtocol {
    const val DEFAULT_PORT = 8492
    const val SCRIPT_URL = "https://raw.githubusercontent.com/itskaitou/opad/main/scripts/pair.sh"
    const val REPO_URL = "https://github.com/itskaitou/opad"

    private val rng = SecureRandom()
    private val userRegex = Regex("^[a-zA-Z0-9_.-]{1,64}$")
    private val hostRegex = Regex("^[a-zA-Z0-9._:-]{1,253}$")

    fun generateCode(): String = (100_000 + rng.nextInt(900_000)).toString()

    fun isTailscaleIpv4(raw: String): Boolean {
        var ip = raw.trim()
        if (ip.lowercase().startsWith("::ffff:")) ip = ip.substring(7)
        val parts = ip.split(".")
        if (parts.size != 4) return false
        val nums = parts.map { it.toIntOrNull() ?: return false }
        if (nums.any { it !in 0..255 }) return false
        return nums[0] == 100 && nums[1] in 64..127
    }

    fun detectLocalAddresses(): PairingLocalAddresses {
        var lan: String? = null
        var fallbackLan: String? = null
        var ts: String? = null
        runCatching {
            val ifaces = NetworkInterface.getNetworkInterfaces() ?: return@runCatching
            while (ifaces.hasMoreElements()) {
                val iface = ifaces.nextElement()
                if (!iface.isUp || iface.isLoopback) continue
                val name = iface.name.lowercase()
                val addrs = iface.inetAddresses
                while (addrs.hasMoreElements()) {
                    val addr = addrs.nextElement()
                    if (addr !is Inet4Address || addr.isLoopbackAddress) continue
                    val ip = addr.hostAddress ?: continue
                    if (ip.startsWith("169.254.")) continue
                    when {
                        isTailscaleIpv4(ip) || name.startsWith("tun") || name.startsWith("utun") -> {
                            if (ts == null && isTailscaleIpv4(ip)) ts = ip
                        }
                        name.startsWith("wlan") || name.startsWith("en0") -> {
                            if (lan == null) lan = ip
                        }
                        else -> {
                            if (fallbackLan == null) fallbackLan = ip
                        }
                    }
                }
            }
        }
        return PairingLocalAddresses(lanIp = lan ?: fallbackLan, tailscaleIp = ts)
    }

    fun curlCommand(ip: String, port: Int, code: String): String =
        "curl -fsSL $SCRIPT_URL | bash -s -- $ip:$port $code"

    fun agentPrompt(ip: String, port: Int, code: String): String =
        "Pair my computer with OPad at $ip:$port using code $code (run scripts/pair.sh from $REPO_URL)"

    fun validateAndResolve(
        payload: PairingRequestPayload,
        expectedCode: String,
        peerIp: String?,
        localAddresses: PairingLocalAddresses,
    ): Result<ResolvedPairedHost> {
        if (expectedCode.isEmpty() || payload.code != expectedCode) {
            return Result.failure(IllegalAccessException("invalid pairing code"))
        }
        val username = payload.username.trim()
        if (!userRegex.matches(username)) {
            return Result.failure(IllegalArgumentException("invalid username"))
        }
        val port = payload.port ?: 22
        if (port !in 1..65535) {
            return Result.failure(IllegalArgumentException("port must be between 1 and 65535"))
        }

        val cleanTs = sanitizeHost(payload.tailscaleIp)
        if (!payload.tailscaleIp.isNullOrBlank() && cleanTs == null) {
            return Result.failure(IllegalArgumentException("invalid hostname or IP"))
        }
        val cleanLan = sanitizeHost(payload.lanIp)
        if (!payload.lanIp.isNullOrBlank() && cleanLan == null) {
            return Result.failure(IllegalArgumentException("invalid hostname or IP"))
        }
        val cleanHost = sanitizeHost(payload.hostname)

        val peerOnTs = peerIp != null && isTailscaleIpv4(peerIp)
        val localOnTs = localAddresses.tailscaleIp != null

        val chosen: String
        val viaTs: Boolean
        when {
            (peerOnTs || localOnTs) && cleanTs != null -> {
                chosen = cleanTs; viaTs = true
            }
            cleanLan != null -> {
                chosen = cleanLan; viaTs = isTailscaleIpv4(cleanLan)
            }
            cleanHost != null -> {
                chosen = cleanHost; viaTs = isTailscaleIpv4(cleanHost)
            }
            cleanTs != null -> {
                chosen = cleanTs; viaTs = true
            }
            else -> return Result.failure(IllegalArgumentException("invalid hostname or IP"))
        }

        val cleanName = payload.name.trim().ifEmpty { chosen }.take(64)
        return Result.success(
            ResolvedPairedHost(
                name = cleanName,
                hostname = chosen,
                username = username,
                port = port,
                viaTailscale = viaTs,
            ),
        )
    }

    fun handleHttp(
        req: RawHttpRequest,
        session: PairingSession,
        publicKey: String,
        onResolved: ((ResolvedPairedHost) -> Unit)? = null,
    ): RawHttpResponse {
        val method = req.method.uppercase()
        return when {
            method == "GET" && req.path == "/pubkey" -> {
                val code = parseQueryParam(req.query, "code")
                if (code == null || code != session.code) {
                    RawHttpResponse.jsonError(403, "invalid pairing code")
                } else {
                    RawHttpResponse.text(200, publicKey.trim() + "\n")
                }
            }
            method == "POST" && req.path == "/pair" -> {
                val payload = parsePayload(req.body)
                    ?: return RawHttpResponse.jsonError(400, "invalid pairing payload")
                val res = validateAndResolve(payload, session.code, req.peerIp, session.localAddresses)
                res.fold(
                    onSuccess = { host ->
                        onResolved?.invoke(host)
                        RawHttpResponse.jsonOk("confirm_on_device")
                    },
                    onFailure = { err ->
                        val status = if (err is IllegalAccessException) 403 else 400
                        RawHttpResponse.jsonError(status, err.message ?: "error")
                    },
                )
            }
            req.path == "/pubkey" || req.path == "/pair" -> {
                RawHttpResponse.jsonError(405, "method not allowed")
            }
            else -> {
                RawHttpResponse.jsonError(404, "not found")
            }
        }
    }

    private fun sanitizeHost(raw: String?): String? {
        val s = raw?.trim().orEmpty()
        if (s.isEmpty() || !hostRegex.matches(s) || s.startsWith("-")) return null
        return s
    }

    private fun parseQueryParam(query: String, key: String): String? {
        if (query.isEmpty()) return null
        for (pair in query.split("&")) {
            val eq = pair.indexOf('=')
            val k = if (eq >= 0) pair.substring(0, eq) else pair
            if (k == key) {
                val raw = if (eq >= 0) pair.substring(eq + 1) else ""
                return runCatching { URLDecoder.decode(raw, "UTF-8") }.getOrDefault(raw)
            }
        }
        return null
    }

    private fun extractJsonString(body: String, key: String): String? {
        val m = Regex("\"" + Regex.escape(key) + "\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\"").find(body) ?: return null
        return m.groupValues[1].replace("\\\"", "\"").replace("\\\\", "\\")
    }

    private fun extractJsonInt(body: String, key: String): Int? {
        val m = Regex("\"" + Regex.escape(key) + "\"\\s*:\\s*(-?\\d+)").find(body) ?: return null
        return m.groupValues[1].toIntOrNull()
    }

    private fun parsePayload(body: String): PairingRequestPayload? {
        val trimmed = body.trim()
        if (!trimmed.startsWith("{") || !trimmed.endsWith("}")) return null
        val code = extractJsonString(trimmed, "code") ?: return null
        val username = extractJsonString(trimmed, "username") ?: return null
        return PairingRequestPayload(
            code = code,
            name = extractJsonString(trimmed, "name").orEmpty(),
            hostname = extractJsonString(trimmed, "hostname").orEmpty(),
            lanIp = extractJsonString(trimmed, "lanIp")?.ifBlank { null },
            tailscaleIp = extractJsonString(trimmed, "tailscaleIp")?.ifBlank { null },
            username = username,
            port = extractJsonInt(trimmed, "port"),
        )
    }
}

/**
 * Pure JVM `ServerSocket` ephemeral HTTP listener for Zero-Form Agent Pairing
 * (`GET /pubkey?code=` and `POST /pair`), generating a fresh Ed25519 OpenSSH keypair via JSch.
 */
class AgentPairingServer(
    private val preferredPort: Int = AgentPairingProtocol.DEFAULT_PORT,
    private val addresses: PairingLocalAddresses = AgentPairingProtocol.detectLocalAddresses(),
    private val onHostResolved: (ResolvedPairedHost, String) -> Unit = { _, _ -> },
) : AutoCloseable {
    val openSshPublicKey: String
    val privateKeyPem: String

    @Volatile var session: PairingSession
        private set
    private val running = AtomicBoolean(false)
    @Volatile private var serverSocket: ServerSocket? = null
    private val executor = Executors.newCachedThreadPool()

    init {
        val (pub, pem) = generateEd25519Keypair()
        openSshPublicKey = pub
        privateKeyPem = pem
        session = PairingSession(
            code = AgentPairingProtocol.generateCode(),
            listenPort = preferredPort,
            localAddresses = addresses,
        )
    }

    val isRunning: Boolean get() = running.get()

    fun start(): PairingSession {
        if (running.get()) return session
        val sock = runCatching {
            ServerSocket(preferredPort, 16, InetAddress.getByName("0.0.0.0"))
        }.getOrElse {
            ServerSocket(0, 16, InetAddress.getByName("0.0.0.0"))
        }
        sock.reuseAddress = true
        serverSocket = sock
        session = session.copy(listenPort = sock.localPort)
        running.set(true)
        executor.execute { acceptLoop(sock) }
        return session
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
            val req = readHttpRequest(s)
            val resp = if (req == null) {
                RawHttpResponse.jsonError(400, "malformed request")
            } else {
                AgentPairingProtocol.handleHttp(
                    req = req,
                    session = session,
                    publicKey = openSshPublicKey,
                    onResolved = { host -> onHostResolved(host, privateKeyPem) },
                )
            }
            s.getOutputStream().write(resp.serialize())
            s.getOutputStream().flush()
        }
    }

    private fun readHttpRequest(socket: Socket): RawHttpRequest? {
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
            val headerText = headerBytes.toString(Charsets.US_ASCII.name())
            val lines = headerText.split("\r\n").filter { it.isNotEmpty() }
            if (lines.isEmpty()) return null
            val requestParts = lines[0].split(" ")
            if (requestParts.size < 2) return null
            val method = requestParts[0]
            val target = requestParts[1]
            val qIdx = target.indexOf('?')
            val path = if (qIdx >= 0) target.substring(0, qIdx) else target
            val query = if (qIdx >= 0) target.substring(qIdx + 1) else ""
            var contentLength = 0
            for (line in lines.drop(1)) {
                val colon = line.indexOf(':')
                if (colon > 0) {
                    val k = line.substring(0, colon).trim().lowercase()
                    if (k == "content-length") {
                        contentLength = line.substring(colon + 1).trim().toIntOrNull()?.coerceIn(0, 65536) ?: 0
                    }
                }
            }
            val bodyBuf = ByteArray(contentLength)
            var read = 0
            while (read < contentLength) {
                val n = input.read(bodyBuf, read, contentLength - read)
                if (n <= 0) break
                read += n
            }
            RawHttpRequest(
                method = method,
                path = path,
                query = query,
                body = String(bodyBuf, 0, read, Charsets.UTF_8),
                peerIp = socket.inetAddress?.hostAddress,
            )
        }.getOrNull()
    }

    companion object {
        private fun writeSshString(out: ByteArrayOutputStream, bytes: ByteArray) {
            val len = bytes.size
            out.write((len ushr 24) and 0xFF)
            out.write((len ushr 16) and 0xFF)
            out.write((len ushr 8) and 0xFF)
            out.write(len and 0xFF)
            out.write(bytes)
        }

        private fun writeUint32(out: ByteArrayOutputStream, v: Int) {
            out.write((v ushr 24) and 0xFF)
            out.write((v ushr 16) and 0xFF)
            out.write((v ushr 8) and 0xFF)
            out.write(v and 0xFF)
        }

        fun generateEd25519Keypair(): Pair<String, String> {
            val ed: Pair<String, String>? = runCatching {
                val kpg = java.security.KeyPairGenerator.getInstance("Ed25519")
                val pair = kpg.generateKeyPair()
                val pubEncoded = pair.public.encoded
                val privEncoded = pair.private.encoded
                val rawPub = pubEncoded.copyOfRange(pubEncoded.size - 32, pubEncoded.size)
                val rawSeed = privEncoded.copyOfRange(privEncoded.size - 32, privEncoded.size)
                val keyType = "ssh-ed25519".toByteArray(Charsets.US_ASCII)

                val pubBlob = ByteArrayOutputStream().apply {
                    writeSshString(this, keyType)
                    writeSshString(this, rawPub)
                }.toByteArray()
                val pubB64 = java.util.Base64.getEncoder().encodeToString(pubBlob)
                val openSshPub = "ssh-ed25519 $pubB64 opad"

                val check = SecureRandom().nextInt()
                val privSection = ByteArrayOutputStream().apply {
                    writeUint32(this, check)
                    writeUint32(this, check)
                    writeSshString(this, keyType)
                    writeSshString(this, rawPub)
                    writeSshString(this, rawSeed + rawPub)
                    writeSshString(this, "opad".toByteArray(Charsets.US_ASCII))
                    var pad = 1
                    while (size() % 8 != 0) {
                        write(pad++)
                    }
                }.toByteArray()

                val full = ByteArrayOutputStream().apply {
                    write("openssh-key-v1\u0000".toByteArray(Charsets.US_ASCII))
                    writeSshString(this, "none".toByteArray(Charsets.US_ASCII))
                    writeSshString(this, "none".toByteArray(Charsets.US_ASCII))
                    writeSshString(this, ByteArray(0))
                    writeUint32(this, 1)
                    writeSshString(this, pubBlob)
                    writeSshString(this, privSection)
                }.toByteArray()
                val privB64 = java.util.Base64.getEncoder().encodeToString(full).chunked(70).joinToString("\n")
                val openSshPriv = "-----BEGIN OPENSSH PRIVATE KEY-----\n$privB64\n-----END OPENSSH PRIVATE KEY-----\n"
                openSshPub to openSshPriv
            }.getOrNull()
            if (ed != null) return ed

            val jsch = JSch()
            val kp = KeyPair.genKeyPair(jsch, KeyPair.RSA, 2048)
            try {
                val pubOut = ByteArrayOutputStream()
                val privOut = ByteArrayOutputStream()
                kp.writePublicKey(pubOut, "opad")
                kp.writePrivateKey(privOut)
                return pubOut.toString(Charsets.UTF_8.name()).trim() to privOut.toString(Charsets.UTF_8.name())
            } finally {
                kp.dispose()
            }
        }
    }
}
