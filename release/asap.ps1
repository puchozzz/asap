# ASAP Launcher — AMD First. Made in Argentina.
# Based on the JAXE launcher (GPL-3.0-or-later). Detects the PC, applies the chosen profile, shows the
# loading screen with the real startup progress, runs the game.
# Settings live in asap.ini beside this file (jaxe.ini is carried over once); every run writes
# logs\run-<time>.log, logs\settings-<time>.txt and logs\frametimes-<time>.csv.
param([switch]$NoGui, [switch]$Warm)
$ErrorActionPreference = 'Stop'
# The .cmd starts PowerShell in a visible console with -NoExit, so that if anything fails before the
# window opens the error stays on screen. Once this script runs, hide that console.
Add-Type -Namespace asapLauncher -Name Con -MemberDefinition '[DllImport("kernel32.dll")] public static extern System.IntPtr GetConsoleWindow(); [DllImport("user32.dll")] public static extern bool ShowWindow(System.IntPtr h, int c);'
if (-not $NoGui -and -not $Warm) { [void][asapLauncher.Con]::ShowWindow([asapLauncher.Con]::GetConsoleWindow(), 0) }
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$Root = $PSScriptRoot
$Exe = Join-Path $Root 'asap.exe'
# A folder that still has only the JAXE build keeps working.
if (-not (Test-Path -LiteralPath $Exe) -and (Test-Path -LiteralPath (Join-Path $Root 'jaxe.exe'))) { $Exe = Join-Path $Root 'jaxe.exe' }
$ExeName = [IO.Path]::GetFileNameWithoutExtension($Exe)
$Ini = Join-Path $Root 'asap.ini'
$Profiles = Join-Path $Root 'profiles'
# Settings saved by an older release (JAXE's, or the name before it) carry over once.
foreach ($old in @((Join-Path $Root 'jaxe.ini'), (Join-Path $Root ('vic' + 'tory.ini')))) {
    if (-not (Test-Path -LiteralPath $Ini) -and (Test-Path -LiteralPath $old)) { Copy-Item -LiteralPath $old $Ini }
}
$Repo = 'puchozzz/asap'
$AsapVersion = '0.1.0 AMD Experimental'
# The title's executable and title ID come from the game folder's own MicrosoftGame.Config, so any title
# folder the player picks works; nothing title-specific is written here.
function Read-TitleInfo($dir) {
    $cfg = if ($dir) { Join-Path $dir 'MicrosoftGame.Config' } else { $null }
    if (-not $cfg -or -not (Test-Path -LiteralPath $cfg)) { return $null }
    $text = Get-Content -LiteralPath $cfg -Raw
    $exe = [regex]::Match($text, '<Executable\s+Name="([^"]+)"').Groups[1].Value
    $id = [regex]::Match($text, '<TitleId>\s*([0-9A-Fa-f]+)\s*</TitleId>').Groups[1].Value
    if (-not $exe) { return $null }
    [pscustomobject]@{ Exe = $exe; TitleId = $id.ToUpper() }
}
$GameExeName = ''
$TitleId = ''
function Set-Title($dir) {
    $t = Read-TitleInfo $dir
    if ($t) { $script:GameExeName = $t.Exe; $script:TitleId = $t.TitleId }
    [bool]$t
}
$Version = if (Test-Path "$Root\version.txt") { (Get-Content "$Root\version.txt" -Raw).Trim() } else { '' }

function Show-Msg($text, $buttons = 'OK', $icon = 'Information') { [Windows.Forms.MessageBox]::Show($text, 'ASAP', $buttons, $icon) }

# ---------- hardware ----------
function Get-Hardware {
    $gpus = Get-CimInstance Win32_VideoController | Where-Object { $_.Name -match 'AMD|Radeon' -and $_.Name -notmatch 'Graphics$' }
    if (-not $gpus) { $gpus = Get-CimInstance Win32_VideoController }
    $gpu = $gpus | Select-Object -First 1
    $name = $gpu.Name
    # Real VRAM size: Win32_VideoController caps at 4 GB, the driver key has the 64-bit value.
    # Only the driver key of the chosen GPU counts (another card may be bigger).
    $vram = 0
    Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}' -ErrorAction SilentlyContinue | ForEach-Object {
        $p = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue
        $v = $p.'HardwareInformation.qwMemorySize'
        if ($p.DriverDesc -eq $name -and $v -and [uint64]$v -gt $vram) { $vram = [uint64]$v }
    }
    $warn = @()
    if (-not $vram -and $gpu.AdapterRAM) { $vram = [uint64]$gpu.AdapterRAM; $warn += 'VRAM read from WMI, may show max 4 GB' }
    if (-not $vram) { $warn += 'VRAM unknown, Auto uses Low' }
    $gen = switch -Regex ($name) {
        'RX\s*9\d{3}' { 'RDNA4' } 'RX\s*7\d{3}' { 'RDNA3' } 'RX\s*6\d{3}' { 'RDNA2' } default { 'Unknown' }
    }
    if ($gen -eq 'Unknown') { $warn += 'GPU no reconocida (ASAP necesita AMD RX 6000 o más nueva)' }
    [pscustomobject]@{
        Gpu = $name; Gen = $gen
        VramGB = [math]::Round($vram / 1GB)
        RamGB = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB)
        Threads = [Environment]::ProcessorCount
        Cpu = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim()
        Warning = $warn -join '; '
    }
}

