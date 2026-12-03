<#
.SYNOPSIS
    Controlled A/B diagnostic and tuning runner for 6 GB VRAM NVIDIA GPUs on foxhound.
.DESCRIPTION
    Launches victory.exe (either a prebuilt release binary for Phase 0/1 baseline tests
    or the locally compiled target\release\victory.exe) with reproducible switch profiles,
    logs to %LOCALAPPDATA%\victory\logs, and prints a structured performance summary on exit.
.EXAMPLE
    .\scripts\bench-6gb.ps1 -Exe 'C:\Games\MyTitle' -Profile phase0-probe -VictoryExe 'C:\path\to\victory.exe'
#>
param(
    [Parameter(Mandatory)][string]$Exe,
    [ValidateSet('phase0-probe', 'phase1-sharp-6gb', 'phase1b-vram-clean', 'phase1b-inplace1', 'phase1c-inplace1', 'phase2-patch1-vram', 'phase2-unified-sections', 'phase2-unified-full', 'phase3-30fps-target', 'phase4-vram-unblocked', 'phase4-30fps-smooth', 'stock-fsr3')]
    [string]$Profile = 'phase0-probe',
    [string]$VictoryExe = '',
    [ValidateSet('off', 'dlaa', 'quality', 'balanced', 'performance', 'ultraperformance')]
    [string]$Dlss = 'performance',
    [switch]$NoFsrFrameGen,
    [switch]$NoPrepare,
    [string]$StreamlineDir = '',
    [string]$FidelityFxDir = '',
    [hashtable]$More = @{}
)

$repo = Split-Path $PSScriptRoot -Parent
if (-not $VictoryExe) {
    $VictoryExe = Join-Path $repo 'target\release\victory.exe'
}
if (-not (Test-Path -LiteralPath $VictoryExe)) {
    Write-Error "victory.exe not found at '$VictoryExe'. Pass -VictoryExe or build with: cargo build --release --locked -p victory"
    exit 1
}
if (-not (Test-Path -LiteralPath $Exe)) {
    Write-Error "Game path not found: '$Exe'"
    exit 1
}
if (Test-Path -LiteralPath $Exe -PathType Container) {
    $found = @(Get-ChildItem -LiteralPath $Exe -Filter *.exe -File)
    if ($found.Count -gt 1) { $found = @($found | Where-Object Name -like 'game*') }
    if ($found.Count -ne 1) {
        Write-Error "Could not uniquely locate game executable inside '$Exe'."
        exit 1
    }
    $Exe = $found[0].FullName
}

# Resolve Streamline & FidelityFX directories without hardcoding user-specific paths.
if (-not $StreamlineDir) {
    if ($env:VICTORY_STREAMLINE_DIR -and (Test-Path (Join-Path $env:VICTORY_STREAMLINE_DIR 'sl.interposer.dll'))) {
        $StreamlineDir = $env:VICTORY_STREAMLINE_DIR
    } else {
        $defaultSl = Join-Path $env:LOCALAPPDATA 'VIctory\nvidia-sdk\Streamline\bin\x64'
        if (Test-Path (Join-Path $defaultSl 'sl.interposer.dll')) { $StreamlineDir = $defaultSl }
    }
}
if (-not $FidelityFxDir) {
    if ($env:VICTORY_FIDELITYFX_DIR -and (Test-Path (Join-Path $env:VICTORY_FIDELITYFX_DIR 'amd_fidelityfx_loader_dx12.dll'))) {
        $FidelityFxDir = $env:VICTORY_FIDELITYFX_DIR
    } else {
        $beside = Join-Path (Split-Path -Parent $VictoryExe) 'fidelityfx'
        if (Test-Path (Join-Path $beside 'amd_fidelityfx_loader_dx12.dll')) { $FidelityFxDir = $beside }
    }
}

