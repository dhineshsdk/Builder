function Read-SdkUpdateConfig([string]$BinDir) {
    $configPath = Join-Path $BinDir 'update-config.json'
    $result = @{ version = '1.2.0'; repo = '' }
    if (-not (Test-Path -LiteralPath $configPath)) { return $result }
    try {
        $raw = [IO.File]::ReadAllText($configPath)
        $parsed = $raw | ConvertFrom-Json
        if ($parsed.version) { $result.version = ([string]$parsed.version).Trim() }
        if ($null -ne $parsed.repo) { $result.repo = ([string]$parsed.repo).Trim() }
    } catch {
        # Fall back to defaults if update-config.json is malformed.
    }
    return $result
}

function Write-SdkUpdateConfig([string]$BinDir, [hashtable]$Config) {
    $configPath = Join-Path $BinDir 'update-config.json'
    $payload = [ordered]@{
        version = if ($Config.version) { [string]$Config.version } else { '1.2.0' }
        repo    = if ($null -ne $Config.repo) { [string]$Config.repo } else { '' }
    }
    $text = ($payload | ConvertTo-Json -Depth 2) + "`n"
    $encoding = [Text.UTF8Encoding]::new($false)
    if ((Test-Path -LiteralPath $configPath) -and ([IO.File]::ReadAllText($configPath) -ceq $text)) { return }
    $temporary = "$configPath.$([guid]::NewGuid().ToString('N')).tmp"
    [IO.File]::WriteAllText($temporary, $text, $encoding)
    if (Test-Path -LiteralPath $configPath) {
        [IO.File]::Replace($temporary, $configPath, [NullString]::Value)
    } else {
        [IO.File]::Move($temporary, $configPath)
    }
}

function Normalize-SdkRepo([string]$InputRepo) {
    if ([string]::IsNullOrWhiteSpace($InputRepo)) { return '' }
    $norm = $InputRepo.Trim()
    $norm = $norm -replace '^https?://github\.com/', ''
    $norm = $norm.Trim('/')
    $norm = $norm -replace '\.git$', ''
    $norm = $norm.Trim('/')
    if ($norm -notmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') {
        throw "Invalid GitHub repository '$InputRepo'. Expected format: owner/repo"
    }
    return $norm
}

function ConvertTo-SdkVersion([string]$Raw) {
    $clean = ($Raw -replace '^[vV]', '').Trim()
    $clean = $clean -replace '[-+].*$', ''
    if ($clean -match '^\d+$') { $clean = "$clean.0.0" }
    elseif ($clean -match '^\d+\.\d+$') { $clean = "$clean.0" }
    return [version]$clean
}

function Compare-SdkVersion([string]$Current, [string]$Latest) {
    $vCurrent = ConvertTo-SdkVersion $Current
    $vLatest = ConvertTo-SdkVersion $Latest
    if ($vLatest -gt $vCurrent) { return 1 }
    if ($vLatest -lt $vCurrent) { return -1 }
    return 0
}

function Get-SdkLatestRelease([string]$Repo) {
    $normRepo = Normalize-SdkRepo $Repo
    if (-not $normRepo) {
        throw 'Enter a GitHub repository (owner/repo) first.'
    }
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $uri = "https://api.github.com/repos/$normRepo/releases/latest"
    $headers = @{
        'User-Agent' = 'SDK-Build-Launcher'
        'Accept'     = 'application/vnd.github+json'
    }
    $release = Invoke-RestMethod -Uri $uri -Headers $headers -TimeoutSec 15

    $zipAssets = @($release.assets | Where-Object { $_.name -match '\.zip$' })
    $preferred = $zipAssets | Where-Object { $_.name -match 'launcher|bin' } | Select-Object -First 1
    if (-not $preferred) { $preferred = $zipAssets | Where-Object { $_.name -match 'windows-FULL' } | Select-Object -First 1 }
    if (-not $preferred) { $preferred = $zipAssets | Where-Object { $_.name -match 'windows' -and $_.name -notmatch 'amd|linux' } | Select-Object -First 1 }
    if (-not $preferred) { $preferred = $zipAssets | Select-Object -First 1 }

    $assetName = if ($preferred) { [string]$preferred.name } else { 'source-archive.zip' }
    $downloadUrl = if ($preferred) { [string]$preferred.browser_download_url } else { [string]$release.zipball_url }
    if (-not $downloadUrl) {
        throw "Release $($release.tag_name) has no downloadable zip archive."
    }

    return @{
        Tag         = [string]$release.tag_name
        Version     = ([string]$release.tag_name -replace '^[vV]', '')
        Name        = [string]$release.name
        Notes       = [string]$release.body
        AssetName   = $assetName
        DownloadUrl = $downloadUrl
        HtmlUrl     = [string]$release.html_url
    }
}

