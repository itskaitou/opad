package org.omarchypad.shell

import uniffi.opad_core.NormalizedSshHost
import uniffi.opad_core.RemoteCommandResolution
import uniffi.opad_core.SshHostSpec
import uniffi.opad_core.isValidRemoteCommandName
import uniffi.opad_core.mergeManagedSshConfig
import uniffi.opad_core.normalizeHostAliases
import uniffi.opad_core.renderHostsShellProfile
import uniffi.opad_core.renderManagedSshConfig
import uniffi.opad_core.resolveDefaultHost
import uniffi.opad_core.resolveRemoteCommand
import java.io.File

/**
 * Pure Kotlin bridge over `opad_core`'s shared SSH hosts & remote-command engine.
 * Keeps alias normalization, managed `~/.ssh/config`, proot shell profile sync,
 * `hosts --plain` rendering, and bare-word remote TUI command routing unit-testable on JVM.
 */
object SshHostsBridge {
    const val EMPTY_HOSTS_GUIDANCE =
        "No SSH hosts configured yet — add one in OPad Settings -> Hosts or Omarchy Menu -> Setup -> Import ~/.ssh/config."

    private const val PROFILE_SOURCE_MARKER = "# OPAD MANAGED HOSTS PROFILE"
    private const val PROFILE_SOURCE_SNIPPET =
        "\n# OPAD MANAGED HOSTS PROFILE\n[ -f \"\$HOME/.opad-hosts.sh\" ] && . \"\$HOME/.opad-hosts.sh\"\n"

    fun toSshHostSpecs(hosts: List<SshTarget>): List<SshHostSpec> =
        hosts.map { host ->
            SshHostSpec(
                id = host.id,
                label = host.name,
                hostname = host.hostname,
                user = host.username,
                port = host.port.coerceIn(1, 65535).toUShort(),
                explicitAlias = null,
                isDefault = host.isDefault,
            )
        }

    fun normalizeHosts(hosts: List<SshTarget>): List<NormalizedSshHost> =
        normalizeHostAliases(toSshHostSpecs(hosts))

    fun resolveDefaultTarget(hosts: List<SshTarget>): SshTarget? {
        val defaultSpec = resolveDefaultHost(toSshHostSpecs(hosts)) ?: return null
        return hosts.firstOrNull { it.id == defaultSpec.id } ?: hosts.firstOrNull()
    }

    fun resolveHostAlias(alias: String, hosts: List<SshTarget>): SshTarget? {
        val query = alias.trim().lowercase()
        if (query.isEmpty() || hosts.isEmpty()) return null
        val normalized = normalizeHosts(hosts)
        val matched = normalized.firstOrNull { host ->
            host.primaryAlias.equals(query, ignoreCase = true) ||
                host.aliases.any { it.equals(query, ignoreCase = true) }
        }
        if (matched != null) {
            return hosts.firstOrNull { it.id == matched.id }
        }
        return hosts.firstOrNull {
            it.id.equals(alias.trim(), ignoreCase = true) ||
                it.name.equals(alias.trim(), ignoreCase = true)
        }
    }

    fun parseRemoteCommandsCsv(raw: String): List<String> {
        val seen = LinkedHashSet<String>()
        raw.split(',', '\n', '\r', ' ', '\t').forEach { token ->
            val trimmed = token.trim()
            if (trimmed.isNotEmpty() && isValidRemoteCommandName(trimmed)) {
                seen += trimmed
            }
        }
        return seen.toList()
    }

    fun readRemoteCommandsFile(file: File): List<String> {
        if (!file.isFile) return emptyList()
        val seen = LinkedHashSet<String>()
        runCatching {
            file.readLines().forEach { line ->
                val trimmed = line.trim()
                if (trimmed.isEmpty() || trimmed.startsWith("#")) return@forEach
                if (isValidRemoteCommandName(trimmed)) {
                    seen += trimmed
                }
            }
        }
        return seen.toList()
    }

    fun mergeRemoteCommands(vararg sources: List<String>): List<String> {
        val seen = LinkedHashSet<String>()
        for (source in sources) {
            for (cmd in source) {
                val trimmed = cmd.trim()
                if (trimmed.isNotEmpty() && isValidRemoteCommandName(trimmed)) {
                    seen += trimmed
                }
            }
        }
        return seen.toList()
    }

