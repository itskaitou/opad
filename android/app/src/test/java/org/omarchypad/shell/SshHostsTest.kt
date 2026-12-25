package org.omarchypad.shell

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import uniffi.opad_core.mergeManagedSshConfig
import uniffi.opad_core.renderManagedSshConfig
import java.io.File

class SshHostsTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    private fun sampleHosts(defaultSecond: Boolean = false): List<SshTarget> = listOf(
        SshTarget(
            username = "alex",
            hostname = "10.0.0.10",
            port = 22,
            name = "Workstation",
            isDefault = !defaultSecond && false,
        ),
        SshTarget(
            username = "dev",
            hostname = "10.0.0.20",
            port = 2222,
            name = "Dev Box",
            isDefault = defaultSecond,
        ),
    )

    @Test
    fun aliasNormalizationAndCollisionDedup() {
        val hosts = listOf(
            SshTarget(username = "alex", hostname = "10.0.0.10", name = "Workstation"),
            SshTarget(username = "dev", hostname = "10.0.0.20", port = 2222, name = "Dev Box"),
            SshTarget(username = "ops", hostname = "10.0.0.30", name = "Dev Box"),
        )
        val normalized = SshHostsBridge.normalizeHosts(hosts)
        assertEquals(3, normalized.size)
        assertEquals("workstation", normalized[0].primaryAlias)
        assertEquals("devbox", normalized[1].primaryAlias)
        assertTrue(normalized[1].aliases.contains("dev-box"))
        assertEquals("devbox-2", normalized[2].primaryAlias)
        assertTrue(normalized[0].isDefault)
        assertFalse(normalized[1].isDefault)
    }

    @Test
    fun defaultHostSelectionAndFallback() {
        assertNull(SshHostsBridge.resolveDefaultTarget(emptyList()))

        val fallback = SshHostsBridge.resolveDefaultTarget(sampleHosts(defaultSecond = false))
        assertEquals("Workstation", fallback?.name)

        val explicit = SshHostsBridge.resolveDefaultTarget(sampleHosts(defaultSecond = true))
        assertEquals("Dev Box", explicit?.name)
    }

    @Test
    fun shortAliasResolutionWorksCaseInsensitively() {
        val hosts = sampleHosts(defaultSecond = true)
        assertEquals("Workstation", SshHostsBridge.resolveHostAlias("workstation", hosts)?.name)
        assertEquals("Dev Box", SshHostsBridge.resolveHostAlias("DEVBOX", hosts)?.name)
        assertEquals("Dev Box", SshHostsBridge.resolveHostAlias("dev-box", hosts)?.name)
        assertNull(SshHostsBridge.resolveHostAlias("unknown-box", hosts))
    }

    @Test
    fun managedSshConfigMergePreservesUserStanzas() {
        val existing = """
            Host custom-bastion
                HostName bastion.example.test
                User jump
                IdentityFile ~/.ssh/id_bastion
        """.trimIndent()

        val managed = renderManagedSshConfig(SshHostsBridge.toSshHostSpecs(sampleHosts(defaultSecond = true)))
        val merged = mergeManagedSshConfig(existing, managed)

        assertTrue(merged.contains("Host custom-bastion"))
        assertTrue(merged.contains("IdentityFile ~/.ssh/id_bastion"))
        assertTrue(merged.contains("# BEGIN OPAD MANAGED HOSTS"))
        assertTrue(merged.contains("Host workstation"))
        assertTrue(merged.contains("Host devbox dev-box"))
        assertTrue(merged.contains("Port 2222"))
        assertTrue(merged.contains("# END OPAD MANAGED HOSTS"))

        // Merging a second time replaces the managed block without duplicating custom stanzas
        val mergedAgain = mergeManagedSshConfig(merged, managed)
        assertEquals(1, Regex("# BEGIN OPAD MANAGED HOSTS").findAll(mergedAgain).count())
        assertEquals(1, Regex("Host custom-bastion").findAll(mergedAgain).count())
    }

    @Test
    fun hostsPlainTableAndEmptyGuidance() {
        val emptyOut = SshHostsBridge.formatHostsPlainTable(emptyList(), listOf("mycli"))
        assertEquals(SshHostsBridge.EMPTY_HOSTS_GUIDANCE, emptyOut)

        val table = SshHostsBridge.formatHostsPlainTable(sampleHosts(defaultSecond = true), listOf("mycli", "mux"))
        assertTrue(table.contains("ALIAS"))
        assertTrue(table.contains("★ devbox"))
        assertTrue(table.contains("alex@10.0.0.10"))
        assertTrue(table.contains("dev@10.0.0.20:2222"))
        assertTrue(table.contains("ssh workstation"))
        assertTrue(table.contains("mycli devbox"))
        assertTrue(table.contains("Default host: devbox"))
    }

    @Test
    fun remoteCommandRoutingBareAliasAndPassthrough() {
        val hosts = sampleHosts(defaultSecond = true)

        // Bare command -> routes to explicit default host (`devbox`)
        val (bareRes, bareTarget) = SshHostsBridge.resolveRemoteCommandForTargets("mycli", emptyList(), hosts)
        assertTrue(bareRes.ok)
        assertEquals("devbox", bareRes.targetAlias)
        assertEquals("Dev Box", bareTarget?.name)
        assertEquals(
            "export PATH=\"\$HOME/.local/bin:\$PATH\"; exec mycli",
            bareTarget?.attachCommand,
        )

        // Explicit alias first arg -> routes to `workstation` with remaining args
        val (aliasRes, aliasTarget) = SshHostsBridge.resolveRemoteCommandForTargets(
            "mycli",
            listOf("workstation", "--tag", "it's ok"),
            hosts,
        )
        assertTrue(aliasRes.ok)
        assertEquals("workstation", aliasRes.targetAlias)
        assertEquals("Workstation", aliasTarget?.name)
        assertEquals(
            "export PATH=\"\$HOME/.local/bin:\$PATH\"; exec mycli '--tag' 'it'\\''s ok'",
            aliasTarget?.attachCommand,
        )

        // Non-host first arg -> passthrough to default host (`devbox`) with all args
        val (passRes, passTarget) = SshHostsBridge.resolveRemoteCommandForTargets(
            "mycli",
            listOf("--status", "all"),
            hosts,
        )
        assertTrue(passRes.ok)
        assertEquals("devbox", passRes.targetAlias)
        assertEquals(
            "export PATH=\"\$HOME/.local/bin:\$PATH\"; exec mycli '--status' 'all'",
            passTarget?.attachCommand,
        )

        // Empty hosts -> crisp 1-line guidance
        val (emptyRes, emptyTarget) = SshHostsBridge.resolveRemoteCommandForTargets("mycli", emptyList(), emptyList())
        assertFalse(emptyRes.ok)
        assertNull(emptyTarget)
        assertNotNull(emptyRes.guidance)
        assertTrue(emptyRes.guidance!!.contains("No SSH hosts configured yet"))
    }

    @Test
    fun syncProotSshAndProfileWritesFilesAndReadsRemoteCommandsFile() {
        val rootfs = tempFolder.newFolder("arch-rootfs")
        val rootHome = File(rootfs, "root")
        File(rootHome, ".ssh").mkdirs()
        File(rootHome, ".ssh/config").writeText("Host custom\n  HostName 10.9.9.9\n")
        File(rootHome, ".config/opad").mkdirs()
        File(rootHome, ".config/opad/remote-commands").writeText("# comments ignored\nmux\nbad cmd!\n")

        SshHostsBridge.syncProotSshAndProfile(
            rootfsDir = rootfs,
            hosts = sampleHosts(defaultSecond = true),
            remoteCommands = listOf("mycli"),
        )

        val sshConfig = File(rootHome, ".ssh/config").readText()
        assertTrue(sshConfig.contains("Host custom"))
        assertTrue(sshConfig.contains("Host devbox dev-box"))

        val profileScript = File(rootHome, ".opad-hosts.sh").readText()
        assertTrue(profileScript.contains("export OPAD_DEFAULT_HOST='devbox'"))
        assertTrue(profileScript.contains("hosts()"))
        assertTrue(profileScript.contains("alias ssh-help=hosts"))
        assertTrue(profileScript.contains("mycli"))
        assertTrue(profileScript.contains("mux"))
        assertFalse(profileScript.contains("bad cmd!"))

        // Idempotent .profile and .bashrc sourcing
        SshHostsBridge.syncProotSshAndProfile(
            rootfsDir = rootfs,
            hosts = sampleHosts(defaultSecond = true),
            remoteCommands = listOf("mycli"),
        )
        val bashrc = File(rootHome, ".bashrc").readText()
        val profile = File(rootHome, ".profile").readText()
        assertEquals(1, Regex("# OPAD MANAGED HOSTS PROFILE").findAll(bashrc).count())
        assertEquals(1, Regex("# OPAD MANAGED HOSTS PROFILE").findAll(profile).count())
    }
}