function Invoke-SdkArchiveInstall([string]$PackageDir, [string]$TargetSubDir, [string]$DownloadUrl, [bool]$UpdateRootEntrypoints) {
    $tempDir = Join-Path $env:TEMP ("sdk-build-update-" + [guid]::NewGuid().ToString('N'))
    $zipPath = Join-Path $tempDir 'update.zip'
    $extractDir = Join-Path $tempDir 'extracted'
    New-Item -ItemType Directory -Path $extractDir -Force | Out-Null

    try {
        $uriObj = [Uri]$DownloadUrl
        if ($uriObj.IsFile) {
            Copy-Item -LiteralPath $uriObj.LocalPath -Destination $zipPath -Force
        } else {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            Invoke-WebRequest -Uri $DownloadUrl -Headers @{ 'User-Agent' = 'SDK-Build-Launcher' } -OutFile $zipPath -UseBasicParsing -TimeoutSec 120
        }

        Expand-Archive -LiteralPath $zipPath -DestinationPath $extractDir -Force

        $root = $extractDir
        $topFiles = @(Get-ChildItem -LiteralPath $root -File)
        $topDirs = @(Get-ChildItem -LiteralPath $root -Directory)
        if ($topFiles.Count -eq 0 -and $topDirs.Count -eq 1) {
            $root = $topDirs[0].FullName
        }

        $srcBin = Join-Path $root 'bin'
        if (-not (Test-Path -LiteralPath $srcBin -PathType Container)) {
            if ((Test-Path -LiteralPath (Join-Path $root 'larp.exe')) -or
                (Test-Path -LiteralPath (Join-Path $root 'launcher.xaml')) -or
                (Test-Path -LiteralPath (Join-Path $root 'setup.ps1'))) {
                $srcBin = $root
            } else {
                throw 'Update archive does not contain a bin folder or runtime files.'
            }
        }

        $dstDir = Join-Path $PackageDir $TargetSubDir
        New-Item -ItemType Directory -Path $dstDir -Force | Out-Null

        foreach ($item in Get-ChildItem -LiteralPath $srcBin -Recurse -File) {
            $rel = $item.FullName.Substring($srcBin.Length).TrimStart('\', '/')
            if ($rel -ieq 'update-config.json' -or $rel -ieq 'builds.json') { continue }
            $destFile = Join-Path $dstDir $rel
            $destParent = Split-Path -Parent $destFile
            if (-not (Test-Path -LiteralPath $destParent)) {
                New-Item -ItemType Directory -Path $destParent -Force | Out-Null
            }
            Copy-Item -LiteralPath $item.FullName -Destination $destFile -Force
        }

        if ($UpdateRootEntrypoints) {
            $cmdSrc = Join-Path $root 'Play SDK Build.cmd'
            if (Test-Path -LiteralPath $cmdSrc -PathType Leaf) {
                Copy-Item -LiteralPath $cmdSrc -Destination (Join-Path $PackageDir 'Play SDK Build.cmd') -Force
            }

            $exeSrc = Join-Path $root 'SDK Build Launcher.exe'
            if (Test-Path -LiteralPath $exeSrc -PathType Leaf) {
                $exeDst = Join-Path $PackageDir 'SDK Build Launcher.exe'
                try {
                    Copy-Item -LiteralPath $exeSrc -Destination $exeDst -Force -ErrorAction Stop
                } catch [IO.IOException] {
                    $exeNew = "$exeDst.new"
                    Copy-Item -LiteralPath $exeSrc -Destination $exeNew -Force
                    $swapCmd = "ping -n 2 127.0.0.1 >nul & move /y `"$exeNew`" `"$exeDst`""
                    Start-Process -FilePath 'cmd.exe' -ArgumentList '/c', $swapCmd -WindowStyle Hidden
                }
            }

            $srcMods = Join-Path $root 'mods'
            if (Test-Path -LiteralPath $srcMods -PathType Container) {
                $dstMods = Join-Path $PackageDir 'mods'
                New-Item -ItemType Directory -Path $dstMods -Force | Out-Null
                foreach ($mf in Get-ChildItem -LiteralPath $srcMods -Recurse -File) {
                    $mRel = $mf.FullName.Substring($srcMods.Length).TrimStart('\', '/')
                    $mTarget = Join-Path $dstMods $mRel
                    $mParent = Split-Path -Parent $mTarget
                    if (-not (Test-Path -LiteralPath $mParent)) { New-Item -ItemType Directory -Path $mParent -Force | Out-Null }
                    Copy-Item -LiteralPath $mf.FullName -Destination $mTarget -Force
                }
            }
        }
    } finally {
        if (Test-Path -LiteralPath $tempDir) {
            Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

function Install-SdkUpdate([string]$PackageDir, [string]$DownloadUrl, [string]$NewVersion, [string]$Repo) {
    Invoke-SdkArchiveInstall $PackageDir 'bin' $DownloadUrl $true
    $normRepo = if ($Repo) { Normalize-SdkRepo $Repo } else { '' }
    Write-SdkUpdateConfig (Join-Path $PackageDir 'bin') @{ version = $NewVersion; repo = $normRepo }
    return @{ Success = $true; Version = $NewVersion }
}

function New-SdkBuildId([string]$Name, [array]$ExistingIds) {
    $slug = ($Name.Trim().ToLowerInvariant() -replace '[^a-z0-9._-]+', '-').Trim('-')
    if (-not $slug) { $slug = 'build' }
    $existing = @{}
    foreach ($id in $ExistingIds) {
        if ($id) { $existing[([string]$id).ToLowerInvariant()] = $true }
    }
    if (-not $existing.ContainsKey($slug)) { return $slug }
    $n = 2
    while ($existing.ContainsKey("$slug-$n")) { $n++ }
    return "$slug-$n"
}

function Read-SdkBuilds([string]$BinDir) {
    $buildsPath = Join-Path $BinDir 'builds.json'
    $list = [Collections.Generic.List[hashtable]]::new()
    $active = 'default'

    if (Test-Path -LiteralPath $buildsPath) {
        try {
            $parsed = ([IO.File]::ReadAllText($buildsPath)) | ConvertFrom-Json
            if ($parsed.activeBuild) { $active = ([string]$parsed.activeBuild).Trim() }
            foreach ($entry in @($parsed.builds)) {
                if (-not $entry -or -not $entry.id) { continue }
                $id = ([string]$entry.id).Trim()
                $list.Add(@{
                    id      = $id
                    name    = if ($entry.name) { ([string]$entry.name).Trim() } else { $id }
                    version = if ($entry.version) { ([string]$entry.version).Trim() } else { '0.0.0' }
                    repo    = if ($null -ne $entry.repo) { ([string]$entry.repo).Trim() } else { '' }
                    path    = if ($entry.path) { ([string]$entry.path).Trim() } else { if ($id -eq 'default') { 'bin' } else { "builds\$id" } }
                    cache   = if ($entry.cache) { ([string]$entry.cache).Trim() } else { if ($id -eq 'default') { 'cache' } else { "cache\$id" } }
                })
            }
        } catch {
            $list.Clear()
        }
    }

    if ($list.Count -eq 0) {
        $legacy = Read-SdkUpdateConfig $BinDir
        $list.Add(@{
            id      = 'default'
            name    = 'SDK Build'
            version = $legacy.version
            repo    = $legacy.repo
            path    = 'bin'
            cache   = 'cache'
        })
        $active = 'default'
    }

    return @{ activeBuild = $active; builds = $list }
}

function Write-SdkBuilds([string]$BinDir, [hashtable]$Config) {
    $buildsPath = Join-Path $BinDir 'builds.json'
    $entries = @()
    foreach ($b in $Config.builds) {
        $entries += [ordered]@{
            id      = [string]$b.id
            name    = [string]$b.name
            version = [string]$b.version
            repo    = if ($null -ne $b.repo) { [string]$b.repo } else { '' }
            path    = [string]$b.path
            cache   = [string]$b.cache
        }
    }
    $payload = [ordered]@{
        activeBuild = [string]$Config.activeBuild
        builds      = $entries
    }
    $text = ($payload | ConvertTo-Json -Depth 5) + "`n"
    $encoding = [Text.UTF8Encoding]::new($false)
    if ((Test-Path -LiteralPath $buildsPath) -and ([IO.File]::ReadAllText($buildsPath) -ceq $text)) { return }
    $temporary = "$buildsPath.$([guid]::NewGuid().ToString('N')).tmp"
    [IO.File]::WriteAllText($temporary, $text, $encoding)
    if (Test-Path -LiteralPath $buildsPath) {
        [IO.File]::Replace($temporary, $buildsPath, [NullString]::Value)
    } else {
        [IO.File]::Move($temporary, $buildsPath)
    }
}

function Get-SdkActiveBuild([hashtable]$Config) {
    foreach ($b in $Config.builds) {
        if ($b.id -eq $Config.activeBuild) { return $b }
    }
    return $Config.builds[0]
}

function Resolve-SdkBuildDir([string]$PackageDir, [hashtable]$Build) {
    return Join-Path $PackageDir $Build.path
}

function Resolve-SdkBuildCacheDir([string]$PackageDir, [hashtable]$Build) {
    return Join-Path $PackageDir $Build.cache
}

function Test-SdkBuildInstalled([string]$PackageDir, [hashtable]$Build) {
    return Test-Path -LiteralPath (Join-Path (Resolve-SdkBuildDir $PackageDir $Build) 'larp.exe')
}

function Install-SdkBuildUpdate([string]$PackageDir, [hashtable]$Build, [string]$DownloadUrl, [string]$NewVersion) {
    $isDefault = ($Build.id -eq 'default')
    Invoke-SdkArchiveInstall $PackageDir $Build.path $DownloadUrl $isDefault
    return @{ Success = $true; Version = $NewVersion }
}

$script:precompileSupportCache = @{}

function Test-SdkSupportsPrecompile([string]$BuildDir) {
    $exe = Join-Path $BuildDir 'larp.exe'
    if (-not (Test-Path -LiteralPath $exe)) { return $false }
    $info = Get-Item -LiteralPath $exe
    $cacheKey = "$($info.FullName)|$($info.LastWriteTimeUtc.Ticks)"
    if ($script:precompileSupportCache.ContainsKey($cacheKey)) {
        return [bool]$script:precompileSupportCache[$cacheKey]
    }
    $supported = $false
    $proc = $null
    try {
        $psi = [Diagnostics.ProcessStartInfo]::new()
        $psi.FileName = $exe
        $psi.Arguments = '--help'
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $proc = [Diagnostics.Process]::Start($psi)
        $out = $proc.StandardOutput.ReadToEnd()
        $null = $proc.WaitForExit(3000)
        $supported = ($out -match '(?m)^\s+precompile\b')
    } catch {
        $supported = $false
    } finally {
        if ($proc) { $proc.Dispose() }
    }
    $script:precompileSupportCache[$cacheKey] = $supported
    return $supported
}
