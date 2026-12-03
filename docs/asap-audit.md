# ASAP audit — what the code shows, and what still has to be measured

This audit reads the runtime's code and its own comments; the figures in
quotes come from earlier JAXE measurements recorded in those comments. Each
point is marked:

* **Confirmed (code)**: the mechanism is in the code as described.
* **Hypothesis**: likely, not measured on an RX 6800 XT yet.
* **To measure**: ASAP now records what is needed (`ASAP_TELEMETRY_LOG`,
  `ASAP_FRAMETIME_LOG`, the overlay); the launcher's benchmark collects it.

No optimisation below was turned on by default without a measurement behind
it.

## 1. Objects and vegetation that appear and disappear

| Mechanism | Status | Where |
|-----------|--------|-------|
| **Indirect budget per command list.** Past 2^27 vertex instances (or threads), REST mode empties every later record of the list, and which records those are changes with the camera. ASAP raised it to 2^29 on AMD. | Confirmed (code), fixed in 0.1.0 | `jaxe-gpu/src/indirect.rs` (`budget_log2`, `rest`) |
| **Draws dropped while their pipeline compiles.** A pipeline is made by workers on its first draw. Past the frame's wait budget, 500 ms by default (`JAXE_PIPELINE_WAIT_MS`), the draw is dropped and the object is missing until the pipeline is ready. Screen passes and compute have 10 s budgets. | Confirmed (code) | `jaxe-gpu/src/pipeline/make.rs` |
| **Textures shown late.** The texture pass runs under a per-frame time and byte budget (launcher: 8 ms, `JAXE_TEXTURE_STAGE_MS`). With `JAXE_TEXTURE_NO_WAIT=1` (launcher default) a texture whose memory is being remapped is read a frame later. A texture not uploaded yet uses the neutral texture. | Confirmed (code) | `jaxe-gpu/src/draw.rs`, `texture.rs`, `descriptor/host.rs` (`neutral_hits`) |

**Risk of the larger indirect budget.**
* **Purpose of the budget:** it stops garbage records from running for
  seconds and triggering a TDR.
* **Per-record caps are unchanged:** 2^26 vertex instances a record and 2^20
  threads a dispatch.
* **Effect of 2^29:** a list of garbage records can run 4× longer before it
  is cut. It adds no memory: the budget is one counter per list.
* **Status: hypothesis.** On RDNA 2 this should stay far below the 2 s TDR
  limit. This is not measured.
* **How to check:**
  * the overlay's **cut** counter and `cut_indirect_per_frame` in the
    telemetry;
  * any TDR in the log;
  * `ASAP_INDIRECT_BUDGET_LOG2=27` / `28` to compare (launcher: Diagnóstico →
    Presupuesto indirecto).

**What the telemetry now separates:**
* `dropped_draws_per_frame` (pipelines not ready, missing views);
* `cut_indirect_per_frame` (indirect budget);
* `pipelines_compiling`.

A vegetation pop that coincides with `pipelines_compiling > 0` and dropped
draws is the pipeline cause. One with cut > 0 is the indirect cause.

## 2. Stutter and shader compilation

* **Confirmed (code): compiling and caching.**
  * Pipelines compile on worker threads (`JAXE_PIPELINE_WORKERS`, 2 to 6 by
    core count), never on the title's recording threads. JAXE measured over
    30 s for the first world frame when that was done inline.
  * The pipeline book (`known-pipelines.bin`) records every pipeline a
    session used. `asap warm` compiles them ahead with several processes
    (launcher: *Compilar shaders antes*, *Precompilar shaders*).
  * The book is keyed by a fingerprint of the translator and the **driver
    version** (`pipeline/known.rs::fingerprint`). A driver or ASAP update
    recompiles automatically.
  * A pipeline that crashed the driver is quarantined in `warm-bad.txt` with
    its fingerprint, and retried after a driver update.
  * *Reparar shaders* moves the cache aside.
* **Confirmed (code): the driver keeps compiling afterwards.** The driver's
  background recompilation ("D3D Background Thread") made frames slower in
  a JAXE run. It is left on by default (`JAXE_D3D12_BACKGROUND`), because
  the cost of turning it off was not measured.
* **To measure:**
  * how many pipelines are still compiled during play after a warm cache
    (`pipelines_compiling`);
  * the benchmark's cold-cache vs warm-cache runs.

## 3. CPU: low total use but low frame rate

* **Confirmed (code): what the runtime does on the CPU.**
  * Title threads record command lists.
  * The runtime translates and submits them: "thin" and "land" threads, 4 to
    8 by core count (`JAXE_THIN_THREADS`, `JAXE_LAND_THREADS`).
  * Pipeline workers compile.
  * The texture pass and the title-memory copy-back run in the submission
    path (`COPY_BACK`, `PREPARING`).
* **Hypothesis.** One saturated thread (the title's main/render thread, or
  submission) limits the frame while 12 cores average 20–30 %. A per-core
  CPU average hides this.
* **New measurement.** The overlay and the telemetry show the **busiest
  logical processor** (`cpu_peak_core_pct`) beside the total, and the copy-back
  time per frame. With `gpu_busy_pct` low and one core near 100 %, the limit
  is a CPU thread, not the GPU.
* **Not done.** No priorities were raised and no threads were forced. The
  launcher keeps JAXE's thread counts by core count.

