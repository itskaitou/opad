package org.omarchypad.shell

import android.content.Context
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.util.concurrent.atomic.AtomicBoolean

data class ProotLaunchSpec(
    val command: List<String>,
    val environment: Map<String, String>,
    val workingDirectory: File,
)

/**
 * Pure, unit-testable builder for launching an Arch Linux ARM64 rootfs via bundled `libproot.so`
 * and `libproot-loader.so` in `applicationInfo.nativeLibraryDir`.
 */
object ProotCommandBuilder {
    fun validateRootfsPath(rootfs: File, allowedBaseDir: File): Boolean {
        val rawPath = rootfs.path
        if (rawPath.isBlank() || rawPath.contains("..")) return false
        val canonicalBase = allowedBaseDir.canonicalFile
        val canonicalRoot = rootfs.canonicalFile
        return canonicalRoot.path.startsWith(canonicalBase.path + File.separator) || canonicalRoot == canonicalBase
    }

    fun build(
        nativeLibraryDir: File,
        rootfsDir: File,
        tmpDir: File,
        resolvConfFile: File,
        extraBinds: List<Pair<File, String>> = emptyList(),
        guestCommand: List<String> = listOf("/bin/bash", "-l"),
        cols: Int = 80,
        rows: Int = 24,
    ): ProotLaunchSpec {
        require(rootfsDir.path.isNotBlank() && !rootfsDir.path.contains("..")) {
            "Invalid rootfs path: ${rootfsDir.path}"
        }
        val prootBin = File(nativeLibraryDir, "libproot.so")
        val loaderBin = File(nativeLibraryDir, "libproot-loader.so")

        val args = mutableListOf(
            prootBin.absolutePath,
            "-0",
            "--link2symlink",
            "--kill-on-exit",
            "-r", rootfsDir.absolutePath,
            "-w", "/root",
            "-b", "/dev",
            "-b", "/proc",
            "-b", "/sys",
            "-b", "${tmpDir.absolutePath}:/tmp",
            "-b", "${tmpDir.absolutePath}:/dev/shm",
            "-b", "${resolvConfFile.absolutePath}:/etc/resolv.conf",
        )
        for ((hostDir, guestPath) in extraBinds) {
            args += "-b"
            args += "${hostDir.absolutePath}:$guestPath"
        }
        args.addAll(guestCommand)

        val env = linkedMapOf(
            "PROOT_LOADER" to loaderBin.absolutePath,
            "PROOT_TMP_DIR" to tmpDir.absolutePath,
            "PROOT_NO_SECCOMP" to "1",
            "LD_LIBRARY_PATH" to nativeLibraryDir.absolutePath,
            "HOME" to "/root",
            "USER" to "root",
            "TERM" to "xterm-256color",
            "COLORTERM" to "truecolor",
            "LANG" to "C.UTF-8",
            "PATH" to "/usr/local/sbin:/usr/local/bin:/usr/bin:/bin",
            "COLUMNS" to cols.coerceIn(10, 400).toString(),
            "LINES" to rows.coerceIn(4, 200).toString(),
        )

        return ProotLaunchSpec(
            command = args,
            environment = env,
            workingDirectory = tmpDir,
        )
    }
}

/**
 * Manages the on-device `proot` Arch Linux rootfs paths, DNS `resolv.conf`, and live interactive shell processes.
 */
class ProotLinuxBackend(private val context: Context) {
    val nativeDir = File(context.applicationInfo.nativeLibraryDir ?: context.filesDir.absolutePath)
    val rootfsDir = File(context.filesDir, "arch-rootfs")
    val tmpDir = File(context.filesDir, "proot-tmp")
    val resolvConf = File(context.filesDir, "resolv.conf")
    val notesDir = File(context.filesDir, "Notes")
    val themesDir = File(context.filesDir, "Themes")

    fun hasProotBinary(): Boolean =
        File(nativeDir, "libproot.so").isFile && File(nativeDir, "libproot-loader.so").isFile

