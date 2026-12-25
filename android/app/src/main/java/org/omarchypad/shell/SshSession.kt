package org.omarchypad.shell

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import com.jcraft.jsch.ChannelShell
import com.jcraft.jsch.JSch
import com.jcraft.jsch.Session
import java.io.InputStream
import java.io.OutputStream
import java.security.KeyStore
import java.util.concurrent.atomic.AtomicBoolean
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

data class SshTarget(
    val username: String,
    val hostname: String,
    val port: Int = 22,
    val name: String = "$username@$hostname",
    val attachCommand: String? = null,
    val isDefault: Boolean = false,
) {
    val id: String get() = "$username@$hostname:$port"
}

/**
 * Pure parser for `user@host`, `user@host:port`, `ssh user@host`, `ssh -p 2222 user@host`,
 * IPv6 `user@[::1]:22`, and Tailscale `100.x.y.z` addresses.
 */
object SshTargetParser {
    private val userRegex = Regex("^[a-zA-Z0-9_.-]{1,64}$")
    private val hostRegex = Regex("^[a-zA-Z0-9.-]{1,253}$")
    private val ipv6Regex = Regex("^[0-9a-fA-F:]{2,45}$")

    fun parse(rawInput: String): SshTarget? {
        val tokens = rawInput.trim().split(Regex("\\s+")).filter { it.isNotEmpty() }
        if (tokens.isEmpty()) return null

        var i = if (tokens[0].equals("ssh", ignoreCase = true)) 1 else 0
        var portFlag: Int? = null
        var targetToken: String? = null

        while (i < tokens.size) {
            val tok = tokens[i]
            if (tok == "-p" && i + 1 < tokens.size) {
                val parsed = tokens[i + 1].toIntOrNull() ?: return null
                if (parsed !in 1..65535) return null
                portFlag = parsed
                i += 2
            } else if (tok.startsWith("-")) {
                return null
            } else if (targetToken == null) {
                targetToken = tok
                i += 1
            } else {
                return null
            }
        }

        val spec = targetToken ?: return null
        val atIdx = spec.indexOf('@')
        if (atIdx <= 0 || atIdx != spec.lastIndexOf('@')) return null

        val user = spec.substring(0, atIdx)
        if (!userRegex.matches(user)) return null

        val hostPart = spec.substring(atIdx + 1)
        if (hostPart.isEmpty()) return null

        val host: String
        val inlinePort: Int?

        if (hostPart.startsWith("[")) {
            val closeBracket = hostPart.indexOf(']')
            if (closeBracket <= 1) return null
            host = hostPart.substring(1, closeBracket)
            if (!ipv6Regex.matches(host)) return null
            val tail = hostPart.substring(closeBracket + 1)
            inlinePort = when {
                tail.isEmpty() -> null
                tail.startsWith(":") -> {
                    val p = tail.substring(1).toIntOrNull() ?: return null
                    if (p !in 1..65535) return null
                    p
                }
                else -> return null
            }
        } else {
            val colonIdx = hostPart.lastIndexOf(':')
            if (colonIdx >= 0 && hostPart.indexOf(':') == colonIdx) {
                host = hostPart.substring(0, colonIdx)
                val p = hostPart.substring(colonIdx + 1).toIntOrNull() ?: return null
                if (p !in 1..65535) return null
                inlinePort = p
            } else {
                host = hostPart
                inlinePort = null
            }
            if (!hostRegex.matches(host) || host.startsWith('-') || host.startsWith('.') || host.endsWith('.')) {
                return null
            }
        }

        val finalPort = portFlag ?: inlinePort ?: 22
        return SshTarget(username = user, hostname = host, port = finalPort)
    }
}

/**
 * Android Keystore (AES-256-GCM) backed credential store for SSH passwords and private keys.
 */
class HostCredentialStore(context: Context) {
    private val prefs = context.getSharedPreferences("opad_ssh_vault", Context.MODE_PRIVATE)
    private val keyAlias = "opad_ssh_vault_aes_key"