# Base foxhound 0.8.2 Series S switch set (matching Foxhound.exe defaults).
$settings = @{
    VICTORY_DISPLAY              = 'fullscreen'
    VICTORY_THIN                 = '1'
    VICTORY_JOIN_PARTS           = '8'
    VICTORY_RELAY                = '2'
    VICTORY_RELAY_COPY           = '1'
    VICTORY_WIDE_BACK            = '1'
    VICTORY_CARD_REHASH_RUNS     = '1'
    VICTORY_JOIN_COPIES          = '1'
    VICTORY_CARD_STEPS           = '2'
    VICTORY_CARD_AWAKE           = '1'
    VICTORY_CARD_BUFFERS_MIN_KB  = '64'
    VICTORY_INDIRECT_WINDOW      = '1'
    VICTORY_INDIRECT_BATCH       = '2'
    VICTORY_UPLOAD_AHEAD         = '1'
    VICTORY_SHOW_AFTER           = '1'
    VICTORY_MAP_THREADS          = '1'
    VICTORY_WC_NO_BACK           = '1'
    VICTORY_WC_NO_BACK_MIN_KB    = '1024'
    VICTORY_SOFT_VIEWS           = 'copies'
    VICTORY_TEXTURE_POOL         = '1'
    VICTORY_RIPE_BLOCKS          = '0'
    VICTORY_TEXTURE_NO_WAIT      = '1'
    VICTORY_TEXTURE_CATCHUP      = '0'
    VICTORY_TEXTURE_STAGE_MS     = '16'
    VICTORY_LEVELS_ON_DEMAND     = '0'
    VICTORY_PRELUDE_UPLOADS      = '1'
    VICTORY_SHOW_NEW_LATER       = '1'
    VICTORY_POOL_SMALL           = '0'
    VICTORY_TABLED_REREAD        = '1'
    VICTORY_QUEUE_HOST_TEXTURES  = '0'
    VICTORY_TEXSPK_PASS_MS       = '8'
    VICTORY_PASSES_HOT           = '1'
    VICTORY_SUBMIT_SPLIT         = '1'
    VICTORY_ASK_FIRST            = '1'
    VICTORY_OFF_LINE             = '1'
    VICTORY_FAULT_UNLOCKED       = '1'
    VICTORY_STORE_BESIDE         = '1'
    VICTORY_GUARD_HOT            = '50'
    VICTORY_HEAP_SYNC_FIRST      = '1'
    VICTORY_SYNC_IN_PLACE        = '1'
    VICTORY_SPANS_QUICK          = '1'
    VICTORY_SYNC_FINE            = '1'
    VICTORY_HEAP_SYNC_AT_SUBMIT  = '1'
    VICTORY_HELPER_PRIORITY      = '1'
    VICTORY_AMBIENT              = '0.8'
    VICTORY_AMBIENT_AIR          = '1.5'
    VICTORY_AMBIENT_SPECULAR     = '1'
    VICTORY_EARLY_DEPTH          = '1'
    VICTORY_LEAVE_OUT            = '02384a60fda6f2d0,731a39171b568298'
    VICTORY_PIPELINE_BOOK        = '1'
}

if ($Dlss -ne 'off' -and $StreamlineDir) {
    $settings.VICTORY_DLSS = '1'
    $settings.VICTORY_DLSS_MODE = $Dlss
    $settings.VICTORY_STREAMLINE_DIR = $StreamlineDir
}
if (-not $NoFsrFrameGen -and $FidelityFxDir) {
    $settings.VICTORY_FSR_FRAMEGEN = '1'
    $settings.VICTORY_FIDELITYFX_DIR = $FidelityFxDir
    $settings.VICTORY_FG_RECT = 'auto'
    $settings.VICTORY_FG_BARS_CLEAR = '1'
}
$controlsFile = Join-Path $env:LOCALAPPDATA 'foxhound\controls.txt'
if (Test-Path -LiteralPath $controlsFile) {
    $settings.VICTORY_CONTROLS_FILE = $controlsFile
}