# ---------- settings ----------
# ASAP defaults keep the title's own picture: full world detail (LOD 1.0), FSR at Quality, nothing lowered
# behind the player's back. Lower settings are there to pick, never applied automatically.
$Defaults = [ordered]@{
    GameDir = ''; Quality = 'Auto'; Resolution = 'Auto'; Console = 'Auto'; Fps = '30'; VSync = 'Off'; RayTracing = 'Off'
    Window = 'Borderless'; Overlay = 'Off'; OverlayMode = 'Compact'; OverlayPos = 'top-right'; FrametimeLog = 'On'
    Mouse = 'On'; Performance = 'Off'; Upscaler = 'Auto'; UpscaleQuality = 'Quality'; FrameGen = 'Off'; Precompile = 'On'
    AntiLag = 'Off'; Ultrawide = 'Off'; SkipIntro = 'Off'; WorldDetail = 'High'; Profile = 'Equilibrado'; Extra = ''
}
function Load-Settings {
    $s = [ordered]@{}; foreach ($k in $Defaults.Keys) { $s[$k] = $Defaults[$k] }
    if (Test-Path $Ini) { Get-Content $Ini | Where-Object { $_ -match '^(\w+)=(.*)$' } | ForEach-Object { $s[$Matches[1]] = $Matches[2] } }
    # An older ini has FrameRate instead of Fps.
    if ($s.Contains('FrameRate')) {
        if ($s.FrameRate -like 'Uncapped*') { $s.Fps = '60' }
        if ($s.FrameRate -like '*Frame Gen*' -and $s.FrameGen -eq 'Off') { $s.FrameGen = 'FSR 3 FG' }
        $s.Remove('FrameRate')
    }
    if (-not $s.GameDir) {
        foreach ($d in @((Split-Path $Root), $Root)) { if (Read-TitleInfo $d) { $s.GameDir = $d; break } }
    }
    [void](Set-Title $s.GameDir)
    $s
}
function Save-Settings($s) { $s.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" } | Set-Content $Ini -Encoding UTF8 }

# Proven base (jaxe balanced profile): every tier starts here.
$Base = [ordered]@{
    JAXE_FSR_PC = 1; JAXE_AMBIENT = 0.75; JAXE_AMBIENT_AIR = 1.5; JAXE_AMBIENT_REFLECT = 1.0; JAXE_SCALAR_SPLITS = 0
    JAXE_FRAMEGEN_AHEAD = 1; JAXE_FRAMEGEN_HUDLESS = 1; JAXE_COMPUTE_WAIT_MS = 5000; JAXE_COMPUTE_LATE_WAIT_MS = 400
    JAXE_HELPER_PRIORITY = 1; JAXE_SUBMIT_FRAMES = 2; JAXE_CARD_STEPS = 2; JAXE_PLACED_ORDER = 1; JAXE_FETCH_CHECK = 1
    JAXE_TEXTURE_NO_WAIT = 1; JAXE_TEXTURE_LOOK_MS = 350; JAXE_RELAY = 2; JAXE_WIDE_BACK = 1; JAXE_WIDE_SPIN = 100
    JAXE_CARD_REHASH_RUNS = 1; JAXE_JOIN_COPIES = 1; JAXE_JOIN_BARRIERS = 1; JAXE_UP_QUEUE = 1; JAXE_INDIRECT_WINDOW = 0
    JAXE_RELAY_COPY = 1; JAXE_INDIRECT_BATCH = 1; JAXE_MAP_THREADS = 1; JAXE_CARD_AWAKE = 1; JAXE_SHOW_AFTER = 1
    JAXE_KEEP_SHOWN = 2; JAXE_TEXTURE_AWAY_MS = 10000; JAXE_THIN = 1; JAXE_THIN_THREADS = 4; JAXE_LAND_THREADS = 3
    JAXE_LAND_SKIP = 1; JAXE_JOIN_PARTS = 16; JAXE_UPLOAD_AHEAD = 1; JAXE_HOLES_ONCE = 30; JAXE_FILE_CACHE = 1
    # GPU writes stay on the card (fast); the CPU's own stores go up dword by dword so they never
    # overwrite what shaders wrote beside them (corrupted meshes otherwise). A larger minimum size
    # also avoids that, but its copy-backs are much slower.
    JAXE_WC_NO_BACK = 1; JAXE_WC_KEEP_STORES = 1
    JAXE_CLOSED_PLAN = 1; JAXE_PORT_JOURNAL = 1; JAXE_PORT_GUARD = 1; JAXE_PORT_DESCRIPTORS = 1
    JAXE_SWEEP_ASYNC = 1; JAXE_LIBRARY = 1; JAXE_LIBRARY_STORE_LATER = 1; JAXE_LIBRARY_SAVE_S = 60; JAXE_PIPELINE_BOOK = 1
    JAXE_PIPELINE_WORKERS = 4; JAXE_RESIDENCY = 1; JAXE_SEGMENT_TIGHT = 92; JAXE_STAGING_IDLE_MS = 1500
    JAXE_WINDOW_IDLE_MS = 2500; JAXE_SCRATCH_SPARE_MB = 128; JAXE_READ_KEEP_MB = 16; JAXE_WAIT_RESIDENT = 'textures'
    JAXE_KEEP_FREED = 0; JAXE_LIST_IDLE_MOST = 1024; JAXE_LIST_IDLE_TRIM_S = 60; JAXE_LATE_WAIT_LISTS = 160
    JAXE_BURY_LAG = 4; JAXE_SNAPSHOT_POOL = 32; JAXE_MEMORY_MAP = 0; JAXE_FILE_PHYSICAL = 'auto'
    JAXE_STAGING_BAR = 0; JAXE_SEND_BAR = 0
    JAXE_VIEW_HEAP_BITS = 22          # upstream: larger descriptor heap so dense scenes never refuse draws
    JAXE_SKIP_PIPELINES = '240cb516c1af0bc3'   # RDNA4 driver crash in one hair-shadow shader
    JAXE_KBM_PC = 1; JAXE_PANEL = 1
    # Game buffers used in place on the card instead of copied back every frame (far less copy
    # time per frame), FSR 4 Performance, title-thread fill.
    JAXE_PORT_CONSTANTS = 1; JAXE_PORT_ALL = 1; JAXE_CARD_BUFFERS_MIN_MB = 1; JAXE_WINDOW_KB = 512
    # Constant views read in place, not copied into each list's scratch (less shared memory).
    JAXE_PORT_CBV = 1
    JAXE_FSR_4K = 'performance'; JAXE_FILL_TITLE = 2
    # mimalloc gives freed memory back at once instead of holding it: steadier frames, lower peak RAM.
    MIMALLOC_PURGE_DELAY = 0; MIMALLOC_ARENA_EAGER_COMMIT = 0
    # Windows in CPU-mapped card memory: the default policy lets them grow until the GPU slows down; capped.
    JAXE_WINDOWS_BAR_MB = 1024; JAXE_CARD_WINDOWS_MB = 2560
}

# Tier: what this PC gets. Returns env overrides and a one-line summary.
function Get-Tier($hw, $s, [bool]$NoMod = $false) {
    # Performance mode: the start a PC with 8 GB of video memory and 16 GB of RAM gets (goal: a steady 30 fps
    # there): Low quality's memory settings, the 16 GB RAM settings, Series S at its own 1080p with the PC FSR
    # from 540p (performance), world detail Performance. Off: this PC's own settings, as chosen.
    if ($s.Performance -eq 'On') {
        $hw = [pscustomobject]@{ VramGB = [math]::Min([double]$hw.VramGB, 8); RamGB = [math]::Min([double]$hw.RamGB, 16); Gen = $hw.Gen; Threads = $hw.Threads }
        $copy = [ordered]@{}; foreach ($k in $s.Keys) { $copy[$k] = $s[$k] }; $s = $copy
        $s.Quality = 'Low'; $s.Console = 'Series S'; $s.Resolution = 'Auto'; $s.Ultrawide = 'Off'
        $s.UpscaleQuality = 'Performance'; $s.WorldDetail = 'Performance'
    }
    $e = [ordered]@{}
    $q = $s.Quality
    if ($q -eq 'Auto') { $q = if ($hw.VramGB -ge 16) { 'High' } elseif ($hw.VramGB -ge 12) { 'Medium' } else { 'Low' } }
    switch ($q) {
        # Leave headroom under the VRAM budget: Windows can shrink the budget during play, and what
        # does not fit spills into system RAM, where the GPU reads it slowly over PCIe (textures load
        # late or stay black). Texture room/keep and window caps below the base's policy corrupted textures.
        'High'   { $e.JAXE_TEXTURE_MAX = 1024; $e.JAXE_CARD_BUFFERS_MB = 512 }
        'Medium' { $e.JAXE_TEXTURE_MAX = 1024; $e.JAXE_TEXTURE_ROOM_PERCENT = 75; $e.JAXE_TEXTURE_KEEP_PERCENT = 60
                   $e.JAXE_CARD_BUFFERS_MB = 1024; $e.JAXE_CARD_WINDOWS_MB = 768; $e.JAXE_CARD_WINDOWS_PERCENT = 70
                   $e.JAXE_CARD_ROOM_FOR_TARGETS_MB = 2560 }
        'Low'    { # fits 8 GB cards (RX 7600 / RX 6600)
                   $e.JAXE_TEXTURE_MAX = 512; $e.JAXE_TEXTURE_KEEP_PERCENT = 40; $e.JAXE_TEXTURE_ROOM_PERCENT = 65
                   $e.JAXE_TEXTURE_STAGE_MB = 64; $e.JAXE_CARD_BUFFERS_MIN_KB = 128; $e.JAXE_CARD_BUFFERS_MB = 768
                   $e.JAXE_CARD_ROOM_FOR_TARGETS_MB = 2048; $e.JAXE_SEGMENT_TIGHT = 85; $e.JAXE_WINDOW_BUDGET_MB = 96
                   $e.JAXE_CARD_WINDOWS_MB = 384; $e.JAXE_CARD_WINDOWS_PERCENT = 65 }
    }
    # RAM: every PC gets the lean pools. The game's own memory is backed by a file on the SSD only on
    # PCs under 24 GB (less commit, at the cost of disk reads): on 32 GB it went out to disk and came
    # back while the world streamed in, frames of 200+ ms while moving.
    if ($hw.RamGB -lt 24) { $e.JAXE_FILE_PHYSICAL = 1 } else { $e.JAXE_FILE_PHYSICAL = 0 }
    # 2026-12-02 (16 GB RAM bench, camera turning): ~211 lists a frame with 2-3 frames in flight; 128 idle made
    # ~60 new lists a frame (25-35 ms CPU). 1024 kept, their allocator memory bounded by ALLOCATOR_CAP_MB:
    # 24 fps vs 21.6 at the same working set. Texture pass budget 8 ms (was 35 + 50% catch-up on one thread).
    $e.JAXE_LIST_IDLE_MOST = 1024; $e.JAXE_LIST_IDLE_TRIM_S = 60; $e.JAXE_ALLOCATOR_CAP_MB = 512
    $e.JAXE_TEXTURE_STAGE_MS = 8; $e.JAXE_TEXTURE_CATCHUP = 0; $e.JAXE_EARLY_TEXTURES_MS = 4
    $e.JAXE_SECTION_MB = 64; $e.JAXE_PLACED_RECLAIM = 1
    # Kept spares: ~1,500 title windows were remade every 15 s under a 16 GB RAM squeeze; with these ~10.
    $e.JAXE_WINDOW_SPARE_MB = 1024
    if ($hw.RamGB -le 20) { $e.JAXE_TRIM_SET_MB = 'auto' }
    $e.JAXE_LATE_WAIT_LISTS = 128; $e.JAXE_SNAPSHOT_POOL = 24; $e.JAXE_STAGING_MAX_MB = 96
    $e.JAXE_STAGING_IDLE_MS = 1000; $e.JAXE_WINDOW_IDLE_MS = 2000
    # Copies of title memory in the card's memory nothing read for 30 s go (they were kept ten minutes): beach
    # save, RX 9070 XT, VRAM 11.7-11.8 -> 11.1 GB and 0.3 GB less RAM, fps the same (2 runs).
    $e.JAXE_CARD_WINDOW_IDLE_MS = 30000
    $e.JAXE_READ_KEEP_MB = 8
    # Upload spares stay 128 MB: at 8/24 MB every frame made its upload memory anew (~330 buffers a
    # second, GBs zeroed), which cost p10 fps and slow frames and raised peak RAM, not lowered it.
    $e.JAXE_SEND_SPARE_MB = 512; $e.JAXE_SCRATCH_SPARE_MB = 128
    # CPU: worker threads by core count (6-core parts keep 2 pipeline workers, the game needs the rest).
    $t = $hw.Threads
    $e.JAXE_PIPELINE_WORKERS = [math]::Max(2, [math]::Min(6, [int]($t / 4)))
    # List translation: more threads on big CPUs (4 cannot keep up there), fewer on smaller ones.
    if ($t -ge 16) { $e.JAXE_THIN_THREADS = 8; $e.JAXE_LAND_THREADS = 4 }
    elseif ($t -ge 12) { $e.JAXE_THIN_THREADS = 6 }
    if ($t -lt 12) { $e.JAXE_THIN_THREADS = 4; $e.JAXE_LAND_THREADS = 2; $e.JAXE_JOIN_PARTS = 12 }
    if ($t -le 12) { $e.JAXE_HELPER_PRIORITY = 0; $e.JAXE_SUBMIT_FRAMES = 1 }

    # Console profile: Series X (less flicker, fuller LODs) needs 32 GB RAM and a 16 GB card;
    # Series S makes the title itself use less memory (16 GB RAM PCs).
    $cp = $s.Console -replace ' \(.*$', ''
    # Auto is Series S: Series X halves fps while driving (same build: 16.5 vs 30.0 median); pick it by hand.
    if ($cp -eq 'Auto') { $cp = 'Series S' }
    $console = if ($cp -eq 'Series X') { 'series-x' } else { 'series-s' }
    # Series S keeps its own 1080p output; the PC FSR's quality picked below sets its render size there (Quality:
    # the title's own 720p; Performance: 540p). Ran clean (2026-12-03, beach save, camera turning).
    # Output size. Each profile has its own: Series S 1080p (PC FSR from 720p), Series X 4K (PC FSR to 4K); the
    # title ignores the size DXGI reports. Another size, or an ultrawide monitor, is made by the ultrawide mod
    # (Get-ResolutionMod): the game renders at it and lays out its HUD for it, with its own upscaler (its FSR only
    # has tables for the profile's own size, so the PC FSR and frame generation are not used then).
    $natural = if ($console -eq 'series-x') { '4K' } else { '1080p' }
    $pick = $s.Resolution
    $size = $null
    $nativeRes = $null
    if (-not $NoMod) {
        # (A saved 'Auto' from v2026.11.30.3-.6 counts as Off: the mod can break the pause map.)
        if ($s.Ultrawide -eq 'On' -and (Test-WideScreen)) {
            $pb = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
            $size = "$($pb.Width)x$($pb.Height)"
        } elseif ($console -eq 'series-s' -and $pick -eq '1440p') {
            # Series S at 1440p from the title's own settings (jaxe.exe, native_1440p): no mod, so the minimap's
            # icons stay where the map has them, and the PC FSR and frame generation run at 1440p.
            $e.JAXE_NATIVE_1440P = 1
            $nativeRes = '2560x1440'
        } elseif ($pick -in '1080p', '1440p', '4K' -and $pick -ne $natural) {
            $size = switch ($pick) { '4K' { '3840x2160' } '1440p' { '2560x1440' } default { '1920x1080' } }
        }
    }
    $custom = [bool]$size
    # Series X: the PC FSR (and frame generation) upscale to the mod's size too (jaxe.exe selects FidelityFX
    # after the mod patched). Series S: its FSR only knows 1080p, so the game's own upscaler runs there.
    $ownUp = $custom -and $console -ne 'series-x'
    if ($custom) {
        $e.JAXE_DISPLAY_MODE = $size
        $e.JAXE_ULTRAWIDE_DLL = $UwDll
        if ($ownUp) { $e.JAXE_FSR_4K = '0' }
        $res = "$size $cp"
    } elseif ($nativeRes) {
        $res = "$nativeRes $cp"
    } else {
        # (What DXGI reports, for the window: 1440p on 16 GB+ cards with Auto, as before.)
        $dm = if ($pick -eq 'Auto') { if ($hw.VramGB -ge 16) { '1440p' } else { '1080p' } } else { $pick }
        $e.JAXE_DISPLAY_MODE = switch ($dm) { '4K' { '3840x2160' } '1440p' { '2560x1440' } default { '1920x1080' } }
        $res = "$natural $cp"
    }

    # Upscaler: FSR 4 (RDNA4 / RX 9000) or FSR 3.1 (any card) at the chosen quality; Off = the game's own.
    $up = ($s.Upscaler -replace ' \(.*$', '')
    # Auto: FSR 4 where the hardware runs it natively (RDNA4 / RX 9000); FSR 3.1 on RDNA2/3, where FSR 4 is
    # the driver's INT8 port and costs more GPU time. FSR 4 can still be picked by hand there.
    if ($up -eq 'Auto') { $up = if ($hw.Gen -eq 'RDNA4') { 'FSR 4' } else { 'FSR 3' } }
    # FSR 4: RX 9000 always; RX 7000 / RX 6000 with a 2026 driver (AMD's INT8 FSR 4.1). The runtime asks the
    # driver and falls back to FSR 3.1 by itself when the card is not offered FSR 4 (said in the log).
    if ($up -eq 'FSR 4' -and $hw.Gen -notin 'RDNA4', 'RDNA3', 'RDNA2') { $up = 'FSR 3' }
    if ($up -eq 'Off') { $e.JAXE_FSR_4K = '0'; $e.JAXE_FSR_PC = 0 }
    else {
        if ($up -eq 'FSR 3') { $e.JAXE_FSR_VERSION = 3 }
        if ($e.JAXE_FSR_4K -ne '0') { $e.JAXE_FSR_4K = $s.UpscaleQuality.ToLower() }
    }
    # Frame generation needs the PC upscaler. FG 4 (ML) on RDNA2-4: the game falls back to FG 3 itself when the driver lacks it.
    $fg = ($s.FrameGen -replace ' \(.*$', '')
    # FG 4 (ML) is the driver's, RX 9000 only: on RX 6000/7000 it is refused and the game uses FG 3 itself.
    if ($fg -eq 'Auto') { $fg = if ($hw.Gen -eq 'RDNA4') { 'FSR 4 FG' } else { 'FSR 3 FG' } }
    if ($fg -eq 'FSR 4 FG' -and $hw.Gen -notin 'RDNA4', 'RDNA3', 'RDNA2') { $fg = 'FSR 3 FG' }
    if ($up -eq 'Off') { $fg = 'Off' }
    if ($ownUp) {
        # The game's own upscaler at this size (see the output size above): no PC FSR, no frame generation.
        $fg = 'Off'; $e.JAXE_FIDELITYFX_FRAMEGEN = 0
        $up = "game's own upscaler (PC FSR at this size: Series X)"
    }
    $res = "$res, $up"
    if ($fg -ne 'Off') { $res = "$res + $fg" }
    # FPS limit: the title's frame interval (its simulation runs at it). 30 is the console's; 60 is experimental.
    $fpsCap = ($s.Fps -replace '[^0-9]', '')
    if (-not $fpsCap) { $fpsCap = '30' }
    $e.JAXE_FRAME_INTERVAL_MS = [string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0:0.###}', 1000.0 / [double]$fpsCap)
    if ($s.VSync -eq 'On') { $e.JAXE_VSYNC = 1; $e.JAXE_ALLOW_TEARING = 0 } else { $e.JAXE_VSYNC = 0; $e.JAXE_ALLOW_TEARING = 1 }
    $e.JAXE_FIDELITYFX_FRAMEGEN = switch ($fg) { 'FSR 3 FG' { 1 } 'FSR 4 FG' { 4 } default { 0 } }
    # World detail: the title's base level-of-detail scale (camera-turning bench 2026-12-02: 0.5 gave +2.4 fps
    # with clean ground; 0.4 no further gain). Advanced switches below may still override it.
    $e.JAXE_LOD_SCALE = switch -Regex ($s.WorldDetail) { '^High' { '1.0' } '^Balanced' { '0.75' } default { '0.5' } }
    switch ($s.RayTracing) { 'Software' { $e.JAXE_BVH_BUILDER = 1 } }
    # AMD Radeon Anti-Lag 2: less delay from input to picture. Not together with frame generation (that needs
    # the driver told which frames are generated), so off there.
    if ($s.AntiLag -eq 'On' -and $e.JAXE_FIDELITYFX_FRAMEGEN -eq 0) { $e.JAXE_ANTILAG2 = 1 }
    $e.JAXE_WINDOW_MODE = if ($s.Window -eq 'Borderless') { 'borderless' } else { 'windowed' }
    if ($s.Mouse -eq 'Off') { $e.JAXE_KBM_PC = 0 }
    # ASAP Performance Monitor: F3 cycles compact -> detailed -> hidden whatever is set here.
    $e.JAXE_PANEL = if ($s.Overlay -eq 'On') { 1 } else { 0 }
    $e.JAXE_PANEL_MODE = if ($s.OverlayMode -eq 'Detailed') { 'detailed' } else { 'compact' }
    $e.JAXE_PANEL_POS = $s.OverlayPos
    # Performance mode: less memory (RAM, VRAM, shared GPU memory) and steadier frames for some picture:
    # smaller textures, native output instead of FSR to 4K, tight pools.
    if ($s.Performance -eq 'On') {
        $e.JAXE_TEXTURE_MAX = 512
        $e.JAXE_STAGING_MAX_MB = 96
        $e.JAXE_READ_KEEP_MB = 8
        $res = "$res, performance mode (8 GB video memory / 16 GB RAM profile)"
    }   # F3 still shows it
    # Opt-in startup video skipping, using the runtime's existing Bink fast-forward support.
    $e.JAXE_SKIP_INTRO = if ($s.SkipIntro -eq 'On') { 1 } else { 0 }
    # Advanced switches: KEY=value pairs separated by ';' (values may contain spaces).
    foreach ($kv in ($s.Extra -split ';')) {
        if ($kv.Trim() -match '^(?:ASAP|JAXE)_(\w+)=(.*)$') { $e["JAXE_$($Matches[1])"] = $Matches[2].Trim() }
        elseif ($kv.Trim() -match '^(MIMALLOC_\w+)=(.*)$') { $e[$Matches[1]] = $Matches[2].Trim() }
    }
    [pscustomobject]@{ Env = $e; Console = $console; Upscaler = $up; FrameGen = $fg; Summary = "$q quality, $res, $fpsCap fps cap" }
}

function Set-GameEnv($s, $tier) {
    # ASAP_* values win over JAXE_* in asap.exe: stale ones from the user's environment are cleared too.
    Get-ChildItem env: | Where-Object Name -match '^(ASAP|JAXE|MIMALLOC)_' | ForEach-Object { Remove-Item "env:$($_.Name)" }
    $env:JAXE_GAME_DIR = $s.GameDir
    $env:JAXE_CACHE_DIR = "$Root\cache"; $env:JAXE_DATA_DIR = "$Root\data"; $env:JAXE_FIDELITYFX_DIR = "$Root\fidelityfx"
    $env:JAXE_LOG = 'info'
    foreach ($m in @($Base, $tier.Env)) { foreach ($k in $m.Keys) { Set-Item "env:$k" ([string]$m[$k]) } }
}

# Checks shared by Play and Warm Shaders; says why when something is missing.
function Test-Ready($s) {
    if (-not (Test-Path -LiteralPath $Exe)) { Show-Msg "Falta asap.exe en $Root.`nVolvé a extraer el zip de la versión (algunos antivirus lo ponen en cuarentena)." 'OK' 'Error' | Out-Null; return $false }
    if (-not $s.GameDir -or -not (Set-Title $s.GameDir) -or -not (Test-Path -LiteralPath (Join-Path $s.GameDir $GameExeName))) { Show-Msg "Elegí primero la carpeta del juego (la que tiene MicrosoftGame.Config y el .exe del juego)." 'OK' 'Warning' | Out-Null; return $false }
    $running = @(Get-Process asap, jaxe -ErrorAction SilentlyContinue)
    if ($running) {
        # A first launch can sit without a window for minutes while shaders compile, or hang; offer a way out.
        if ((Show-Msg "El juego ya está abierto (puede estar iniciando o trabado sin ventana).`n`n¿Cerrarlo y volver a empezar?" 'YesNo' 'Question') -ne 'Yes') { return $false }
        $running | Stop-Process -Force -ErrorAction SilentlyContinue
        $running | Wait-Process -Timeout 10 -ErrorAction SilentlyContinue
    }
    $true
}

# A new release unpacked into a new folder starts with no saves: offer the newest saves found in a
# sibling folder (an older jaxe release next to this one). Copies, never moves.
function Copy-OldSaves {
    $rel = "data\$TitleId\saves"
    if (Test-Path -LiteralPath (Join-Path $Root $rel)) { return }
    $old = Get-ChildItem -LiteralPath (Split-Path $Root) -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -ne $Root -and (Test-Path -LiteralPath (Join-Path $_.FullName $rel)) } |
        Sort-Object { (Get-Item -LiteralPath (Join-Path $_.FullName $rel)).LastWriteTime } -Descending | Select-Object -First 1
    if (-not $old) { return }
    if ((Show-Msg "Todavía no hay partidas guardadas en esta carpeta. ¿Copiar tus partidas desde`n$($old.FullName)?" 'YesNo' 'Question') -ne 'Yes') { return }
    New-Item -ItemType Directory -Force (Join-Path $Root "data\$TitleId") | Out-Null
    Copy-Item -LiteralPath (Join-Path $old.FullName $rel) (Join-Path $Root "data\$TitleId") -Recurse
}

# Ultrawide: on a monitor wider than 16:9 a community ultrawide mod (resolution, FOV, HUD) is fetched once
# from its own GitHub release, pinned and hash-checked, into ultrawide\. Not shipped with us. jaxe.exe loads it
# itself once the game is mapped (JAXE_ULTRAWIDE_DLL): as a dxgi.dll beside the exe it starts too early, takes the
# AMD driver for the game and patches nothing.
$UwUrl = 'https://github.com/outcome/VI-Ultrawide/releases/download/v0.1.5/dxgi.dll'
$UwSha = 'A2FAC3F1BA58221868A5B5AAF85B8A532046F12987FD6A045A8B79D28103D2DC'
$UwDir = Join-Path $Root 'ultrawide'
$UwDll = Join-Path $UwDir 'ultrawide-mod.dll'
function Test-WideScreen {
    $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $b.Width / [double]$b.Height -gt 1.85
}
# The mod for `$size` ("WxH"): fetched once (pinned, hash-checked) and its options file told the size. $false:
# not there (offline, refused); the game then runs at the profile's own size.
function Get-ResolutionMod($size) {
    # An old copy beside the exe (earlier test builds) would load too early: move it into the folder.
    $old = Join-Path $Root 'dxgi.dll'
    if ((Test-Path -LiteralPath $old) -and (Get-FileHash -LiteralPath $old -Algorithm SHA256).Hash -eq $UwSha) {
        New-Item -ItemType Directory -Force $UwDir | Out-Null
        Move-Item -LiteralPath $old -Destination $UwDll -Force
    }
    if (-not (Test-Path -LiteralPath $UwDll)) {
        New-Item -ItemType Directory -Force $UwDir | Out-Null
        $tmp = "$UwDll.download"
        try {
            Invoke-WebRequest -Uri $UwUrl -OutFile $tmp -UseBasicParsing -TimeoutSec 30
            if ((Get-FileHash -LiteralPath $tmp -Algorithm SHA256).Hash -ne $UwSha) { throw 'hash mismatch' }
            Move-Item -LiteralPath $tmp -Destination $UwDll -Force
        } catch {
            Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue
            Write-Warning "Resolution mod not set up ($($_.Exception.Message)); the game runs at its own size."
            return $false
        }
    }
    # Its options: the size, never its own guess; everything else (FOV, HUD size) stays as the player set it.
    $w, $h = $size -split 'x'
    $ini = Join-Path $UwDir 'uw-options.ini'
    $text = if (Test-Path -LiteralPath $ini) { [IO.File]::ReadAllText($ini) } else { '' }
    foreach ($kv in @(@('auto_res', 'false'), @('res_x', $w), @('res_y', $h))) {
        $pattern = "(?m)^[ \t]*$($kv[0])[ \t]*=.*$"
        if ($text -match $pattern) { $text = [regex]::Replace($text, $pattern, "$($kv[0]) = $($kv[1])") }
        else { $text += "`r`n$($kv[0]) = $($kv[1])`r`n" }
    }
    [IO.File]::WriteAllText($ini, $text)
    $true
}

# Everything a run needs set up, without starting it: environment, log files, settings record.
# Returns the tier, or $null when the run cannot start.
function Initialize-Run($s, $hw) {
    if (-not (Test-Ready $s)) { return $null }
    if (-not $NoGui) { Copy-OldSaves }
    $tier = Get-Tier $hw $s
    if ($tier.Env.Contains('JAXE_ULTRAWIDE_DLL') -and -not (Get-ResolutionMod $tier.Env.JAXE_DISPLAY_MODE)) {
        $tier = Get-Tier $hw $s $true
    }
    Set-GameEnv $s $tier
    New-Item -ItemType Directory -Force "$Root\logs" | Out-Null
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    # The run's own files; set for the game only (Use-RunFiles), so shader preparation does not write into them.
    $script:RunFiles = [ordered]@{ JAXE_LOG_FILE = "$Root\logs\run-$stamp.log"; JAXE_STATUS_FILE = "$Root\logs\status-$stamp.txt" }
    if ($s.FrametimeLog -ne 'Off') { $script:RunFiles.JAXE_FRAMETIME_LOG = "$Root\logs\frametimes-$stamp.csv" }
    Use-RunFiles $true
    @("ASAP $AsapVersion", "$($hw.Cpu) | $($hw.Threads) threads | $($hw.RamGB) GB RAM | $($hw.Gpu) $($hw.Gen) $($hw.VramGB) GB", $tier.Summary, "console=$($tier.Console)") +
        (Get-ChildItem env: | Where-Object Name -match '^(JAXE|MIMALLOC)_' | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Value)" }) |
        Set-Content "$Root\logs\settings-$stamp.txt"
    # Keep the newest 15 runs' files.
    foreach ($pattern in 'run-*.log', 'settings-*.txt', 'frametimes-*.csv', 'status-*.txt', 'prep-*.txt') {
        Get-ChildItem -LiteralPath "$Root\logs" -Filter $pattern -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -Skip 15 | Remove-Item -Force -ErrorAction SilentlyContinue
    }
    $tier
}

function Use-RunFiles([bool]$on) {
    foreach ($k in $script:RunFiles.Keys) { if ($on) { Set-Item "env:$k" $script:RunFiles[$k] } else { Remove-Item "env:$k" -ErrorAction SilentlyContinue } }
}
function Start-AsapProcess($s, $tier) {
    Use-RunFiles $true
    Start-Process -FilePath $Exe -WorkingDirectory $Root -PassThru -ArgumentList @('run', '--console', $tier.Console, "`"$(Join-Path $s.GameDir $GameExeName)`"", '--execute')
}

# Without the window (-NoGui): prepare shaders in a console, then start.
function Start-Game($s, $hw) {
    $tier = Initialize-Run $s $hw
    if (-not $tier) { return }
    if ($s.Precompile -ne 'Off') { Use-RunFiles $false; Start-Process -FilePath (New-PrepCmd $hw $false) -WorkingDirectory $Root -Wait }
    [void](Start-AsapProcess $s $tier)
}

# Temp batch file: translate all shaders (shaders.rpf + the game exe), then compile every recorded pipeline.
# Run from $Root; the game folder comes from JAXE_GAME_DIR (set by Set-GameEnv) and is expanded inside
# quotes, so spaces, &, ^ and % in folder names are safe. Deletes itself when done.
function New-PrepCmd($hw, $pause) {
    $jobs = [math]::Max(2, [int]($hw.Threads * 2 / 3))
    $cmd = Join-Path $env:TEMP "asap-prep-$(Get-Random).cmd"
    $end = if ($pause) { @('echo.', 'echo Listo. Ya podés cerrar esta ventana.', 'pause') } else { @() }
    @('@echo off', 'title ASAP - Preparando shaders (la primera vez después de una actualización: varios minutos)',
      'echo Paso 1/2: traduciendo shaders (salta lo ya hecho)...',
      ".\$ExeName.exe shaders `"%JAXE_GAME_DIR%\shaders.rpf`" `"%JAXE_GAME_DIR%\$GameExeName`"",
      'echo Paso 2/2: compilando pipelines (salta lo ya hecho)...',
      ".\$ExeName.exe warm --jobs $jobs") + $end + @('(goto) 2>nul & del "%~f0"') | Set-Content -LiteralPath $cmd -Encoding ASCII
    $cmd
}

function Start-Warm($s, $hw) {
    if (-not (Test-Ready $s)) { return }
    Set-GameEnv $s (Get-Tier $hw $s)
    Start-Process -FilePath (New-PrepCmd $hw $true) -WorkingDirectory $Root
}

function Reset-Shaders {
    if (Get-Process asap, jaxe -ErrorAction SilentlyContinue) { Show-Msg 'Cerrá el juego primero y después usá Reparar shaders.' 'OK' 'Warning' | Out-Null; return }
    if (-not (Test-Path -LiteralPath "$Root\cache")) { Show-Msg 'No hay caché de shaders para reiniciar. Usá Precompilar shaders para crear una.' | Out-Null; return }
    $old = "$Root\cache-old-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
    Move-Item -LiteralPath "$Root\cache" $old
    # Keep only the newest moved-aside cache (names sort by time).
    Get-ChildItem -LiteralPath $Root -Directory -Filter 'cache-old-*' | Sort-Object Name -Descending | Select-Object -Skip 1 | Remove-Item -Recurse -Force
    Show-Msg "La caché de shaders se movió a $(Split-Path $old -Leaf). Ahora usá Precompilar shaders." | Out-Null
}

function Import-Save {
    $d = New-Object Windows.Forms.OpenFileDialog -Property @{ Filter = 'Save (zip)|*.zip'; Title = 'Pick a save zip (SARCxxxx~...zip)' }
    if ($d.ShowDialog() -ne 'OK') { return }
    $slot = Join-Path $Root "data\$TitleId\saves\0009000000000001\00000000-0000-0000-0000-0000$($TitleId.ToLower())"
    $tmp = Join-Path $env:TEMP "asap-save-$(Get-Random)"
    try {
        Expand-Archive -LiteralPath $d.FileName -DestinationPath $tmp
        $dirs = @(Get-ChildItem -LiteralPath $tmp -Directory -Recurse | Where-Object Name -match '^(SARC\d+|Player)~')
        if (-not $dirs.Count) { Show-Msg 'No save slots found in that zip (expected SARC...~ or Player~ folders). Nothing was imported.' 'OK' 'Error' | Out-Null; return }
        # Replace the whole save, never merge: leftover SARC folders (or .bak copies) beside the imported
        # ones make the game reject the slot. The previous save goes to data\save-backup-<time>, outside
        # the folders the game reads; so does its storage folder when the zip brings one.
        $backup = Join-Path $Root "data\save-backup-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
        if (Test-Path -LiteralPath $slot) { New-Item -ItemType Directory -Force $backup | Out-Null; Move-Item -LiteralPath $slot (Join-Path $backup 'slot') }
        New-Item -ItemType Directory -Force $slot | Out-Null
        foreach ($x in $dirs) { Copy-Item -LiteralPath $x.FullName (Join-Path $slot $x.Name) -Recurse }
        $storage = @(Get-ChildItem -LiteralPath $tmp -Directory -Recurse | Where-Object Name -eq 'storage') | Select-Object -First 1
        if ($storage) {
            $to = Join-Path $Root "data\$TitleId\storage"
            if (Test-Path -LiteralPath $to) { New-Item -ItemType Directory -Force $backup | Out-Null; Move-Item -LiteralPath $to (Join-Path $backup 'storage') }
            Copy-Item -LiteralPath $storage.FullName $to -Recurse
        }
        $kept = if (Test-Path -LiteralPath $backup) { "`nThe previous save was moved to $backup." } else { '' }
        Show-Msg "Imported $($dirs.Count) save folder(s)$(if ($storage) { ' and storage' }).$kept" | Out-Null
    } catch { Show-Msg "Import failed: $($_.Exception.Message)" 'OK' 'Error' | Out-Null }
    finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue } }
}

