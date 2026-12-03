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

Check that the launcher script parses (prints nothing when it is fine), and
run its self test:

```bash
powershell -NoProfile -Command "$e=$null; [void][System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path release\asap.ps1), [ref]$null, [ref]$e); $e"
```

```bash
powershell -NoProfile -ExecutionPolicy Bypass -File release\asap.ps1 -SelfTest
```

## 2. Vegetation flicker (the main fix)

1. Start with **ASAP Launcher.cmd**, preset **ASAP RDNA 2** (or **ASAP Balanced**), overlay on,
   mode **Detallado**.
2. Go somewhere with dense trees and grass and turn the camera slowly.
3. In the overlay, the **cut** counter should stay at 0 (it counts indirect
   records that ran empty for lack of budget).
4. In `logs\run-*.log`, look for
   `indirect records a frame ran empty for want of their list's budget`.
   The frame lines show the budget in use: `2^29` on AMD.

Before / after on the same spot: set **Rendimiento → Presupuesto indirecto**
to 2^27 (JAXE's budget), play the same scene,
then set it back to Auto. With 27, the old flicker and refusals should come back; with
the default, not. If a driver ever hangs (TDR) with 29, try 28 and report it.

## 3. Benchmark (launcher → Benchmark)

1. Pick the duration (120 s is a good start), the warm-up (10 s) and a name
   for the route. Press **Iniciar benchmark**. Drive the same route every
   time, then close the game.
2. The launcher measures from the end of the warm-up to the end of the
   duration. It saves `benchmarks\bench-*.json` and a row in
   `benchmarks\results.csv` with:
   * render, generated and presented fps;
   * 1% and 0.1% lows;
   * frame time average, p99 and worst, and spikes;
   * CPU and busiest core, GPU busy, VRAM peak;
   * dropped draws, cut indirect records, seconds compiling pipelines.
3. **Cold vs warm cache.** The first run after an update or a driver change
   is detected as *fría*: pipelines had to be compiled. Run it again for
   *caliente*.
4. **Frame generation.** Run once with FG off and once with it on. Render
   fps should be about the same; generated fps appears;
   presented = render + generated.
5. Diagnóstico → **Generar informe técnico** puts the system, the D3D12
   capabilities, the settings, every benchmark and the log's warnings into
   one text file in `reports\`. That file is what to send back.

The raw logs are `logs\frametimes-*.csv` (`time_ms,frame_ms,generated`)
and `logs\telemetry-*.jsonl` (one JSON line a second).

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
