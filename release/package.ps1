# Builds the release folder and ZIP of ASAP from a finished release build.
#   powershell -NoProfile -ExecutionPolicy Bypass -File release\package.ps1 [-Version 0.1.0] [-Out dist]
# Expects target\release\asap.exe and target\release\D3D12\D3D12Core.dll (cargo xtask agility, then
# cargo build --release -p jaxe). Writes <Out>\ASAP-v<Version>-AMD-Windows-x64.zip and <Out>\SHA256SUMS.txt
# (the ZIP's SHA-256); inside the ZIP, SHA256SUMS.txt lists every file's.
# Only files from this repository and the build go in: no game files, no firmware, nothing proprietary
# except Microsoft's redistributable D3D12 Agility runtime.
param([string]$Version = '', [string]$Out = 'dist')
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root
if (-not $Version) {
    $Version = (Select-String -Path Cargo.toml -Pattern '^version = "([^"]+)"' | Select-Object -First 1).Matches[0].Groups[1].Value
}
$Name = "ASAP-v$Version-AMD-Windows-x64"
$Stage = Join-Path $Out $Name
$Zip = Join-Path $Out "$Name.zip"

$exe = 'target\release\asap.exe'
$core = 'target\release\D3D12\D3D12Core.dll'
foreach ($need in $exe, $core) { if (-not (Test-Path -LiteralPath $need)) { throw "missing $need (run cargo xtask agility and cargo build --release -p jaxe first)" } }

if (Test-Path -LiteralPath $Stage) { Remove-Item -LiteralPath $Stage -Recurse -Force }
if (Test-Path -LiteralPath $Zip) { Remove-Item -LiteralPath $Zip -Force }
New-Item -ItemType Directory -Force $Stage, "$Stage\D3D12", "$Stage\fidelityfx", "$Stage\docs" | Out-Null

Copy-Item -LiteralPath $exe -Destination $Stage
# The diagnostics build (cargo build --profile diag -p jaxe --features diagnostics), when there is one: the
# launcher's "Diagnostico GPU" runs it (GPU time per list and pipeline, DRED, frame captures).
$diag = 'target\diag\asap.exe'
if (Test-Path -LiteralPath $diag) { Copy-Item -LiteralPath $diag -Destination "$Stage\asap-diag.exe" }
Copy-Item -LiteralPath $core -Destination "$Stage\D3D12"
Copy-Item -LiteralPath 'release\ASAP Launcher.cmd', 'release\asap.ps1' -Destination $Stage
Copy-Item -LiteralPath 'asap.example.toml', 'README.md', 'LICENSE', 'CHANGELOG.md' -Destination $Stage
Copy-Item -LiteralPath 'docs\asap-changes.md', 'docs\asap-testing.md', 'docs\asap-audit.md', 'docs\asset-policy.md' -Destination "$Stage\docs"
Set-Content -LiteralPath "$Stage\version.txt" -Value $Version -Encoding ASCII

@"
ASAP $Version - AMD FidelityFX

FSR 3.1 / FSR 4 and Frame Generation on PC need the DLLs of the AMD FidelityFX SDK (MIT), which are
not in this package. Import them once from the launcher: ASAP Launcher > FSR y Frame Gen >
Dependencias FidelityFX (from a folder, the SDK's ZIP, or an older ASAP / JAXE folder). Only DLLs with
a valid Authenticode signature by Advanced Micro Devices are taken. They are kept in
%LOCALAPPDATA%\ASAP\fidelityfx, where every later ASAP version finds them.
DLLs put in this folder instead are used first (JAXE's layout).

Las DLL del AMD FidelityFX SDK no vienen en el paquete: importalas una vez desde el launcher
(FSR y Frame Gen > Dependencias FidelityFX). Solo se aceptan DLL firmadas por AMD.

Official SDK: https://github.com/GPUOpen-LibrariesAndSDKs/FidelityFX-SDK/releases
"@ | Set-Content -LiteralPath "$Stage\fidelityfx\README.txt" -Encoding UTF8

@"
Third-party components in this package

D3D12\D3D12Core.dll
  Microsoft DirectX 12 Agility SDK $((Select-String -Path xtask\src\agility.rs -Pattern 'const VERSION: &str = "([^"]+)"').Matches[0].Groups[1].Value),
  redistributable runtime, from the Microsoft.Direct3D.D3D12 NuGet package (checksum-pinned).
  Microsoft's license terms apply: https://www.nuget.org/packages/Microsoft.Direct3D.D3D12

asap.exe
  ASAP, based on JAXE. GPL-3.0-or-later (LICENSE). Built from https://github.com/puchozzz/asap.
  Rust crates it links are listed in the repository's Cargo.lock with their licenses.

Not included: AMD FidelityFX SDK DLLs (see fidelityfx\README.txt), games, firmware or any
proprietary console files. You need your own legally obtained copy of a title.
"@ | Set-Content -LiteralPath "$Stage\THIRD-PARTY.txt" -Encoding UTF8

# Nothing but what is listed above may be in the package.
$allowed = '\.(exe|dll|cmd|ps1|toml|md|txt)$|^LICENSE$'
$bad = Get-ChildItem -LiteralPath $Stage -Recurse -File | Where-Object { $_.Name -notmatch $allowed }
if ($bad) { throw "unexpected files in the package: $($bad.FullName -join ', ')" }
$dlls = @(Get-ChildItem -LiteralPath $Stage -Recurse -Filter *.dll | ForEach-Object Name)
if ($dlls.Count -ne 1 -or $dlls[0] -ne 'D3D12Core.dll') { throw "unexpected DLLs: $($dlls -join ', ')" }

# SHA-256 of every file in the package, inside it (Get-FileHash / sha256sum -c format).
Get-ChildItem -LiteralPath $Stage -Recurse -File | Sort-Object FullName | ForEach-Object {
    "$((Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant())  $($_.FullName.Substring($Stage.Length + 1) -replace '\\', '/')"
} | Set-Content -LiteralPath "$Stage\SHA256SUMS.txt" -Encoding ASCII

Compress-Archive -Path "$Stage\*" -DestinationPath $Zip -CompressionLevel Optimal
$hash = (Get-FileHash -LiteralPath $Zip -Algorithm SHA256).Hash.ToLowerInvariant()
"$hash  $Name.zip" | Set-Content -LiteralPath (Join-Path $Out 'SHA256SUMS.txt') -Encoding ASCII
Get-ChildItem -LiteralPath $Stage -Recurse -File | ForEach-Object { '{0,12:N0}  {1}' -f $_.Length, $_.FullName.Substring($Stage.Length + 1) }
"$Zip"
"SHA-256 $hash"