    private fun secretKey(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(keyAlias, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        val spec = KeyGenParameterSpec.Builder(
            keyAlias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
        gen.init(spec)
        return gen.generateKey()
    }

    private fun encrypt(plain: String): String {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, secretKey())
        val iv = cipher.iv
        val enc = cipher.doFinal(plain.toByteArray(Charsets.UTF_8))
        val combined = ByteArray(1 + iv.size + enc.size)
        combined[0] = iv.size.toByte()
        System.arraycopy(iv, 0, combined, 1, iv.size)
        System.arraycopy(enc, 0, combined, 1 + iv.size, enc.size)
        return Base64.encodeToString(combined, Base64.NO_WRAP)
    }

    private fun decrypt(blob: String): String? = runCatching {
        val raw = Base64.decode(blob, Base64.NO_WRAP)
        val ivLen = raw[0].toInt() and 0xFF
        val iv = raw.copyOfRange(1, 1 + ivLen)
        val enc = raw.copyOfRange(1 + ivLen, raw.size)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, secretKey(), GCMParameterSpec(128, iv))
        String(cipher.doFinal(enc), Charsets.UTF_8)
    }.getOrNull()

    fun savePassword(hostId: String, password: String) {
        prefs.edit().putString("pw:$hostId", encrypt(password)).apply()
    }

    fun readPassword(hostId: String): String? = prefs.getString("pw:$hostId", null)?.let(::decrypt)

    fun savePrivateKey(hostId: String, pem: String) {
        prefs.edit().putString("key:$hostId", encrypt(pem)).apply()
    }

    fun readPrivateKey(hostId: String): String? = prefs.getString("key:$hostId", null)?.let(::decrypt)

    fun remove(hostId: String) {
        prefs.edit().remove("pw:$hostId").remove("key:$hostId").apply()
    }
}

/**
 * Live bidirectional SSH2 PTY session backed by `com.github.mwiede:jsch`.
 */
class SshSession(
    val target: SshTarget,
    private val password: String? = null,
    private val privateKeyPem: String? = null,
    private val privateKeyPassphrase: String? = null,
    private val initialCols: Int = 80,
    private val initialRows: Int = 24,
) : AutoCloseable {
    private val closed = AtomicBoolean(false)
    private val jsch = JSch()
    private var session: Session? = null
    @Volatile private var channel: ChannelShell? = null
    private var output: OutputStream? = null

    val isConnected: Boolean
        get() = !closed.get() && (channel?.isConnected == true)

    fun connect(): InputStream {
        check(!closed.get()) { "SSH session already closed" }
        if (!privateKeyPem.isNullOrBlank()) {
            jsch.addIdentity(
                target.id,
                privateKeyPem.toByteArray(Charsets.UTF_8),
                null,
                privateKeyPassphrase?.toByteArray(Charsets.UTF_8),
            )
        }
        val sess = jsch.getSession(target.username, target.hostname, target.port).apply {
            if (!password.isNullOrEmpty()) {
                setPassword(password)
            }
            setConfig("StrictHostKeyChecking", "no")
            setConfig("PreferredAuthentications", "publickey,keyboard-interactive,password")
            setServerAliveInterval(15_000)
            setServerAliveCountMax(3)
        }
        session = sess
        sess.connect(20_000)
        if (closed.get()) {
            sess.disconnect()
            error("SSH session cancelled during connect")
        }
        val shell = (sess.openChannel("shell") as ChannelShell).apply {
            setPty(true)
            setPtyType("xterm-256color", initialCols.coerceIn(10, 400), initialRows.coerceIn(4, 200), 0, 0)
            setAgentForwarding(false)
            setXForwarding(false)
        }
        channel = shell
        val input = shell.inputStream
        output = shell.outputStream
        shell.connect(15_000)

        target.attachCommand?.trim()?.takeIf { it.isNotEmpty() }?.let { cmd ->
            write("$cmd\r".toByteArray(Charsets.UTF_8))
        }
        return input
    }

    @Synchronized
    fun write(bytes: ByteArray) {
        if (closed.get()) return
        runCatching {
            output?.write(bytes)
            output?.flush()
        }
    }

    fun resize(cols: Int, rows: Int) {
        if (closed.get()) return
        runCatching {
            channel?.setPtySize(cols.coerceIn(10, 400), rows.coerceIn(4, 200), 0, 0)
        }
    }

    override fun close() {
        if (closed.compareAndSet(false, true)) {
            runCatching { channel?.disconnect() }
            runCatching { session?.disconnect() }
            runCatching { jsch.removeAllIdentity() }
            channel = null
            session = null
            output = null
        }
    }
}