switch ($Profile) {
    'stock-fsr3' {
        # Pure stock baseline with FSR 3 enabled
    }
    'phase0-probe' {
        # Phase 0: read-only VRAM accounting + safe in-place driver probe
        $settings.VICTORY_CARD_ACCOUNTING = '1'
        $settings.VICTORY_INPLACE_PROBE   = '1'
    }
    'phase1-sharp-6gb' {
        # DEPRECATED (kept for reproducibility): LEVELS_ON_DEMAND=1 disables VICTORY_HELD_LEVELS in resource.rs:1345,
        # exploding <4 MiB textures from 2.7 GB to 7.2 GB and starving tiled textures to 0 MB.
        $settings.VICTORY_CARD_ACCOUNTING = '1'
        $settings.VICTORY_CARD_BUFFERS_MB = '512'
        $settings.VICTORY_EXACT_POOL_MB   = '128'
        $settings.VICTORY_LEVELS_ON_DEMAND = '1'
        $settings.VICTORY_LEVELS_MIN_KB   = '4096'
    }
    'phase1b-vram-clean' {
        # Keep LEVELS_ON_DEMAND=0 so VICTORY_HELD_LEVELS stays ON (100% sharp clothing/faces),
        # while reclaiming ~620 MB from card buffers + exact pool and tightening idle VRAM eviction
        # so usage stays strictly under WDDM's 5,206 MB budget.
        $settings.VICTORY_CARD_ACCOUNTING = '1'
        $settings.VICTORY_LEVELS_ON_DEMAND = '0'
        $settings.VICTORY_CARD_BUFFERS_MB = '384'
        $settings.VICTORY_EXACT_POOL_MB   = '128'
        $settings.VICTORY_TEXTURE_KEEP    = '0'
    }
    'phase1b-inplace1' {
        # phase1b-vram-clean + Stage 1 zero-copy for private memory windows (validated by phase0-probe)
        $settings.VICTORY_CARD_ACCOUNTING = '1'
        $settings.VICTORY_LEVELS_ON_DEMAND = '0'
        $settings.VICTORY_CARD_BUFFERS_MB = '384'
        $settings.VICTORY_EXACT_POOL_MB   = '128'
        $settings.VICTORY_TEXTURE_KEEP    = '0'
        $settings.VICTORY_INPLACE         = '1'
    }
    'phase1c-inplace1' {
        # Clean Stage 1 zero-copy test (no accounting overhead, default 942 MB card buffers,
        # HELD_LEVELS ON for sharp clothing, and specular estimate off to fix indoor blue glare)
        $settings.VICTORY_INPLACE          = '1'
        $settings.VICTORY_AMBIENT_SPECULAR = '0'
    }
    'phase2-patch1-vram' {
        # Compiled fork Patch #1: HELD_LEVELS + LEVELS_ON_DEMAND (>= 4 MiB) working together
        # with safe room_lately() fallback (zero black tiles, sharp clothing) + Stage 1 zero-copy
        $settings.VICTORY_LEVELS_ON_DEMAND = '1'
        $settings.VICTORY_LEVELS_MIN_KB    = '4096'
        $settings.VICTORY_INPLACE          = '1'
    }
    'phase2-unified-sections' {
        # Compiled fork Patch #1 + Patch #2 (Stage 1 + SEC_COMMIT page pool zero-copy sections)
        $settings.VICTORY_LEVELS_ON_DEMAND = '1'
        $settings.VICTORY_LEVELS_MIN_KB    = '4096'
        $settings.VICTORY_XMEM_COMMIT      = '1'
        $settings.VICTORY_INPLACE          = '1'
        $settings.VICTORY_INPLACE_SECTIONS = '1'
    }
    'phase2-unified-full' {
        # Compiled fork Patch #1 + Patch #2 (Stage 2: private + section title buffers zero-copy;
        # VICTORY_LATE_WAIT=0 required by inplace.rs for Stage 2 safety)
        $settings.VICTORY_LEVELS_ON_DEMAND = '1'
        $settings.VICTORY_LEVELS_MIN_KB    = '4096'
        $settings.VICTORY_XMEM_COMMIT      = '1'
        $settings.VICTORY_INPLACE          = '2'
        $settings.VICTORY_INPLACE_SECTIONS = '1'
        $settings.VICTORY_LATE_WAIT        = '0'
    }
    'phase3-30fps-target' {
        # Compiled fork Patch #1 + #2 + #3 (16 MiB packed texture pool, water light pass cut -15 ms GPU,
        # no FSR 3 FG to preserve ~500 MB VRAM headroom, pipeline pre-warming, and AVX2 build)
        $settings.VICTORY_LEVELS_ON_DEMAND = '1'
        $settings.VICTORY_LEVELS_MIN_KB    = '4096'
        $settings.VICTORY_XMEM_COMMIT      = '1'
        $settings.VICTORY_INPLACE          = '1'
        $settings.VICTORY_INPLACE_SECTIONS = '1'
        $settings.VICTORY_TEXTURE_BLOCK_MB = '16'
        $settings.VICTORY_POOL_PACK        = '1'
        $settings.VICTORY_TEXSPK_PASS_MS   = '16'
        $settings.VICTORY_AMBIENT_SPECULAR = '0'
        $settings.VICTORY_LEAVE_OUT        = '02384a60fda6f2d0,731a39171b568298,5dc3b25986622949,6f225b641c5b0708'
        $settings.Remove('VICTORY_FSR_FRAMEGEN')
        $settings.Remove('VICTORY_FIDELITYFX_DIR')
        $settings.Remove('VICTORY_FG_RECT')
        $settings.Remove('VICTORY_FG_BARS_CLEAR')
    }
    'phase4-vram-unblocked' {
        # Compiled fork Patch #1..#4: breaks let_go_idle vs VICTORY_ROOM_REAL deadlock on fragmented
        # 16 MiB pools, restores VICTORY_AMBIENT_SPECULAR=1 to eliminate indoor sky-miss snow, and
        # keeps FSR 3 FG disabled for clean base-FPS / VRAM validation.
        $settings.VICTORY_LEVELS_ON_DEMAND = '1'
        $settings.VICTORY_LEVELS_MIN_KB    = '4096'
        $settings.VICTORY_XMEM_COMMIT      = '1'
        $settings.VICTORY_INPLACE          = '1'
        $settings.VICTORY_INPLACE_SECTIONS = '1'
        $settings.VICTORY_TEXTURE_BLOCK_MB = '16'
        $settings.VICTORY_POOL_PACK        = '1'
        $settings.VICTORY_TEXSPK_PASS_MS   = '16'
        $settings.VICTORY_AMBIENT_SPECULAR = '1'
        $settings.VICTORY_LEAVE_OUT        = '02384a60fda6f2d0,731a39171b568298,5dc3b25986622949,6f225b641c5b0708'
        $settings.Remove('VICTORY_FSR_FRAMEGEN')
        $settings.Remove('VICTORY_FIDELITYFX_DIR')
        $settings.Remove('VICTORY_FG_RECT')
        $settings.Remove('VICTORY_FG_BARS_CLEAR')
    }
    'phase4-30fps-smooth' {
        # Phase 4 Patch #1..#4 + FSR 3 Frame Generation (pass -FidelityFxDir to enable 2x smoothing).
        $settings.VICTORY_LEVELS_ON_DEMAND = '1'
        $settings.VICTORY_LEVELS_MIN_KB    = '4096'
        $settings.VICTORY_XMEM_COMMIT      = '1'
        $settings.VICTORY_INPLACE          = '1'
        $settings.VICTORY_INPLACE_SECTIONS = '1'
        $settings.VICTORY_TEXTURE_BLOCK_MB = '16'
        $settings.VICTORY_POOL_PACK        = '1'
        $settings.VICTORY_TEXSPK_PASS_MS   = '16'
        $settings.VICTORY_AMBIENT_SPECULAR = '1'
        $settings.VICTORY_LEAVE_OUT        = '02384a60fda6f2d0,731a39171b568298,5dc3b25986622949,6f225b641c5b0708'
    }
}

