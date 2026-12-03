# ASAP — AMD First. Made in Argentina.

**ASAP v0.1.0 AMD Experimental** runs Xbox Series titles natively on Windows,
translating D3D12.X onto the PC's DirectX 12, with AMD Radeon (RDNA 2/3/4) as
the primary target.

ASAP is based on the AMD branch of **JAXE** (`eikkapine/jaxe`), licensed
GPL-3.0-or-later. The license, the crate names (`jaxe-*`) and every `JAXE_*`
setting are kept; see [Credits](#credits).

> You need your own legally obtained copy of a title (or homebrew / test
> applications). Nothing from any game is stored in this repository — see
> [docs/asset-policy.md](docs/asset-policy.md).

## What is new in 0.1.0 AMD Experimental

| Area | Change |
|------|--------|
| Graphics | Vegetation (trees, grass and their shadows) no longer pops in and out when a command list's indirect work passes the clamp's budget — see [docs/asap-changes.md](docs/asap-changes.md). |
| Measurement | Native, generated and output frame rates are measured apart; 1% / 0.1% lows; optional per-frame CSV (`ASAP_FRAMETIME_LOG`). |
| Overlay | **ASAP Performance Monitor** on F3: compact → detailed → hidden. |
| Launcher | `ASAP Launcher.cmd`: dark theme, profiles, FSR and Frame Generation set independently, FPS limit, overlay, diagnostics and logs, benchmark. |
| Identity | `asap.exe`, `ASAP_*` settings, window titles, logs, docs. |

## Recommended hardware (reference machine)

Ryzen 9 7900X · Radeon RX 6800 XT (16 GB) · 32 GB RAM · Windows 11.
Any AMD RX 6000 or newer is supported; other GPUs may run with reduced
features.

## Settings

Every setting can be given as `ASAP_<NAME>` or `JAXE_<NAME>`. When both are
set, the `ASAP_` value wins. Older presets keep working unchanged.

| Setting | Meaning |
|---------|---------|
| `ASAP_GAME_DIR` | The title's folder (the one with `MicrosoftGame.Config`). |
| `ASAP_CACHE_DIR`, `ASAP_DATA_DIR` | Caches and saves. Default `%LOCALAPPDATA%\asap\…`; an existing `%LOCALAPPDATA%\jaxe\…` keeps being used. |
| `ASAP_FIDELITYFX_DIR` | The FidelityFX SDK `signedbin` folder (FSR upscaler / frame generation DLLs). |
| `ASAP_PANEL=1` | Show the Performance Monitor at start (F3 cycles it anyway). |
| `ASAP_PANEL_MODE` | `compact` (default) or `detailed`. |
| `ASAP_PANEL_POS` | `top-left`, `top-right` (default), `bottom-left`, `bottom-right`. |
| `ASAP_FRAMETIME_LOG` | Path of a CSV with one line per native frame. |
| `ASAP_INDIRECT_BUDGET_LOG2` | Per-list indirect work budget (20..30; default 29 on AMD, 27 elsewhere). |
| `ASAP_CONFIG` | A config file other than `asap.toml` (then `jaxe.toml`). |

## Building

Windows, Rust toolchain from `rust-toolchain.toml`:

```bash
cargo xtask agility
```

```bash
cargo build --release -p jaxe
```

The executable is `target\release\asap.exe`. Copy it beside the files in
`release\` (`ASAP Launcher.cmd`, `asap.ps1`).

## Verifying on your machine

See [docs/asap-testing.md](docs/asap-testing.md): what to run on the
RX 6800 XT, what to look at in the logs, and how to compare frame times
before and after with the launcher's benchmark.

## Credits

* **JAXE** and its AMD branch: the emulator core, D3D12.X translation, shader
  translator, HLE runtime and the original launcher — all the hard work this
  builds on. GPL-3.0-or-later; see [LICENSE](LICENSE).
* AMD FidelityFX SDK (MIT) — loaded at run time from the user's own folder.
* ASAP: AMD-first fixes, measurement, overlay, launcher and identity.