# Tags like v2026.11.28 or v1.2.3(-beta) -> [version]; anything else -> $null.
function ConvertTo-Version($tag) { if ("$tag" -match '^v?(\d+(\.\d+){1,3})') { [version]$Matches[1] } }

function Check-Update {
    try { $r = Invoke-RestMethod "https://api.github.com/repos/$Repo/releases/latest" -Headers @{ 'User-Agent' = 'asap-launcher' } -TimeoutSec 10 }
    catch {
        $code = try { [int]$_.Exception.Response.StatusCode } catch { 0 }
        if ($code -eq 404) { Show-Msg 'Todavía no hay versiones publicadas.' | Out-Null } else { Show-Msg "No se pudo buscar actualizaciones: $($_.Exception.Message)" 'OK' 'Warning' | Out-Null }
        return
    }
    $tag = $r.tag_name
    if (-not $tag) { Show-Msg 'Todavía no hay versiones publicadas.' | Out-Null; return }
    $latest = ConvertTo-Version $tag; $mine = ConvertTo-Version $Version
    if (-not $Version) {
        if ((Show-Msg "La última versión es $tag. No se sabe cuál tenés (falta version.txt). ¿Abrir la página de descarga?" 'YesNo' 'Question') -eq 'Yes') { Start-Process $r.html_url }
    } elseif ($latest -and $mine) {
        if ($latest -gt $mine) {
            if ((Show-Msg "Nueva versión $tag (tenés $Version). ¿Abrir la página de descarga?" 'YesNo' 'Question') -eq 'Yes') { Start-Process $r.html_url }
        } else { Show-Msg "Tenés la última versión ($Version)." | Out-Null }
    } elseif ($tag -eq $Version) { Show-Msg "Tenés la última versión ($Version)." | Out-Null }
    else { Show-Msg "La última versión es $tag y tenés $Version (no se pueden comparar)." | Out-Null }
}

