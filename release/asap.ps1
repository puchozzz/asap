# ASAP Launcher — AMD First. Made in Argentina.
# Based on the JAXE launcher (GPL-3.0-or-later). Detects the PC, applies the chosen profile, shows the
# loading screen with the real startup progress, runs the game.
# Settings live in asap.ini beside this file (jaxe.ini is carried over once); every run writes
# logs\run-<time>.log, logs\settings-<time>.txt and logs\frametimes-<time>.csv.
param([switch]$NoGui, [switch]$Warm, [switch]$SelfTest, [switch]$UiTest)
$ErrorActionPreference = 'Stop'
# The .cmd starts PowerShell in a visible console with -NoExit, so that if anything fails before the
# window opens the error stays on screen. Once this script runs, hide that console.
Add-Type -Namespace asapLauncher -Name Con -MemberDefinition '[DllImport("kernel32.dll")] public static extern System.IntPtr GetConsoleWindow(); [DllImport("user32.dll")] public static extern bool ShowWindow(System.IntPtr h, int c);'
if (-not $NoGui -and -not $Warm -and -not $SelfTest -and -not $UiTest) { [void][asapLauncher.Con]::ShowWindow([asapLauncher.Con]::GetConsoleWindow(), 0) }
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
    $os = try {
        $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
        $build = [int]$cv.CurrentBuildNumber
        $product = if ($build -ge 22000) { $cv.ProductName -replace 'Windows 10', 'Windows 11' } else { $cv.ProductName }
        "$product $($cv.DisplayVersion) (build $build.$($cv.UBR))"
    } catch { 'Windows (versión desconocida)' }
    [pscustomobject]@{
        Gpu = $name; Gen = $gen; Driver = $gpu.DriverVersion; Os = $os; Caps = $null
        VramGB = [math]::Round($vram / 1GB)
        RamGB = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB)
        Threads = [Environment]::ProcessorCount
        Cpu = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim()
        Warning = $warn -join '; '
    }
}

