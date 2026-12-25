import Foundation
import XCTest

final class SshHostsTests: XCTestCase {

    private func sampleHosts() -> [Host] {
        [
            Host(name: "Workstation", hostname: "workstation.local", username: "dev", port: 22),
            Host(name: "Dev Box", hostname: "192.168.1.50", username: "alice", port: 2222, isDefault: true),
            Host(name: "GPU Rig", hostname: "10.0.0.12", username: "ops", port: nil),
        ]
    }

    func testAliasNormalizationAndDefaultHostFallback() {
        let specs = OnDeviceLinuxProvisioner.sshHostSpecs(from: sampleHosts())
        let normalized = normalizeHostAliases(hosts: specs)
        XCTAssertEqual(normalized.count, 3)
        XCTAssertEqual(normalized[0].primaryAlias, "workstation")
        XCTAssertEqual(normalized[1].primaryAlias, "devbox")
        XCTAssertEqual(normalized[1].aliases, ["devbox", "dev-box"])
        XCTAssertEqual(normalized[2].primaryAlias, "gpurig")
        XCTAssertEqual(normalized[2].aliases, ["gpurig", "gpu-rig"])

        let defHost = resolveDefaultHost(hosts: specs)
        XCTAssertEqual(defHost?.primaryAlias, "devbox")
        XCTAssertEqual(defHost?.isDefault, true)

        // When no host is explicitly marked default, fall back to the first saved host.
        var noExplicit = specs
        for i in noExplicit.indices { noExplicit[i].isDefault = false }
        XCTAssertEqual(resolveDefaultHost(hosts: noExplicit)?.primaryAlias, "workstation")
    }

    func testManagedSSHConfigAndShellProfileGeneration() throws {
        let hosts = sampleHosts()
        let managed = OnDeviceLinuxProvisioner.renderManagedSSHConfig(hosts: hosts)
        XCTAssertTrue(managed.contains(OnDeviceLinuxProvisioner.sshBeginMarker))
        XCTAssertTrue(managed.contains("Host workstation"))
        XCTAssertTrue(managed.contains("Host devbox dev-box"))
        XCTAssertTrue(managed.contains("ServerAliveCountMax 3"))

        let profile = OnDeviceLinuxProvisioner.renderHostsShellProfile(
            hosts: hosts,
            remoteCommands: ["mycli", "mux"]
        )
        XCTAssertTrue(profile.contains("export OPAD_DEFAULT_HOST='devbox'"))
        XCTAssertTrue(profile.contains("_OPAD_CONFIGURED_REMOTE_CMDS='mycli mux'"))
        XCTAssertTrue(profile.contains("alias ssh-help=hosts"))
        XCTAssertTrue(profile.contains("run-on()"))
    }

    func testRemoteCommandRoutingBareAliasAndPassthrough() throws {
        let specs = OnDeviceLinuxProvisioner.sshHostSpecs(from: sampleHosts())

        let empty = try resolveRemoteCommand(command: "mycli", args: [], hosts: [])
        XCTAssertFalse(empty.ok)
        XCTAssertTrue(empty.guidance?.contains("No SSH hosts configured yet") == true)

        let bare = try resolveRemoteCommand(command: "mycli", args: [], hosts: specs)
        XCTAssertTrue(bare.ok)
        XCTAssertEqual(bare.targetAlias, "devbox")

        let byAlias = try resolveRemoteCommand(command: "mycli", args: ["gpu-rig", "--watch"], hosts: specs)
        XCTAssertEqual(byAlias.targetAlias, "gpurig")
        XCTAssertEqual(byAlias.remoteArgs, ["--watch"])

        let passthrough = try resolveRemoteCommand(command: "mux", args: ["ls", "-a"], hosts: specs)
        XCTAssertEqual(passthrough.targetAlias, "devbox")
        XCTAssertEqual(passthrough.remoteArgs, ["ls", "-a"])
    }

    func testConfigCodableBackwardsCompatibilityForIsDefaultAndRemoteCommands() throws {
        let legacyJSON = """
        {"hosts":[{"name":"Dev Box","hostname":"192.168.1.50","username":"alice"}]}
        """
        let decoded = try JSONDecoder().decode(Config.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.hosts?.count, 1)
        XCTAssertNil(decoded.hosts?.first?.isDefault)
        XCTAssertNil(decoded.remoteCommands)
    }
}
