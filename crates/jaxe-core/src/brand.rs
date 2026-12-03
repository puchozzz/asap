//! ASAP's identity: the names users see, and the `ASAP_*` settings.
//!
//! ASAP is based on the AMD branch of JAXE (GPL-3.0-or-later); the crates
//! keep their `jaxe-*` names and every `JAXE_*` setting keeps working. The
//! new `ASAP_*` names are copied onto the `JAXE_*` ones at start
//! ([`adopt_asap_env`]), the `ASAP_` value winning when both are set.

/// The product name.
pub const NAME: &str = "ASAP";
/// The tagline.
pub const TAGLINE: &str = "AMD First. Made in Argentina.";
/// The release channel of this version.
pub const CHANNEL: &str = "AMD Experimental";
/// The version as users see it, e.g. `0.1.0 AMD Experimental`.
pub fn version() -> String {
    format!("{} {CHANNEL}", env!("CARGO_PKG_VERSION"))
}

/// The prefix of ASAP's settings.
pub const ENV_PREFIX: &str = "ASAP_";
/// The prefix the code reads (JAXE's).
pub const BASE_PREFIX: &str = "JAXE_";

/// The `JAXE_*` name an `ASAP_*` setting stands for (`None` for others).
pub fn base_name(name: &str) -> Option<String> {
    name.strip_prefix(ENV_PREFIX).filter(|rest| !rest.is_empty()).map(|rest| format!("{BASE_PREFIX}{rest}"))
}

/// Copies every `ASAP_*` variable to its `JAXE_*` name (overwriting it).
///
/// # Safety
/// Changes the process environment: call it at the very start of `main`,
/// before any other thread exists.
pub unsafe fn adopt_asap_env() {
    let ours: Vec<_> = std::env::vars_os()
        .filter_map(|(k, v)| Some((base_name(k.to_str()?)?, v)))
        .collect();
    for (name, value) in ours {
        // SAFETY: the caller's promise: no other thread runs.
        unsafe { std::env::set_var(name, value) };
    }
}

/// The startup stages the launcher's loading screen shows, in order.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Stage {
    /// Reading and preparing the title's executable.
    Preparing = 1,
    /// The title's image is mapped and its imports are bound.
    Loaded = 2,
    /// The D3D12 device is made.
    Gpu = 3,
    /// Title code runs.
    Running = 4,
    /// The first frame was presented.
    FirstFrame = 5,
}

/// The number of stages (for a progress fraction).
pub const STAGES: u8 = 5;

impl Stage {
    pub fn label(self) -> &'static str {
        match self {
            Stage::Preparing => "Preparing the title",
            Stage::Loaded => "Title loaded",
            Stage::Gpu => "GPU ready",
            Stage::Running => "Starting the title",
            Stage::FirstFrame => "First frame",
        }
    }
}

/// The line [`stage`] writes: `<n>/<STAGES> <label>[: <detail>]`.
pub fn stage_line(stage: Stage, detail: &str) -> String {
    let n = stage as u8;
    if detail.is_empty() {
        format!("{n}/{STAGES} {}", stage.label())
    } else {
        format!("{n}/{STAGES} {}: {detail}", stage.label())
    }
}

/// Tells the launcher's loading screen that startup reached `stage`: the
/// file `JAXE_STATUS_FILE` (`ASAP_STATUS_FILE`) is rewritten with
/// [`stage_line`]. Nothing without the variable; a failed write is ignored
/// (the screen then waits for the window instead).
pub fn stage(stage: Stage, detail: &str) {
    if let Some(path) = std::env::var_os("JAXE_STATUS_FILE").filter(|p| !p.is_empty()) {
        let _ = std::fs::write(path, stage_line(stage, detail));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn asap_names_map_onto_jaxe_names() {
        assert_eq!(base_name("ASAP_PANEL").as_deref(), Some("JAXE_PANEL"));
        assert_eq!(base_name("ASAP_INDIRECT_BUDGET_LOG2").as_deref(), Some("JAXE_INDIRECT_BUDGET_LOG2"));
        assert_eq!(base_name("ASAP_"), None);
        assert_eq!(base_name("JAXE_PANEL"), None);
        assert_eq!(base_name("PATH"), None);
    }

    #[test]
    fn stages_are_numbered_in_order() {
        assert_eq!(stage_line(Stage::Preparing, ""), "1/5 Preparing the title");
        assert_eq!(stage_line(Stage::Gpu, "AMD Radeon RX 6800 XT"), "3/5 GPU ready: AMD Radeon RX 6800 XT");
        assert_eq!(Stage::FirstFrame as u8, STAGES);
    }

    #[test]
    fn version_names_the_channel() {
        assert!(version().ends_with("AMD Experimental"));
    }
}