    fun resolveRemoteCommandForTargets(
        command: String,
        args: List<String>,
        hosts: List<SshTarget>,
    ): Pair<RemoteCommandResolution, SshTarget?> {
        val resolution = resolveRemoteCommand(command, args, toSshHostSpecs(hosts))
        val targetHost = resolution.targetHost
        val matched = if (resolution.ok && targetHost != null) {
            hosts.firstOrNull { it.id == targetHost.id }?.copy(
                attachCommand = resolution.remoteExec,
            )
        } else {
            null
        }
        return resolution to matched
    }

    fun formatHostsPlainTable(hosts: List<SshTarget>, remoteCommands: List<String>): String {
        val normalized = normalizeHosts(hosts)
        if (normalized.isEmpty()) {
            return EMPTY_HOSTS_GUIDANCE
        }
        val validCmds = mergeRemoteCommands(remoteCommands)
        val lines = mutableListOf<String>()
        lines += String.format("%-3s %-18s %-30s %s", "#", "ALIAS", "TARGET", "COMMANDS")
        normalized.forEachIndexed { idx, host ->
            val star = if (host.isDefault) "★ " else "  "
            val aliasCol = "$star${host.primaryAlias}"
            val portSuffix = if (host.port.toInt() != 22) ":${host.port}" else ""
            val targetCol = "${host.user}@${host.hostname}$portSuffix"
            val ready = buildList {
                add("ssh ${host.primaryAlias}")
                for (cmd in validCmds.take(3)) {
                    add("$cmd ${host.primaryAlias}")
                }
            }.joinToString(" · ")
            lines += String.format("%-3d %-18s %-30s %s", idx + 1, aliasCol, targetCol, ready)
        }
        if (validCmds.isNotEmpty()) {
            val defaultAlias = normalized.firstOrNull { it.isDefault }?.primaryAlias ?: normalized.first().primaryAlias
            lines += "Default host: $defaultAlias  ·  Quick remote commands: ${validCmds.joinToString(", ")}"
        }
        return lines.joinToString("\n")
    }

    /**
     * Syncs `$rootfsDir/root/.ssh/config`, `$rootfsDir/root/.opad-hosts.sh`, and
     * idempotently sources `.opad-hosts.sh` from `.profile` and `.bashrc`.
     */
    fun syncProotSshAndProfile(
        rootfsDir: File,
        hosts: List<SshTarget>,
        remoteCommands: List<String>,
    ) {
        val rootHome = File(rootfsDir, "root")
        val sshDir = File(rootHome, ".ssh")
        sshDir.mkdirs()
        runCatching {
            sshDir.setReadable(false, false)
            sshDir.setWritable(false, false)
            sshDir.setExecutable(false, false)
            sshDir.setReadable(true, true)
            sshDir.setWritable(true, true)
            sshDir.setExecutable(true, true)
        }

        val fileRemoteCommands = readRemoteCommandsFile(File(rootHome, ".config/opad/remote-commands"))
        val effectiveCommands = mergeRemoteCommands(remoteCommands, fileRemoteCommands)
        val specs = toSshHostSpecs(hosts)

        val sshConfigFile = File(sshDir, "config")
        val existingConfig = if (sshConfigFile.isFile) sshConfigFile.readText() else ""
        val managedBlock = renderManagedSshConfig(specs)
        val mergedConfig = mergeManagedSshConfig(existingConfig, managedBlock)
        sshConfigFile.writeText(mergedConfig)
        runCatching {
            sshConfigFile.setReadable(false, false)
            sshConfigFile.setWritable(false, false)
            sshConfigFile.setReadable(true, true)
            sshConfigFile.setWritable(true, true)
        }

        val profileScript = renderHostsShellProfile(specs, effectiveCommands)
        val hostsScriptFile = File(rootHome, ".opad-hosts.sh")
        hostsScriptFile.writeText(profileScript)

        for (rcName in listOf(".profile", ".bashrc")) {
            val rcFile = File(rootHome, rcName)
            val existingRc = if (rcFile.isFile) rcFile.readText() else ""
            if (!existingRc.contains(PROFILE_SOURCE_MARKER)) {
                rcFile.writeText(existingRc + PROFILE_SOURCE_SNIPPET)
            }
        }
    }
}