# ---------- profiles ----------
# The settings a profile carries (not the game folder, window or advanced switches).
$ProfileKeys = @('Quality', 'Resolution', 'Console', 'Fps', 'VSync', 'Upscaler', 'UpscaleQuality', 'FrameGen', 'WorldDetail',
                 'RayTracing', 'AntiLag', 'Performance', 'Overlay', 'OverlayMode')
# Built-in profiles. None lowers anything unless its name says so, and each is picked by the player.
$BuiltIn = [ordered]@{
    'Equilibrado' = @{
        Note = 'Recomendado. Calidad automática por VRAM, Series S, FSR en Calidad, detalle del mundo completo, 30 fps estables.'
        Set = @{ Quality = 'Auto'; Resolution = 'Auto'; Console = 'Auto'; Fps = '30'; VSync = 'Off'; Upscaler = 'Auto'; UpscaleQuality = 'Quality'
                 FrameGen = 'Off'; WorldDetail = 'High'; RayTracing = 'Off'; AntiLag = 'Off'; Performance = 'Off'; Overlay = 'Off'; OverlayMode = 'Compact' } }
    'Calidad máxima' = @{
        Note = 'Perfil Series X (4K con FSR en Calidad), calidad Alta, detalle completo. Necesita 16 GB de VRAM y 32 GB de RAM; bastante más pesado.'
        Set = @{ Quality = 'High'; Resolution = 'Auto'; Console = 'Series X (heavier)'; Fps = '30'; VSync = 'Off'; Upscaler = 'Auto'; UpscaleQuality = 'Quality'
                 FrameGen = 'Off'; WorldDetail = 'High'; RayTracing = 'Off'; AntiLag = 'Off'; Performance = 'Off'; Overlay = 'Off'; OverlayMode = 'Compact' } }
    'Seguro 8-12 GB VRAM' = @{
        Note = 'Para placas de 8 a 12 GB y 16 GB de RAM: texturas de hasta 512 px, FSR Rendimiento, detalle del mundo reducido. Baja la calidad a propósito: elegilo sólo si lo necesitás.'
        Set = @{ Quality = 'Low'; Resolution = 'Auto'; Console = 'Series S'; Fps = '30'; VSync = 'Off'; Upscaler = 'Auto'; UpscaleQuality = 'Performance'
                 FrameGen = 'Off'; WorldDetail = 'Performance'; RayTracing = 'Off'; AntiLag = 'Off'; Performance = 'On'; Overlay = 'Off'; OverlayMode = 'Compact' } }
    'FPS experimental' = @{
        Note = 'Límite de 60 fps nativos (el juego simula a ese ritmo) con Anti-Lag 2. Experimental: puede haber inestabilidad, tirones y objetos que aparecen tarde.'
        Set = @{ Quality = 'Auto'; Resolution = 'Auto'; Console = 'Auto'; Fps = '60'; VSync = 'Off'; Upscaler = 'Auto'; UpscaleQuality = 'Quality'
                 FrameGen = 'Off'; WorldDetail = 'High'; RayTracing = 'Off'; AntiLag = 'On'; Performance = 'Off'; Overlay = 'On'; OverlayMode = 'Detailed' } }
}
function Get-UserProfiles {
    if (-not (Test-Path -LiteralPath $Profiles)) { return @() }
    @(Get-ChildItem -LiteralPath $Profiles -Filter '*.ini' | Sort-Object Name | ForEach-Object { $_.BaseName })
}
function Read-UserProfile($name) {
    $p = @{}
    Get-Content -LiteralPath (Join-Path $Profiles "$name.ini") | Where-Object { $_ -match '^(\w+)=(.*)$' } |
        ForEach-Object { if ($Matches[1] -in $ProfileKeys) { $p[$Matches[1]] = $Matches[2] } }
    $p
}
function Save-UserProfile($name, $s) {
    New-Item -ItemType Directory -Force $Profiles | Out-Null
    $ProfileKeys | ForEach-Object { "$_=$($s[$_])" } | Set-Content -LiteralPath (Join-Path $Profiles "$name.ini") -Encoding UTF8
}

