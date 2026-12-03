# ASAP 0.1.0 AMD Experimental — what changed and why

Each change names the cause found in the code first, then the fix. Nothing
here lowers the picture to gain frames.

## 1. Vegetation, trees and their shadows popping in and out

**Cause.** Indirect draws and dispatches (the title's GPU-culled work: foliage,
trees, shadow cascades) go through a compute shader that clamps every record
before the host executes it (`crates/jaxe-gpu/src/indirect.rs`, and its batched
form in `indirect/batch.rs`). Besides clamping each record, it charges each one
against a **per-command-list budget**: 2^27 work items. Past the budget, in
the default REST mode, **every later record in that list runs empty**.

The records that come last in a list are the ones the title culls on the GPU,
and their count changes from frame to frame with the camera. So the frames that
crossed the budget drew those meshes, and the next frame did not: the
flicker. The runtime already logged it as
`N indirect records a frame ran empty for want of their list's budget`.

**Fix.**
* The budget is a compile-time define in the shader (`BUDGET_LOG2`). It is
  now 2^29 on AMD adapters and stays 2^27 elsewhere. RDNA 2/3/4 cards execute
  that much work in a list without a TDR.
* `ASAP_INDIRECT_BUDGET_LOG2` (20..30) sets it by hand. Use it to compare
  before and after (27 is the old value) or to go back if a driver misbehaves.
* Refusals are counted (`BUDGET_REFUSED_TOTAL`). The first one logs a warning
  with the budget in use. The per-frame log line shows `2^n`, and the overlay
  shows a **cut** counter in detailed mode.

**What was checked and left unchanged.**
* **FSR inputs.** The reactive and transparency masks reach the PC upscaler
  correctly.
* **Frame generation flags.** The flag mask matches the SDK's bits.
* **Other pop-in sources, not changed without a capture that shows them:**
  * the neutral texture used while a texture streams in (alpha `0x7F`);
  * draws dropped while their pipeline is still compiling. Shader
    preparation before playing avoids most of these.

## 2. Measurement: native and generated frames apart

**Cause.** Frame generation inserts frames between the title's own frames. A
counter on the swap chain counts both kinds, which makes the title look faster
than it is.

**Fix.** `crates/jaxe-gpu/src/perfmon.rs` times every native present and
counts the frames FG generated alongside it. Over a 5 s window it reports:
* native, generated and output FPS;
* average, last and worst frame time;
* 1% and 0.1% lows (1000 / mean of the slowest 1 % or 0.1 % of frame times,
  as PresentMon and CapFrameX compute them).

`ASAP_FRAMETIME_LOG=<file.csv>` writes one line per native frame
(`time_ms,frame_ms,generated`). A thread of its own writes it, so the present
thread never waits for the disk.

No optimisation was applied blind. This build measures, so that the next change
can be justified with numbers from the RX 6800 XT.

## 3. Identity: JAXE → ASAP

* **Executable and config.** The executable is `asap.exe`. The config file
  is `asap.toml`, then `jaxe.toml`.
* **Data folders.** The default is `%LOCALAPPDATA%\asap`. An existing
  `%LOCALAPPDATA%\jaxe` keeps being used.
* **Settings.** Every `ASAP_*` variable is copied onto its `JAXE_*` name at
  start, and the `ASAP_` value wins. Every older preset keeps working.
* **Visible text.** Top-level window titles end in `— ASAP <version>`. Console
  and log messages use `asap:`.
* **Kept on purpose.**
  * The crate names (`jaxe-*`) and the `JAXE_*` settings, for compatibility.
  * The GPL-3.0-or-later license.
  * The credits to JAXE.

## 4. ASAP Performance Monitor (F3)

`crates/jaxe-gpu/src/host/panel.rs`:
* **Rendering.** The panel is drawn on the CPU (GDI text, antialiased rounded
  card) into one small texture and alpha-blended over the back buffer. It
  only covers its own rectangle.
* **Look.** A semi-transparent black card with celeste accents, scaled to the
  output height.
* **Modes.** F3 cycles compact → detailed → hidden.
* **Data.**
  * Native / output / generated FPS, 1% and 0.1% lows, frame time with a live
    graph.
  * CPU and GPU busy, RAM and VRAM.
  * Internal and output resolution, the FSR mode, the FG state, the version.
  * Each value comes from the runtime. A value that is not known shows
    **N/A**, never a guess.

## 5. Launcher and loading screen

`release/ASAP Launcher.cmd` + `release/asap.ps1`. See the README's settings
table and the launcher's tooltips.
* **Defaults that keep the picture.**
  * World detail starts at High (LOD 1.0). JAXE's launcher started at
    Performance (0.5).
  * FSR starts at Quality.
  * FSR Auto picks FSR 4 on RDNA 4 and FSR 3.1 on RDNA 2/3, where FSR 4 is
    the driver's slower INT8 port.
* **FSR and frame generation.** They are chosen separately. FG needs the PC
  upscaler, because it uses FSR's depth and motion vectors. The launcher says
  so and disables FG when FSR is off, rather than pretending FG works alone.
* **Loading screen.** Progress comes from two real sources:
  * the shader preparation's own output (`N of M` pipelines);
  * the runtime's startup stages (`JAXE_STATUS_FILE`: preparing, loaded,
    GPU ready, running, first frame).

  It adds no waits of its own.