# What the D3D12 device really offers, asked of asap.exe itself (`asap hardware`: adapter, architecture from
# the PCI ID, driver, feature level, shader model, wave lanes, tiers, tearing, Agility runtime). Cached in
# logs\hardware.json for the report; $null when asap.exe cannot answer (said in the Sistema page).
function Get-D3D12Caps($hw) {
    if (-not (Test-Path -LiteralPath $Exe)) { return $null }
    New-Item -ItemType Directory -Force "$Root\logs" | Out-Null
    $out = "$Root\logs\hardware.json"; $err = "$Root\logs\hardware-err.txt"
    try {
        $p = Start-Process -FilePath $Exe -ArgumentList 'hardware' -WorkingDirectory $Root -NoNewWindow -PassThru `
            -RedirectStandardOutput $out -RedirectStandardError $err
        if (-not $p.WaitForExit(20000)) { try { $p.Kill() } catch { }; return $null }
        if ($p.ExitCode -ne 0) { return $null }
        $caps = Get-Content -LiteralPath $out -Raw | ConvertFrom-Json
        # The PCI ID is more exact than the name (mobile and OEM names vary).
        if ($caps.architecture -and $hw.Gen -eq 'Unknown') { $hw.Gen = $caps.architecture }
        if ($caps.driver_version) { $hw.Driver = $caps.driver_version }
        $caps
    } catch { $null }
}

# ---------- settings ----------
# ASAP defaults keep the title's own picture: full world detail (LOD 1.0), FSR at Quality, nothing lowered
# behind the player's back. Lower settings are there to pick, never applied automatically.
$Defaults = [ordered]@{
    GameDir = ''; Quality = 'Auto'; Resolution = 'Auto'; Console = 'Auto'; Fps = '30'; VSync = 'Off'; RayTracing = 'Off'
    Window = 'Borderless'; Overlay = 'Off'; OverlayMode = 'Compact'; OverlayPos = 'top-right'; OverlayScale = '100'
    FrametimeLog = 'On'; Telemetry = 'On'; IndirectBudget = 'Auto'; Textures = 'Auto'
    Mouse = 'On'; Performance = 'Off'; Upscaler = 'Auto'; UpscaleQuality = 'Quality'; FrameGen = 'Off'; Precompile = 'On'
    AntiLag = 'Off'; Ultrawide = 'Off'; SkipIntro = 'Off'; WorldDetail = 'High'; Profile = 'ASAP Balanced'; Extra = ''
}
# Earlier settings, kept on every save (config-backups\), for "Restaurar configuracion anterior".
$Backups = Join-Path $Root 'config-backups'
function Load-Settings {
    $s = [ordered]@{}; foreach ($k in $Defaults.Keys) { $s[$k] = $Defaults[$k] }
    if (Test-Path $Ini) { Get-Content $Ini | Where-Object { $_ -match '^(\w+)=(.*)$' } | ForEach-Object { $s[$Matches[1]] = $Matches[2] } }
    # An older ini has FrameRate instead of Fps.
    if ($s.Contains('FrameRate')) {
        # JAXE's 'Uncapped (unstable)' was a 16.667 ms interval: 60.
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
function Save-Settings($s) {
    $text = ($s.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join "`r`n"
    if (Test-Path -LiteralPath $Ini) {
        $old = [IO.File]::ReadAllText($Ini).Trim([char]0xFEFF).Trim()
        if ($old -eq $text.Trim()) { return }
        # The settings before this change, so they can be restored; the newest 10 are kept.
        New-Item -ItemType Directory -Force $Backups | Out-Null
        Copy-Item -LiteralPath $Ini (Join-Path $Backups "asap-$(Get-Date -Format 'yyyyMMdd-HHmmss-fff').ini")
        Get-ChildItem -LiteralPath $Backups -Filter 'asap-*.ini' | Sort-Object Name -Descending | Select-Object -Skip 10 | Remove-Item -Force
    }
    Set-Content -LiteralPath $Ini -Value $text -Encoding UTF8
}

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
    # Texture size (ASAP). JAXE kept every streamed texture at most 1024 px wide even on 16 GB cards with room
    # to spare. Original: the title's own sizes while the card has room (below 95 % of its VRAM budget; 512 /
    # 256 px above, as before). Auto: original on 16 GB+ cards at High quality, the quality's cap otherwise.
    switch ($s.Textures) {
        'Original' { $e.JAXE_TEXTURE_MAX = 'full' }
        '1024'     { $e.JAXE_TEXTURE_MAX = 1024 }
        '512'      { $e.JAXE_TEXTURE_MAX = 512 }
        default    { if ($q -eq 'High' -and $hw.VramGB -ge 16) { $e.JAXE_TEXTURE_MAX = 'full' } }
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
    # FG 4 (ML) is offered by the driver on RX 9000 (RDNA 4) only: elsewhere FG 3 is what would run, so it is said
    # and used outright (the runtime would fall back the same way).
    $fgNote = ''
    if ($fg -eq 'FSR 4 FG' -and $hw.Gen -ne 'RDNA4') { $fg = 'FSR 3 FG'; $fgNote = 'FG 4 (ML) es sólo de RX 9000: se usa FG 3.' }
    if ($up -eq 'Off') { $fg = 'Off' }
    if ($ownUp) {
        # The game's own upscaler at this size (see the output size above): no PC FSR, no frame generation.
        $fg = 'Off'; $e.JAXE_FIDELITYFX_FRAMEGEN = 0
        $up = "game's own upscaler (PC FSR at this size: Series X)"
    }
    $res = "$res, $up"
    if ($fg -ne 'Off') { $res = "$res + $fg" }
    # Frame rate: the title's frame interval (its own limiter and simulation step follow it, jaxe-loader's
    # frame_rate). 30 is the console's; 'Uncapped' is 0 (no wait at all); JAXE's 'Uncapped (unstable)' was 60.
    if ($s.Fps -eq 'Uncapped') { $e.JAXE_FRAME_INTERVAL_MS = '0'; $fpsCap = 'sin límite' }
    else {
        $fpsCap = ($s.Fps -replace '[^0-9]', '')
        if (-not $fpsCap) { $fpsCap = '30' }
        $e.JAXE_FRAME_INTERVAL_MS = [string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0:0.###}', 1000.0 / [double]$fpsCap)
    }
    # The per-list indirect budget (ASAP's vegetation fix): Auto = the runtime's default (2^29 on AMD).
    if ($s.IndirectBudget -match '^\d+$') { $e.JAXE_INDIRECT_BUDGET_LOG2 = $s.IndirectBudget }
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
    if ($s.OverlayScale -match '^\d+$' -and $s.OverlayScale -ne '100') { $e.JAXE_PANEL_SCALE = [string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0:0.##}', [double]$s.OverlayScale / 100) }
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
    [pscustomobject]@{ Env = $e; Console = $console; Upscaler = $up; FrameGen = $fg; FgNote = $fgNote; Quality = $q; Fps = $fpsCap
                       Summary = "$q quality, $res, $fpsCap fps" }
}

function Set-GameEnv($s, $tier) {
    # ASAP_* values win over JAXE_* in asap.exe: stale ones from the user's environment are cleared too.
    Get-ChildItem env: | Where-Object Name -match '^(ASAP|JAXE|MIMALLOC)_' | ForEach-Object { Remove-Item "env:$($_.Name)" }
    $env:JAXE_GAME_DIR = $s.GameDir
    $env:JAXE_CACHE_DIR = "$Root\cache"; $env:JAXE_DATA_DIR = "$Root\data"; $env:JAXE_FIDELITYFX_DIR = Get-FfxDir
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
    if ($s.Telemetry -ne 'Off') { $script:RunFiles.JAXE_TELEMETRY_LOG = "$Root\logs\telemetry-$stamp.jsonl" }
    $script:RunStamp = $stamp
    Use-RunFiles $true
    @("ASAP $AsapVersion", "$($hw.Cpu) | $($hw.Threads) threads | $($hw.RamGB) GB RAM | $($hw.Gpu) $($hw.Gen) $($hw.VramGB) GB", $tier.Summary, "console=$($tier.Console)") +
        (Get-ChildItem env: | Where-Object Name -match '^(JAXE|MIMALLOC)_' | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Value)" }) |
        Set-Content "$Root\logs\settings-$stamp.txt"
    # Keep the newest 15 runs' files.
    foreach ($pattern in 'run-*.log', 'settings-*.txt', 'frametimes-*.csv', 'telemetry-*.jsonl', 'status-*.txt', 'prep-*.txt') {
        Get-ChildItem -LiteralPath "$Root\logs" -Filter $pattern -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -Skip 15 | Remove-Item -Force -ErrorAction SilentlyContinue
    }
    $tier
}

function Use-RunFiles([bool]$on) {
    foreach ($k in $script:RunFiles.Keys) { if ($on) { Set-Item "env:$k" $script:RunFiles[$k] } else { Remove-Item "env:$k" -ErrorAction SilentlyContinue } }
}
function Start-AsapProcess($s, $tier) {
    Use-RunFiles $true
    # A diagnostics session runs the instrumented build (asap-diag.exe) instead.
    $run = if ($script:RunExe) { $script:RunExe } else { $Exe }
    Start-Process -FilePath $run -WorkingDirectory $Root -PassThru -ArgumentList @('run', '--console', $tier.Console, "`"$(Join-Path $s.GameDir $GameExeName)`"", '--execute')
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

# ---------- presets and profiles ----------
# The settings a preset or profile carries (not the game folder, window placement or advanced switches).
$ProfileKeys = @('Quality', 'Textures', 'Resolution', 'Console', 'Fps', 'VSync', 'Upscaler', 'UpscaleQuality', 'FrameGen', 'WorldDetail',
                 'RayTracing', 'AntiLag', 'Performance', 'Overlay', 'OverlayMode', 'Window', 'Ultrawide')
# ASAP presets. Each says what it changes before it is applied; none lowers anything without saying so.
# 'ASAP Custom' changes nothing: it marks the settings as the player's own.
$Presets = [ordered]@{
    'ASAP Quality' = @{
        Note = 'Fidelidad y estabilidad: calidad Alta, detalle del mundo completo, FSR en Calidad, 30 fps estables, sin Frame Generation.'
        Set = @{ Quality = 'High'; Textures = 'Original'; Console = 'Auto'; Fps = '30'; Upscaler = 'Auto'; UpscaleQuality = 'Quality'; FrameGen = 'Off'
                 WorldDetail = 'High'; RayTracing = 'Off'; AntiLag = 'Off'; Performance = 'Off' } }
    'ASAP Balanced' = @{
        Note = 'Recomendado para empezar. Calidad automática según la VRAM, detalle completo, FSR en Calidad, 30 fps, Anti-Lag 2.'
        Set = @{ Quality = 'Auto'; Console = 'Auto'; Fps = '30'; Upscaler = 'Auto'; UpscaleQuality = 'Quality'; FrameGen = 'Off'
                 WorldDetail = 'High'; RayTracing = 'Off'; AntiLag = 'On'; Performance = 'Off' } }
    'ASAP Performance' = @{
        Note = 'Prioriza FPS nativos: FSR en Equilibrado y detalle del mundo Equilibrado (menos detalle lejano, ~+10 % fps según JAXE). Baja la calidad a propósito, y lo dice.'
        Set = @{ Quality = 'Auto'; Console = 'Auto'; Fps = '30'; Upscaler = 'Auto'; UpscaleQuality = 'Balanced'; FrameGen = 'Off'
                 WorldDetail = 'Balanced'; RayTracing = 'Off'; AntiLag = 'On'; Performance = 'Off' } }
    'ASAP RDNA 2' = @{
        Note = 'Para RX 6000 (RDNA 2): FSR 3.1 (FSR 4 en RDNA 2 es el puerto INT8, más costoso), Calidad, detalle completo, Anti-Lag 2, 30 fps. Basado en las capacidades de RDNA 2; pendiente de validar con el benchmark en una RX 6800 XT.'
        Set = @{ Quality = 'Auto'; Textures = 'Auto'; Console = 'Series S'; Fps = '30'; Upscaler = 'FSR 3'; UpscaleQuality = 'Quality'; FrameGen = 'Off'
                 WorldDetail = 'High'; RayTracing = 'Off'; AntiLag = 'On'; Performance = 'Off' } }
    'ASAP Safe Mode' = @{
        Note = 'Recuperación: el escalador propio del juego (sin DLL de FidelityFX), sin Frame Generation, sin Anti-Lag, sin ultrawide, ventana, Series S, 30 fps. Para descartar problemas.'
        Set = @{ Quality = 'Auto'; Textures = '1024'; Console = 'Series S'; Fps = '30'; VSync = 'Off'; Upscaler = 'Off'; FrameGen = 'Off'; RayTracing = 'Off'
                 AntiLag = 'Off'; Ultrawide = 'Off'; Window = 'Windowed'; Performance = 'Off' } }
    'ASAP Custom' = @{
        Note = 'Tus propios ajustes: no cambia nada, sólo marca la configuración como personalizada.'
        Set = @{} }
}
function Get-UserProfiles {
    if (-not (Test-Path -LiteralPath $Profiles)) { return @() }
    @(Get-ChildItem -LiteralPath $Profiles -Filter '*.ini' | Sort-Object Name | ForEach-Object { $_.BaseName })
}
function Read-ProfileFile($path) {
    $p = @{}
    Get-Content -LiteralPath $path | Where-Object { $_ -match '^(\w+)=(.*)$' } |
        ForEach-Object { if ($Matches[1] -in $ProfileKeys) { $p[$Matches[1]] = $Matches[2] } }
    $p
}
function Save-ProfileFile($path, $s) {
    New-Item -ItemType Directory -Force (Split-Path -Parent $path) | Out-Null
    @("; ASAP profile ($AsapVersion)") + ($ProfileKeys | ForEach-Object { "$_=$($s[$_])" }) | Set-Content -LiteralPath $path -Encoding UTF8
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
# Frame statistics of a frame time CSV (asap.exe, one line per native frame), optionally only the frames
# between $fromS and $toS seconds. Same definitions as the overlay: 1% low = 1000 / mean of the slowest 1 %.
function Measure-Frames($csvPath, $fromS = 0, $toS = [double]::MaxValue) {
    $ms = New-Object Collections.Generic.List[double]; $gen = 0L
    $inv = [Globalization.CultureInfo]::InvariantCulture
    foreach ($line in [IO.File]::ReadLines($csvPath)) {
        $p = $line.Split(',')
        if ($p.Count -lt 3 -or $p[0] -eq 'time_ms') { continue }
        $t = [double]::Parse($p[0], $inv) / 1000
        if ($t -lt $fromS -or $t -gt $toS) { continue }
        $ms.Add([double]::Parse($p[1], $inv)); $gen += [long]$p[2]
    }
    if ($ms.Count -lt 2) { return $null }
    $total = 0.0; foreach ($v in $ms) { $total += $v }
    $sorted = $ms.ToArray(); [Array]::Sort($sorted); [Array]::Reverse($sorted)
    $low = { param($share) $n = [math]::Max(1, [math]::Ceiling($sorted.Length * $share)); $sum = 0.0; for ($i = 0; $i -lt $n; $i++) { $sum += $sorted[$i] }; 1000.0 / ($sum / $n) }
    $median = $sorted[[int]($sorted.Length / 2)]
    $sec = $total / 1000.0
    [ordered]@{
        frames = $ms.Count; seconds = [math]::Round($sec, 2)
        avg_fps = [math]::Round($ms.Count / $sec, 2); low1_fps = [math]::Round((& $low 0.01), 2); low01_fps = [math]::Round((& $low 0.001), 2)
        avg_ms = [math]::Round($total / $ms.Count, 3); p99_ms = [math]::Round($sorted[[int]($sorted.Length * 0.01)], 3); max_ms = [math]::Round($sorted[0], 3)
        spikes_2x_median = @($sorted | Where-Object { $_ -gt 2 * $median }).Count
        spikes_over_50ms = @($sorted | Where-Object { $_ -gt 50 }).Count
        generated_fps = [math]::Round($gen / $sec, 2); output_fps = [math]::Round(($ms.Count + $gen) / $sec, 2)
    }
}
# Averages and peaks of the telemetry log (asap.exe, one JSON line a second) in a time window.
function Measure-Telemetry($path, $fromS = 0, $toS = [double]::MaxValue) {
    $rows = @(Get-Content -LiteralPath $path | Where-Object { $_.Trim() } | ForEach-Object { try { $_ | ConvertFrom-Json } catch { } } |
        Where-Object { $_.t_s -ge $fromS -and $_.t_s -le $toS })
    if (-not $rows) { return $null }
    $avg = { param($name) $v = @($rows | ForEach-Object { $_.$name } | Where-Object { $null -ne $_ }); if ($v) { [math]::Round(($v | Measure-Object -Average).Average, 2) } else { $null } }
    $max = { param($name) $v = @($rows | ForEach-Object { $_.$name } | Where-Object { $null -ne $_ }); if ($v) { ($v | Measure-Object -Maximum).Maximum } else { $null } }
    [ordered]@{
        samples = $rows.Count
        cpu_pct_avg = (& $avg 'cpu_pct'); cpu_peak_core_pct_avg = (& $avg 'cpu_peak_core_pct'); gpu_busy_pct_avg = (& $avg 'gpu_busy_pct')
        gpu_idle_us_avg = (& $avg 'gpu_idle_us'); copy_back_us_avg = (& $avg 'copy_back_us')
        vram_used_bytes_max = (& $max 'vram_used_bytes'); vram_budget_bytes = (& $max 'vram_budget_bytes')
        process_commit_bytes_max = (& $max 'process_commit_bytes'); ram_used_bytes_max = (& $max 'ram_used_bytes')
        draws_per_frame_avg = (& $avg 'draws_per_frame'); dropped_draws_per_frame_avg = (& $avg 'dropped_draws_per_frame')
        cut_indirect_per_frame_avg = (& $avg 'cut_indirect_per_frame')
        seconds_compiling_pipelines = @($rows | Where-Object { $_.pipelines_compiling -gt 0 }).Count
        pipelines_compiling_max = (& $max 'pipelines_compiling')
        upscaler = ($rows[-1]).upscaler; render_size = ($rows[-1]).render_size -join 'x'; output_size = ($rows[-1]).output_size -join 'x'
        frame_generation = ($rows[-1]).frame_generation
    }
}
function Get-LogCounts($logPath) {
    $text = Read-Shared $logPath
    [ordered]@{
        warnings = ([regex]::Matches($text, '(?m)\bWARN\b')).Count
        errors = ([regex]::Matches($text, '(?m)\bERROR\b')).Count
        indirect_budget_lines = ([regex]::Matches($text, 'ran empty for want of')).Count
        device_removed = ([regex]::Matches($text, '(?i)device (removed|hung|reset)|DXGI_ERROR_DEVICE')).Count
    }
}
function Format-Bytes($b) { if ($null -eq $b) { 'N/A' } else { '{0:0.0} GB' -f ($b / 1GB) } }
# The last session's numbers, from its frame time CSV, telemetry and log.
function Get-SessionReport {
    $csv = Get-Newest 'frametimes-*.csv'; $tel = Get-Newest 'telemetry-*.jsonl'; $log = Get-Newest 'run-*.log'
    $out = New-Object Collections.Generic.List[string]
    if ($csv -and ($f = Measure-Frames $csv.FullName)) {
        $out.Add("Sesión: $($csv.Name)  ($([math]::Round($f.seconds / 60, 1)) min, $($f.frames) cuadros nativos)")
        $out.Add(('FPS renderizados: {0:0.0}   1% low: {1:0.0}   0.1% low: {2:0.0}' -f $f.avg_fps, $f.low1_fps, $f.low01_fps))
        $out.Add(('Frametime: medio {0:0.00} ms · p99 {1:0.0} ms · peor {2:0.0} ms · picos >2× mediana: {3} · >50 ms: {4}' -f $f.avg_ms, $f.p99_ms, $f.max_ms, $f.spikes_2x_median, $f.spikes_over_50ms))
        $out.Add(('FPS generados (Frame Gen): {0:0.0}   FPS presentados: {1:0.0}' -f $f.generated_fps, $f.output_fps))
    } else { $out.Add('No hay registro de frametimes todavía (se crea al jugar con "Registrar frametimes" activo).') }
    if ($tel -and ($m = Measure-Telemetry $tel.FullName)) {
        $out.Add(("CPU: {0}% (núcleo más cargado {1}%)   GPU ocupada: {2}%   VRAM máx: {3} de {4}" -f $m.cpu_pct_avg, $m.cpu_peak_core_pct_avg, $m.gpu_busy_pct_avg, (Format-Bytes $m.vram_used_bytes_max), (Format-Bytes $m.vram_budget_bytes)))
        $out.Add(("Draws/cuadro: {0}   descartadas: {1}   indirectas recortadas: {2}   segundos compilando pipelines: {3}" -f $m.draws_per_frame_avg, $m.dropped_draws_per_frame_avg, $m.cut_indirect_per_frame_avg, $m.seconds_compiling_pipelines))
    }
    if ($log) {
        $c = Get-LogCounts $log.FullName
        $out.Add("Log: $($log.Name)  avisos: $($c.warnings)  errores: $($c.errors)  avisos de presupuesto indirecto: $($c.indirect_budget_lines)  errores de dispositivo D3D12: $($c.device_removed)")
    }
    $out -join "`r`n"
}
function Get-SystemReport($hw, $s) {
    $ffx = (Get-FfxInventory | ForEach-Object { "$($_.Name) $($_.Version) [$($_.Signature)] sha256=$($_.Sha256.Substring(0, 16))" }) -join '; '
    if (-not $ffx) { $ffx = "ninguna DLL en $(Get-FfxDir)" } else { $ffx = "$(Get-FfxDir): $ffx" }
    $t = Get-Tier $hw $s
    $caps = if ($hw.Caps) { $hw.Caps | ConvertTo-Json -Compress } else { 'N/A (asap.exe hardware no respondió)' }
    @("ASAP $AsapVersion ($([IO.Path]::GetFileName($Exe)), launcher $Version)",
      "Windows: $($hw.Os)",
      "CPU: $($hw.Cpu), $($hw.Threads) hilos | RAM: $($hw.RamGB) GB",
      "GPU: $($hw.Gpu) ($($hw.Gen), $($hw.VramGB) GB), driver $($hw.Driver)",
      "D3D12: $caps",
      "FidelityFX: $ffx",
      "Perfil: $($s.Profile) | $($t.Summary)",
      '', (Get-SessionReport)) -join "`r`n"
}
# A report to share: system, settings, D3D12 capabilities, benchmarks, the last session and the log's warnings.
function New-TechReport($hw, $s) {
    $dir = "$Root\reports"; New-Item -ItemType Directory -Force $dir | Out-Null
    $file = Join-Path $dir "asap-report-$(Get-Date -Format 'yyyyMMdd-HHmmss').txt"
    $parts = New-Object Collections.Generic.List[string]
    $parts.Add("=== ASAP technical report ($(Get-Date -Format 'yyyy-MM-dd HH:mm')) ===")
    $parts.Add((Get-SystemReport $hw $s))
    $parts.Add(''); $parts.Add('=== Settings (asap.ini) ===')
    $s.GetEnumerator() | Where-Object Key -ne 'GameDir' | ForEach-Object { $parts.Add("$($_.Key)=$($_.Value)") }
    if (Test-Path -LiteralPath "$Root\benchmarks\results.csv") {
        $parts.Add(''); $parts.Add('=== Benchmarks (benchmarks\results.csv) ===')
        Get-Content -LiteralPath "$Root\benchmarks\results.csv" | ForEach-Object { $parts.Add($_) }
    }
    $log = Get-Newest 'run-*.log'
    if ($log) {
        # Diagnostics sessions (asap-diag.exe): the card's time by list and by pipeline, slow lists and their
        # slowest commands, device-removed data, dropped draws by reason, the CPU / memory profile.
        $diagLines = @((Read-Shared $log.FullName) -split "`r?`n" | Where-Object { $_ -match "the card's time by|slow host list|slow list command|DRED|device removed|dropped by reason|PHASE2|memory in blocks|indirect records a frame ran empty" } | Select-Object -Last 400)
        if ($diagLines) {
            $parts.Add(''); $parts.Add("=== GPU time and diagnostics of $($log.Name) (last 400 lines) ===")
            $diagLines | ForEach-Object { $parts.Add($_) }
        }
        $parts.Add(''); $parts.Add("=== Warnings and errors of $($log.Name) (first 200) ===")
        (Read-Shared $log.FullName) -split "`r?`n" | Where-Object { $_ -match '\b(WARN|ERROR)\b' } | Select-Object -First 200 | ForEach-Object { $parts.Add($_) }
    }
    $parts | Set-Content -LiteralPath $file -Encoding UTF8
    $file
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
# Files the run needs, checked before Play (said, never silently skipped).
function Get-FileProblems {
    $p = @()
    if (-not (Test-Path -LiteralPath $Exe)) { $p += 'Falta asap.exe (algunos antivirus lo ponen en cuarentena).' }
    if (-not (Test-Path -LiteralPath "$Root\D3D12\D3D12Core.dll")) { $p += 'Falta D3D12\D3D12Core.dll (runtime Agility): en Windows 10 no se dibuja nada sin él.' }
    if (-not (Test-Path -LiteralPath (Join-Path (Get-FfxDir) $FfxUpscaler))) { $p += 'Sin FidelityFX: FSR y Frame Generation de PC no van a cargar (el escalador propio del juego sí). Importalo en FSR y Frame Gen → Dependencias.' }
    $p
}
# Pipeline cache state for the Shaders page.
function Get-ShaderCacheText {
    $dir = "$Root\cache"
    if (-not (Test-Path -LiteralPath $dir)) { return 'Caché de shaders: todavía no existe (se crea en la primera sesión).' }
    $bytes = (Get-ChildItem -LiteralPath $dir -Recurse -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
    $book = Get-ChildItem -LiteralPath $dir -Recurse -Filter 'known-pipelines.bin' -ErrorAction SilentlyContinue | Select-Object -First 1
    $bad = Get-ChildItem -LiteralPath $dir -Recurse -Filter 'warm-bad.txt' -ErrorAction SilentlyContinue | Select-Object -First 1
    $badN = if ($bad) { @(Get-Content -LiteralPath $bad.FullName | Where-Object { $_ -and $_ -notmatch '^\s*#' }).Count } else { 0 }
    $last = Get-Newest 'prep-*-warm-out.txt'
    $lastLine = if ($last) { (Read-Shared $last.FullName) -split "`r?`n" | Where-Object { $_ -match 'made in|to make' } | Select-Object -Last 1 } else { $null }
    $txt = "Caché: $([math]::Round($bytes / 1MB)) MB en cache\."
    if ($book) { $txt += " Libro de pipelines: $([math]::Round($book.Length / 1KB)) KB (actualizado $($book.LastWriteTime.ToString('g')))." }
    $txt += " Pipelines en cuarentena (warm-bad.txt): $badN."
    if ($lastLine) { $txt += "`r`nÚltima precompilación: $($lastLine.Trim())" }
    $txt + "`r`nLa caché se invalida sola cuando cambia el driver o el traductor de ASAP (huella en el libro de pipelines)."
}
# What FidelityFX this PC can run, said plainly (the runtime checks again and logs what it picked).
function Get-FfxText($hw) {
    $dlls = @(Get-FfxInventory)
    $have = if ($dlls) { "DLL de FidelityFX: $($dlls.Count) en $(Get-FfxDir)." } else { 'Sin DLL de FidelityFX: FSR y Frame Generation de PC no cargan (importalas abajo).' }
    $rows = @(
        "FSR 2: no implementado en ASAP (la integración usa los proveedores FSR 3.1 y 4.1.2 del SDK).",
        "FSR 3.1: cualquier GPU D3D12 con las DLL del SDK.",
        $(if ($hw.Gen -eq 'RDNA4') { 'FSR 4 (4.1.2): nativo en RX 9000.' } elseif ($hw.Gen -in 'RDNA2', 'RDNA3') { "FSR 4 (4.1.2): en $($hw.Gen) sólo si el driver lo ofrece (puerto INT8, más costoso); si no, corre FSR 3.1 y el overlay lo muestra." } else { 'FSR 4: no disponible en esta GPU.' }),
        'Modos: Calidad, Equilibrado, Rendimiento. Native AA y Ultra Rendimiento no están implementados.',
        'Frame Generation 3 (analítica): necesita el FSR de PC (usa su profundidad y vectores de movimiento).',
        $(if ($hw.Gen -eq 'RDNA4') { 'Frame Generation 4 (ML): disponible en RX 9000.' } else { "Frame Generation 4 (ML): no disponible en $($hw.Gen) (el driver sólo la ofrece en RX 9000); se usa FG 3." })
    )
    ($rows -join "`r`n") + "`r`n" + $have
}

# ---------- FidelityFX dependencies ----------
# The PC FidelityFX DLLs (AMD FidelityFX SDK, MIT) are not in the package. ASAP keeps them in a store of
# its own that every ASAP version finds (%LOCALAPPDATA%\ASAP\fidelityfx); a fidelityfx\ folder beside
# asap.exe that holds them still wins (JAXE's layout). A DLL is imported only when Windows reports a valid
# Authenticode signature by Advanced Micro Devices: whatever folder or ZIP it comes from, it is AMD's file.
$FfxStore = Join-Path $env:LOCALAPPDATA 'ASAP\fidelityfx'
$FfxUpscaler = 'amd_fidelityfx_upscaler_dx12.dll'
$FfxFrameGen = 'amd_fidelityfx_framegeneration_dx12.dll'
$FfxSdkPage = 'https://github.com/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK/releases'
# Where the run takes them from: beside asap.exe if there, else the shared store.
function Get-FfxDir {
    $local = Join-Path $Root 'fidelityfx'
    if (Test-Path -LiteralPath (Join-Path $local $FfxUpscaler)) { return $local }
    if (Test-Path -LiteralPath (Join-Path $FfxStore $FfxUpscaler)) { return $FfxStore }
    $local
}
# Name, version, signature state and SHA-256 of one DLL.
function Test-FfxDll($path) {
    $item = Get-Item -LiteralPath $path
    $sig = try { Get-AuthenticodeSignature -LiteralPath $path } catch { $null }
    $signer = if ($sig -and $sig.SignerCertificate) { $sig.SignerCertificate.Subject } else { '' }
    $amd = $sig -and $sig.Status -eq 'Valid' -and $signer -match 'Advanced Micro Devices'
    [pscustomobject]@{
        Name = $item.Name; Path = $item.FullName
        Version = $(if ($item.VersionInfo.FileVersion) { $item.VersionInfo.FileVersion.Trim() } else { '?' })
        Signature = $(if ($amd) { 'firmada por AMD' } elseif ($sig) { "firma: $($sig.Status)" } else { 'sin firma' })
        Trusted = [bool]$amd
        Sha256 = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
    }
}
function Get-FfxInventory {
    $dir = Get-FfxDir
    if (-not (Test-Path -LiteralPath $dir)) { return @() }
    @(Get-ChildItem -LiteralPath $dir -Filter 'amd_fidelityfx_*.dll' -ErrorAction SilentlyContinue | ForEach-Object { Test-FfxDll $_.FullName })
}
# Copies the AMD-signed FidelityFX DX12 DLLs found under $from into the store. Returns what was done.
function Import-FfxFrom($from) {
    $found = @(Get-ChildItem -LiteralPath $from -Recurse -Filter 'amd_fidelityfx_*_dx12.dll' -ErrorAction SilentlyContinue)
    if (-not $found) { return "No hay DLL de FidelityFX para DX12 (amd_fidelityfx_*_dx12.dll) en $from." }
    New-Item -ItemType Directory -Force $FfxStore | Out-Null
    $done = New-Object Collections.Generic.List[string]
    # The newest file version of each name, among the signed ones.
    foreach ($group in ($found | Group-Object Name)) {
        $checked = @($group.Group | ForEach-Object { Test-FfxDll $_.FullName })
        $ok = @($checked | Where-Object Trusted)
        if (-not $ok) { $done.Add("RECHAZADA $($group.Name): $($checked[0].Signature) (sólo se aceptan DLL firmadas por AMD)"); continue }
        $best = $ok | Sort-Object { try { [version]($_.Version -replace '[^0-9.].*$', '') } catch { [version]'0.0' } } -Descending | Select-Object -First 1
        Copy-Item -LiteralPath $best.Path -Destination (Join-Path $FfxStore $best.Name) -Force
        $done.Add("importada $($best.Name) $($best.Version) (firmada por AMD)")
    }
    $done -join "`r`n"
}
function Import-FfxZip($zip) {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) "asap-ffx-$PID-$(Get-Random)"
    try { Expand-Archive -LiteralPath $zip -DestinationPath $tmp -Force; Import-FfxFrom $tmp }
    finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}
# fidelityfx\ folders of other ASAP / JAXE releases beside this one (unpacked next to each other).
function Find-FfxInstalls {
    @(Get-ChildItem -LiteralPath (Split-Path $Root) -Directory -ErrorAction SilentlyContinue | Where-Object { $_.FullName -ne $Root } |
        ForEach-Object { Join-Path $_.FullName 'fidelityfx' } | Where-Object { Test-Path -LiteralPath (Join-Path $_ $FfxUpscaler) })
}
function Get-FfxStatusText($hw) {
    $inv = @(Get-FfxInventory)
    $lines = New-Object Collections.Generic.List[string]
    $lines.Add("Carpeta en uso: $(Get-FfxDir)$(if ((Get-FfxDir) -eq $FfxStore) { '  (almacén compartido de ASAP)' })")
    foreach ($need in $FfxUpscaler, $FfxFrameGen) {
        $d = $inv | Where-Object Name -eq $need
        $what = if ($need -eq $FfxUpscaler) { 'FSR (escalador)' } else { 'Frame Generation' }
        $lines.Add($(if ($d) { "OK  $what`: $($d.Name) $($d.Version), $($d.Signature)$(if (-not $d.Trusted) { ' ← no verificada' })" } else { "FALTA  $what`: $need" }))
    }
    $lines.Add($(switch ($hw.Gen) {
        'RDNA2' { 'RDNA 2: corre FSR 3.1 y Frame Generation 3 de estas DLL. FSR 4 sólo si el driver lo ofrece (el runtime vuelve a FSR 3.1 y lo dice); Frame Generation 4 no.' }
        'RDNA3' { 'RDNA 3: FSR 3.1 y Frame Generation 3; FSR 4 sólo si el driver lo ofrece; Frame Generation 4 no.' }
        'RDNA4' { 'RDNA 4: FSR 4 y Frame Generation 4 (del driver), y FSR 3.1.' }
        default { 'GPU no reconocida: FSR 3.1 si el driver lo admite.' }
    }))
    $lines -join "`r`n"
}

# ---------- benchmark ----------
# A benchmark is a normal run with the frame time and telemetry logs on; when the game is closed the window
# from <warm-up> to <warm-up + duration> seconds after the first frame is measured and saved in benchmarks\.
# Cold or warm cache is decided from the shader preparation's own output (pipelines it had to make).
function Complete-Benchmark($b) {
    $csv = $script:RunFiles.JAXE_FRAMETIME_LOG; $tel = $script:RunFiles.JAXE_TELEMETRY_LOG
    if (-not $csv -or -not (Test-Path -LiteralPath $csv)) { Show-Msg 'El benchmark no tiene registro de frametimes (¿se cerró el juego antes del primer cuadro?).' 'OK' 'Warning' | Out-Null; return }
    $from = [double]$b.Warmup; $to = $from + [double]$b.Duration
    $frames = Measure-Frames $csv $from $to
    if (-not $frames) { Show-Msg "Muy pocos cuadros entre los segundos $from y $to. Jugá al menos $to s antes de cerrar." 'OK' 'Warning' | Out-Null; return }
    $short = $frames.seconds -lt ($b.Duration * 0.9)
    $result = [ordered]@{
        asap = $AsapVersion; date = (Get-Date -Format 's'); label = $b.Label
        cache = $b.Cache; pipelines_made_before_start = $b.Made
        settings = [ordered]@{ preset = $b.Settings.Profile; console = $b.Tier.Console; upscaler = $b.Tier.Upscaler; upscale_quality = $b.Settings.UpscaleQuality
                               frame_generation = $b.Tier.FrameGen; fps_limit = $b.Tier.Fps; quality = $b.Tier.Quality; world_detail = $b.Settings.WorldDetail }
        window_s = @($from, $to); window_shorter_than_asked = $short
        frames = $frames
        telemetry = $(if ($tel -and (Test-Path -LiteralPath $tel)) { Measure-Telemetry $tel $from $to } else { $null })
        log = $(if (Test-Path -LiteralPath $script:RunFiles.JAXE_LOG_FILE) { Get-LogCounts $script:RunFiles.JAXE_LOG_FILE } else { $null })
        gpu = $hw.Gpu; driver = $hw.Driver; cpu = $hw.Cpu; ram_gb = $hw.RamGB
    }
    $dir = "$Root\benchmarks"; New-Item -ItemType Directory -Force $dir | Out-Null
    $name = "bench-$($script:RunStamp)"
    $result | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath "$dir\$name.json" -Encoding UTF8
    $csvOut = "$dir\results.csv"
    $row = [pscustomobject][ordered]@{
        date = $result.date; label = $b.Label; cache = $b.Cache; preset = $b.Settings.Profile; upscaler = $b.Tier.Upscaler; quality_mode = $b.Settings.UpscaleQuality
        frame_generation = $b.Tier.FrameGen; fps_limit = $b.Tier.Fps; seconds = $frames.seconds; render_fps = $frames.avg_fps; low1 = $frames.low1_fps; low01 = $frames.low01_fps
        avg_ms = $frames.avg_ms; p99_ms = $frames.p99_ms; max_ms = $frames.max_ms; spikes_50ms = $frames.spikes_over_50ms; generated_fps = $frames.generated_fps; presented_fps = $frames.output_fps
        cpu_pct = $result.telemetry.cpu_pct_avg; cpu_peak_core = $result.telemetry.cpu_peak_core_pct_avg; gpu_busy = $result.telemetry.gpu_busy_pct_avg
        vram_max_gb = $(if ($result.telemetry.vram_used_bytes_max) { [math]::Round($result.telemetry.vram_used_bytes_max / 1GB, 2) } else { $null })
        dropped_draws = $result.telemetry.dropped_draws_per_frame_avg; cut_indirect = $result.telemetry.cut_indirect_per_frame_avg
        compiling_s = $result.telemetry.seconds_compiling_pipelines; file = "$name.json"
    }
    $row | Export-Csv -LiteralPath $csvOut -Append -NoTypeInformation -Encoding UTF8
    $script:LastBench = "$dir\$name.json"
    $msg = "Benchmark '$($b.Label)' ($($b.Cache), $($b.Tier.FrameGen -replace '^Off$', 'sin FG'))`n`n" +
           ("FPS renderizados: {0:0.0}   1% low: {1:0.0}   0.1% low: {2:0.0}`nFrametime medio {3:0.00} ms, p99 {4:0.0} ms, peor {5:0.0} ms`nFPS generados: {6:0.0}   presentados: {7:0.0}" -f $frames.avg_fps, $frames.low1_fps, $frames.low01_fps, $frames.avg_ms, $frames.p99_ms, $frames.max_ms, $frames.generated_fps, $frames.output_fps)
    if ($short) { $msg += "`n`nAtención: se midieron $($frames.seconds) s de $($b.Duration) pedidos (el juego se cerró antes)." }
    $msg += "`n`nGuardado en benchmarks\$name.json y benchmarks\results.csv."
    Show-Msg $msg | Out-Null
    if ($script:benchList) { Fill-Benchmarks }
}

# ---------- loading screen ----------
# Real stages, in order: what the launcher does (its own work, the shader preparation's output) and what
# asap.exe reports in JAXE_STATUS_FILE (1 preparing, 2 loaded, 3 GPU ready, 4 running, 5 first frame).
# No percentages are made up: a stage is pending, running, done or skipped. It closes at the first frame.
$LoadStages = @('Inicializando ASAP', 'Detectando hardware', 'Cargando caché de shaders', 'Preparando pipelines',
                'Cargando recursos', 'Iniciando runtime', 'Inicializando D3D12', 'Primer cuadro')
function Set-Stage($index, $state, $detail = $null) {
    $L = $script:Ld
    $L.States[$index] = $state
    if ($null -ne $detail) { $L.Details[$index] = $detail }
}
function Step-Loading {
    $L = $script:Ld
    if ($L.Steps.Count -gt 0) {
        $st = $L.Steps[0]; $L.Steps.RemoveAt(0)
        Set-Stage $st.Stage 'run' 'Saltea lo que ya está hecho.'
        $L.Current = $st.Stage; $L.Kind = 'prep'
        $L.Out = "$Root\logs\prep-$($L.Stamp)-$($st.Args[0])-out.txt"; $L.Err = "$Root\logs\prep-$($L.Stamp)-$($st.Args[0])-err.txt"
        Use-RunFiles $false
        $L.Proc = Start-Process -FilePath $Exe -WorkingDirectory $Root -ArgumentList $st.Args -NoNewWindow -PassThru `
            -RedirectStandardOutput $L.Out -RedirectStandardError $L.Err
    } else {
        Set-Stage 4 'run' ''; $L.Current = 4; $L.Kind = 'game'
        $L.Proc = Start-AsapProcess $L.Settings $L.Tier
        $script:GameProc = $L.Proc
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
        $i = $L.Current
        $lines = @((Read-Shared $L.Out) -split "`r?`n" | Where-Object { $_ })
        $prog = $lines | Where-Object { $_ -match '^\d+ of \d+, \d+ s$' } | Select-Object -Last 1
        $plan = $lines | Where-Object { $_ -match '; \d+ to make, \d+ processes$' } | Select-Object -Last 1
        if ($plan -and $plan -match '; (\d+) to make, (\d+) processes$') { $L.Made = [int]$Matches[1] }
        if ($prog -and $prog -match '^(\d+) of (\d+), (\d+) s$') { $L.Details[$i] = "$($Matches[1]) de $($Matches[2]) pipelines · $($Matches[3]) s" }
        elseif ($plan -and $plan -match '; (\d+) to make, (\d+) processes$') { $L.Details[$i] = "$($Matches[1]) por compilar con $($Matches[2]) procesos" }
        elseif ($lines) { $last = $lines[-1] -replace '\s+', ' '; $L.Details[$i] = $last.Substring(0, [math]::Min(80, $last.Length)) }
        if ($p.HasExited) {
            # A failed step is said, and the game still starts: it compiles what is missing as it goes.
            if ($p.ExitCode -ne 0) { Set-Stage $i 'fail' "Terminó con código $($p.ExitCode) (logs\$([IO.Path]::GetFileName($L.Err))); el juego compila lo que falte." }
            else { Set-Stage $i 'done' }
            Step-Loading
        }
    } elseif ($L.Kind -eq 'game') {
        $line = (Read-Shared $script:RunFiles.JAXE_STATUS_FILE).Trim()
        if ($line -match '^(\d)/(\d) ([^:]+)(?:: (.*))?$') {
            $n = [int]$Matches[1]
            # Runtime stage -> screen stage: 1 preparing and 2 loaded = resources, 4 running = runtime,
            # 3 GPU ready = D3D12 (with the adapter), 5 = first frame.
            $at = switch ($n) { 1 { 4 } 2 { 5 } 4 { 6 } 3 { 7 } default { 8 } }
            for ($k = 4; $k -lt [math]::Min($at, 8); $k++) { if ($L.States[$k] -ne 'done') { Set-Stage $k 'done' } }
            if ($n -eq 3 -and $Matches[4]) { $L.Details[6] = $Matches[4] }
            if ($at -lt 8) { Set-Stage $at 'run'; $L.Current = $at }
            if ($n -ge 5) { Close-Loading $false; return }
        }
        if ($p.HasExited) {
            Close-Loading $true
            $script:GameProc = $null
            Show-CrashDialog $p.ExitCode $true
            return
        }
    }
    $script:LdForm.Invalidate()
}
function Paint-Loading($g, $w, $h) {
    $L = $script:Ld
    $g.SmoothingMode = 'AntiAlias'; $g.TextRenderingHint = 'ClearTypeGridFit'
    # A thin warm stripe along the top: orange into dusk pink (Miami at sunset), the only gradient used.
    $stripe = New-Object Drawing.Drawing2D.LinearGradientBrush((New-Object Drawing.Point(0, 0)), (New-Object Drawing.Point($w, 0)), $Accent, $Dusk)
    $g.FillRectangle($stripe, 0, 0, $w, 3)
    Draw-Logo $g 40 34 1.0
    $g.DrawString('Made in Argentina', (New-Object Drawing.Font('Segoe UI', 9.5)), (New-Object Drawing.SolidBrush $Muted), 44, 100)
    $y = 140
    $fontName = New-Object Drawing.Font('Segoe UI', 9.75); $fontDetail = New-Object Drawing.Font('Segoe UI', 8.5)
    for ($i = 0; $i -lt $LoadStages.Count; $i++) {
        $state = $L.States[$i]
        $color = switch ($state) { 'done' { $Muted } 'run' { $Cream } 'fail' { $WarnColor } 'skip' { $Faint } default { $Faint } }
        $mark = New-Object Drawing.SolidBrush $(switch ($state) { 'done' { $Accent } 'run' { $Accent } 'fail' { $WarnColor } default { $RuleColor } })
        if ($state -eq 'run') {
            # The running stage's dot breathes (activity, not progress).
            $a = [int](140 + 115 * [math]::Abs([math]::Sin($L.Tick / 6.0)))
            $mark = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb($a, $Accent))
        }
        $g.FillEllipse($mark, 42, $y + 6, 8, 8)
        $label = $LoadStages[$i] + $(if ($state -eq 'skip') { '  (omitido)' } else { '' })
        $g.DrawString($label, $fontName, (New-Object Drawing.SolidBrush $color), 60, $y)
        if ($L.Details[$i] -and $state -ne 'pending') {
            $g.DrawString($L.Details[$i], $fontDetail, (New-Object Drawing.SolidBrush $Muted), 250, $y + 2)
        }
        $y += 24
    }
    $g.DrawString("v$AsapVersion", (New-Object Drawing.Font('Segoe UI', 8)), (New-Object Drawing.SolidBrush $Faint), $w - 180, $h - 22)
}
function Show-Loading($s, $hw, $tier, [switch]$DryRun) {
    $steps = New-Object Collections.Generic.List[object]
    $jobs = [math]::Max(2, [int]($hw.Threads * 2 / 3))
    # (Without a game folder there is nothing to prepare: Test-Ready asks for one before a run, and the UI test
    # builds this screen without one.)
    if ($s.Precompile -ne 'Off' -and $s.GameDir) {
        $steps.Add(@{ Stage = 2; Args = @('shaders', "`"$($s.GameDir)\shaders.rpf`"", "`"$(Join-Path $s.GameDir $GameExeName)`"") })
        $steps.Add(@{ Stage = 3; Args = @('warm', '--jobs', "$jobs") })
    }
    $states = @('pending') * $LoadStages.Count; $details = @('') * $LoadStages.Count
    $script:Ld = @{ Kind = ''; Proc = $null; Out = ''; Err = ''; Tick = 0; Current = 0; Made = -1
                    States = $states; Details = $details; Steps = $steps; Settings = $s; Tier = $tier; Stamp = (Get-Date -Format 'yyyyMMdd-HHmmss') }
    Set-Stage 0 'done' "$($tier.Summary)"
    Set-Stage 1 'done' "$($hw.Gpu) · $($hw.Gen)"
    if ($s.Precompile -eq 'Off' -or -not $s.GameDir) { Set-Stage 2 'skip'; Set-Stage 3 'skip' }
    $sp = New-Object Windows.Forms.Form -Property @{ FormBorderStyle = 'None'; StartPosition = 'CenterScreen'; Size = '620,380'; BackColor = $Bg; ShowInTaskbar = $true; Text = 'ASAP' }
    if ($AsapIcon) { $sp.Icon = $AsapIcon }
    $sp.GetType().GetProperty('DoubleBuffered', [Reflection.BindingFlags]'Instance, NonPublic').SetValue($sp, $true, $null)
    $sp.Add_Paint({ param($o, $e) Paint-Loading $e.Graphics $o.ClientSize.Width $o.ClientSize.Height })
    $sp.Add_MouseDown({ if ($_.Button -eq 'Left') { [void][asapLauncher.Ui]::ReleaseCapture(); [void][asapLauncher.Ui]::SendMessage($script:LdForm.Handle, 0xA1, 2, 0) } })
    $cancel = New-Object Windows.Forms.Label -Property @{ Text = 'Cancelar'; ForeColor = $Muted; AutoSize = $true; Location = '40,348'; Cursor = [Windows.Forms.Cursors]::Hand }
    $cancel.Add_Click({
        $p = $script:Ld.Proc
        if ($p -and -not $p.HasExited) { try { $p.Kill() } catch { } }
        $script:GameProc = $null; $script:Bench = $null
        Close-Loading $true
    })
    $sp.Controls.Add($cancel)
    $script:LdTimer = New-Object Windows.Forms.Timer -Property @{ Interval = 100 }
    $script:LdTimer.Add_Tick({ Update-Loading })
    if (-not $DryRun) { $sp.Add_Shown({ Step-Loading; $script:LdTimer.Start() }) }
    $sp.Add_FormClosed({ $script:LdTimer.Stop(); $script:LdTimer.Dispose(); if ($script:Bench) { $script:Bench.Made = $script:Ld.Made } })
    $script:LdForm = $sp
    # The main window is a modal dialog: hiding it would end it, so it is minimized while the game starts.
    if ($DryRun) { return $sp }
    $f.WindowState = 'Minimized'
    $sp.Show()
}
# The game ended with an error (or before its first frame): what happened, the log's last errors, and a way out.
function Show-CrashDialog($code, $early, [switch]$DryRun) {
    $log = $script:RunFiles.JAXE_LOG_FILE
    $tail = if ($log -and (Test-Path -LiteralPath $log)) {
        @((Read-Shared $log) -split "`r?`n" | Where-Object { $_ -match '\b(WARN|ERROR)\b|panic|error' } | Select-Object -Last 40) -join "`r`n"
    } else { '(sin log)' }
    $crash = "$Root\logs\crash-$($script:RunStamp).txt"
    if (-not $DryRun) { @("ASAP $AsapVersion - el juego terminó con código $code$(if ($early) { ' antes del primer cuadro' })", "Log: $log", '', $tail) | Set-Content -LiteralPath $crash -Encoding UTF8 }
    $d = New-Object Windows.Forms.Form -Property @{ Text = 'ASAP - error'; Size = '760,520'; StartPosition = 'CenterScreen'; BackColor = $Bg; ForeColor = $Cream; Font = $UiFont; FormBorderStyle = 'FixedDialog'; MaximizeBox = $false }
    $head = New-Object Windows.Forms.Label -Property @{ Text = "El juego se cerró$(if ($early) { ' durante el inicio' }) (código $code).`r`nAbajo, los últimos avisos y errores del log. Guardado en logs\$([IO.Path]::GetFileName($crash))."; Location = '16,12'; Size = '720,44'; ForeColor = $Cream }
    $box = New-Object Windows.Forms.TextBox -Property @{ Multiline = $true; ReadOnly = $true; ScrollBars = 'Both'; WordWrap = $false; Location = '16,60'; Size = '712,340'; BackColor = $Card; ForeColor = $Cream; Font = New-Object Drawing.Font('Consolas', 8.5); Text = $tail }
    $d.Controls.AddRange(@($head, $box))
    $x = 16
    foreach ($b in @(@('Abrir log', { if ($log -and (Test-Path -LiteralPath $log)) { Start-Process notepad.exe -ArgumentList "`"$log`"" } }),
                     @('Generar informe técnico', { $r = New-TechReport $hw $s; Show-Msg "Informe: $r" | Out-Null; Start-Process explorer.exe -ArgumentList "/select,`"$r`"" }),
                     @('Iniciar en modo seguro', { $d.Close(); Start-SafeMode }),
                     @('Cerrar', { $d.Close() }))) {
        $bt = New-Object Windows.Forms.Button -Property @{ Text = $b[0]; Location = "$x,416"; Size = '170,34'; FlatStyle = 'Flat'; BackColor = $Card; ForeColor = $Cream }
        $bt.FlatAppearance.BorderColor = $RuleColor; $bt.Add_Click($b[1]); $d.Controls.Add($bt); $x += 178
    }
    if ($DryRun) { return $d }
    [void]$d.ShowDialog()
}

# ---------- self test ----------
# `asap.ps1 -SelfTest`: runs the launcher's logic without its window (CI on Windows): every preset through
# Get-Tier on an RDNA 2 PC, the frame rate and frame generation rules, and the frame time / telemetry
# analysis on known data. Exits 1 on the first wrong answer.
function Invoke-SelfTest {
    $fails = New-Object Collections.Generic.List[string]
    function Check($what, $ok) { if (-not $ok) { $fails.Add($what) } else { "ok   $what" } }
    $rdna2 = [pscustomobject]@{ Gpu = 'AMD Radeon RX 6800 XT'; Gen = 'RDNA2'; VramGB = 16; RamGB = 32; Threads = 24; Cpu = 'AMD Ryzen 9 7900X'; Driver = 'test'; Os = 'test'; Caps = $null; Warning = '' }
    foreach ($name in $Presets.Keys) {
        $t = [ordered]@{}; foreach ($k in $Defaults.Keys) { $t[$k] = $Defaults[$k] }
        foreach ($k in $Presets[$name].Set.Keys) { $t[$k] = $Presets[$name].Set[$k] }
        $tier = Get-Tier $rdna2 $t $true
        Check "$name -> frame interval set" ($tier.Env.Contains('JAXE_FRAME_INTERVAL_MS'))
        Check "$name -> LOD scale set" ($tier.Env.Contains('JAXE_LOD_SCALE'))
        if ($t.Upscaler -eq 'Off') { Check "$name -> no PC FSR, no frame generation" ($tier.Env.JAXE_FSR_PC -eq 0 -and $tier.Env.JAXE_FIDELITYFX_FRAMEGEN -eq 0) }
    }
    $t = [ordered]@{}; foreach ($k in $Defaults.Keys) { $t[$k] = $Defaults[$k] }
    $tier = Get-Tier $rdna2 $t $true
    Check 'defaults keep full world detail' ($tier.Env.JAXE_LOD_SCALE -eq '1.0')
    Check 'defaults keep the title''s texture sizes on a 16 GB card' ($tier.Env.JAXE_TEXTURE_MAX -eq 'full')
    $small = [pscustomobject]@{ Gpu = 'AMD Radeon RX 6600'; Gen = 'RDNA2'; VramGB = 8; RamGB = 16; Threads = 12; Cpu = 'x'; Driver = 'x'; Os = 'x'; Caps = $null; Warning = '' }
    Check '8 GB card keeps a texture cap' ((Get-Tier $small $t $true).Env.JAXE_TEXTURE_MAX -eq 512)
    Check 'defaults keep FSR at Quality' ($tier.Env.JAXE_FSR_4K -eq 'quality')
    Check 'Auto upscaler on RDNA 2 is FSR 3.1' ($tier.Env.JAXE_FSR_VERSION -eq 3)
    Check '30 fps is a 33.333 ms interval' ($tier.Env.JAXE_FRAME_INTERVAL_MS -eq '33.333')
    $t.Fps = '60'; Check '60 fps is 16.667 ms (JAXE Uncapped)' ((Get-Tier $rdna2 $t $true).Env.JAXE_FRAME_INTERVAL_MS -eq '16.667')
    $t.Fps = 'Uncapped'; Check 'Uncapped is no wait (0)' ((Get-Tier $rdna2 $t $true).Env.JAXE_FRAME_INTERVAL_MS -eq '0')
    $t.Fps = '30'; $t.FrameGen = 'FSR 4 FG'; $x = Get-Tier $rdna2 $t $true
    Check 'FG 4 on RDNA 2 is FG 3, said' ($x.Env.JAXE_FIDELITYFX_FRAMEGEN -eq 1 -and $x.FgNote)
    $t.FrameGen = 'FSR 3 FG'; $t.AntiLag = 'On'; $x = Get-Tier $rdna2 $t $true
    Check 'Anti-Lag 2 off with frame generation' (-not $x.Env.Contains('JAXE_ANTILAG2'))
    $t.FrameGen = 'FSR 3 FG'; $t.Upscaler = 'Off'; Check 'no FG without the PC upscaler' ((Get-Tier $rdna2 $t $true).Env.JAXE_FIDELITYFX_FRAMEGEN -eq 0)
    $t.Upscaler = 'Auto'; $t.IndirectBudget = '27'; Check 'indirect budget setting reaches the runtime' ((Get-Tier $rdna2 $t $true).Env.JAXE_INDIRECT_BUDGET_LOG2 -eq '27')
    $t.Extra = 'ASAP_PANEL_POS=bottom-left; JAXE_FOO=1'; $x = Get-Tier $rdna2 $t $true
    Check 'advanced ASAP_ switches map to JAXE_' ($x.Env.JAXE_PANEL_POS -eq 'bottom-left' -and $x.Env.JAXE_FOO -eq '1')
    # Analysis on known data: 98 frames of 10 ms and 2 of 50 ms, one generated frame each.
    $tmp = Join-Path ([IO.Path]::GetTempPath()) "asap-selftest-$PID"
    New-Item -ItemType Directory -Force $tmp | Out-Null
    $lines = @('time_ms,frame_ms,generated'); $time = 0.0
    for ($i = 0; $i -lt 100; $i++) { $ms = if ($i -in 40, 80) { 50.0 } else { 10.0 }; $time += $ms; $lines += [string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0:0.000},{1:0.000},1', $time, $ms) }
    $lines | Set-Content -LiteralPath "$tmp\f.csv" -Encoding ASCII
    $m = Measure-Frames "$tmp\f.csv"
    Check 'frames counted' ($m.frames -eq 100)
    Check 'average fps' ([math]::Abs($m.avg_fps - 100 / 1.08) -lt 0.05)
    Check '1% low is the slowest frame' ([math]::Abs($m.low1_fps - 20) -lt 0.01)
    Check 'generated counted apart' ([math]::Abs($m.output_fps - 2 * $m.avg_fps) -lt 0.05)
    Check 'spikes over 50 ms' ($m.spikes_over_50ms -eq 0 -and $m.spikes_2x_median -eq 2)
    Check 'window cuts frames' ((Measure-Frames "$tmp\f.csv" 0 0.5).frames -lt 100)
    @('{"t_s":0.0,"cpu_pct":20.0,"cpu_peak_core_pct":90.0,"gpu_busy_pct":50,"vram_used_bytes":1000,"pipelines_compiling":2,"render_size":[1280,720],"output_size":[1920,1080],"upscaler":3,"frame_generation":0}',
      '{"t_s":1.0,"cpu_pct":30.0,"cpu_peak_core_pct":100.0,"gpu_busy_pct":70,"vram_used_bytes":3000,"pipelines_compiling":0,"render_size":[1280,720],"output_size":[1920,1080],"upscaler":3,"frame_generation":0}') |
        Set-Content -LiteralPath "$tmp\t.jsonl" -Encoding ASCII
    $tm = Measure-Telemetry "$tmp\t.jsonl"
    Check 'telemetry averages' ($tm.cpu_pct_avg -eq 25 -and $tm.cpu_peak_core_pct_avg -eq 95 -and $tm.gpu_busy_pct_avg -eq 60)
    Check 'telemetry peaks' ($tm.vram_used_bytes_max -eq 3000 -and $tm.seconds_compiling_pipelines -eq 1 -and $tm.render_size -eq '1280x720')
    # FidelityFX: an unsigned file is refused, the store is used when nothing is beside asap.exe.
    $fake = Join-Path $tmp 'ffx'; New-Item -ItemType Directory -Force $fake | Out-Null
    [IO.File]::WriteAllBytes((Join-Path $fake 'amd_fidelityfx_upscaler_dx12.dll'), [byte[]](77, 90, 0, 0))
    $script:FfxStore = Join-Path $tmp 'store'
    $r = Import-FfxFrom $fake
    Check 'unsigned FidelityFX DLL refused' ($r -match 'RECHAZADA' -and -not (Test-Path -LiteralPath (Join-Path $script:FfxStore 'amd_fidelityfx_upscaler_dx12.dll')))
    Check 'no FidelityFX anywhere: the folder beside asap.exe is named' ((Get-FfxDir) -eq (Join-Path $Root 'fidelityfx') -or (Test-Path -LiteralPath (Join-Path $Root 'fidelityfx\amd_fidelityfx_upscaler_dx12.dll')))
    Remove-Item -LiteralPath $tmp -Recurse -Force
    if ($fails.Count) { $fails | ForEach-Object { "FAIL $_" }; exit 1 }
    'self test passed'
    exit 0
}

# ---------- window ----------
# The .cmd starts PowerShell hidden, so any startup error is shown in a message box.
try {
$hw = Get-Hardware
$s = Load-Settings
if ($SelfTest) { Invoke-SelfTest }
if ($NoGui) { Start-Game $s $hw; exit }
if ($Warm) {
    if (-not (Test-Ready $s)) { exit 1 }
    Set-GameEnv $s (Get-Tier $hw $s); $p = Start-Process -FilePath (New-PrepCmd $hw $false) -WorkingDirectory $Root -NoNewWindow -Wait -PassThru; exit $p.ExitCode
}
$hw.Caps = Get-D3D12Caps $hw

Add-Type -Namespace asapLauncher -Name Ui -MemberDefinition @'
[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(System.IntPtr h, int a, ref int v, int s);
[DllImport("user32.dll")] public static extern bool ReleaseCapture();
[DllImport("user32.dll")] public static extern System.IntPtr SendMessage(System.IntPtr h, int m, int w, int l);
'@
Add-Type -AssemblyName Microsoft.VisualBasic

# ASAP palette: warm black, cream white, soft orange; dusk pink only in the loading screen's stripe.
$Bg      = [Drawing.Color]::FromArgb(14, 12, 10)
$SideColor    = [Drawing.Color]::FromArgb(20, 17, 14)
$Card    = [Drawing.Color]::FromArgb(30, 26, 22)
$RuleColor    = [Drawing.Color]::FromArgb(52, 45, 38)
$Cream   = [Drawing.Color]::FromArgb(243, 235, 221)
$Muted   = [Drawing.Color]::FromArgb(166, 156, 142)
$Faint   = [Drawing.Color]::FromArgb(96, 88, 78)
$Accent  = [Drawing.Color]::FromArgb(242, 153, 74)
$Dusk    = [Drawing.Color]::FromArgb(232, 106, 140)
$WarnColor    = [Drawing.Color]::FromArgb(240, 120, 90)
$UiFont  = New-Object Drawing.Font('Segoe UI', 9.75)

# The ASAP mark: a small sun (disc and eight rays) in the accent, and the name in cream.
function Draw-Logo($g, $x, $y, $scale) {
    $g.SmoothingMode = 'AntiAlias'
    $cx = $x + 20 * $scale; $cy = $y + 24 * $scale; $r = 8 * $scale
    $pen = New-Object Drawing.Pen($Accent, [float](2.0 * $scale))
    for ($i = 0; $i -lt 8; $i++) {
        $a = $i * [math]::PI / 4
        $g.DrawLine($pen, [float]($cx + [math]::Cos($a) * $r * 1.45), [float]($cy + [math]::Sin($a) * $r * 1.45), [float]($cx + [math]::Cos($a) * $r * 2.1), [float]($cy + [math]::Sin($a) * $r * 2.1))
    }
    $g.FillEllipse((New-Object Drawing.SolidBrush $Accent), [float]($cx - $r), [float]($cy - $r), [float](2 * $r), [float](2 * $r))
    $g.DrawString('ASAP', (New-Object Drawing.Font('Segoe UI Semibold', [float](24 * $scale))), (New-Object Drawing.SolidBrush $Cream), [float]($x + 44 * $scale), [float]($y + 4 * $scale))
}

$AsapIcon = try { [Drawing.Icon]::ExtractAssociatedIcon($Exe) } catch { $null }
$f = New-Object Windows.Forms.Form -Property @{
    Text = "ASAP $AsapVersion"; ClientSize = '1000,640'; StartPosition = 'CenterScreen'; FormBorderStyle = 'FixedSingle'
    MaximizeBox = $false; BackColor = $Bg; ForeColor = $Cream; Font = $UiFont
}
if ($AsapIcon) { $f.Icon = $AsapIcon }
# Dark title bar on Windows 10 20H1+ / 11 (attribute 20); ignored elsewhere.
$f.Add_HandleCreated({ $one = 1; [void][asapLauncher.Ui]::DwmSetWindowAttribute($f.Handle, 20, [ref]$one, 4) })

$side = New-Object Windows.Forms.Panel -Property @{ Location = '0,0'; Size = '200,640'; BackColor = $SideColor }
$side.Add_Paint({ param($o, $e) Draw-Logo $e.Graphics 14 16 0.85
    $e.Graphics.DrawString('AMD First · Made in Argentina', (New-Object Drawing.Font('Segoe UI', 7.5)), (New-Object Drawing.SolidBrush $Muted), 18, 66) })
$f.Controls.Add($side)
$content = New-Object Windows.Forms.Panel -Property @{ Location = '220,18'; Size = '764,530'; BackColor = $Bg }
$f.Controls.Add($content)

$pages = [ordered]@{}; $navs = @{}
function Select-Page($name) {
    foreach ($k in $pages.Keys) {
        $pages[$k].Visible = ($k -eq $name)
        $navs[$k].ForeColor = if ($k -eq $name) { $Accent } else { $Cream }
        $navs[$k].BackColor = if ($k -eq $name) { $Card } else { $SideColor }
    }
    if ($name -eq 'Shaders') { $cacheNote.Text = Get-ShaderCacheText }
}
function New-Page($name) {
    $p = New-Object Windows.Forms.Panel -Property @{ Location = '0,0'; Size = $content.Size; BackColor = $Bg; Visible = $false; AutoScroll = $true }
    $h = New-Object Windows.Forms.Label -Property @{ Text = $name; Font = New-Object Drawing.Font('Segoe UI Semibold', 15); ForeColor = $Cream; Location = '0,0'; AutoSize = $true }
    $p.Controls.Add($h); $content.Controls.Add($p); $pages[$name] = $p
    $b = New-Object Windows.Forms.Button -Property @{ Text = "   $name"; TextAlign = 'MiddleLeft'; FlatStyle = 'Flat'; Size = '186,32'; Location = "7,$(92 + 35 * ($pages.Count - 1))"; BackColor = $SideColor; ForeColor = $Cream; Cursor = [Windows.Forms.Cursors]::Hand }
    $b.FlatAppearance.BorderSize = 0; $b.FlatAppearance.MouseOverBackColor = $Card
    $b.Tag = $name; $b.Add_Click({ Select-Page $this.Tag }); $side.Controls.Add($b); $navs[$name] = $b
    $p
}

$boxes = @{}
$tips = New-Object Windows.Forms.ToolTip -Property @{ AutoPopDelay = 30000; InitialDelay = 300; ReshowDelay = 100 }
$help = @{
    Quality        = "Presupuesto de memoria de video. Auto: Alta con 16 GB o más, Media con 12 GB, Baja con menos."
    Console        = "Series S (Auto): recomendado, fps más estables y menos memoria.`nSeries X: más detalle, bastante más pesado (a menudo ~20 fps según JAXE) y más VRAM; los autos dañados pueden mostrar paneles estirados."
    Resolution     = "Auto: la del perfil (Series S 1080p, Series X 4K, con FSR).`nOtra: el juego renderiza a ese tamaño con un mod comunitario (se descarga una vez); en Series S corre el escalador propio del juego."
    Fps            = "Cuadros nativos por segundo: el limitador y el paso de simulación del juego lo siguen.`n30: el de la consola (estable).`n40 / 45: no verificados.`n60: lo que JAXE llamaba 'Uncapped (unstable)' (intervalo de 16,7 ms).`nSin límite: sin espera; experimental, la simulación usa el tiempo real."
    VSync          = "Sincronía vertical: sin tearing, a cambio de algo de latencia. Apagado permite tearing y VRR/FreeSync en sin bordes."
    WorldDetail    = "Distancia a la que edificios, árboles y suelo mantienen el detalle completo.`nAlto (por defecto): completo. Equilibrado / Rendimiento: menos detalle lejano, más fps."
    AntiLag        = "AMD Radeon Anti-Lag 2: menos demora entre la entrada y la imagen (RX 6000 o más nueva, driver reciente). Se desactiva con Frame Generation."
    Performance    = "Para PCs con 8 GB de VRAM y 16 GB de RAM: fuerza Series S, FSR desde 540p, calidad Baja, texturas de 512 px. Baja la calidad: dejalo apagado en placas de 16 GB."
    Ultrawide      = "En monitores más anchos que 16:9 el juego corre al tamaño del monitor (mod comunitario). Apagado por defecto: puede romper el mapa de pausa."
    RayTracing     = "Software: construye las estructuras de ray tracing en el procesador del juego (JAXE_BVH_BUILDER)."
    Window         = "Sin bordes (recomendado) o ventana."
    Mouse          = "Mouse y teclado traducidos a control (JAXE_KBM_PC)."
    Upscaler       = "Auto: FSR 4 en RX 9000, FSR 3.1 en RX 6000/7000.`nFSR 4 en RDNA 2/3 sólo si el driver lo ofrece; si no, corre FSR 3.1 (lo dice el log y el overlay).`nApagado: el escalador propio del juego (puede dejar estelas)."
    UpscaleQuality = "Resolución interna antes de escalar.`nSeries S (1080p): Calidad 720p, Equilibrado ~635p, Rendimiento 540p.`nSeries X (4K): Calidad 1440p, Equilibrado ~1270p, Rendimiento 1080p."
    FrameGen       = "Duplica los cuadros mostrados, no la velocidad del juego ni los fps renderizados. Necesita el FSR de PC.`nDebajo de ~25 fps nativos genera artefactos. Desactivá el motion blur del juego."
    Overlay        = "ASAP Performance Monitor. F3 alterna compacto → detallado → oculto en cualquier momento."
    FrametimeLog   = "CSV con el tiempo de cada cuadro nativo (logs\frametimes-*.csv), escrito por un hilo aparte. Lo usan el análisis y el benchmark."
    Telemetry      = "Una línea JSON por segundo (logs\telemetry-*.jsonl): CPU, núcleo más cargado, GPU, RAM, VRAM, draws descartadas, compilaciones. Lo usan el análisis y el benchmark."
    Precompile     = "Antes de cada inicio compila los shaders que vieron sesiones anteriores, para que no haya tirones. Un segundo si no cambió nada; varios minutos tras una actualización o un driver nuevo."
    IndirectBudget = "Presupuesto de trabajo indirecto por lista de comandos (arreglo del parpadeo de vegetación).`nAuto: 2^29 en AMD. 27 = el valor de JAXE (para comparar). Si ves cuelgues del driver (TDR), probá 28."
    Textures       = "Tamaño de las texturas.`nOriginal: el del juego mientras la placa tenga lugar (por debajo del 95 % de su VRAM; arriba baja a 512 / 256 px para no quedarse sin memoria).`n1024: el tope de JAXE (menos detalle en texturas grandes).`nAuto: Original en placas de 16 GB o más con calidad Alta; si no, el tope de la calidad elegida."
    OverlayScale   = "Tamaño del overlay respecto de su tamaño normal (que ya se adapta a la resolución)."
}
# Values shown in Spanish, saved in English (the ini and Get-Tier use the English values).
$Es = @{ 'Auto' = 'Auto'; 'High' = 'Alta'; 'Medium' = 'Media'; 'Low' = 'Baja'; 'Off' = 'Apagado'; 'On' = 'Encendido'; 'Balanced' = 'Equilibrado'
         'Quality' = 'Calidad'; 'Performance' = 'Rendimiento'; 'Borderless' = 'Sin bordes'; 'Windowed' = 'Ventana'; 'Software' = 'Software'
         'Compact' = 'Compacto'; 'Detailed' = 'Detallado'; 'top-left' = 'Arriba a la izquierda'; 'top-right' = 'Arriba a la derecha'
         'bottom-left' = 'Abajo a la izquierda'; 'bottom-right' = 'Abajo a la derecha'; 'Series X (heavier)' = 'Series X (más pesado)'
         'Auto (newest for this card)' = 'Auto (lo mejor para esta placa)'; 'FSR 3' = 'FSR 3.1'; 'FSR 4' = 'FSR 4 (4.1.2)'
         'FSR 3 FG' = 'FSR Frame Generation 3 (analítica)'; 'FSR 4 FG' = 'FSR Frame Generation 4 (ML, RX 9000)'
         '30' = '30 (Locked 30, consola)'; '40' = '40 (no verificado)'; '45' = '45 (no verificado)'; '60' = '60 (el "Uncapped" de JAXE)'
         'Uncapped' = 'Sin límite (experimental)'; 'Original' = 'Original (tamaño del juego)' }
function Get-Label($key, $value) {
    $value = [string]$value
    if ($key -eq 'IndirectBudget' -and $value -match '^\d+$') { return "2^$value$(if ($value -eq '27') { ' (JAXE)' })" }
    if ($key -eq 'OverlayScale') { return "$value %" }
    if ($key -eq 'Textures' -and $value -match '^\d+$') { return "$value px (tope)" }
    if ($key -ne 'Fps' -and $value -match '^\d+$') { return $value }
    if ($Es.ContainsKey($value)) { $Es[$value] } else { $value }
}
function Add-Row($page, [ref]$y, $label, $key, $items) {
    $l = New-Object Windows.Forms.Label -Property @{ Text = $label; Location = "0,$($y.Value + 4)"; Size = '230,24'; ForeColor = $Cream }
    $c = New-Object Windows.Forms.ComboBox -Property @{ DropDownStyle = 'DropDownList'; Location = "240,$($y.Value)"; Size = '330,26'; BackColor = $Card; ForeColor = $Cream; FlatStyle = 'Flat' }
    $c.Tag = $items
    foreach ($i in $items) { [void]$c.Items.Add((Get-Label $key $i)) }
    $at = [array]::IndexOf($items, [string]$s[$key])
    if ($at -lt 0) { $base = "$($s[$key])" -replace ' \(.*$', ''; for ($i = 0; $i -lt $items.Count; $i++) { if (($items[$i] -replace ' \(.*$', '') -eq $base) { $at = $i; break } } }
    $c.SelectedIndex = [math]::Max(0, $at)
    if ($help[$key]) { $tips.SetToolTip($l, $help[$key]); $tips.SetToolTip($c, $help[$key]); $l.Text += '  ⓘ' }
    $page.Controls.AddRange(@($l, $c)); $script:boxes[$key] = $c; $y.Value += 36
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
    $n = New-Object Windows.Forms.Label -Property @{ Text = $text; Location = "0,$($y.Value)"; Size = "740,$height"; ForeColor = $color }
    $page.Controls.Add($n); $y.Value += $height + 6; $n
}
function New-Button($page, $x, $y, $text, $action, $w = 220, $primary = $false) {
    $b = New-Object Windows.Forms.Button -Property @{ Text = $text; Location = "$x,$y"; Size = "$w,32"; FlatStyle = 'Flat'; BackColor = $(if ($primary) { $Accent } else { $Card }); ForeColor = $(if ($primary) { $Bg } else { $Cream }); Cursor = [Windows.Forms.Cursors]::Hand }
    $b.FlatAppearance.BorderColor = $(if ($primary) { $Accent } else { $RuleColor }); $b.FlatAppearance.MouseOverBackColor = $(if ($primary) { $Dusk } else { $RuleColor })
    $b.Add_Click($action); $page.Controls.Add($b); $b
}

# --- Jugar ---
$pg = New-Page 'Jugar'; $y = 44
$vramText = if ($hw.VramGB) { "$($hw.VramGB) GB" } else { 'VRAM ?' }
New-Note $pg ([ref]$y) "$($hw.Gpu)  ·  $($hw.Gen)  ·  $vramText  ·  driver $($hw.Driver)`r`n$($hw.Cpu)  ·  $($hw.Threads) hilos  ·  $($hw.RamGB) GB RAM  ·  $($hw.Os)" 40 | Out-Null
if ($hw.Warning) { New-Note $pg ([ref]$y) "Atención: $($hw.Warning)" 22 $WarnColor | Out-Null }
$problems = @(Get-FileProblems)
if ($problems) { New-Note $pg ([ref]$y) ($problems -join "`r`n") (20 * $problems.Count) $WarnColor | Out-Null }
$gl = New-Object Windows.Forms.Label -Property @{ Text = 'Carpeta del juego'; Location = "0,$($y + 4)"; Size = '230,24' }
$gt = New-Object Windows.Forms.TextBox -Property @{ Text = $s.GameDir; Location = "240,$y"; Size = '330,26'; BackColor = $Card; ForeColor = $Cream; BorderStyle = 'FixedSingle' }
$pg.Controls.AddRange(@($gl, $gt))
New-Button $pg 580 ($y - 3) 'Elegir…' { $d = New-Object Windows.Forms.FolderBrowserDialog; if ($d.ShowDialog() -eq 'OK') { $gt.Text = $d.SelectedPath; Show-Tier } } 110 | Out-Null
$y += 42
$pl = New-Object Windows.Forms.Label -Property @{ Text = 'Preset'; Location = "0,$($y + 4)"; Size = '230,24' }
$presetBox = New-Object Windows.Forms.ComboBox -Property @{ DropDownStyle = 'DropDownList'; Location = "240,$y"; Size = '330,26'; BackColor = $Card; ForeColor = $Cream; FlatStyle = 'Flat' }
foreach ($k in $Presets.Keys) { [void]$presetBox.Items.Add($k) }
$pg.Controls.AddRange(@($pl, $presetBox))
New-Button $pg 580 ($y - 3) 'Aplicar' { Apply-Preset ([string]$presetBox.SelectedItem) } 110 | Out-Null
$y += 36
$presetNote = New-Note $pg ([ref]$y) '' 64
$recNote = New-Note $pg ([ref]$y) '' 22 $Accent
$skipIntro = New-Object Windows.Forms.CheckBox -Property @{ Text = 'Saltar el video de introducción (Skip intro movie)'; Location = "0,$y"; Size = '520,24'; ForeColor = $Cream; Checked = ($s.SkipIntro -eq 'On') }
$tips.SetToolTip($skipIntro, 'Adelanta los videos de inicio. Las escenas del juego no cambian.')
$pg.Controls.Add($skipIntro); $y += 34
$tierl = New-Note $pg ([ref]$y) '' 60 $Cream
New-Button $pg 0 $y 'Iniciar en modo seguro' { Start-SafeMode } 220 | Out-Null

# --- Gráficos ---
$pg = New-Page 'Gráficos'; $y = 44
Add-Row $pg ([ref]$y) 'Quality (memoria de video)' 'Quality' @('Auto', 'High', 'Medium', 'Low') | Out-Null
Add-Row $pg ([ref]$y) 'Texturas' 'Textures' @('Auto', 'Original', '1024', '512') | Out-Null
Add-Row $pg ([ref]$y) 'Resolution (salida)' 'Resolution' @('Auto', '1080p', '1440p', '4K') | Out-Null
Add-Row $pg ([ref]$y) 'Console profile' 'Console' @('Auto', 'Series S', 'Series X (heavier)') | Out-Null
Add-Row $pg ([ref]$y) 'World detail' 'WorldDetail' @('High', 'Balanced', 'Performance') | Out-Null
Add-Row $pg ([ref]$y) 'Ray tracing' 'RayTracing' @('Off', 'Software') | Out-Null
Add-Row $pg ([ref]$y) 'Window mode' 'Window' @('Borderless', 'Windowed') | Out-Null
Add-Row $pg ([ref]$y) 'Ultrawide' 'Ultrawide' @('Off', 'On') | Out-Null
Add-Row $pg ([ref]$y) 'Mouse and keyboard' 'Mouse' @('On', 'Off') | Out-Null

# --- Rendimiento ---
$pg = New-Page 'Rendimiento'; $y = 44
Add-Row $pg ([ref]$y) 'Frame rate' 'Fps' @('30', '40', '45', '60', 'Uncapped') | Out-Null
Add-Row $pg ([ref]$y) 'VSync' 'VSync' @('Off', 'On') | Out-Null
Add-Row $pg ([ref]$y) 'Anti-Lag 2' 'AntiLag' @('Off', 'On') | Out-Null
Add-Row $pg ([ref]$y) 'Performance mode (8 GB)' 'Performance' @('Off', 'On') | Out-Null
Add-Row $pg ([ref]$y) 'Presupuesto indirecto' 'IndirectBudget' @('Auto', '27', '28', '29', '30') | Out-Null
$fpsNote = New-Note $pg ([ref]$y) '' 40 $WarnColor
New-Note $pg ([ref]$y) "Frame Generation no reemplaza al rendimiento nativo: el overlay y el benchmark muestran los FPS renderizados y los generados por separado." 40 | Out-Null

# --- FSR y Frame Gen ---
$pg = New-Page 'FSR y Frame Gen'; $y = 44
Add-Row $pg ([ref]$y) 'Upscaler' 'Upscaler' @('Auto', 'FSR 4', 'FSR 3', 'Off') | Out-Null
Add-Row $pg ([ref]$y) 'Upscale quality' 'UpscaleQuality' @('Quality', 'Balanced', 'Performance') | Out-Null
Add-Row $pg ([ref]$y) 'Frame generation' 'FrameGen' @('Off', 'Auto (newest for this card)', 'FSR 3 FG', 'FSR 4 FG') | Out-Null
$fgNote = New-Note $pg ([ref]$y) '' 44 $Accent
New-Note $pg ([ref]$y) (Get-FfxText $hw) 130 | Out-Null
$ffxHead = New-Object Windows.Forms.Label -Property @{ Text = 'Dependencias FidelityFX'; Font = New-Object Drawing.Font('Segoe UI Semibold', 11); ForeColor = $Cream; Location = "0,$y"; AutoSize = $true }
$pg.Controls.Add($ffxHead); $y += 30
$ffxNote = New-Note $pg ([ref]$y) (Get-FfxStatusText $hw) 74 $Cream
function Update-Ffx($msg) { $ffxNote.Text = Get-FfxStatusText $hw; Show-Tier; if ($msg) { Show-Msg $msg | Out-Null } }
New-Button $pg 0 $y 'Importar carpeta…' {
    $d = New-Object Windows.Forms.FolderBrowserDialog -Property @{ Description = 'Carpeta con las DLL de FidelityFX (p. ej. signedbin del SDK, o fidelityfx de JAXE)' }
    if ($d.ShowDialog() -eq 'OK') { Update-Ffx (Import-FfxFrom $d.SelectedPath) }
} 180 | Out-Null
New-Button $pg 190 $y 'Importar ZIP del SDK…' {
    $d = New-Object Windows.Forms.OpenFileDialog -Property @{ Filter = 'ZIP del AMD FidelityFX SDK (*.zip)|*.zip' }
    if ($d.ShowDialog() -eq 'OK') { Update-Ffx (Import-FfxZip $d.FileName) }
} 180 | Out-Null
New-Button $pg 380 $y 'Buscar instalaciones previas' {
    $found = @(Find-FfxInstalls)
    if (-not $found) { Show-Msg "No hay carpetas fidelityfx de otras versiones de ASAP / JAXE junto a $Root." | Out-Null; return }
    Update-Ffx (($found | ForEach-Object { "Desde $_`:`r`n" + (Import-FfxFrom $_) }) -join "`r`n`r`n")
} 190 | Out-Null
New-Button $pg 580 $y 'SDK oficial (AMD)' { Start-Process $FfxSdkPage } 170 | Out-Null
$y += 40
New-Note $pg ([ref]$y) "Se guardan en $FfxStore, que encuentra cualquier versión de ASAP (no hace falta copiarlas otra vez). Sólo se importan DLL con firma digital válida de Advanced Micro Devices; se muestran su versión y su SHA-256 en el informe técnico." 40 | Out-Null

# --- Shaders ---
$pg = New-Page 'Shaders'; $y = 44
Add-Row $pg ([ref]$y) 'Compile shaders first' 'Precompile' @('On', 'Off') | Out-Null
$cacheNote = New-Note $pg ([ref]$y) '' 80
New-Button $pg 0 $y 'Warm Shaders (precompilar)' { Read-Form; Save-Settings $s; Start-Warm $s $hw } | Out-Null
New-Button $pg 230 $y 'Fix Shaders (reparar caché)' { Reset-Shaders; $cacheNote.Text = Get-ShaderCacheText } | Out-Null
New-Button $pg 460 $y 'Abrir carpeta de caché' { New-Item -ItemType Directory -Force "$Root\cache" | Out-Null; Start-Process "$Root\cache" } | Out-Null
$y += 44
New-Note $pg ([ref]$y) "Warm Shaders compila de antemano todos los pipelines que registraron las sesiones anteriores (en varios procesos).`r`nFix Shaders aparta la caché actual si está corrupta o tras cuelgues repetidos; la próxima sesión la reconstruye." 44 | Out-Null

# --- Overlay ---
$pg = New-Page 'Overlay'; $y = 44
New-Note $pg ([ref]$y) "ASAP Performance Monitor: FPS renderizados, generados y presentados, 1% y 0.1% low, frametime con gráfico, CPU (total y núcleo más cargado), GPU, RAM, VRAM, resolución interna y de salida, FSR, Frame Generation y compilación de shaders. F3: compacto → detallado → oculto. Las temperaturas no se muestran: ASAP no tiene una fuente fiable para leerlas." 60 | Out-Null
Add-Row $pg ([ref]$y) 'F3 overlay at start' 'Overlay' @('Off', 'On') | Out-Null
Add-Row $pg ([ref]$y) 'Modo inicial' 'OverlayMode' @('Compact', 'Detailed') | Out-Null
Add-Row $pg ([ref]$y) 'Posición' 'OverlayPos' @('top-right', 'top-left', 'bottom-right', 'bottom-left') | Out-Null
Add-Row $pg ([ref]$y) 'Tamaño' 'OverlayScale' @('75', '100', '125', '150') | Out-Null
Add-Row $pg ([ref]$y) 'Registrar frametimes' 'FrametimeLog' @('On', 'Off') | Out-Null
Add-Row $pg ([ref]$y) 'Registrar telemetría' 'Telemetry' @('On', 'Off') | Out-Null

# --- Perfiles ---
$pg = New-Page 'Perfiles'; $y = 44
$plist = New-Object Windows.Forms.ListBox -Property @{ Location = "0,$y"; Size = '280,300'; BackColor = $Card; ForeColor = $Cream; BorderStyle = 'None'; IntegralHeight = $false }
$pnote = New-Object Windows.Forms.Label -Property @{ Location = "300,$y"; Size = '450,110'; ForeColor = $Muted }
$pg.Controls.AddRange(@($plist, $pnote))
function Fill-Profiles {
    $plist.Items.Clear()
    foreach ($k in $Presets.Keys) { [void]$plist.Items.Add($k) }
    foreach ($k in (Get-UserProfiles)) { [void]$plist.Items.Add("★ $k") }
}
Fill-Profiles
$plist.Add_SelectedIndexChanged({
    $n = [string]$plist.SelectedItem
    $pnote.Text = if ($Presets.Contains($n)) { $Presets[$n].Note + "`r`n" + (Get-PresetDiff $Presets[$n].Set) } elseif ($n) { "Perfil guardado (profiles\$($n.Substring(2)).ini).`r`n" + (Get-PresetDiff (Read-ProfileFile (Join-Path $Profiles "$($n.Substring(2)).ini"))) } else { '' }
})
$bx = 300; $by = $y + 120
New-Button $pg $bx $by 'Aplicar' {
    $n = [string]$plist.SelectedItem; if (-not $n) { return }
    if ($Presets.Contains($n)) { Apply-Preset $n } else { Apply-Settings (Read-ProfileFile (Join-Path $Profiles "$($n.Substring(2)).ini")) $n.Substring(2) }
} 210 | Out-Null
New-Button $pg ($bx + 220) $by 'Guardar ajustes actuales…' {
    Read-Form
    $name = ([Microsoft.VisualBasic.Interaction]::InputBox('Nombre del perfil:', 'ASAP', '') -replace '[\\/:*?"<>|]', '').Trim()
    if (-not $name) { return }
    Save-ProfileFile (Join-Path $Profiles "$name.ini") $s; $s.Profile = $name; Fill-Profiles; Show-Tier
} 210 | Out-Null
New-Button $pg $bx ($by + 40) 'Exportar…' {
    Read-Form
    $d = New-Object Windows.Forms.SaveFileDialog -Property @{ Filter = 'Perfil ASAP (*.ini)|*.ini'; FileName = "$($s.Profile).ini" }
    if ($d.ShowDialog() -eq 'OK') { Save-ProfileFile $d.FileName $s }
} 210 | Out-Null
New-Button $pg ($bx + 220) ($by + 40) 'Importar…' {
    $d = New-Object Windows.Forms.OpenFileDialog -Property @{ Filter = 'Perfil ASAP (*.ini)|*.ini' }
    if ($d.ShowDialog() -ne 'OK') { return }
    $p = Read-ProfileFile $d.FileName
    if (-not $p.Count) { Show-Msg 'Ese archivo no tiene ajustes de un perfil ASAP.' 'OK' 'Warning' | Out-Null; return }
    New-Item -ItemType Directory -Force $Profiles | Out-Null
    Copy-Item -LiteralPath $d.FileName (Join-Path $Profiles ([IO.Path]::GetFileName($d.FileName))) -Force
    Fill-Profiles
} 210 | Out-Null
New-Button $pg $bx ($by + 80) 'Borrar perfil' {
    $n = [string]$plist.SelectedItem
    if (-not $n -or $Presets.Contains($n)) { Show-Msg 'Los presets incluidos no se pueden borrar.' | Out-Null; return }
    if ((Show-Msg "¿Borrar el perfil $($n.Substring(2))?" 'YesNo' 'Question') -eq 'Yes') { Remove-Item -LiteralPath (Join-Path $Profiles "$($n.Substring(2)).ini"); Fill-Profiles }
} 210 | Out-Null
New-Button $pg ($bx + 220) ($by + 80) 'Restaurar valores de fábrica' {
    if ((Show-Msg '¿Volver a los valores por defecto de ASAP? (La carpeta del juego y los ajustes avanzados se conservan; la configuración actual queda en config-backups\.)' 'YesNo' 'Question') -ne 'Yes') { return }
    foreach ($k in $Defaults.Keys) { if ($k -notin 'GameDir', 'Extra') { Set-Box $k $Defaults[$k]; $s[$k] = $Defaults[$k] } }
    $skipIntro.Checked = ($Defaults.SkipIntro -eq 'On'); Show-Tier; Save-Settings $s
} 210 | Out-Null
New-Button $pg $bx ($by + 120) 'Restaurar configuración anterior…' {
    $d = New-Object Windows.Forms.OpenFileDialog -Property @{ Filter = 'Configuración ASAP (asap-*.ini)|asap-*.ini'; InitialDirectory = $Backups }
    if ($d.ShowDialog() -ne 'OK') { return }
    $old = [ordered]@{}; Get-Content -LiteralPath $d.FileName | Where-Object { $_ -match '^(\w+)=(.*)$' } | ForEach-Object { $old[$Matches[1]] = $Matches[2] }
    foreach ($k in $old.Keys) { if ($boxes[$k]) { Set-Box $k $old[$k] }; $s[$k] = $old[$k] }
    $gt.Text = $s.GameDir; $xt.Text = $s.Extra; $skipIntro.Checked = ($s.SkipIntro -eq 'On'); Show-Tier
} 430 | Out-Null

# --- Benchmark ---
$pg = New-Page 'Benchmark'; $y = 44
New-Note $pg ([ref]$y) "Juega una sesión normal con los registros de frametimes y telemetría. Hacé siempre el mismo recorrido; al terminar, cerrá el juego: se mide desde el calentamiento hasta el final de la duración elegida. La caché fría o caliente se detecta sola (pipelines que hubo que compilar antes de empezar). Para comparar Frame Generation, corré uno con FG apagado y otro encendido." 64 | Out-Null
$benchDur = New-Object Windows.Forms.ComboBox -Property @{ DropDownStyle = 'DropDownList'; Location = "240,$y"; Size = '160,26'; BackColor = $Card; ForeColor = $Cream; FlatStyle = 'Flat' }
@('60', '120', '180', '300') | ForEach-Object { [void]$benchDur.Items.Add("$_ s") }; $benchDur.SelectedIndex = 1
$pg.Controls.AddRange(@((New-Object Windows.Forms.Label -Property @{ Text = 'Duración medida'; Location = "0,$($y + 4)"; Size = '230,24' }), $benchDur)); $y += 36
$benchWarm = New-Object Windows.Forms.ComboBox -Property @{ DropDownStyle = 'DropDownList'; Location = "240,$y"; Size = '160,26'; BackColor = $Card; ForeColor = $Cream; FlatStyle = 'Flat' }
@('0', '10', '30', '60') | ForEach-Object { [void]$benchWarm.Items.Add("$_ s") }; $benchWarm.SelectedIndex = 1
$pg.Controls.AddRange(@((New-Object Windows.Forms.Label -Property @{ Text = 'Calentamiento (no se mide)'; Location = "0,$($y + 4)"; Size = '230,24' }), $benchWarm)); $y += 36
$benchLabel = New-Object Windows.Forms.TextBox -Property @{ Text = 'recorrido 1'; Location = "240,$y"; Size = '330,26'; BackColor = $Card; ForeColor = $Cream; BorderStyle = 'FixedSingle' }
$pg.Controls.AddRange(@((New-Object Windows.Forms.Label -Property @{ Text = 'Nombre de la prueba'; Location = "0,$($y + 4)"; Size = '230,24' }), $benchLabel)); $y += 40
New-Button $pg 0 $y 'Iniciar benchmark' {
    Read-Form; Save-Settings $s
    $t = Initialize-Run $s $hw
    if (-not $t) { return }
    if ($s.FrametimeLog -eq 'Off') { $script:RunFiles.JAXE_FRAMETIME_LOG = "$Root\logs\frametimes-$($script:RunStamp).csv" }
    if ($s.Telemetry -eq 'Off') { $script:RunFiles.JAXE_TELEMETRY_LOG = "$Root\logs\telemetry-$($script:RunStamp).jsonl" }
    $script:RunExe = $null
    $script:Bench = @{ Duration = [int]($benchDur.SelectedItem -replace '\D', ''); Warmup = [int]($benchWarm.SelectedItem -replace '\D', '')
                       Label = $benchLabel.Text.Trim(); Settings = $s; Tier = $t; Made = -1; Cache = '' }
    Show-Loading $s $hw $t
} 220 $true | Out-Null
New-Button $pg 230 $y 'Abrir resultados' { New-Item -ItemType Directory -Force "$Root\benchmarks" | Out-Null; Start-Process "$Root\benchmarks" } | Out-Null
New-Button $pg 460 $y 'Exportar CSV / JSON…' {
    if (-not (Test-Path -LiteralPath "$Root\benchmarks\results.csv")) { Show-Msg 'Todavía no hay benchmarks.' | Out-Null; return }
    $d = New-Object Windows.Forms.FolderBrowserDialog -Property @{ Description = 'Carpeta donde copiar results.csv y los JSON' }
    if ($d.ShowDialog() -eq 'OK') { Copy-Item -Path "$Root\benchmarks\*" -Destination $d.SelectedPath -Force; Show-Msg "Copiado a $($d.SelectedPath)" | Out-Null }
} | Out-Null
$y += 44
$benchList = New-Object Windows.Forms.TextBox -Property @{ Multiline = $true; ReadOnly = $true; ScrollBars = 'Both'; WordWrap = $false; Location = "0,$y"; Size = '750,220'; BackColor = $Card; ForeColor = $Cream; BorderStyle = 'None'; Font = New-Object Drawing.Font('Consolas', 8.5) }
$pg.Controls.Add($benchList)
function Fill-Benchmarks {
    $csv = "$Root\benchmarks\results.csv"
    if (-not (Test-Path -LiteralPath $csv)) { $benchList.Text = 'Sin resultados todavía.'; return }
    $rows = @(Import-Csv -LiteralPath $csv)
    $benchList.Text = (@('fecha               prueba            caché     FG        fps    1%low  0.1%low  p99ms   gen   pres  cpu%/núcleo  gpu%  VRAMGB  compil.s') +
        ($rows | Select-Object -Last 20 | ForEach-Object {
            '{0,-19} {1,-17} {2,-9} {3,-9} {4,6} {5,6} {6,8} {7,6} {8,5} {9,6} {10,5}/{11,-5} {12,5} {13,7} {14,8}' -f $_.date, ($_.label.Substring(0, [math]::Min(17, $_.label.Length))), $_.cache, ($_.frame_generation -replace ' FG', ''), $_.render_fps, $_.low1, $_.low01, $_.p99_ms, $_.generated_fps, $_.presented_fps, $_.cpu_pct, $_.cpu_peak_core, $_.gpu_busy, $_.vram_max_gb, $_.compiling_s
        })) -join "`r`n"
}
$script:benchList = $benchList
Fill-Benchmarks

# --- Diagnóstico ---
$pg = New-Page 'Diagnóstico'; $y = 44
$diag = New-Object Windows.Forms.TextBox -Property @{ Multiline = $true; ReadOnly = $true; ScrollBars = 'Vertical'; Location = "0,$($y + 210)"; Size = '750,230'; BackColor = $Card; ForeColor = $Cream; BorderStyle = 'None'; Font = New-Object Drawing.Font('Consolas', 8.5) }
$pg.Controls.Add($diag)
New-Button $pg 0 $y 'Analizar última sesión' { $diag.Text = Get-SessionReport } | Out-Null
New-Button $pg 230 $y 'Generar informe técnico' { Read-Form; $r = New-TechReport $hw $s; $diag.Text = "Informe guardado en $r`r`n(compartilo para seguir optimizando ASAP)"; Start-Process explorer.exe -ArgumentList "/select,`"$r`"" } | Out-Null
New-Button $pg 460 $y 'Copiar informe del sistema' { Read-Form; $r = Get-SystemReport $hw $s; [Windows.Forms.Clipboard]::SetText($r); $diag.Text = $r } | Out-Null
New-Button $pg 0 ($y + 40) 'Abrir carpeta de logs' { New-Item -ItemType Directory -Force "$Root\logs" | Out-Null; Start-Process "$Root\logs" } | Out-Null
New-Button $pg 230 ($y + 40) 'Ver último log' { $l = Get-Newest 'run-*.log'; if ($l) { Start-Process notepad.exe -ArgumentList "`"$($l.FullName)`"" } else { Show-Msg 'Todavía no hay logs.' | Out-Null } } | Out-Null
New-Button $pg 460 ($y + 40) 'Buscar actualizaciones' { Check-Update } | Out-Null
New-Button $pg 0 ($y + 80) 'Copia de partidas' { Backup-Saves } | Out-Null
New-Button $pg 230 ($y + 80) 'Restaurar partidas' { Restore-Saves } | Out-Null
New-Button $pg 460 ($y + 80) 'Import Save' { Import-Save } | Out-Null
$xl = New-Object Windows.Forms.Label -Property @{ Text = 'Advanced switches'; Location = "0,$($y + 128)"; Size = '230,24' }
$xt = New-Object Windows.Forms.TextBox -Property @{ Text = $s.Extra; Location = "240,$($y + 124)"; Size = '510,26'; BackColor = $Card; ForeColor = $Cream; BorderStyle = 'FixedSingle' }
$tips.SetToolTip($xt, 'Pares ASAP_NOMBRE=valor (o JAXE_NOMBRE=valor) separados por ";". Pisan lo elegido en las otras secciones.')
$pg.Controls.AddRange(@($xl, $xt))
New-Note $pg ([ref]([int]($y + 158))) 'Los ajustes avanzados pisan a todos los demás: usalos sólo para pruebas.' 22 | Out-Null

# --- Diagnóstico GPU ---
$pg = New-Page 'Diagnóstico GPU'; $y = 44
$DiagExe = Join-Path $Root 'asap-diag.exe'
New-Note $pg ([ref]$y) ("Una sesión de diagnóstico corre la build instrumentada (asap-diag.exe) para encontrar la causa de un problema en tu PC: cuánto tarda la GPU en cada lista y en cada pipeline (separando el trabajo del juego del que agrega ASAP), datos de DRED si el driver se cae, capturas PNG de cuadros, el perfil de CPU y memoria y las draws descartadas por motivo. Es más lenta que la normal: los FPS de esta sesión no sirven como benchmark. Al cerrar el juego, generá el informe técnico." + $(if (-not (Test-Path -LiteralPath $DiagExe)) { "`r`nFalta asap-diag.exe en esta carpeta." } else { '' })) 74 $(if (Test-Path -LiteralPath $DiagExe) { $Muted } else { $WarnColor }) | Out-Null
$diagChecks = [ordered]@{}
$dx = 0; $dy = $y
foreach ($o in @(@('timing', 'Tiempo de GPU por lista y pipeline', 'JAXE_GPU_TIMING=1; JAXE_D3D12_DRED=1'),
                 @('dred', 'DRED (datos si el driver se cae)', 'JAXE_D3D12_DRED=1'),
                 @('capture', 'Capturas PNG de cuadros', 'capture'),
                 @('profile', 'Perfil de CPU, hilos y memoria', 'JAXE_PHASE2_PROFILE=1; JAXE_MEMORY_CATEGORIES=1'),
                 @('drops', 'Draws descartadas por motivo', 'JAXE_DROP_LOG=1'),
                 @('debug', 'Capa de depuración D3D12 (muy lenta)', 'JAXE_D3D12_DEBUG=1'))) {
    $cb = New-Object Windows.Forms.CheckBox -Property @{ Text = $o[1]; Location = "$dx,$dy"; Size = '370,24'; ForeColor = $Cream; Checked = ($o[0] -in 'timing', 'drops') }
    $cb.Tag = $o[2]; $pg.Controls.Add($cb); $diagChecks[$o[0]] = $cb
    if ($dx -eq 0) { $dx = 380 } else { $dx = 0; $dy += 28 }
}
$y = $dy + 36
New-Note $pg ([ref]$y) 'Aislar causas (A/B): cambiá uno solo, compará con la sesión normal y con capturas. No son arreglos: sirven para identificar qué etapa produce el error.' 36 | Out-Null
function New-DiagRow($label, $items, $tip) {
    $l = New-Object Windows.Forms.Label -Property @{ Text = $label; Location = "0,$($script:y + 4)"; Size = '300,24' }
    $c = New-Object Windows.Forms.ComboBox -Property @{ DropDownStyle = 'DropDownList'; Location = "310,$script:y"; Size = '440,26'; BackColor = $Card; ForeColor = $Cream; FlatStyle = 'Flat' }
    foreach ($i in $items) { [void]$c.Items.Add($i[0]) }
    $c.Tag = $items; $c.SelectedIndex = 0; $tips.SetToolTip($c, $tip); $tips.SetToolTip($l, $tip)
    $pg.Controls.AddRange(@($l, $c)); $script:y += 34
    $c
}
$abReflect = New-DiagRow 'Reflejos sin rayos (tope)' @(@('Como siempre (1× la luz del lugar)', ''), @('2× la luz del lugar', 'JAXE_AMBIENT_REFLECT=2'), @('4× la luz del lugar', 'JAXE_AMBIENT_REFLECT=4'), @('Sin tope: el cielo del juego a pleno', 'JAXE_AMBIENT_REFLECT=0')) "Sin ray tracing, todo rayo de reflejo 'falla' y el juego pone la luz del cielo: reflejos encandilantes. ASAP (como JAXE) los limita a la luz del lugar. Si la pintura de los autos se ve negra, probá 2× / 4×: si mejora, el tope es la causa."
$abAmbient = New-DiagRow 'Iluminación indirecta sustituta' @(@('Como siempre (0,75 de la estimación)', ''), @('Toda la estimación (1,0)', 'JAXE_AMBIENT=1'), @('Apagada: la salida del juego sin rayos', 'JAXE_AMBIENT=0')) 'Sin ray tracing la iluminación indirecta del juego queda negra en interiores; ASAP la reemplaza por una estimación de la escena. Apagarla muestra el problema original (para comparar).'
$abRt = New-DiagRow 'Ray tracing (estructuras)' @(@('Como en Gráficos', ''), @('Software (construir BVH)', 'JAXE_BVH_BUILDER=1')) 'Con estructuras de ray tracing construidas por software, los rayos del juego encuentran geometría: reflejos e iluminación reales, a un costo de CPU/GPU a medir.'
New-Button $pg 0 $y 'Iniciar sesión de diagnóstico' {
    if (-not (Test-Path -LiteralPath $DiagExe)) { Show-Msg "Falta asap-diag.exe en $Root (viene en el ZIP de la versión)." 'OK' 'Warning' | Out-Null; return }
    Read-Form; Save-Settings $s
    $t = Initialize-Run $s $hw
    if (-not $t) { return }
    $pairs = New-Object Collections.Generic.List[string]
    foreach ($cb in $diagChecks.Values) { if ($cb.Checked -and $cb.Tag -ne 'capture') { $pairs.Add($cb.Tag) } }
    if ($diagChecks.capture.Checked) {
        $cap = "$Root\logs\capture-$($script:RunStamp)"; New-Item -ItemType Directory -Force $cap | Out-Null
        $pairs.Add("JAXE_CAPTURE=$cap; JAXE_CAPTURE_WORLD=1")
    }
    foreach ($c in $abReflect, $abAmbient, $abRt) { $v = $c.Tag[$c.SelectedIndex][1]; if ($v) { $pairs.Add($v) } }
    foreach ($kv in (($pairs -join ';') -split ';')) { if ($kv.Trim() -match '^(\w+)=(.*)$') { Set-Item "env:$($Matches[1])" $Matches[2].Trim() } }
    $env:JAXE_LOG = 'info'
    @("diagnostics session: $($pairs -join '; ')") | Add-Content -LiteralPath "$Root\logs\settings-$($script:RunStamp).txt"
    $script:RunExe = $DiagExe; $script:Bench = $null
    Show-Loading $s $hw $t
} 260 $true | Out-Null
New-Button $pg 270 $y 'Generar informe técnico' { Read-Form; $r = New-TechReport $hw $s; Show-Msg "Informe guardado en`n$r`n`nIncluye el tiempo de GPU por lista y pipeline de la última sesión de diagnóstico." | Out-Null; Start-Process explorer.exe -ArgumentList "/select,`"$r`"" } 240 | Out-Null
New-Button $pg 520 $y 'Abrir capturas' { $c = Get-ChildItem -LiteralPath "$Root\logs" -Directory -Filter 'capture-*' -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1; if ($c) { Start-Process $c.FullName } else { Show-Msg 'Todavía no hay capturas.' | Out-Null } } 230 | Out-Null

# --- Sistema ---
$pg = New-Page 'Sistema'; $y = 44
$c = $hw.Caps
$yesNo = { param($v) if ($null -eq $v) { 'N/A' } elseif ($v) { 'sí' } else { 'no' } }
$sysText = @(
    "GPU: $($hw.Gpu)   Arquitectura: $($hw.Gen)   VRAM: $vramText   Driver: $($hw.Driver)",
    "CPU: $($hw.Cpu)   Hilos: $($hw.Threads)   RAM: $($hw.RamGB) GB",
    "Windows: $($hw.Os)",
    '')
if ($c) {
    $sysText += @(
        "D3D12 (asap.exe hardware): feature level $($c.max_feature_level), shader model $($c.shader_model), binding tier $($c.resource_binding_tier)",
        "Ondas: $($c.wave_lanes_min)-$($c.wave_lanes_max) lanes ($($c.total_lanes) en total)   Ray tracing tier: $($c.raytracing_tier)   Mesh shaders tier: $($c.mesh_shader_tier)   VRS tier: $($c.variable_shading_rate_tier)",
        "Enhanced barriers: $(& $yesNo $c.enhanced_barriers)   GPU upload heap: $(& $yesNo $c.gpu_upload_heap)   Tearing (VRR): $(& $yesNo $c.tearing)   Runtime Agility cargado: $(& $yesNo $c.agility_runtime)")
} else { $sysText += 'D3D12: asap.exe hardware no respondió (ver logs\hardware-err.txt).' }
$sysText += @('', (Get-FfxText $hw), '', 'ASAP no cambia ajustes de Windows, BIOS, drivers ni registro.')
New-Note $pg ([ref]$y) ($sysText -join "`r`n") 300 $Cream | Out-Null
New-Button $pg 0 $y 'Volver a detectar' { $hw.Caps = Get-D3D12Caps $hw; Show-Msg 'Detección actualizada (se verá al reabrir el launcher).' | Out-Null } | Out-Null

# --- bottom bar: summary + play ---
$bar = New-Object Windows.Forms.Panel -Property @{ Location = '220,560'; Size = '764,66'; BackColor = $Bg }
$sum = New-Object Windows.Forms.Label -Property @{ Location = '0,4'; Size = '520,58'; ForeColor = $Muted }
$play = New-Object Windows.Forms.Button -Property @{ Text = 'JUGAR'; Location = '544,6'; Size = '220,54'; FlatStyle = 'Flat'; BackColor = $Accent; ForeColor = $Bg; Cursor = [Windows.Forms.Cursors]::Hand; Font = New-Object Drawing.Font('Segoe UI Semibold', 14) }
$play.FlatAppearance.BorderSize = 0; $play.FlatAppearance.MouseOverBackColor = $Dusk
$bar.Controls.AddRange(@($sum, $play)); $f.Controls.Add($bar)
$side.Controls.Add((New-Object Windows.Forms.Label -Property @{ Text = "v$AsapVersion`r`nBasado en JAXE (GPL-3.0)"; Location = '16,596'; Size = '180,36'; ForeColor = $Faint; Font = New-Object Drawing.Font('Segoe UI', 7.5) }))

# Read-Form only updates $s; asap.ini is written on Play, Warm Shaders and close.
function Read-Form {
    foreach ($k in $boxes.Keys) { $s[$k] = [string](Get-Box $k) }
    $s.SkipIntro = if ($skipIntro.Checked) { 'On' } else { 'Off' }
    $s.GameDir = $gt.Text.Trim(); $s.Extra = $xt.Text.Trim()
}
# What a preset would change, setting by setting ("Calidad: Auto -> Alta").
function Get-PresetDiff($set) {
    Read-Form
    $changes = foreach ($k in $set.Keys) { if ([string]$s[$k] -ne [string]$set[$k]) { "$k`: $(Get-Label $k $s[$k]) → $(Get-Label $k $set[$k])" } }
    if ($changes) { 'Cambia: ' + ($changes -join ' · ') } else { 'No cambia nada respecto de lo actual.' }
}
function Apply-Settings($set, $name) {
    $script:Applying = $true
    try { foreach ($k in $set.Keys) { Set-Box $k $set[$k] } } finally { $script:Applying = $false }
    $s.Profile = $name
    Show-Tier
}
function Apply-Preset($name) {
    if (-not $Presets.Contains($name)) { return }
    Apply-Settings $Presets[$name].Set $name
    $presetBox.SelectedItem = $name
}
# Safe Mode: the 'ASAP Safe Mode' preset for one run, without changing the saved settings.
function Start-SafeMode {
    Read-Form
    $safe = [ordered]@{}; foreach ($k in $s.Keys) { $safe[$k] = $s[$k] }
    foreach ($k in $Presets['ASAP Safe Mode'].Set.Keys) { $safe[$k] = $Presets['ASAP Safe Mode'].Set[$k] }
    $safe.Extra = ''; $safe.Profile = 'ASAP Safe Mode'
    $script:RunExe = $null; $script:Bench = $null
    $t = Initialize-Run $safe $hw
    if ($t) { Show-Loading $safe $hw $t }
}
function Show-Tier {
    if ($script:Applying) { return }
    Read-Form
    $t = Get-Tier $hw $s
    $sum.Text = "Esta PC: $($t.Summary)"
    $tierl.Text = "Perfil: $($s.Profile)`r`nEscalador: $($t.Upscaler)   ·   Frame Generation: $($t.FrameGen)   ·   Consola: $($t.Console)   ·   FPS: $($t.Fps)"
    $fgOk = (Get-Box 'Upscaler') -ne 'Off' -and $t.Upscaler -notlike "game's own*"
    $boxes.FrameGen.Enabled = $fgOk
    $boxes.UpscaleQuality.Enabled = (Get-Box 'Upscaler') -ne 'Off'
    $fgNote.Text = if (-not $fgOk) { 'Frame Generation no disponible: necesita el FSR de PC (usa su profundidad y vectores de movimiento). Activá el escalador FSR para habilitarlo.' }
                   elseif ($t.FgNote) { "$($t.FgNote) Activa: $($t.FrameGen)." }
                   elseif ($t.FrameGen -ne 'Off') { "Activa: $($t.FrameGen). Con FG encendido, Anti-Lag 2 queda apagado." }
                   else { 'Frame Generation apagado: sólo escalado. Se elige aparte del escalador.' }
    $fpsNote.Text = switch (Get-Box 'Fps') { 'Uncapped' { 'Sin límite es experimental: la simulación usa el tiempo real de cada cuadro y puede ser inestable.' } { $_ -in '40', '45' } { '40 y 45 fps no están verificados con este juego.' } '60' { '60 fps es lo que JAXE llamaba "Uncapped (unstable)": puede ser inestable.' } default { '' } }
    $recNote.Text = "Recomendado para esta PC: $(Get-Recommended)"
}
# The recommendation from the detected hardware (the player decides).
function Get-Recommended {
    if ($hw.VramGB -and $hw.VramGB -lt 12) { return 'ASAP Performance o el modo rendimiento (menos de 12 GB de VRAM)' }
    switch ($hw.Gen) { 'RDNA2' { 'ASAP RDNA 2' } 'RDNA3' { 'ASAP Balanced' } 'RDNA4' { 'ASAP Quality' } default { 'ASAP Safe Mode (GPU no reconocida)' } }
}
foreach ($c in $boxes.Values) { $c.Add_SelectedIndexChanged({ if (-not $script:Applying) { $s.Profile = 'ASAP Custom'; $presetBox.SelectedItem = 'ASAP Custom' }; Show-Tier }) }
$presetBox.Add_SelectedIndexChanged({ $n = [string]$presetBox.SelectedItem; if ($Presets.Contains($n)) { $presetNote.Text = $Presets[$n].Note + "`r`n" + (Get-PresetDiff $Presets[$n].Set) } })
$presetBox.SelectedItem = if ($Presets.Contains($s.Profile)) { $s.Profile } else { 'ASAP Custom' }

$play.Add_Click({
    Read-Form; Save-Settings $s
    $t = Initialize-Run $s $hw
    if ($t) { $script:Bench = $null; $script:RunExe = $null; Show-Loading $s $hw $t }
})
# After the loading screen: the game's process is watched; an error exit is reported with its log, and a
# benchmark is measured once the game is closed.
$watch = New-Object Windows.Forms.Timer -Property @{ Interval = 1000 }
$watch.Add_Tick({
    $p = $script:GameProc
    if (-not $p -or $script:LdForm.Visible) { return }
    if (-not $p.HasExited) { return }
    $script:GameProc = $null; $script:RunExe = $null
    $code = $p.ExitCode
    $f.WindowState = 'Normal'; $f.Activate()
    if ($script:Bench) {
        $b = $script:Bench; $script:Bench = $null
        $b.Cache = if ($b.Made -gt 0) { "fría ($($b.Made) pipelines compilados antes)" } elseif ($b.Made -eq 0) { 'caliente' } else { 'sin precompilación' }
        Complete-Benchmark $b
    }
    if ($code -ne 0) { Show-CrashDialog $code $false }
})
$watch.Start()
$f.Add_FormClosing({ try { Read-Form; Save-Settings $s } catch { } })
Select-Page 'Jugar'
Show-Tier
$work = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea
if ($f.Height -gt $work.Height) { $f.AutoScroll = $true; $f.Height = $work.Height }
$f.StartPosition = 'Manual'
$f.Location = New-Object Drawing.Point(($work.X + [math]::Max(0, ($work.Width - $f.Width) / 2)), ($work.Y + [math]::Max(0, ($work.Height - $f.Height) / 2)))
# `asap.ps1 -UiTest` (CI, Windows PowerShell 5.1): everything above has built the real window and all its
# controls; here every page is shown, every preset applied, the main window, the loading screen and the
# error dialog are shown and painted, then closed. Any error ends in the catch below with exit 1.
if ($UiTest) {
    foreach ($k in @($pages.Keys)) { Select-Page $k; "ok   page $k" }
    foreach ($k in @($Presets.Keys)) { Apply-Preset $k; "ok   preset $k" }
    foreach ($i in 0..($plist.Items.Count - 1)) { $plist.SelectedIndex = $i }
    $presetBox.SelectedItem = 'ASAP Custom'; Fill-Benchmarks; Show-Tier
    $f.Show(); $f.Refresh(); [Windows.Forms.Application]::DoEvents()
    "ok   main window shown ($($f.ClientSize.Width)x$($f.ClientSize.Height), $($boxes.Count) settings)"
    $loadingForm = Show-Loading $s $hw (Get-Tier $hw $s $true) -DryRun
    $loadingForm.Show(); $loadingForm.Refresh(); [Windows.Forms.Application]::DoEvents(); $loadingForm.Close()
    'ok   loading screen shown and painted'
    $crashForm = Show-CrashDialog 1 $true -DryRun
    $crashForm.Show(); $crashForm.Refresh(); [Windows.Forms.Application]::DoEvents(); $crashForm.Close()
    'ok   error dialog shown'
    $f.Close()
    'ui test passed'
    [Environment]::Exit(0)
}
[void]$f.ShowDialog()
[Environment]::Exit(0)   # also ends the -NoExit console the .cmd opened
} catch {
    # Without a window (-SelfTest in CI) an error is printed and fails the run; a dialog would wait forever.
    if ($SelfTest -or $UiTest) { "FAIL (error) $($_.Exception.Message)`r`n$($_.InvocationInfo.PositionMessage)"; [Environment]::Exit(1) }
    [void][Windows.Forms.MessageBox]::Show("El launcher encontró un error:`n`n$($_.Exception.Message)`n`n$($_.InvocationInfo.PositionMessage)", 'ASAP', 'OK', 'Error')
    [Environment]::Exit(1)
}