# ---------- diagnostics ----------
function Get-Newest($filter) {
    if (-not (Test-Path -LiteralPath "$Root\logs")) { return $null }
    Get-ChildItem -LiteralPath "$Root\logs" -Filter $filter -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1
}
# Reads a file another process still has open for writing.
function Read-Shared($path) {
    try {
        $fs = [IO.File]::Open($path, 'Open', 'Read', 'ReadWrite, Delete')
        try { (New-Object IO.StreamReader($fs)).ReadToEnd() } finally { $fs.Dispose() }
    } catch { '' }
}
# The last session's numbers, from its frame time CSV (written by asap.exe, one line per native frame) and its log.
# Same definitions as the overlay: 1% low = 1000 / mean of the slowest 1 % of frame times.
function Get-SessionReport {
    $csv = Get-Newest 'frametimes-*.csv'
    $log = Get-Newest 'run-*.log'
    $out = New-Object Collections.Generic.List[string]
    if ($csv) {
        $ms = New-Object Collections.Generic.List[double]; $gen = 0L
        $inv = [Globalization.CultureInfo]::InvariantCulture
        foreach ($line in [IO.File]::ReadLines($csv.FullName)) {
            $p = $line.Split(',')
            if ($p.Count -ge 3 -and $p[0] -ne 'time_ms') { $ms.Add([double]::Parse($p[1], $inv)); $gen += [long]$p[2] }
        }
        if ($ms.Count -ge 2) {
            $total = 0.0; foreach ($v in $ms) { $total += $v }
            $sorted = $ms.ToArray(); [Array]::Sort($sorted); [Array]::Reverse($sorted)
            $low = { param($share) $n = [math]::Max(1, [math]::Ceiling($sorted.Length * $share)); $sum = 0.0; for ($i = 0; $i -lt $n; $i++) { $sum += $sorted[$i] }; 1000.0 / ($sum / $n) }
            $sec = $total / 1000.0
            $out.Add("Sesión: $($csv.Name)  ($([math]::Round($sec / 60, 1)) min, $($ms.Count) cuadros nativos)")
            $out.Add(('FPS nativos promedio: {0:0.0}   frametime medio: {1:0.00} ms   peor: {2:0.0} ms' -f ($ms.Count / $sec), ($total / $ms.Count), $sorted[0]))
            $out.Add(('1% low: {0:0.0} fps   0.1% low: {1:0.0} fps' -f (& $low 0.01), (& $low 0.001)))
            $out.Add(('FPS generados (Frame Gen): {0:0.0}   FPS mostrados: {1:0.0}' -f ($gen / $sec), (($ms.Count + $gen) / $sec)))
        } else { $out.Add("Sesión: $($csv.Name): sin cuadros registrados.") }
    } else { $out.Add('No hay registro de frametimes todavía (se crea al jugar con "Registrar frametimes" activo).') }
    if ($log) {
        $text = Read-Shared $log.FullName
        $warn = ([regex]::Matches($text, '(?m)\bWARN\b')).Count
        $err = ([regex]::Matches($text, '(?m)\bERROR\b')).Count
        $empty = ([regex]::Matches($text, 'ran empty for want of')).Count
        $out.Add("Log: $($log.Name)  avisos: $warn  errores: $err  cuadros con trabajo indirecto recortado: $empty")
        $last = ($text -split "`r?`n" | Where-Object { $_ -match 'indirect records a frame ran empty' } | Select-Object -Last 1)
        if ($last) { $out.Add("Último aviso de presupuesto indirecto: $($last.Trim())") }
    }
    $out -join "`r`n"
}
function Get-SystemReport($hw, $s) {
    $drv = try { (Get-CimInstance Win32_VideoController | Where-Object Name -eq $hw.Gpu | Select-Object -First 1).DriverVersion } catch { '?' }
    $os = try { (Get-CimInstance Win32_OperatingSystem).Caption + ' ' + (Get-CimInstance Win32_OperatingSystem).Version } catch { '?' }
    $ffx = if (Test-Path -LiteralPath "$Root\fidelityfx") { (Get-ChildItem -LiteralPath "$Root\fidelityfx" -Filter '*.dll' -ErrorAction SilentlyContinue | ForEach-Object Name) -join ', ' } else { 'carpeta fidelityfx ausente' }
    $t = Get-Tier $hw $s
    @("ASAP $AsapVersion ($([IO.Path]::GetFileName($Exe)), launcher $Version)",
      "Windows: $os",
      "CPU: $($hw.Cpu), $($hw.Threads) hilos | RAM: $($hw.RamGB) GB",
      "GPU: $($hw.Gpu) ($($hw.Gen), $($hw.VramGB) GB), driver $drv",
      "FidelityFX: $ffx",
      "Perfil: $($s.Profile) | $($t.Summary)",
      '', (Get-SessionReport)) -join "`r`n"
}
function Backup-Saves {
    if (-not (Test-Path -LiteralPath "$Root\data")) { Show-Msg 'Todavía no hay partidas guardadas (jugá al menos una vez).' | Out-Null; return }
    $dst = Join-Path $Root "saves-backup\snapshot-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
    New-Item -ItemType Directory -Force $dst | Out-Null
    Copy-Item -Path "$Root\data\*" -Destination $dst -Recurse -Force
    Show-Msg "Copia hecha en`n$dst" | Out-Null
}
function Restore-Saves {
    if (Get-Process asap, jaxe -ErrorAction SilentlyContinue) { Show-Msg 'Cerrá el juego antes de restaurar.' 'OK' 'Warning' | Out-Null; return }
    $d = New-Object Windows.Forms.FolderBrowserDialog -Property @{ Description = 'Elegí la copia a restaurar (saves-backup\snapshot-...)'; SelectedPath = "$Root\saves-backup" }
    if ($d.ShowDialog() -ne 'OK') { return }
    if ((Show-Msg "¿Restaurar las partidas de`n$($d.SelectedPath)?`nLas actuales se guardan antes en data-antes-de-restaurar-<fecha>." 'YesNo' 'Question') -ne 'Yes') { return }
    if (Test-Path -LiteralPath "$Root\data") { Move-Item -LiteralPath "$Root\data" "$Root\data-antes-de-restaurar-$(Get-Date -Format 'yyyyMMdd-HHmmss')" }
    New-Item -ItemType Directory -Force "$Root\data" | Out-Null
    Copy-Item -Path (Join-Path $d.SelectedPath '*') -Destination "$Root\data" -Recurse -Force
    Show-Msg 'Partidas restauradas.' | Out-Null
}
# What FidelityFX this PC can run, said plainly (the runtime checks again and logs what it picked).
function Get-FfxText($hw) {
    $dir = "$Root\fidelityfx"
    $dlls = if (Test-Path -LiteralPath $dir) { @(Get-ChildItem -LiteralPath $dir -Filter 'amd_fidelityfx*.dll' -ErrorAction SilentlyContinue) } else { @() }
    $have = if ($dlls) { "DLLs de FidelityFX encontradas: $($dlls.Count) en fidelityfx\." } else { 'No se encontraron DLLs de FidelityFX en fidelityfx\: FSR y Frame Generation de PC no van a cargar.' }
    $gen = switch ($hw.Gen) {
        'RDNA4' { 'RX 9000 (RDNA 4): FSR 4 y Frame Gen 4 (ML) nativos; FSR 3.1 también.' }
        'RDNA3' { 'RX 7000 (RDNA 3): FSR 3.1 + Frame Gen 3. FSR 4 sólo con driver 2026 (puerto INT8, más costoso); Frame Gen 4 lo rechaza el driver y se usa FG 3.' }
        'RDNA2' { 'RX 6000 (RDNA 2): FSR 3.1 + Frame Gen 3. FSR 4 sólo con driver 2026 (puerto INT8, más costoso); Frame Gen 4 lo rechaza el driver y se usa FG 3.' }
        default { 'GPU no reconocida: FSR 3.1 si el driver lo ofrece.' }
    }
    "$gen`r`n$have"
}