## 4. Streaming (new areas: buildings, vegetation, textures)

* **Confirmed (code): what limits streaming.**
  * Texture uploads are paced by a time budget per frame, with a bounded
    catch-up when ≥1024 textures are due (`JAXE_TEXTURE_CATCHUP`).
  * Under host memory pressure (free RAM ≤ 3 GiB or commit ≤ 4 GiB) prefetch
    is limited and idle staging is trimmed (`residency.rs`).
  * Title memory is remapped while the world streams in. JAXE measured
    waits of up to 3.7 s on the mapping lock, which is the reason for
    `JAXE_TEXTURE_NO_WAIT`.
* **Confirmed (launcher): RAM-dependent settings.** On PCs with less than
  24 GB, the title's memory is backed by a file (`JAXE_FILE_PHYSICAL`). It is
  not on 32 GB PCs: there it caused 200 ms frames.
* **To measure:**
  * frame time spikes against `vram_used_bytes`, `vram_budget_bytes` and the
    runtime's VRAM split (textures, render targets, buffers, BVH);
  * whether the 16 GB RX 6800 XT runs near its budget (eviction) or not.

## 5. Output and frame pacing

* **Confirmed (code): what sets the pace.**
  * The frame clock ticks at the title's interval, or at
    `JAXE_FRAME_INTERVAL_MS` (0 means no wait). The loader patches the
    title's own frame rate to match, so its limiter and simulation step
    follow.
  * The simulation step is at least `1/rate` and at most 1/15 s.
  * The title scales some per-frame amounts by rate (0.7 at 40, 0.5 from
    60). This is the title's own code, not a guess.
* **Frame rates offered by the launcher:**
  * 30: the console's rate.
  * 40 and 45: not validated.
  * 60: the original "Uncapped (unstable)" used 16.667 ms, so 60.
  * Sin límite: 0 ms, experimental.
* **Confirmed (code): presentation.**
  * VSync and tearing follow `JAXE_VSYNC` and `JAXE_ALLOW_TEARING`. Tearing
    needs DXGI support, which `asap hardware` reports.
  * VRR/FreeSync works through tearing-allowed presents in borderless mode.
    ASAP has no setting of its own for it.
* **Confirmed (code): counting.**
  * `perfmon` counts native presents. Generated frames are counted
    separately, from the frame generation proxy.
  * Output = native + generated.

## 6. FSR and Frame Generation — what the runtime really supports

| Option | Runtime | Notes |
|--------|---------|-------|
| Upscaler Off (game's own) | `JAXE_FSR_PC=0` | |
| FSR 3.1 | `JAXE_FSR_VERSION=3` | Newest FSR 3.1.x the SDK offers |
| FSR 4 (4.1.2) | default when offered | Only when the SDK/driver offers FSR 4.1.2 for the adapter; otherwise FSR 3.1, said in the log and shown in the overlay (`fsr_version`) |
| FSR 2 | **not supported** | The integration selects FSR 3.1/4.1.2 providers only |
| Quality / Balanced / Performance | `JAXE_FSR_4K` | |
| Native AA, Ultra Performance | **not supported** | `FsrPreset` has three modes |
| Frame Generation 3 (analytical) | `JAXE_FIDELITYFX_FRAMEGEN=1` | Needs the PC upscaler (its depth and motion vectors) |
| Frame Generation 4 (ML, 4.0.2) | `JAXE_FIDELITYFX_FRAMEGEN=4` | Driver-provided; on RX 6000/7000 refused → falls back to FG 3 (logged) |

The launcher offers exactly these and labels fallbacks. The overlay names the
upscaler and frame generation actually loaded.

## 7. RDNA 2 specifics

* **Confirmed (code).**
  * Wave size: RDNA reports 32–64 lanes. The shader translator is told the
    host's widest wave and whether it is RDNA (`set_host_rdna`), so the
    console's wave64 compute keeps its cross-lane semantics.
  * The indirect budget default is per vendor.
  * Root signatures, descriptor heaps (`JAXE_VIEW_HEAP_BITS=22`) and the
    residency policy are JAXE's, tuned on RDNA 3/4 cards.
* **Not done.** RDNA 3/4-only features are not forced. `asap hardware`
    reports the real tiers (mesh shaders, VRS, sampler feedback, enhanced
    barriers, GPU upload heap) so that any later change can be gated on them.
* **Hypothesis.** RDNA 2 (Infinity Cache 128 MB on Navi 21) may react
  differently from RDNA 3/4 to the window and VRAM caps the launcher sets.
  Run the benchmark before changing any of them.

## 8. Next steps that need measurements from the RX 6800 XT

1. Benchmark in two configurations, cold and warm cache, then with FG off and
   on (launcher → Diagnóstico → Benchmark), and send the report.
2. From `cpu_peak_core_pct`, `gpu_busy_pct` and `gpu_idle_us`, decide
   whether the limit is a CPU thread or the GPU.
3. If pops coincide with `pipelines_compiling`, see whether a longer
   `JAXE_PIPELINE_WAIT_MS` during the first minutes trades a hitch for a
   missing object. This is a choice the user makes, not a default.
4. If spikes coincide with VRAM near its budget, revisit the card windows
   and buffer caps for 16 GB RDNA 2.
