# ASAP — AMD First. Made in Argentina.

**ASAP v0.1.0 — AMD First Experimental** runs Xbox Series titles natively on Windows,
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
| Overlay | **ASAP Performance Monitor** on F3: compact → detailed → hidden; render, generated and presented FPS, lows, frame time graph, CPU (total and busiest core), GPU, RAM, VRAM split, resolution, FSR, frame generation, console profile, shader state. |
| Launcher | `ASAP Launcher.cmd`: every setting of the original launcher, ASAP presets (Quality, Balanced, Performance, RDNA 2, Safe Mode, Custom), profiles import/export, hardware and D3D12 capability detection, benchmark (cold/warm cache, FG off/on), diagnostics and technical report, shader tools, recovery. |
| Measurement | `ASAP_TELEMETRY_LOG`: one JSON line a second (CPU, busiest core, GPU, memory, dropped draws, cut indirect records, pipelines compiling). `asap.exe hardware`: the D3D12 device's real capabilities as JSON. |
| Identity | `asap.exe` with its own icon and version information, `ASAP_*` settings, window titles, logs, docs. |
| Releases | GitHub Actions builds, tests and packages `ASAP-v0.1.0-AMD-Windows-x64.zip` (+ SHA-256) on Windows x64. |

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
| `ASAP_TELEMETRY_LOG` | Path of a JSON-lines file with one record of measurements a second. |
| `ASAP_PANEL_SCALE` | Overlay size on top of its resolution scaling (0.5–2). |
| `ASAP_INDIRECT_BUDGET_LOG2` | Per-list indirect work budget (20..30; default 29 on AMD, 27 elsewhere). |
| `ASAP_CONFIG` | A config file other than `asap.toml` (then `jaxe.toml`); see `asap.example.toml`. |
| `ASAP_STATUS_FILE` | File where `asap.exe` writes its startup stage (the launcher's loading screen reads it). |

## Building

Windows, Rust toolchain from `rust-toolchain.toml`:

```bash
cargo xtask agility
```

```bash
cargo build --release -p jaxe
```

The executable is `target\release\asap.exe` (with ASAP's icon and version
information when the Windows SDK's `rc.exe` is found; `RC=<path>` picks another
resource compiler). To make the same package as a release:

```bash
powershell -NoProfile -ExecutionPolicy Bypass -File release\package.ps1
```

It writes `dist\ASAP-v<version>-AMD-Windows-x64.zip` and its `.sha256`.

### Continuous integration and releases

* `.github/workflows/ci.yml`: once per change of a pull request (and on pushes
  to `dev`); a newer commit cancels the run of the one before it. Jobs:
  clippy (default and diagnostics builds), the default tests (including the
  loader's homebrew probe title and the asset policy), the diagnostics tests,
  and the launcher (parsed in Windows PowerShell 5.1 and 7, `-SelfTest`).
* `.github/workflows/release.yml`: on a `v*` tag (or run by hand), what CI does
  not build: the Windows x64 release executable, smoke checks of `asap.exe`
  and the launcher, the ZIP and `SHA256SUMS.txt`; for a tag, a GitHub
  **pre-release** with `docs/release-notes-v<version>.md` as its notes. Tag
  only commits whose pull request passed CI.

To publish a version: set `version` in `Cargo.toml`, add its
`docs/release-notes-v<version>.md` and `CHANGELOG.md` entry, then push the tag:

```bash
git tag v0.1.0
```

```bash
git push origin v0.1.0
```

## Verifying on your machine

See [docs/asap-testing.md](docs/asap-testing.md): what to run on the
RX 6800 XT, what to look at in the logs, and how to compare frame times
before and after with the launcher's benchmark.

See also [CHANGELOG.md](CHANGELOG.md) and the audit of the runtime,
[docs/asap-audit.md](docs/asap-audit.md) (what is confirmed in the code, what
still has to be measured).

## Credits

* **JAXE** and its AMD branch: the emulator core, D3D12.X translation, shader
  translator, HLE runtime and the original launcher — all the hard work this
  builds on. GPL-3.0-or-later; see [LICENSE](LICENSE).
* AMD FidelityFX SDK (MIT) — loaded at run time from the user's own folder.
* ASAP: AMD-first fixes, measurement, overlay, launcher and identity.
