param([ValidateSet('Launcher', 'Setup', 'Play', 'Check', 'Bind', 'Warm', 'WarmFull')][string]$Mode = 'Launcher')

$ErrorActionPreference = 'Stop'
$bin = $PSScriptRoot
$package = Split-Path -Parent $bin
. (Join-Path $bin 'updater.ps1')
. (Join-Path $bin 'mods.ps1')
$buildsConfig = Read-SdkBuilds $bin
$activeBuild = Get-SdkActiveBuild $buildsConfig
$buildDir = Resolve-SdkBuildDir $package $activeBuild
$cacheDir = Resolve-SdkBuildCacheDir $package $activeBuild
$runner = Join-Path $buildDir 'larp.exe'
$gameDirFile = Join-Path $package 'game-dir.txt'
$gameDir = if (Test-Path -LiteralPath $gameDirFile) {
    ((Get-Content -LiteralPath $gameDirFile -TotalCount 1) -join '').Trim()
} else { '' }
$title = if ($gameDir) { Join-Path $gameDir 'game_scarlett_master.exe' } else { '' }
$data = Join-Path $package 'data'
$profilePath = Join-Path $data '7952987A\settings.ini'
if (-not (Test-Path -LiteralPath $profilePath)) { throw "Missing $profilePath" }

function Assert-SdkBuildFiles([string]$Dir) {
    $required = @(
        (Join-Path $Dir 'larp.exe'),
        (Join-Path $Dir 'dlss\nvngx_dlss.dll'),
        (Join-Path $Dir 'D3D12\D3D12Core.dll'),
        (Join-Path $Dir 'shader-replace')
    )
    foreach ($path in $required) {
        if (-not (Test-Path -LiteralPath $path)) { throw "Missing $path" }
    }
}

if ($Mode -notin 'Launcher','Setup') {
    Assert-SdkBuildFiles $buildDir
    if (-not $title -or -not (Test-Path -LiteralPath $title)) {
        throw "Missing game_scarlett_master.exe in '$gameDir'. Update $gameDirFile or run the launcher to set the game folder."
    }
}

$options = @{ console = 'series-x'; frame_rate = '25'; stream_budget = '5800'; recording_threads = 'default'
    keyboard = 'on'; shader_wait = 'full'; ray_tracing = 'full'; graphics = 'default'; menyoo = 'on' }
$optionFile = Join-Path $package 'options.ini'
foreach ($line in Get-Content -LiteralPath $optionFile) {
    $entry = ($line -replace '[;#].*$', '').Trim()
    if (-not $entry) { continue }
    $key, $value = $entry -split '=', 2 | ForEach-Object { $_.Trim().ToLowerInvariant() }
    if ($null -eq $value -or -not $options.ContainsKey($key)) { throw "Invalid option in ${optionFile}: $line" }
    $options[$key] = $value
}
$allowed = @{ console = '^series-[xs]$'; frame_rate = '^(2[5-9]|30|40|60)$'; stream_budget = '^(default|[1-9][0-9]{0,6})$'
    recording_threads = '^(default|[5-8])$'; keyboard = '^(on|off)$'; shader_wait = '^(full|skip)$'
    ray_tracing = '^(full|reduced|off)$'; graphics = '^(default|ultra)$'; menyoo = '^(on|off)$' }
foreach ($key in $allowed.Keys) {
    if ($options[$key] -notmatch $allowed[$key]) { throw "Invalid value for $key in $optionFile" }
}

. (Join-Path $bin 'setup.ps1')
$profile = Read-SdkProfile $profilePath
$migration = @{}
if (!$profile.resolution -or $profile.resolution -eq 'default') { $migration.resolution = '1920x1080' }
if (!$profile.frame_rate -or $profile.frame_rate -eq 'default') { $migration.frame_rate = $options.frame_rate }
foreach ($key in $migration.Keys) { $profile[$key] = $migration[$key] }

if ($Mode -eq 'Check') {
    Write-Host "SDK Build ready [$($activeBuild.name) v$($activeBuild.version)]. $($profile.resolution), $($profile.frame_rate) FPS cap, $($options.console), Menyoo $($options.menyoo)."
    exit 0
}

