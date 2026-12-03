//! Link settings for the Windows executable, and its icon and version
//! information (ASAP's identity in Explorer, the taskbar and the file's
//! properties).

use std::path::{Path, PathBuf};

#[path = "build_icon.rs"]
mod icon;

fn main() {
    println!("cargo::rustc-check-cfg=cfg(agility_runtime)");
    if std::env::var("CARGO_CFG_TARGET_ENV").as_deref() != Ok("msvc") {
        return;
    }
    resources();
    // The D3D12 Agility SDK exports (src/agility.rs), only when `cargo xtask
    // agility` has put the runtime in this profile's `D3D12\` folder. D3D12
    // uses the runtime an executable names only if it is there: with the
    // exports but no `D3D12Core.dll`, device creation fails (on Windows 11
    // too, D3D12_ERROR_INVALID_REDIST) instead of falling back to the in-box
    // runtime. Without the folder the executable names none, as before.
    // OUT_DIR is <target>/<profile>/build/<package>-<hash>/out.
    let out = PathBuf::from(std::env::var_os("OUT_DIR").expect("cargo sets OUT_DIR"));
    let core = out
        .ancestors()
        .find(|p| p.file_name().is_some_and(|n| n == "build"))
        .and_then(|p| p.parent())
        .map(|profile| profile.join("D3D12").join("D3D12Core.dll"));
    match core {
        Some(core) if core.exists() => {
            println!("cargo::rerun-if-changed={}", core.display());
            println!("cargo::rustc-cfg=agility_runtime");
            // Only the MSVC linker takes /EXPORT on a binary.
            println!("cargo:rustc-link-arg-bins=/EXPORT:D3D12SDKVersion,DATA");
            println!("cargo:rustc-link-arg-bins=/EXPORT:D3D12SDKPath,DATA");
        }
        _ => {
            // A release executable without the exports runs on Windows 11's
            // in-box D3D12 only; on Windows 10 the title's root signatures are
            // refused (flags 0xc00, heaps indexed directly need the Agility
            // runtime). A release build without the staged runtime is an error
            // (`JAXE_ALLOW_INBOX_D3D12=1` to build one anyway).
            println!("cargo::rerun-if-env-changed=JAXE_ALLOW_INBOX_D3D12");
            if std::env::var("PROFILE").as_deref() == Ok("release")
                && std::env::var_os("JAXE_ALLOW_INBOX_D3D12").is_none()
            {
                panic!(
                    "release build without the D3D12 Agility runtime: run `cargo xtask agility` for this \
                     target folder first (or set JAXE_ALLOW_INBOX_D3D12=1)"
                );
            }
            // Watching a missing file would rebuild the executable every
            // time; `cargo xtask agility` touches this file instead.
            println!("cargo::rerun-if-changed=build.rs");
        }
    }
}

/// The resource compiler: `RC` if set (e.g. llvm-rc), else the newest
/// Windows SDK's x64 rc.exe, else rc.exe on PATH.
fn find_rc() -> Option<PathBuf> {
    println!("cargo::rerun-if-env-changed=RC");
    if let Some(rc) = std::env::var_os("RC").filter(|v| !v.is_empty()) {
        return Some(rc.into());
    }
    let kits = std::env::var_os("ProgramFiles(x86)")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(r"C:\Program Files (x86)"))
        .join(r"Windows Kits\10\bin");
    let mut versions: Vec<PathBuf> = std::fs::read_dir(&kits)
        .into_iter()
        .flatten()
        .filter_map(Result::ok)
        .map(|e| e.path().join("x64").join("rc.exe"))
        .filter(|p| p.exists())
        .collect();
    versions.sort();
    versions
        .pop()
        .or_else(|| cfg!(windows).then(|| PathBuf::from("rc.exe")))
}

/// Writes asap.ico and asap.rc to OUT_DIR, compiles them, links the .res
/// into the executable. Without a resource compiler the build goes on
/// without them (a warning says so): they are identity, not function.
fn resources() {
    println!("cargo::rerun-if-changed=build_icon.rs");
    let out = PathBuf::from(std::env::var_os("OUT_DIR").expect("cargo sets OUT_DIR"));
    let version = std::env::var("CARGO_PKG_VERSION").unwrap_or_default();
    let mut parts: Vec<u16> = version
        .split(['.', '-'])
        .filter_map(|p| p.parse().ok())
        .collect();
    parts.resize(4, 0);
    let numeric = format!("{},{},{},{}", parts[0], parts[1], parts[2], parts[3]);
    let ico = out.join("asap.ico");
    if std::fs::write(&ico, icon::ico()).is_err() {
        return;
    }
    let rc = format!(
        r#"1 ICON "{icon}"
1 VERSIONINFO
FILEVERSION {numeric}
PRODUCTVERSION {numeric}
FILEOS 0x40004
FILETYPE 0x1
BEGIN
  BLOCK "StringFileInfo"
  BEGIN
    BLOCK "040904B0"
    BEGIN
      VALUE "CompanyName", "ASAP project"
      VALUE "FileDescription", "ASAP - AMD First. Made in Argentina."
      VALUE "FileVersion", "{version} AMD Experimental"
      VALUE "InternalName", "asap"
      VALUE "LegalCopyright", "GPL-3.0-or-later. Based on JAXE."
      VALUE "OriginalFilename", "asap.exe"
      VALUE "ProductName", "ASAP"
      VALUE "ProductVersion", "{version} AMD Experimental"
    END
  END
  BLOCK "VarFileInfo"
  BEGIN
    VALUE "Translation", 0x409, 1200
  END
END
"#,
        icon = ico.display().to_string().replace('\\', "\\\\"),
    );
    let script = out.join("asap.rc");
    let res = out.join("asap.res");
    if std::fs::write(&script, rc).is_err() {
        return;
    }
    let Some(compiler) = find_rc() else {
        println!(
            "cargo::warning=no resource compiler (rc.exe): asap.exe is built without its icon and version information"
        );
        return;
    };
    if compile_rc(&compiler, &script, &res) {
        println!("cargo:rustc-link-arg-bins={}", res.display());
    } else {
        println!(
            "cargo::warning={} could not compile the icon and version resource: asap.exe is built without them",
            compiler.display()
        );
    }
}

fn compile_rc(compiler: &Path, script: &Path, res: &Path) -> bool {
    std::process::Command::new(compiler)
        .arg("/nologo")
        .arg("/fo")
        .arg(res)
        .arg(script)
        .status()
        .is_ok_and(|s| s.success())
}
