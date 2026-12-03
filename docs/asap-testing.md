# Verifying ASAP on your PC (RX 6800 XT reference)

This build was compiled and checked for `x86_64-pc-windows-msvc` and its unit
tests were run where the platform allows. It has **not** been run on AMD
hardware: the numbers below come from your machine, not from us.

## 1. Build

On Windows, from the repository root (Rust toolchain from
`rust-toolchain.toml`):

```bash
cargo xtask agility
```

```bash
cargo build --release -p jaxe
```

Copy `target\release\asap.exe` and the D3D12 folder beside
`release\ASAP Launcher.cmd` and `release\asap.ps1`, in your existing release
folder (your `cache`, `data` and `fidelityfx` folders stay where they are;
`jaxe.ini` is carried over to `asap.ini`).

Check that the launcher script parses (prints nothing when it is fine):

```bash
powershell -NoProfile -Command "$e=$null; [void][System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path release\asap.ps1), [ref]$null, [ref]$e); $e"
```

## 2. Vegetation flicker (the main fix)

1. Start with **ASAP Launcher.cmd**, profile **Equilibrado**, overlay on,
   mode **Detallado**.
2. Go somewhere with dense trees and grass and turn the camera slowly.
3. In the overlay, the **cut** counter should stay at 0 (it counts indirect
   records that ran empty for lack of budget).
4. In `logs\run-*.log`, look for
   `indirect records a frame ran empty for want of their list's budget`.
   The frame lines show the budget in use: `2^29` on AMD.

Before / after on the same spot: put `ASAP_INDIRECT_BUDGET_LOG2=27` in
**Diagnóstico → Ajustes avanzados** (the old budget), play the same scene,
then clear it. With 27, the old flicker and refusals should come back; with
the default, not. If a driver ever hangs (TDR) with 29, try 28 and report it.

## 3. Frame times, native vs generated

1. Leave **Registrar frametimes** on (Overlay section).
2. Play a fixed route for 2-3 minutes; close the game.
3. **Diagnóstico → Analizar última sesión**: average native fps, frame time,
   worst frame, 1% and 0.1% lows, generated fps and output fps.
4. Repeat with Frame Generation on: native fps should stay about the same,
   generated fps should appear, and output = native + generated.

The CSV is `logs\frametimes-*.csv` (`time_ms,frame_ms,generated`) if you want
to load it in CapFrameX or a spreadsheet.

## 4. Overlay

* F3 cycles compact → detailed → hidden.
* Values that the runtime does not know show **N/A** (e.g. internal
  resolution when the PC FSR is not used).
* Positions: Overlay → Posición. Scales with the output height.

## 5. FSR and Frame Generation

* FSR on, FG off; then FSR on, FG on: both must start; check the log's
  FidelityFX lines for the version and provider picked.
* FSR off: FG is disabled in the launcher with the reason.
* On RX 6800 XT: Auto picks FSR 3.1 and FG 3. FSR 4 can be chosen by hand; it
  needs a 2026 driver and falls back to FSR 3.1 by itself otherwise (logged).

## 6. Loading screen

* First start after an update: "Traduciendo shaders", then "Compilando
  pipelines" with `N de M`, then the startup stages, closing on the first
  frame.
* Later starts: preparation takes about a second.
* Kill `asap.exe` from Task Manager during start-up: the launcher reports it
  and offers to open the log.

## 7. What to send back

`Diagnóstico → Copiar informe del sistema` (copies hardware, driver,
FidelityFX DLLs, settings and the last session's numbers) plus the
`logs\run-*.log` of a run that shows a problem.