if ($Mode -in 'Launcher','Setup','Play') {
    $running = Get-Process -Name larp -ErrorAction SilentlyContinue | Where-Object Path -eq $runner
    if ($running) { throw 'Close the current SDK Build session before starting another.' }
    if ($Mode -in 'Launcher','Setup') {
        $selected = Show-SdkSetup $profile $options ($Mode -eq 'Launcher') $gameDir
        if ($null -eq $selected) { exit 0 }
        Write-SdkProfile $profilePath $selected.Profile
        Write-SdkProfile $optionFile $selected.Options
        Write-SdkGameDir $gameDirFile $selected.GameDir
        $gameDir = $selected.GameDir
        $title = Join-Path $gameDir 'game_scarlett_master.exe'
        foreach ($key in $selected.Options.Keys) { $options[$key] = $selected.Options[$key] }
        foreach ($key in $selected.Profile.Keys) { $profile[$key] = $selected.Profile[$key] }
        $action = if ($selected.Action) { [string]$selected.Action } elseif ($selected.Play) { 'Play' } else { 'Save' }
        if ($action -eq 'Save') { exit 0 }
        $buildsConfig = Read-SdkBuilds $bin
        $activeBuild = Get-SdkActiveBuild $buildsConfig
        $buildDir = Resolve-SdkBuildDir $package $activeBuild
        $cacheDir = Resolve-SdkBuildCacheDir $package $activeBuild
        $runner = Join-Path $buildDir 'larp.exe'
        $runningSelected = Get-Process -Name larp -ErrorAction SilentlyContinue | Where-Object Path -eq $runner
        if ($runningSelected) { throw 'Close the current SDK Build session before starting another.' }
        Assert-SdkBuildFiles $buildDir
        if (-not (Test-Path -LiteralPath $title)) { throw "Missing $title" }
        $Mode = switch ($action) {
            'WarmQuick' { 'Warm' }
            'WarmFull'  { 'WarmFull' }
            default     { 'Play' }
        }
    } elseif ($migration.Count -gt 0) {
        Write-SdkProfile $profilePath $migration
    }
}

# The combined package keeps its own data, cache and logs.
New-Item -ItemType Directory -Path $cacheDir -Force | Out-Null
$keepNvidiaShadow = $env:LARP_NVIDIA_SHADOW_REPLACE
Get-ChildItem env:LARP_* -ErrorAction SilentlyContinue | ForEach-Object { Remove-Item "env:$($_.Name)" -ErrorAction SilentlyContinue }
if ($keepNvidiaShadow) { $env:LARP_NVIDIA_SHADOW_REPLACE = $keepNvidiaShadow }
$extraEnv = Join-Path $buildDir 'extra-env.txt'
if (Test-Path -LiteralPath $extraEnv) {
    foreach ($ln in Get-Content -LiteralPath $extraEnv) {
        if ($ln -match '^\s*(LARP_\w+)\s*=\s*(.*?)\s*$') {
            Set-Item -Path "env:$($Matches[1])" -Value $Matches[2]
        }
    }
}
$env:LARP_GAME_DIR = $gameDir
$env:LARP_CACHE_DIR = $cacheDir
$env:LARP_DATA_DIR = $data
$env:LARP_DLSS_PATH = Join-Path $buildDir 'dlss'
$env:LARP_FSR_PATH = Join-Path $buildDir 'fsr'
$env:MENYOO_DX12 = if ($Mode -eq 'Play' -and $options.menyoo -eq 'on') { '1' } else { '0' }
if ($profile.resolution -and $profile.resolution -ne 'default') { $env:LARP_RESOLUTION = [string]$profile.resolution }
if ($profile.frame_rate -and $profile.frame_rate -ne 'default') { $env:LARP_FRAME_RATE = [string]$profile.frame_rate }
if ($profile.upscaler_mode -eq 'native' -and $activeBuild.id -eq 'gimzzy-3.0') { $env:LARP_UPSCALER_SCALE = 'quality' }
if ($options.ray_tracing -in 'reduced', 'off') { $env:LARP_RAY_TRACING = $options.ray_tracing }
if ($options.graphics -eq 'ultra') { $env:LARP_GRAPHICS = 'ultra' }
if ($options.recording_threads -ne 'default') { $env:LARP_SUBRENDER_WORKERS = $options.recording_threads }
if ($options.keyboard -eq 'on') {
    $bindingsPath = Join-Path $buildDir 'bindings.ini'
    if (-not (Test-Path -LiteralPath $bindingsPath)) { $bindingsPath = Join-Path $bin 'bindings.ini' }
    $env:LARP_MNK_BINDINGS = $bindingsPath
}
if ($options.shader_wait -eq 'skip') { $env:LARP_PIPELINE_WAIT = '0' }
$mfgDll = Join-Path $buildDir 'mfg\MFGUnlocker.dll'
if (Test-Path -LiteralPath $mfgDll) { $env:LARP_MFG_UNLOCKER_DLL = $mfgDll }

