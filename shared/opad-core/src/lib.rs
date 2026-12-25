uniffi::setup_scaffolding!();

pub mod bar;
pub mod dock;
pub mod motion;
pub mod plugins;
pub mod shell_json;
pub mod ssh_hosts;
pub mod themes;
pub mod ui_catalog;
pub mod wing;
pub mod wm;
pub mod workspace_preview;
pub mod zstd_util;

/// Returns the semantic version of the shared OPad Rust core.
#[uniffi::export]
pub fn core_version() -> String {
    env!("CARGO_PKG_VERSION").to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reports_core_version() {
        assert_eq!(core_version(), "0.2.0");
    }
}