# ---------- loading screen ----------
# Shows what really happens before the game's first frame: shader translation, pipeline compilation
# (counted from asap.exe warm's own output) and the runtime's startup stages (JAXE_STATUS_FILE). No waits
# of its own: it closes the moment the runtime reports the first presented frame.
# Its state is script-scoped: WinForms events run after Show-Loading has returned.
function Step-Loading {
    $L = $script:Ld
    if ($L.Steps.Count -gt 0) {
        $st = $L.Steps[0]; $L.Steps.RemoveAt(0)
        $L.Phase = $st.Name; $L.Detail = 'Saltea lo que ya está hecho.'; $L.Done = 0.0; $L.Kind = 'prep'
        $L.Out = "$Root\logs\prep-$($L.Stamp)-$($st.Args[0])-out.txt"; $L.Err = "$Root\logs\prep-$($L.Stamp)-$($st.Args[0])-err.txt"
        Use-RunFiles $false
        $L.Proc = Start-Process -FilePath $Exe -WorkingDirectory $Root -ArgumentList $st.Args -NoNewWindow -PassThru `
            -RedirectStandardOutput $L.Out -RedirectStandardError $L.Err
    } else {
        $L.Phase = 'Iniciando el juego'; $L.Detail = ''; $L.Done = 0.0; $L.Kind = 'game'
        $L.Proc = Start-AsapProcess $L.Settings $L.Tier
    }
}
function Close-Loading($restore) {
    $script:LdTimer.Stop()
    $script:LdForm.Close()
    if ($restore) { $f.WindowState = 'Normal'; $f.Activate() }
}
function Update-Loading {
    $L = $script:Ld
    $L.Tick++
    $p = $L.Proc
    if ($L.Kind -eq 'prep') {
        $lines = @((Read-Shared $L.Out) -split "`r?`n" | Where-Object { $_ })
        $prog = $lines | Where-Object { $_ -match '^\d+ of \d+, \d+ s$' } | Select-Object -Last 1
        $plan = $lines | Where-Object { $_ -match '; \d+ to make, \d+ processes$' } | Select-Object -Last 1
        if ($prog -and $prog -match '^(\d+) of (\d+), (\d+) s$') {
            $L.Done = [double]$Matches[1] / [math]::Max(1.0, [double]$Matches[2])
            $L.Detail = "$($Matches[1]) de $($Matches[2]) pipelines · $($Matches[3]) s"
        } elseif ($plan -and $plan -match '; (\d+) to make, (\d+) processes$') {
            $L.Detail = "$($Matches[1]) pipelines por compilar con $($Matches[2]) procesos"
        } elseif ($lines) {
            $last = $lines[-1] -replace '\s+', ' '
            $L.Detail = $last.Substring(0, [math]::Min(90, $last.Length))
        }
        if ($p.HasExited) {
            # A failed step is said, but the game still starts: it compiles what is missing as it goes.
            if ($p.ExitCode -ne 0) { $L.Detail = "Terminó con código $($p.ExitCode); detalles en logs\$([IO.Path]::GetFileName($L.Err))" }
            Step-Loading
        }
    } elseif ($L.Kind -eq 'game') {
        $line = (Read-Shared $script:RunFiles.JAXE_STATUS_FILE).Trim()
        if ($line -match '^(\d)/(\d) ([^:]+)(?:: (.*))?$') {
            $n = [int]$Matches[1]; $of = [int]$Matches[2]
            $L.Done = $n / $of
            $L.Phase = switch ($n) { 1 { 'Preparando el juego' } 2 { 'Juego cargado' } 3 { 'GPU lista' } 4 { 'Ejecutando el juego' } default { 'Primer cuadro' } }
            $L.Detail = if ($Matches[4]) { $Matches[4] } else { "Etapa $n de $of" }
            if ($n -ge $of) { Close-Loading $false; return }
        }
        if ($p.HasExited) {
            Close-Loading $true
            $log = $script:RunFiles.JAXE_LOG_FILE
            if ((Show-Msg "El juego se cerró durante el inicio (código $($p.ExitCode)).`n`n¿Abrir el log?`n$log" 'YesNo' 'Error') -eq 'Yes' -and (Test-Path -LiteralPath $log)) {
                Start-Process notepad.exe -ArgumentList "`"$log`""
            }
            return
        }
    }
    $script:LdForm.Invalidate()
}
function Paint-Loading($g, $w, $h) {
    $L = $script:Ld
    $g.SmoothingMode = 'AntiAlias'; $g.TextRenderingHint = 'ClearTypeGridFit'
    # Celeste, white, celeste: a thin band along the top.
    $third = [int]($w / 3)
    $cb = New-Object Drawing.SolidBrush $Celeste
    $g.FillRectangle($cb, 0, 0, $third, 4)
    $g.FillRectangle([Drawing.Brushes]::White, $third, 0, $third, 4)
    $g.FillRectangle($cb, 2 * $third, 0, $w - 2 * $third, 4)
    Draw-Logo $g 40 58 1.0
    $g.DrawString('Made in Argentina', (New-Object Drawing.Font('Segoe UI', 10)), (New-Object Drawing.SolidBrush $Muted), 44, 128)
    # Progress: the real fraction when one is known; otherwise a short sliding segment (activity, not progress).
    $bx = 40; $by = 196; $bw = $w - 80
    $g.FillRectangle((New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(34, 38, 46))), $bx, $by, $bw, 4)
    if ($L.Done -gt 0) { $g.FillRectangle($cb, $bx, $by, [int]($bw * [math]::Min(1.0, $L.Done)), 4) }
    else {
        $seg = [int]($bw / 5); $pos = ($L.Tick * 6) % ($bw + $seg) - $seg
        $from = [math]::Max(0, $pos); $to = [math]::Min($bw, $pos + $seg)
        if ($to -gt $from) { $g.FillRectangle($cb, $bx + $from, $by, $to - $from, 4) }
    }
    $g.DrawString($L.Phase, (New-Object Drawing.Font('Segoe UI Semibold', 10.5)), (New-Object Drawing.SolidBrush $Text), 38, 210)
    $g.DrawString($L.Detail, (New-Object Drawing.Font('Segoe UI', 9)), (New-Object Drawing.SolidBrush $Muted), 38, 234)
    $g.DrawString("v$AsapVersion", (New-Object Drawing.Font('Segoe UI', 8)), (New-Object Drawing.SolidBrush $Muted), $w - 190, $h - 24)
}
function Show-Loading($s, $hw, $tier) {
    $steps = New-Object Collections.Generic.List[object]
    if ($s.Precompile -ne 'Off') {
        $jobs = [math]::Max(2, [int]($hw.Threads * 2 / 3))
        $steps.Add(@{ Name = 'Traduciendo shaders'; Args = @('shaders', "`"$($s.GameDir)\shaders.rpf`"", "`"$(Join-Path $s.GameDir $GameExeName)`"") })
        $steps.Add(@{ Name = 'Compilando pipelines'; Args = @('warm', '--jobs', "$jobs") })
    }
    $script:Ld = @{ Phase = ''; Detail = ''; Kind = ''; Proc = $null; Out = ''; Err = ''; Tick = 0; Done = 0.0
                    Steps = $steps; Settings = $s; Tier = $tier; Stamp = (Get-Date -Format 'yyyyMMdd-HHmmss') }
    $sp = New-Object Windows.Forms.Form -Property @{ FormBorderStyle = 'None'; StartPosition = 'CenterScreen'; Size = '560,300'; BackColor = [Drawing.Color]::FromArgb(10, 12, 16); ShowInTaskbar = $true; Text = 'ASAP' }
    if ($AsapIcon) { $sp.Icon = $AsapIcon }
    $sp.GetType().GetProperty('DoubleBuffered', [Reflection.BindingFlags]'Instance, NonPublic').SetValue($sp, $true, $null)
    $sp.Add_Paint({ param($o, $e) Paint-Loading $e.Graphics $o.ClientSize.Width $o.ClientSize.Height })
    # Drag the borderless window.
    $sp.Add_MouseDown({ if ($_.Button -eq 'Left') { [void][asapLauncher.Ui]::ReleaseCapture(); [void][asapLauncher.Ui]::SendMessage($script:LdForm.Handle, 0xA1, 2, 0) } })
    $cancel = New-Object Windows.Forms.Label -Property @{ Text = 'Cancelar'; ForeColor = $Muted; AutoSize = $true; Location = '40,268'; Cursor = 'Hand' }
    $cancel.Add_Click({
        $p = $script:Ld.Proc
        if ($p -and -not $p.HasExited) { try { $p.Kill() } catch { } }
        Close-Loading $true
    })
    $sp.Controls.Add($cancel)
    $script:LdTimer = New-Object Windows.Forms.Timer -Property @{ Interval = 100 }
    $script:LdTimer.Add_Tick({ Update-Loading })
    $sp.Add_Shown({ Step-Loading; $script:LdTimer.Start() })
    $sp.Add_FormClosed({ $script:LdTimer.Stop(); $script:LdTimer.Dispose() })
    $script:LdForm = $sp
    # The main window is a modal dialog: hiding it would end it, so it is minimized while the game starts.
    $f.WindowState = 'Minimized'
    $sp.Show()
}

