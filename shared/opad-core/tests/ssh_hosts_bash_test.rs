#[cfg(unix)]
mod bash_verification {
    use opad_core::ssh_hosts::{render_hosts_shell_profile, SshHostSpec};
    use std::fs;
    use std::process::Command;

    fn sample_hosts() -> Vec<SshHostSpec> {
        vec![
            SshHostSpec {
                id: "1".to_string(),
                label: "Workstation".to_string(),
                hostname: "10.0.0.10".to_string(),
                user: "alex".to_string(),
                port: 22,
                explicit_alias: None,
                is_default: false,
            },
            SshHostSpec {
                id: "2".to_string(),
                label: "Dev Box".to_string(),
                hostname: "10.0.0.20".to_string(),
                user: "dev".to_string(),
                port: 2222,
                explicit_alias: None,
                is_default: true,
            },
        ]
    }

    #[test]
    fn live_bash_verifies_empty_hosts_guidance() {
        let dir = std::env::temp_dir().join(format!(
            "opad-hosts-bash-empty-{}",
            std::process::id()
        ));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();

        let script = render_hosts_shell_profile(vec![], vec!["mycli".to_string()]);
        let profile_path = dir.join("opad-hosts.sh");
        fs::write(&profile_path, &script).unwrap();

        let cmd = format!(
            "set -e; export HOME='{}'; source '{}'; hosts --plain; echo '---'; shopt -s expand_aliases; ssh-help --plain; echo '---'; if mycli; then exit 99; else echo 'MYCLI_EXITED_NONZERO'; fi",
            dir.display(),
            profile_path.display()
        );
        let out = Command::new("/bin/bash")
            .arg("-c")
            .arg(&cmd)
            .output()
            .expect("spawn /bin/bash");
        let stdout = String::from_utf8_lossy(&out.stdout);
        let stderr = String::from_utf8_lossy(&out.stderr);
        let _ = fs::remove_dir_all(&dir);

        assert!(
            out.status.success(),
            "bash failed: status={:?}\nstdout:\n{}\nstderr:\n{}",
            out.status,
            stdout,
            stderr
        );
        assert!(stdout.contains("No SSH hosts configured yet"), "stdout: {stdout}");
        assert!(stdout.contains("MYCLI_EXITED_NONZERO"), "stdout: {stdout}");
        assert!(
            stderr.contains("No SSH hosts configured yet")
                || stdout.matches("No SSH hosts configured yet").count() >= 2,
            "expected empty-host guidance for mycli: stdout={stdout} stderr={stderr}"
        );
    }

    #[test]
    fn live_bash_verifies_hosts_plain_and_remote_command_routing() {
        let dir = std::env::temp_dir().join(format!(
            "opad-hosts-bash-full-{}",
            std::process::id()
        ));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(dir.join(".config/opad")).unwrap();
        fs::write(dir.join(".config/opad/remote-commands"), "# custom remote CLI\nmux\n").unwrap();

        let script = render_hosts_shell_profile(sample_hosts(), vec!["mycli".to_string()]);
        let profile_path = dir.join("opad-hosts.sh");
        fs::write(&profile_path, &script).unwrap();

        let bash_driver = format!(
            r#"set -euo pipefail
export HOME='{home}'
export TERM='xterm-256color'
shopt -s expand_aliases
source '{profile}'

echo "=== HOSTS_PLAIN ==="
hosts --plain
echo "=== SSH_HELP_PLAIN ==="
ssh-help --plain

ssh() {{
  printf 'SSH_CALL|TERM=%s' "$TERM"
  for a in "$@"; do
    printf '|%s' "$a"
  done
  printf '\n'
}}

echo "=== CALLS ==="
mycli
mycli workstation --tag "it's ok"
mycli --status all
mux dev-box attach
"#,
            home = dir.display(),
            profile = profile_path.display()
        );

        let out = Command::new("/bin/bash")
            .arg("-c")
            .arg(&bash_driver)
            .output()
            .expect("spawn /bin/bash");
        let stdout = String::from_utf8_lossy(&out.stdout);
        let stderr = String::from_utf8_lossy(&out.stderr);
        let _ = fs::remove_dir_all(&dir);

        assert!(
            out.status.success(),
            "bash failed: status={:?}\nstdout:\n{}\nstderr:\n{}",
            out.status,
            stdout,
            stderr
        );

        println!("{stdout}");

        assert!(stdout.contains("★ devbox") || stdout.contains("★") && stdout.contains("devbox"), "stdout:\n{stdout}");
        assert!(stdout.contains("workstation"), "stdout:\n{stdout}");
        assert!(stdout.contains("alex@10.0.0.10"), "stdout:\n{stdout}");
        assert!(stdout.contains("dev@10.0.0.20:2222"), "stdout:\n{stdout}");
        assert!(stdout.contains("ssh workstation"), "stdout:\n{stdout}");
        assert!(stdout.contains("mycli"), "stdout:\n{stdout}");
        assert!(stdout.contains("mux"), "stdout:\n{stdout}");

        // Verify exact ssh argv routing, PATH export, exec, TERM preservation, and POSIX quoting
        assert!(
            stdout.contains(
                "SSH_CALL|TERM=xterm-256color|-t|devbox|export PATH=\"$HOME/.local/bin:$PATH\"; exec mycli"
            ),
            "missing bare mycli call:\n{stdout}"
        );
        assert!(
            stdout.contains(
                "SSH_CALL|TERM=xterm-256color|-t|workstation|export PATH=\"$HOME/.local/bin:$PATH\"; exec mycli '--tag' 'it'\\''s ok'"
            ),
            "missing alias+quoted mycli call:\n{stdout}"
        );
        assert!(
            stdout.contains(
                "SSH_CALL|TERM=xterm-256color|-t|devbox|export PATH=\"$HOME/.local/bin:$PATH\"; exec mycli '--status' 'all'"
            ),
            "missing passthrough mycli call:\n{stdout}"
        );
        assert!(
            stdout.contains(
                "SSH_CALL|TERM=xterm-256color|-t|devbox|export PATH=\"$HOME/.local/bin:$PATH\"; exec mux 'attach'"
            ),
            "missing file-loaded mux secondary-alias call:\n{stdout}"
        );
    }
}