    fun isArchRootfsInstalled(): Boolean {
        val binSh = File(rootfsDir, "usr/bin/sh")
        val legacySh = File(rootfsDir, "bin/sh")
        return rootfsDir.isDirectory && (binSh.exists() || legacySh.exists())
    }

    fun prepareHostMounts() {
        tmpDir.mkdirs()
        notesDir.mkdirs()
        themesDir.mkdirs()
        if (!resolvConf.exists()) {
            resolvConf.writeText("nameserver 1.1.1.1\nnameserver 8.8.8.8\n")
        }
        File(rootfsDir, "root").mkdirs()
        File(rootfsDir, "tmp").mkdirs()
        File(rootfsDir, "etc").mkdirs()
    }

    fun readProotRemoteCommands(): List<String> =
        SshHostsBridge.readRemoteCommandsFile(File(rootfsDir, "root/.config/opad/remote-commands"))

    fun syncSshHostFiles(hosts: List<SshTarget>, remoteCommands: List<String>) {
        if (!rootfsDir.isDirectory) return
        runCatching {
            SshHostsBridge.syncProotSshAndProfile(rootfsDir, hosts, remoteCommands)
        }
    }

    fun startArchSession(
        cols: Int = 80,
        rows: Int = 24,
        hosts: List<SshTarget> = emptyList(),
        remoteCommands: List<String> = emptyList(),
    ): LocalProcessSession {
        check(hasProotBinary()) { "libproot.so is missing from nativeLibraryDir" }
        check(isArchRootfsInstalled()) { "Arch Linux rootfs is not installed yet" }
        prepareHostMounts()
        syncSshHostFiles(hosts, remoteCommands)
        val guestShell = if (File(rootfsDir, "usr/bin/bash").exists() || File(rootfsDir, "bin/bash").exists()) {
            listOf("/bin/bash", "-i")
        } else {
            listOf("/bin/sh", "-i")
        }
        val spec = ProotCommandBuilder.build(
            nativeLibraryDir = nativeDir,
            rootfsDir = rootfsDir,
            tmpDir = tmpDir,
            resolvConfFile = resolvConf,
            extraBinds = listOf(
                notesDir to "/root/Notes",
                themesDir to "/root/.config/omarchy/themes",
            ),
            guestCommand = guestShell,
            cols = cols,
            rows = rows,
        )
        return LocalProcessSession.launch(spec)
    }

    fun startAndroidShellSession(cols: Int = 80, rows: Int = 24): LocalProcessSession {
        tmpDir.mkdirs()
        val spec = ProotLaunchSpec(
            command = listOf("/system/bin/sh", "-i"),
            environment = mapOf(
                "HOME" to context.filesDir.absolutePath,
                "TERM" to "xterm-256color",
                "COLORTERM" to "truecolor",
                "COLUMNS" to cols.coerceIn(10, 400).toString(),
                "LINES" to rows.coerceIn(4, 200).toString(),
            ),
            workingDirectory = context.filesDir,
        )
        return LocalProcessSession.launch(spec)
    }
}

class LocalProcessSession private constructor(
    private val process: Process,
) : AutoCloseable {
    private val closed = AtomicBoolean(false)
    val inputStream: InputStream get() = process.inputStream
    private val outputStream: OutputStream get() = process.outputStream
    val isAlive: Boolean get() = !closed.get() && process.isAlive

    @Synchronized
    fun write(bytes: ByteArray) {
        if (closed.get()) return
        runCatching {
            outputStream.write(bytes)
            outputStream.flush()
        }
    }

    override fun close() {
        if (closed.compareAndSet(false, true)) {
            runCatching { outputStream.close() }
            runCatching { process.destroy() }
        }
    }

    companion object {
        fun launch(spec: ProotLaunchSpec): LocalProcessSession {
            val pb = ProcessBuilder(spec.command)
                .directory(spec.workingDirectory)
                .redirectErrorStream(true)
            pb.environment().putAll(spec.environment)
            return LocalProcessSession(pb.start())
        }
    }
}