# ---------- window ----------
# The .cmd starts PowerShell hidden, so any startup error is shown in a message box.
try {
$hw = Get-Hardware
$s = Load-Settings
if ($NoGui) { Start-Game $s $hw; exit }
if ($Warm) {
    if (-not (Test-Ready $s)) { exit 1 }
    Set-GameEnv $s (Get-Tier $hw $s); $p = Start-Process -FilePath (New-PrepCmd $hw $false) -WorkingDirectory $Root -NoNewWindow -Wait -PassThru; exit $p.ExitCode
}

Add-Type -Namespace asapLauncher -Name Ui -MemberDefinition @'
[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr h, int a, ref int v, int s);
[DllImport("user32.dll")] public static extern bool ReleaseCapture();
[DllImport("user32.dll")] public static extern System.IntPtr SendMessage(System.IntPtr h, int m, int w, int l);
'@

# ASAP palette: near-black, Argentine celeste accents, the sun's gold for the logo only.
$Bg      = [Drawing.Color]::FromArgb(13, 15, 19)
$Side    = [Drawing.Color]::FromArgb(18, 21, 27)
$Card    = [Drawing.Color]::FromArgb(26, 30, 38)
$Line    = [Drawing.Color]::FromArgb(40, 46, 58)
$Text    = [Drawing.Color]::FromArgb(232, 236, 242)
$Muted   = [Drawing.Color]::FromArgb(140, 150, 165)
$Celeste = [Drawing.Color]::FromArgb(116, 172, 223)
$Sun     = [Drawing.Color]::FromArgb(246, 180, 14)
$Warn    = [Drawing.Color]::FromArgb(240, 170, 80)
$UiFont  = New-Object Drawing.Font('Segoe UI', 9.75)

# The ASAP mark: a small sun (May sun, simplified: a disc and eight rays) beside the name.
function Draw-Logo($g, $x, $y, $scale) {
    $g.SmoothingMode = 'AntiAlias'
    $cx = $x + 22 * $scale; $cy = $y + 24 * $scale; $r = 9 * $scale
    $pen = New-Object Drawing.Pen($Sun, [float](2.2 * $scale))
    for ($i = 0; $i -lt 8; $i++) {
        $a = $i * [math]::PI / 4
        $g.DrawLine($pen, [float]($cx + [math]::Cos($a) * $r * 1.45), [float]($cy + [math]::Sin($a) * $r * 1.45), [float]($cx + [math]::Cos($a) * $r * 2.1), [float]($cy + [math]::Sin($a) * $r * 2.1))
    }
    $g.FillEllipse((New-Object Drawing.SolidBrush $Sun), [float]($cx - $r), [float]($cy - $r), [float](2 * $r), [float](2 * $r))
    $g.DrawString('ASAP', (New-Object Drawing.Font('Segoe UI Semibold', [float](26 * $scale))), (New-Object Drawing.SolidBrush $Celeste), [float]($x + 48 * $scale), [float]($y + 2 * $scale))
}

$f = New-Object Windows.Forms.Form -Property @{
    Text = "ASAP $AsapVersion"; ClientSize = '900,610'; StartPosition = 'CenterScreen'; FormBorderStyle = 'FixedSingle'
    MaximizeBox = $false; BackColor = $Bg; ForeColor = $Text; Font = $UiFont
}
# ASAP's icon, from asap.exe's own resources (none in an older jaxe.exe: the default icon stays).
$AsapIcon = try { [Drawing.Icon]::ExtractAssociatedIcon($Exe) } catch { $null }
if ($AsapIcon) { $f.Icon = $AsapIcon }
# Dark title bar on Windows 10 20H1+ / 11 (attribute 20); ignored elsewhere.
$f.Add_HandleCreated({ $one = 1; [void][asapLauncher.Ui]::DwmSetWindowAttribute($f.Handle, 20, [ref]$one, 4) })

# Sidebar: logo, sections, this PC.
$side = New-Object Windows.Forms.Panel -Property @{ Location = '0,0'; Size = '210,610'; BackColor = $Side }
$side.Add_Paint({ param($o, $e) Draw-Logo $e.Graphics 16 18 0.85
    $e.Graphics.DrawString('AMD First. Made in Argentina.', (New-Object Drawing.Font('Segoe UI', 8)), (New-Object Drawing.SolidBrush $Muted), 20, 70) })
$f.Controls.Add($side)
$content = New-Object Windows.Forms.Panel -Property @{ Location = '226,16'; Size = '658,500'; BackColor = $Bg }
$f.Controls.Add($content)

$pages = [ordered]@{}; $navs = @{}
function Select-Page($name) {
    foreach ($k in $pages.Keys) { $pages[$k].Visible = ($k -eq $name); $navs[$k].ForeColor = if ($k -eq $name) { $Celeste } else { $Text }; $navs[$k].BackColor = if ($k -eq $name) { $Card } else { $Side } }
}
function New-Page($name) {
    $p = New-Object Windows.Forms.Panel -Property @{ Location = '0,0'; Size = $content.Size; BackColor = $Bg; Visible = $false; AutoScroll = $true }
    $h = New-Object Windows.Forms.Label -Property @{ Text = $name; Font = New-Object Drawing.Font('Segoe UI Semibold', 15); ForeColor = $Text; Location = '0,0'; AutoSize = $true }
    $p.Controls.Add($h); $content.Controls.Add($p); $pages[$name] = $p
    $b = New-Object Windows.Forms.Button -Property @{ Text = "   $name"; TextAlign = 'MiddleLeft'; FlatStyle = 'Flat'; Size = '194,36'; Location = "8,$(100 + 40 * ($pages.Count - 1))"; BackColor = $Side; ForeColor = $Text; Cursor = 'Hand' }
    $b.FlatAppearance.BorderSize = 0; $b.FlatAppearance.MouseOverBackColor = $Card
    $b.Tag = $name; $b.Add_Click({ Select-Page $this.Tag }); $side.Controls.Add($b); $navs[$name] = $b
    $p
}

$boxes = @{}
$tips = New-Object Windows.Forms.ToolTip -Property @{ AutoPopDelay = 30000; InitialDelay = 300; ReshowDelay = 100 }
$help = @{
    Quality        = "Presupuesto de memoria de video. Auto: Alta con 16 GB o más, Media con 12 GB, Baja con menos."
    Console        = "Series S (Auto): recomendado, fps más estables y menos memoria.`nSeries X: más detalle pero bastante más pesado (a menudo ~20 fps) y más VRAM."
    Resolution     = "Auto: la resolución propia del perfil (Series S 1080p, Series X 4K, con FSR).`nOtra: el juego renderiza a ese tamaño con un mod comunitario (se descarga una vez); en Series S corre el escalador propio del juego."
    Fps            = "Límite de cuadros nativos: el juego corre su simulación a este ritmo.`n30 es el de la consola (estable). 40/45 son intermedios. 60 es experimental: puede ser inestable."
    VSync          = "Sincronía vertical: sin tearing, a cambio de algo de latencia."
    WorldDetail    = "Distancia a la que edificios, árboles y suelo mantienen el detalle completo.`nAlta (por defecto): detalle completo. Equilibrado / Rendimiento: menos detalle lejano, más fps; elegilos a mano si los necesitás."
    AntiLag        = "AMD Radeon Anti-Lag 2: menos demora entre la entrada y la imagen. Se desactiva solo con Frame Generation."
    Performance    = "Para PCs con 8 GB de VRAM y 16 GB de RAM: fuerza Series S, FSR desde 540p, texturas de 512 px. Baja la calidad: dejalo apagado en placas de 16 GB."
    Ultrawide      = "En monitores más anchos que 16:9 el juego corre al tamaño del monitor (mod comunitario). Puede romper el mapa de pausa."
    Upscaler       = "FSR 4 / FSR 3.1: el escalador de PC (más nítido; necesario para Frame Generation).`nAuto: FSR 4 en RX 9000, FSR 3.1 en RX 6000/7000.`nApagado: el escalador propio del juego (puede dejar estelas)."
    UpscaleQuality = "Resolución interna antes de escalar.`nSeries S (1080p): Calidad 720p, Equilibrado ~635p, Rendimiento 540p.`nSeries X (4K): Calidad 1440p, Equilibrado ~1270p, Rendimiento 1080p."
    FrameGen       = "Duplica los cuadros mostrados, no la velocidad del juego. Necesita FSR de PC activo (usa su profundidad y vectores de movimiento).`nDebajo de ~25 fps nativos genera artefactos. Desactivá el motion blur del juego."
    Overlay        = "ASAP Performance Monitor. F3 alterna compacto → detallado → oculto en cualquier momento."
    FrametimeLog   = "Guarda un CSV con el tiempo de cada cuadro nativo (logs\frametimes-*.csv) para el análisis de Diagnóstico. Lo escribe un hilo aparte."
    Precompile     = "Antes de cada inicio compila los shaders que vieron sesiones anteriores, para que no haya tirones. Un segundo si no cambió nada; varios minutos tras una actualización."
}
# Values shown in Spanish, saved in English (the ini and Get-Tier use the English values).
$Es = @{ 'Auto' = 'Auto'; 'High' = 'Alta'; 'Medium' = 'Media'; 'Low' = 'Baja'; 'Off' = 'Apagado'; 'On' = 'Encendido'; 'Balanced' = 'Equilibrado'
         'Quality' = 'Calidad'; 'Performance' = 'Rendimiento'; 'Borderless' = 'Sin bordes'; 'Windowed' = 'Ventana'; 'Software' = 'Software'
         'Compact' = 'Compacto'; 'Detailed' = 'Detallado'; 'top-left' = 'Arriba a la izquierda'; 'top-right' = 'Arriba a la derecha'
         'bottom-left' = 'Abajo a la izquierda'; 'bottom-right' = 'Abajo a la derecha'; 'Series X (heavier)' = 'Series X (más pesado)'
         'Auto (newest for this card)' = 'Auto (el más nuevo para esta placa)'; '60' = '60 (experimental)' }
function Add-Row($page, [ref]$y, $label, $key, $items) {
    $l = New-Object Windows.Forms.Label -Property @{ Text = $label; Location = "0,$($y.Value + 4)"; Size = '210,24'; ForeColor = $Text }
    $c = New-Object Windows.Forms.ComboBox -Property @{ DropDownStyle = 'DropDownList'; Location = "220,$($y.Value)"; Size = '300,26'; BackColor = $Card; ForeColor = $Text; FlatStyle = 'Flat' }
    $c.Tag = $items
    foreach ($i in $items) { [void]$c.Items.Add($(if ($Es[$i]) { $Es[$i] } else { $i })) }
    $at = [array]::IndexOf($items, [string]$s[$key])
    if ($at -lt 0) { $base = "$($s[$key])" -replace ' \(.*$', ''; for ($i = 0; $i -lt $items.Count; $i++) { if (($items[$i] -replace ' \(.*$', '') -eq $base) { $at = $i; break } } }
    $c.SelectedIndex = [math]::Max(0, $at)
    if ($help[$key]) { $tips.SetToolTip($l, $help[$key]); $tips.SetToolTip($c, $help[$key]); $l.Text += '  ⓘ' }
    $page.Controls.AddRange(@($l, $c)); $script:boxes[$key] = $c; $y.Value += 38
    $c
}
function Get-Box($key) { $c = $boxes[$key]; $c.Tag[[math]::Max(0, $c.SelectedIndex)] }
function Set-Box($key, $value) {
    $c = $boxes[$key]; if (-not $c) { return }
    $at = [array]::IndexOf($c.Tag, [string]$value)
    if ($at -lt 0) { $base = "$value" -replace ' \(.*$', ''; for ($i = 0; $i -lt $c.Tag.Count; $i++) { if (($c.Tag[$i] -replace ' \(.*$', '') -eq $base) { $at = $i; break } } }
    if ($at -ge 0) { $c.SelectedIndex = $at }
}
function New-Note($page, [ref]$y, $text, $height = 40, $color = $Muted) {
    $n = New-Object Windows.Forms.Label -Property @{ Text = $text; Location = "0,$($y.Value)"; Size = "620,$height"; ForeColor = $color }
    $page.Controls.Add($n); $y.Value += $height + 6; $n
}
function New-Button($page, $x, $y, $text, $action, $w = 200) {
    $b = New-Object Windows.Forms.Button -Property @{ Text = $text; Location = "$x,$y"; Size = "$w,34"; FlatStyle = 'Flat'; BackColor = $Card; ForeColor = $Text; Cursor = 'Hand' }
    $b.FlatAppearance.BorderColor = $Line; $b.FlatAppearance.MouseOverBackColor = $Line
    $b.Add_Click($action); $page.Controls.Add($b); $b
}

# --- Jugar ---
$pg = New-Page 'Jugar'; $y = 48
$vramText = if ($hw.VramGB) { "$($hw.VramGB) GB" } else { 'VRAM ?' }
New-Note $pg ([ref]$y) "$($hw.Gpu)  ·  $($hw.Gen)  ·  $vramText`r`n$($hw.Cpu)  ·  $($hw.Threads) hilos  ·  $($hw.RamGB) GB RAM" 40 | Out-Null
if ($hw.Warning) { New-Note $pg ([ref]$y) "Atención: $($hw.Warning)" 24 $Warn | Out-Null }
$gl = New-Object Windows.Forms.Label -Property @{ Text = 'Carpeta del juego'; Location = "0,$($y + 4)"; Size = '210,24' }
$gt = New-Object Windows.Forms.TextBox -Property @{ Text = $s.GameDir; Location = "220,$y"; Size = '300,26'; BackColor = $Card; ForeColor = $Text; BorderStyle = 'FixedSingle' }
$pg.Controls.AddRange(@($gl, $gt))
New-Button $pg 528 ($y - 3) 'Elegir…' { $d = New-Object Windows.Forms.FolderBrowserDialog; if ($d.ShowDialog() -eq 'OK') { $gt.Text = $d.SelectedPath } } 92 | Out-Null
$y += 44
Add-Row $pg ([ref]$y) 'Compilar shaders antes' 'Precompile' @('On', 'Off') | Out-Null
$skipIntro = New-Object Windows.Forms.CheckBox -Property @{ Text = 'Saltar el video de introducción'; Location = "0,$y"; Size = '520,26'; ForeColor = $Text; Checked = ($s.SkipIntro -eq 'On') }
$tips.SetToolTip($skipIntro, 'Adelanta los videos de inicio. Las escenas del juego no cambian.')
$pg.Controls.Add($skipIntro); $y += 40
$profl = New-Note $pg ([ref]$y) '' 24 $Celeste
$tierl = New-Note $pg ([ref]$y) '' 60

# --- Gráficos ---
$pg = New-Page 'Gráficos'; $y = 48
Add-Row $pg ([ref]$y) 'Calidad (memoria de video)' 'Quality' @('Auto', 'High', 'Medium', 'Low') | Out-Null
Add-Row $pg ([ref]$y) 'Perfil de consola' 'Console' @('Auto', 'Series S', 'Series X (heavier)') | Out-Null
Add-Row $pg ([ref]$y) 'Resolución de salida' 'Resolution' @('Auto', '1080p', '1440p', '4K') | Out-Null
Add-Row $pg ([ref]$y) 'Límite de FPS' 'Fps' @('30', '40', '45', '60') | Out-Null
Add-Row $pg ([ref]$y) 'VSync' 'VSync' @('Off', 'On') | Out-Null
Add-Row $pg ([ref]$y) 'Detalle del mundo' 'WorldDetail' @('High', 'Balanced', 'Performance') | Out-Null
Add-Row $pg ([ref]$y) 'Ray tracing' 'RayTracing' @('Off', 'Software') | Out-Null
Add-Row $pg ([ref]$y) 'AMD Anti-Lag 2' 'AntiLag' @('Off', 'On') | Out-Null
Add-Row $pg ([ref]$y) 'Ventana' 'Window' @('Borderless', 'Windowed') | Out-Null
Add-Row $pg ([ref]$y) 'Ultrawide' 'Ultrawide' @('Off', 'On') | Out-Null
Add-Row $pg ([ref]$y) 'Mouse y teclado' 'Mouse' @('On', 'Off') | Out-Null
Add-Row $pg ([ref]$y) 'Modo rendimiento (8 GB)' 'Performance' @('Off', 'On') | Out-Null
$fpsNote = New-Note $pg ([ref]$y) '' 24 $Warn

# --- FSR y Frame Generation ---
$pg = New-Page 'FSR y Frame Gen'; $y = 48
New-Note $pg ([ref]$y) (Get-FfxText $hw) 56 | Out-Null
Add-Row $pg ([ref]$y) 'Escalador (FSR)' 'Upscaler' @('Auto', 'FSR 4', 'FSR 3', 'Off') | Out-Null
Add-Row $pg ([ref]$y) 'Calidad de FSR' 'UpscaleQuality' @('Quality', 'Balanced', 'Performance') | Out-Null
Add-Row $pg ([ref]$y) 'Frame Generation' 'FrameGen' @('Off', 'Auto (newest for this card)', 'FSR 3 FG', 'FSR 4 FG') | Out-Null
$fgNote = New-Note $pg ([ref]$y) '' 60
New-Note $pg ([ref]$y) "En el overlay (F3) los FPS nativos, generados y de salida se muestran por separado: Frame Generation nunca se cuenta como rendimiento nativo." 40 | Out-Null

# --- Overlay ---
$pg = New-Page 'Overlay'; $y = 48
New-Note $pg ([ref]$y) "ASAP Performance Monitor: FPS nativos, generados y de salida, 1% low, frametime con gráfico, CPU/GPU, RAM/VRAM, resolución interna y de salida, FSR y Frame Gen. F3 alterna compacto → detallado → oculto." 44 | Out-Null
Add-Row $pg ([ref]$y) 'Mostrar al iniciar' 'Overlay' @('Off', 'On') | Out-Null
Add-Row $pg ([ref]$y) 'Modo inicial' 'OverlayMode' @('Compact', 'Detailed') | Out-Null
Add-Row $pg ([ref]$y) 'Posición' 'OverlayPos' @('top-right', 'top-left', 'bottom-right', 'bottom-left') | Out-Null
Add-Row $pg ([ref]$y) 'Registrar frametimes' 'FrametimeLog' @('On', 'Off') | Out-Null

# --- Perfiles ---
$pg = New-Page 'Perfiles'; $y = 48
$plist = New-Object Windows.Forms.ListBox -Property @{ Location = "0,$y"; Size = '260,260'; BackColor = $Card; ForeColor = $Text; BorderStyle = 'None'; IntegralHeight = $false }
$pnote = New-Object Windows.Forms.Label -Property @{ Location = "280,$y"; Size = '340,120'; ForeColor = $Muted }
$pg.Controls.AddRange(@($plist, $pnote))
function Fill-Profiles {
    $plist.Items.Clear()
    foreach ($k in $BuiltIn.Keys) { [void]$plist.Items.Add($k) }
    foreach ($k in (Get-UserProfiles)) { [void]$plist.Items.Add("★ $k") }
}
Fill-Profiles
$plist.Add_SelectedIndexChanged({
    $n = [string]$plist.SelectedItem
    $pnote.Text = if ($BuiltIn.Contains($n)) { $BuiltIn[$n].Note } elseif ($n) { 'Perfil guardado por vos (profiles\' + $n.Substring(2) + '.ini).' } else { '' }
})
New-Button $pg 280 ($y + 130) 'Aplicar perfil' {
    $n = [string]$plist.SelectedItem; if (-not $n) { return }
    $set = if ($BuiltIn.Contains($n)) { $BuiltIn[$n].Set } else { Read-UserProfile $n.Substring(2) }
    foreach ($k in $set.Keys) { Set-Box $k $set[$k] }
    $s.Profile = if ($BuiltIn.Contains($n)) { $n } else { $n.Substring(2) }
    Show-Tier
} | Out-Null
New-Button $pg 280 ($y + 172) 'Guardar ajustes actuales…' {
    Read-Form
    $name = [Microsoft.VisualBasic.Interaction]::InputBox('Nombre del perfil:', 'ASAP', '')
    $name = ($name -replace '[\\/:*?"<>|]', '').Trim()
    if (-not $name) { return }
    Save-UserProfile $name $s; $s.Profile = $name; Fill-Profiles; Show-Tier
} | Out-Null
New-Button $pg 280 ($y + 214) 'Borrar perfil' {
    $n = [string]$plist.SelectedItem
    if (-not $n -or $BuiltIn.Contains($n)) { Show-Msg 'Los perfiles incluidos no se pueden borrar.' | Out-Null; return }
    if ((Show-Msg "¿Borrar el perfil $($n.Substring(2))?" 'YesNo' 'Question') -eq 'Yes') { Remove-Item -LiteralPath (Join-Path $Profiles "$($n.Substring(2)).ini"); Fill-Profiles }
} | Out-Null
Add-Type -AssemblyName Microsoft.VisualBasic

# --- Diagnóstico ---
$pg = New-Page 'Diagnóstico'; $y = 48
$diag = New-Object Windows.Forms.TextBox -Property @{ Multiline = $true; ReadOnly = $true; ScrollBars = 'Vertical'; Location = "0,$($y + 178)"; Size = '640,250'; BackColor = $Card; ForeColor = $Text; BorderStyle = 'None'; Font = New-Object Drawing.Font('Consolas', 9) }
$pg.Controls.Add($diag)
New-Button $pg 0 $y 'Analizar última sesión' { $diag.Text = Get-SessionReport } | Out-Null
New-Button $pg 210 $y 'Abrir carpeta de logs' { New-Item -ItemType Directory -Force "$Root\logs" | Out-Null; Start-Process "$Root\logs" } | Out-Null
New-Button $pg 420 $y 'Ver último log' { $l = Get-Newest 'run-*.log'; if ($l) { Start-Process notepad.exe -ArgumentList "`"$($l.FullName)`"" } else { Show-Msg 'Todavía no hay logs.' | Out-Null } } | Out-Null
New-Button $pg 0 ($y + 42) 'Copiar informe del sistema' { Read-Form; $r = Get-SystemReport $hw $s; [Windows.Forms.Clipboard]::SetText($r); $diag.Text = $r } | Out-Null
New-Button $pg 210 ($y + 42) 'Precompilar shaders' { Read-Form; Save-Settings $s; Start-Warm $s $hw } | Out-Null
New-Button $pg 420 ($y + 42) 'Reparar shaders' { Reset-Shaders } | Out-Null
New-Button $pg 0 ($y + 84) 'Copia de partidas' { Backup-Saves } | Out-Null
New-Button $pg 210 ($y + 84) 'Restaurar partidas' { Restore-Saves } | Out-Null
New-Button $pg 420 ($y + 84) 'Importar partida' { Import-Save } | Out-Null
New-Button $pg 0 ($y + 126) 'Buscar actualizaciones' { Check-Update } | Out-Null
$xl = New-Object Windows.Forms.Label -Property @{ Text = 'Ajustes avanzados'; Location = "210,$($y + 134)"; Size = '130,24' }
$xt = New-Object Windows.Forms.TextBox -Property @{ Text = $s.Extra; Location = "340,$($y + 130)"; Size = '290,26'; BackColor = $Card; ForeColor = $Text; BorderStyle = 'FixedSingle' }
$tips.SetToolTip($xt, 'Pares ASAP_NOMBRE=valor (o JAXE_NOMBRE=valor) separados por ";". Pisan lo elegido arriba.')
$pg.Controls.AddRange(@($xl, $xt))

# --- bottom bar: summary + play ---
$bar = New-Object Windows.Forms.Panel -Property @{ Location = '226,528'; Size = '658,66'; BackColor = $Bg }
$sum = New-Object Windows.Forms.Label -Property @{ Location = '0,4'; Size = '420,58'; ForeColor = $Muted }
$play = New-Object Windows.Forms.Button -Property @{ Text = 'JUGAR'; Location = '438,6'; Size = '220,54'; FlatStyle = 'Flat'; BackColor = $Celeste; ForeColor = $Bg; Cursor = 'Hand'; Font = New-Object Drawing.Font('Segoe UI Semibold', 14) }
$play.FlatAppearance.BorderSize = 0
$bar.Controls.AddRange(@($sum, $play)); $f.Controls.Add($bar)
$side.Controls.Add((New-Object Windows.Forms.Label -Property @{ Text = "v$AsapVersion`r`nBasado en JAXE (GPL-3.0)"; Location = '18,560'; Size = '190,40'; ForeColor = $Muted; Font = New-Object Drawing.Font('Segoe UI', 7.5) }))

# Read-Form only updates $s; asap.ini is written on Play, Warm Shaders and close.
function Read-Form {
    foreach ($k in $boxes.Keys) { $s[$k] = [string](Get-Box $k) }
    $s.SkipIntro = if ($skipIntro.Checked) { 'On' } else { 'Off' }
    $s.GameDir = $gt.Text.Trim(); $s.Extra = $xt.Text.Trim()
}
function Show-Tier {
    Read-Form
    $t = Get-Tier $hw $s
    $sum.Text = "Esta PC: $($t.Summary)"
    $tierl.Text = "Escalador: $($t.Upscaler)`r`nFrame Generation: $($t.FrameGen)"
    $profl.Text = "Perfil: $($s.Profile)"
    $fgOk = (Get-Box 'Upscaler') -ne 'Off' -and $t.Upscaler -notlike "game's own*"
    $boxes.FrameGen.Enabled = $fgOk
    $boxes.UpscaleQuality.Enabled = (Get-Box 'Upscaler') -ne 'Off'
    $fgNote.Text = if (-not $fgOk) { 'Frame Generation no disponible: necesita el FSR de PC (usa su profundidad y vectores de movimiento). Activá el escalador FSR para habilitarlo.' }
                   elseif ($t.FrameGen -ne 'Off') { "Activo: $($t.FrameGen). FSR y Frame Generation se eligen por separado; con FG encendido, Anti-Lag 2 queda apagado." }
                   else { 'Frame Generation apagado: sólo FSR. Podés activarlo sin cambiar el escalador.' }
    $fpsNote.Text = if ((Get-Box 'Fps') -eq '60') { '60 fps es experimental: el juego simula más rápido y puede ser inestable.' } else { '' }
}
foreach ($c in $boxes.Values) { $c.Add_SelectedIndexChanged({ Show-Tier }) }

$play.Add_Click({
    Read-Form; Save-Settings $s
    $t = Initialize-Run $s $hw
    if ($t) { Show-Loading $s $hw $t }
})
$f.Add_FormClosing({ try { Read-Form; Save-Settings $s } catch { } })
Select-Page 'Jugar'
Show-Tier
# Small or scaled screens: never taller than the screen, and on screen.
$work = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea
if ($f.Height -gt $work.Height) { $f.AutoScroll = $true; $f.Height = $work.Height }
$f.StartPosition = 'Manual'
$f.Location = New-Object Drawing.Point(($work.X + [math]::Max(0, ($work.Width - $f.Width) / 2)), ($work.Y + [math]::Max(0, ($work.Height - $f.Height) / 2)))
[void]$f.ShowDialog()
[Environment]::Exit(0)   # also ends the -NoExit console the .cmd opened
} catch {
    [void][Windows.Forms.MessageBox]::Show("El launcher encontró un error:`n`n$($_.Exception.Message)`n`n$($_.InvocationInfo.PositionMessage)", 'ASAP', 'OK', 'Error')
    [Environment]::Exit(1)
}