foreach ($k in $More.Keys) { $settings[$k] = $More[$k] }

# Clear stale VICTORY_* vars except path overrides.
$keepPaths = 'VICTORY_CONFIG', 'VICTORY_GAME_DIR', 'VICTORY_CACHE_DIR', 'VICTORY_DATA_DIR'
Get-ChildItem Env:VICTORY_* -ErrorAction SilentlyContinue | Where-Object { $_.Name -notin $keepPaths } | ForEach-Object { Remove-Item "Env:$($_.Name)" }
foreach ($k in $settings.Keys) { Set-Item "Env:$k" $settings[$k] }

$logs = Join-Path $env:LOCALAPPDATA 'victory\logs'
New-Item -ItemType Directory -Force $logs | Out-Null

if (-not $NoPrepare) {
    $env:VICTORY_HOST_WAVE = '32'
    Push-Location $repo
    try {
        $exeInfo = Get-Item $VictoryExe
        $shaderSwitchKeys = 'VICTORY_EARLY_DEPTH', 'VICTORY_WAVE_WIDE', 'VICTORY_HOST_FLOAT'
        $shaderSwitches = ($shaderSwitchKeys | Sort-Object | ForEach-Object { "$_=$($settings[$_])" }) -join ' '
        $stamp = "$($exeInfo.Length) $($exeInfo.LastWriteTimeUtc.Ticks) $env:VICTORY_HOST_WAVE $shaderSwitches"
        $stampFile = Join-Path $env:LOCALAPPDATA 'victory\prepared-bench6gb.txt'
        if ((Get-Content $stampFile -Raw -ErrorAction SilentlyContinue) -ne $stamp) {
            Write-Host 'Translating the title''s shaders (once per build: uses CPU)...' -ForegroundColor Cyan
            & $VictoryExe shaders (Split-Path -Parent $Exe) 2>&1 | ForEach-Object { $l = "$_"; if ($l -match '^\d+ shaders in the cache') { Write-Host "  $l" } elseif ($l -notmatch '^\d{4}-\d\d-\d\dT') { $l } } | Select-Object -Last 3
            if ($LASTEXITCODE -eq 0) { [IO.File]::WriteAllText($stampFile, $stamp) }
        }
        Write-Host 'Pre-warming known pipelines (prevents missing interior walls)...' -ForegroundColor Cyan
        & $VictoryExe warm 2>&1 | ForEach-Object { $l = "$_"; if ($l -match '^\d+ of \d+') { Write-Host "  $l" } elseif ($l -notmatch '^\d{4}-\d\d-\d\dT') { $l } } | Select-Object -Last 2
    } finally {
        Pop-Location
        Remove-Item Env:VICTORY_HOST_WAVE -ErrorAction SilentlyContinue
    }
}