if ((Test-Path -LiteralPath (Join-Path $buildDir 'mods\Kerosene.asi')) -and -not (Test-Path -LiteralPath (Join-Path $package 'mods\Kerosene.asi'))) {
    Copy-SdkTreeMerge (Join-Path $buildDir 'mods') (Join-Path $package 'mods') @()
}

Set-Location -LiteralPath $package
$logs = Join-Path $package 'logs'
New-Item -ItemType Directory -Path $logs -Force | Out-Null

$log = Join-Path $logs ($Mode.ToLowerInvariant() + '.log')
if ($Mode -eq 'Play' -and (Test-Path -LiteralPath $log) -and (Get-Item -LiteralPath $log).Length -gt 0) {
    $histDir = Join-Path $logs 'history'
    New-Item -ItemType Directory -Path $histDir -Force | Out-Null
    $stamp = (Get-Item -LiteralPath $log).LastWriteTime.ToString('yyyyMMdd-HHmmss')
    Move-Item -LiteralPath $log -Destination (Join-Path $histDir "play-$stamp.log") -Force -ErrorAction SilentlyContinue
}

$hudProc = $null
$modsState = Read-SdkModsState $bin
$hudScript = Join-Path $bin 'Gear-Overlay.ps1'
$manualMod = Get-SdkModCatalog | Where-Object { $_.Id -eq 'manual-6' } | Select-Object -First 1
$manualStatus = if ($manualMod) { Get-SdkModStatus $package $buildDir $manualMod $modsState } else { $null }
if ($Mode -eq 'Play' -and $modsState.manual6HudEnabled -and $manualStatus -and $manualStatus.CompiledInBuild -and (Test-Path -LiteralPath $hudScript)) {
    $env:VICTORY_MANUAL_HUD = Join-Path $logs 'manual-hud.txt'
    $hudProc = Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-File', $hudScript) -PassThru
}

if ($Mode -in 'Warm','WarmFull') {
    if (-not (Test-SdkSupportsPrecompile $buildDir)) {
        [Console]::Error.WriteLine("$($activeBuild.name) does not support offline precompile. Shaders compile automatically when you click Play.")
        exit 1
    }
}

if ($Mode -eq 'Warm') {
    $arguments = @('precompile', '--used-only', '--if-needed', '--jobs', '6')
} elseif ($Mode -eq 'WarmFull') {
    $arguments = @('precompile', '--if-needed', '--jobs', '6')
} else {
    $arguments = @('run', ('"' + $title + '"'), '--console', $options.console)
    if ($Mode -eq 'Play') { $arguments += '--execute' }
    if ($options.stream_budget -ne 'default') { $arguments += @('--stream-budget', $options.stream_budget) }
    $arguments += @('--', '-skipToIIS')
}
Write-Host "SDK Build $Mode [$($activeBuild.name) v$($activeBuild.version)] ($($profile.resolution), $($profile.frame_rate) FPS). Log at $log"
$exitCode = 0
try {
    if ($Mode -in 'Warm','WarmFull') {
        $argStr = ($arguments | ForEach-Object { "'$_'" }) -join ', '
        $warmCmd = "`$ErrorActionPreference='Continue'; Write-Host 'Preloading shaders for $($activeBuild.name)...'; & '$runner' @($argStr) 2>&1 | Tee-Object -FilePath '$log'; exit `$LASTEXITCODE"
        $process = Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-Command', $warmCmd) -Wait -PassThru
        $exitCode = $process.ExitCode
    } else {
        $process = Start-Process -FilePath $runner -ArgumentList $arguments -NoNewWindow -PassThru `
            -RedirectStandardOutput $log -RedirectStandardError "$log.err"
        $null = $process.Handle
        $process.WaitForExit()
        if (Test-Path -LiteralPath "$log.err") {
            Get-Content -LiteralPath "$log.err" | Add-Content -LiteralPath $log
        }
        $exitCode = $process.ExitCode
    }
    if ($exitCode -ne 0 -and (Test-Path -LiteralPath $log)) {
        $tail = @(Get-Content -LiteralPath $log -ErrorAction SilentlyContinue | Where-Object { $_ -and $_.Trim() } | Select-Object -Last 12)
        if ($tail.Count -gt 0) {
            [Console]::Error.WriteLine(($tail -join "`n"))
        }
    }
    exit $exitCode
} finally {
    if ($hudProc -and -not $hudProc.HasExited) {
        Stop-Process -Id $hudProc.Id -Force -ErrorAction SilentlyContinue
    }
}