$log = Join-Path $logs ("bench6gb-$Profile-{0:yyyyMMdd-HHmmss}.log" -f (Get-Date))

Write-Host "=== foxhound 6GB Benchmark ($Profile) ===" -ForegroundColor Cyan
Write-Host "Binary:     $VictoryExe"
Write-Host "DLSS:       $Dlss (Streamline: $StreamlineDir)"
Write-Host "FSR 3 FG:   $(-not $NoFsrFrameGen) (FidelityFX: $FidelityFxDir)"
Write-Host "Log file:   $log"
Write-Host "Play 2-3 minutes in the same scene (e.g. Jason's house + outside), then press Alt+F4 to close cleanly." -ForegroundColor Yellow

$writer = [IO.StreamWriter]::new($log, $false, [Text.UTF8Encoding]::new($false))
$writer.AutoFlush = $true
$writer.WriteLine("# profile=$Profile binary=$VictoryExe switches: " + (($settings.GetEnumerator() | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join ' '))

Push-Location $repo
try {
    & $VictoryExe run $Exe --console series-s --execute 2>&1 | ForEach-Object {
        $line = "$_"
        $writer.WriteLine($line)
    }
} finally {
    Pop-Location
    $writer.Dispose()
}

Write-Host "`n=== SUMMARY ($Profile) ===" -ForegroundColor Green
Write-Host "--- Card Clock & Submitting Thread (last 2) ---"
Select-String -Path $log -Pattern "the card's clock per frame:|preparing per frame, the submitting thread:" | Select-Object -Last 4 | ForEach-Object { $_.Line }
Write-Host "--- VRAM Accounting (last 3) ---"
Select-String -Path $log -Pattern "card accounting|the texture queue's room:|WAIT_RESIDENT|no room for new ones" | Select-Object -Last 6 | ForEach-Object { $_.Line }
Write-Host "--- In-Place Probe / Stats ---"
Select-String -Path $log -Pattern "inplace|OpenExistingHeap|in-place" -CaseSensitive:$false | Select-Object -Last 8 | ForEach-Object { $_.Line }
Write-Host "Full log saved to: $log" -ForegroundColor Cyan
