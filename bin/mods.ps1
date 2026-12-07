function Get-SdkModCatalog {
    return @(
        @{
            Id           = 'menyoo'
            Name         = 'Menyoo DX12'
            Repo         = 'joeplenty/menyoo-dx12'
            DefaultTag   = 'v3.1.8'
            AssetPattern = 'Menyoo-DX12-.*Windows-x64\.zip$'
            Type         = 'dxgi'
            Hotkey       = 'F7 / RB + D-Pad Left'
            Desc         = 'Universal DX12 trainer & mod menu overlay (Schema v38).'
            Url          = 'https://github.com/joeplenty/menyoo-dx12/releases/tag/v3.1.8'
        },
        @{
            Id           = 'kerosene'
            Name         = 'Kerosene'
            Repo         = 'ACDevkit/Kerosene'
            DefaultTag   = 'v0.9.1-alpha'
            AssetPattern = 'Kerosene-.*-larp\.zip$'
            Type         = 'xinput'
            Hotkey       = 'F5'
            Desc         = 'Story-mode menu on ViceHook (spawning, player/weapons, bodyguards, loadouts).'
            Url          = 'https://github.com/ACDevkit/Kerosene/releases/tag/v0.9.1-alpha'
        },
        @{
            Id           = 'protagonist-swap'
            Name         = 'Protagonist Swap Mod'
            Repo         = 'Sweet-Victory/protagonist-swap-mod'
            DefaultTag   = 'alpha-1.4'
            AssetPattern = 'ProtagonistSwapMod.*\.zip$'
            Type         = 'winmm'
            Hotkey       = 'F5'
            Desc         = 'Play as side characters in place of Lucia or Jason with their own outfits.'
            Url          = 'https://github.com/Sweet-Victory/protagonist-swap-mod'
        },
        @{
            Id           = 'manual-6'
            Name         = 'Manual-6'
            Repo         = 'jackonick/Manual-6'
            DefaultTag   = 'main'
            AssetPattern = ''
            Type         = 'manual6'
            Hotkey       = 'B+X / B / X / LB'
            Desc         = 'Semi-realistic manual gearbox (Rust source mod) + optional Windows Gear HUD overlay.'
            Url          = 'https://github.com/jackonick/Manual-6'
        }
    )
}

function Read-SdkModsState([string]$BinDir) {
    $path = Join-Path $BinDir 'mods.json'
    $state = @{
        versions          = @{}
        manual6HudEnabled = $false
    }
    if (-not (Test-Path -LiteralPath $path)) { return $state }
    try {
        $parsed = ([IO.File]::ReadAllText($path)) | ConvertFrom-Json
        if ($parsed.versions) {
            foreach ($prop in $parsed.versions.PSObject.Properties) {
                $state.versions[$prop.Name] = [string]$prop.Value
            }
        }
        if ($null -ne $parsed.manual6HudEnabled) {
            $state.manual6HudEnabled = [bool]$parsed.manual6HudEnabled
        }
    } catch {
        # Fallback to defaults if mods.json is malformed.
    }
    return $state
}

function Write-SdkModsState([string]$BinDir, [hashtable]$State) {
    $path = Join-Path $BinDir 'mods.json'
    $versionsOrdered = [ordered]@{}
    if ($State.versions) {
        foreach ($k in ($State.versions.Keys | Sort-Object)) {
            $versionsOrdered[$k] = [string]$State.versions[$k]
        }
    }
    $payload = [ordered]@{
        versions          = $versionsOrdered
        manual6HudEnabled = [bool]$State.manual6HudEnabled
    }
    $text = ($payload | ConvertTo-Json -Depth 4) + "`n"
    $encoding = [Text.UTF8Encoding]::new($false)
    if ((Test-Path -LiteralPath $path) -and ([IO.File]::ReadAllText($path) -ceq $text)) { return }
    $temporary = "$path.$([guid]::NewGuid().ToString('N')).tmp"
    [IO.File]::WriteAllText($temporary, $text, $encoding)
    if (Test-Path -LiteralPath $path) {
        [IO.File]::Replace($temporary, $path, [NullString]::Value)
    } else {
        [IO.File]::Move($temporary, $path)
    }
}

function Get-SdkModDllName([string]$Type) {
    switch ($Type) {
        'dxgi'   { return 'dxgi.dll' }
        'xinput' { return 'xinput1_4.dll' }
        'winmm'  { return 'winmm.dll' }
        default  { return '' }
    }
}

function Get-SdkModStatus([string]$PackageDir, [string]$BuildDir, [hashtable]$Mod, [hashtable]$State) {
    $ver = if ($State.versions -and $State.versions.ContainsKey($Mod.Id)) { [string]$State.versions[$Mod.Id] } else { '' }
    switch ($Mod.Type) {
        'dxgi' {
            $active = Test-Path -LiteralPath (Join-Path $BuildDir 'dxgi.dll')
            $disabled = Test-Path -LiteralPath (Join-Path $BuildDir 'dxgi.dll.disabled')
            $installed = $active -or $disabled
            $note = if ($active) { 'Active proxy: dxgi.dll' } elseif ($disabled) { 'Disabled (dxgi.dll.disabled)' } else { 'Not installed in active build' }
            return @{ Installed = $installed; Enabled = $active; Version = $ver; Note = $note; CompiledInBuild = $true; HudInstalled = $false }
        }
        'xinput' {
            $activeDll = Test-Path -LiteralPath (Join-Path $BuildDir 'xinput1_4.dll')
            $disabledDll = Test-Path -LiteralPath (Join-Path $BuildDir 'xinput1_4.dll.disabled')
            $buildParent = Split-Path -Parent $BuildDir
            $hasAsi = (Test-Path -LiteralPath (Join-Path $BuildDir 'mods\Kerosene.asi')) -or
                      (Test-Path -LiteralPath (Join-Path $PackageDir 'mods\Kerosene.asi')) -or
                      (Test-Path -LiteralPath (Join-Path $buildParent 'mods\Kerosene.asi'))
            $installed = ($activeDll -or $disabledDll) -and $hasAsi
            $enabled = $activeDll -and $hasAsi
            $note = if ($enabled) { 'Active via xinput1_4.dll + ViceHook' } elseif ($installed) { 'Disabled (xinput1_4.dll.disabled)' } else { 'Not installed in active build' }
            return @{ Installed = $installed; Enabled = $enabled; Version = $ver; Note = $note; CompiledInBuild = $true; HudInstalled = $false }
        }
        'winmm' {
            $active = Test-Path -LiteralPath (Join-Path $BuildDir 'winmm.dll')
            $disabled = Test-Path -LiteralPath (Join-Path $BuildDir 'winmm.dll.disabled')
            $installed = $active -or $disabled
            $note = if ($active) { 'Active via winmm.dll' } elseif ($disabled) { 'Disabled (winmm.dll.disabled)' } else { 'Not installed in active build' }
            return @{ Installed = $installed; Enabled = $active; Version = $ver; Note = $note; CompiledInBuild = $true; HudInstalled = $false }
        }
        'manual6' {
            $exePath = Join-Path $BuildDir 'larp.exe'
            $compiled = $false
            if (Test-Path -LiteralPath $exePath) {
                try {
                    $ascii = [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($exePath))
                    $compiled = $ascii.Contains('VICTORY_MANUAL_HUD')
                } catch {
                    $compiled = $false
                }
            }
            $binDir = Join-Path $PackageDir 'bin'
            $hudInstalled = Test-Path -LiteralPath (Join-Path $binDir 'Gear-Overlay.ps1')
            $hudEnabled = [bool]$State.manual6HudEnabled
            $note = if ($compiled -and $hudInstalled) {
                if ($hudEnabled) { 'Built into larp.exe • Gear HUD active' } else { 'Built into larp.exe • Gear HUD off' }
            } elseif ($compiled) {
                'Built into larp.exe • Click Install for Gear HUD'
            } elseif ($hudInstalled) {
                'Gear HUD installed • Requires Rust source build of Manual-6 in larp.exe'
            } else {
                'Source mod (requires Rust build) + optional Gear HUD overlay'
            }
            return @{
                Installed       = $hudInstalled
                Enabled         = $hudEnabled
                Version         = $ver
                Note            = $note
                CompiledInBuild = $compiled
                HudInstalled    = $hudInstalled
            }
        }
    }
}

function Set-SdkModEnabled([string]$PackageDir, [string]$BuildDir, [hashtable]$Mod, [bool]$Enable, [hashtable]$State, [string]$BinDir) {
    if ($Mod.Type -eq 'manual6') {
        $State.manual6HudEnabled = $Enable
        Write-SdkModsState $BinDir $State
        return
    }
    $dllName = Get-SdkModDllName $Mod.Type
    if (-not $dllName) { return }
    $activePath = Join-Path $BuildDir $dllName
    $disabledPath = Join-Path $BuildDir "$dllName.disabled"

    if ($Enable) {
        if ((Test-Path -LiteralPath $disabledPath) -and -not (Test-Path -LiteralPath $activePath)) {
            Move-Item -LiteralPath $disabledPath -Destination $activePath -Force
        }
    } else {
        if (Test-Path -LiteralPath $activePath) {
            if (Test-Path -LiteralPath $disabledPath) {
                Remove-Item -LiteralPath $disabledPath -Force
            }
            Move-Item -LiteralPath $activePath -Destination $disabledPath -Force
        }
    }
}

function Copy-SdkTreeMerge([string]$SourceDir, [string]$DestDir, [string[]]$PreserveIfExists = @(), [string[]]$ExcludeNames = @(), [string]$ExcludeSubdir = '') {
    New-Item -ItemType Directory -Path $DestDir -Force | Out-Null
    foreach ($item in Get-ChildItem -LiteralPath $SourceDir -Recurse -File) {
        $rel = $item.FullName.Substring($SourceDir.Length).TrimStart('\', '/')
        if ($ExcludeNames -contains $item.Name) { continue }
        if ($ExcludeSubdir -and ($rel -ieq $ExcludeSubdir -or $rel.StartsWith("$ExcludeSubdir\", 'OrdinalIgnoreCase') -or $rel.StartsWith("$ExcludeSubdir/", 'OrdinalIgnoreCase'))) { continue }
        $target = Join-Path $DestDir $rel
        if (($PreserveIfExists -contains $item.Name) -and (Test-Path -LiteralPath $target)) { continue }
        $parent = Split-Path -Parent $target
        if (-not (Test-Path -LiteralPath $parent)) {
            New-Item -ItemType Directory -Path $parent -Force | Out-Null
        }
        Copy-Item -LiteralPath $item.FullName -Destination $target -Force
    }
}

function Install-SdkModFromArchive([string]$PackageDir, [string]$BuildDir, [hashtable]$Mod, [string]$ZipUrl, [string]$Version, [hashtable]$State, [string]$BinDir) {
    $tempDir = Join-Path $env:TEMP ("sdk-mod-install-" + [guid]::NewGuid().ToString('N'))
    $zipPath = Join-Path $tempDir 'mod.zip'
    $extractDir = Join-Path $tempDir 'extracted'
    New-Item -ItemType Directory -Path $extractDir -Force | Out-Null

    try {
        $uriObj = [Uri]$ZipUrl
        if ($uriObj.IsFile) {
            Copy-Item -LiteralPath $uriObj.LocalPath -Destination $zipPath -Force
        } else {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            Invoke-WebRequest -Uri $ZipUrl -Headers @{ 'User-Agent' = 'SDK-Build-Launcher' } -OutFile $zipPath -UseBasicParsing -TimeoutSec 120
        }

        Expand-Archive -LiteralPath $zipPath -DestinationPath $extractDir -Force
        New-Item -ItemType Directory -Path $BuildDir -Force | Out-Null

        switch ($Mod.Type) {
            'dxgi' {
                $dll = Get-ChildItem -LiteralPath $extractDir -Recurse -File -Filter 'dxgi.dll' | Select-Object -First 1
                if (-not $dll) { throw 'Archive does not contain dxgi.dll.' }
                $disabled = Join-Path $BuildDir 'dxgi.dll.disabled'
                if (Test-Path -LiteralPath $disabled) { Remove-Item -LiteralPath $disabled -Force }
                Copy-Item -LiteralPath $dll.FullName -Destination (Join-Path $BuildDir 'dxgi.dll') -Force

                Copy-SdkTreeMerge $dll.DirectoryName $BuildDir @('menyooConfig.ini') @('dxgi.dll')
                $stuffDir = Get-ChildItem -LiteralPath $extractDir -Recurse -Directory -Filter 'menyooStuff' | Select-Object -First 1
                if ($stuffDir -and -not $stuffDir.FullName.StartsWith($dll.DirectoryName, 'OrdinalIgnoreCase')) {
                    Copy-SdkTreeMerge $stuffDir.FullName (Join-Path $BuildDir 'menyooStuff') @('menyooConfig.ini')
                }
            }
            'xinput' {
                $dll = Get-ChildItem -LiteralPath $extractDir -Recurse -File -Filter 'xinput1_4.dll' | Select-Object -First 1
                if (-not $dll) { throw 'Archive does not contain xinput1_4.dll.' }
                $disabled = Join-Path $BuildDir 'xinput1_4.dll.disabled'
                if (Test-Path -LiteralPath $disabled) { Remove-Item -LiteralPath $disabled -Force }
                Copy-Item -LiteralPath $dll.FullName -Destination (Join-Path $BuildDir 'xinput1_4.dll') -Force

                Copy-SdkTreeMerge $dll.DirectoryName $BuildDir @() @('xinput1_4.dll') 'mods'
                $modsDir = Get-ChildItem -LiteralPath $extractDir -Recurse -Directory -Filter 'mods' | Select-Object -First 1
                if (-not $modsDir) { throw 'Archive does not contain a mods folder.' }
                Copy-SdkTreeMerge $modsDir.FullName (Join-Path $BuildDir 'mods') @()
                Copy-SdkTreeMerge $modsDir.FullName (Join-Path $PackageDir 'mods') @()
                $buildParent = Split-Path -Parent $BuildDir
                if ($buildParent -and ($buildParent.TrimEnd('\') -ine $PackageDir.TrimEnd('\')) -and ($buildParent.TrimEnd('\') -ine $BuildDir.TrimEnd('\'))) {
                    Copy-SdkTreeMerge $modsDir.FullName (Join-Path $buildParent 'mods') @()
                }
            }
            'winmm' {
                $allWinmm = @(Get-ChildItem -LiteralPath $extractDir -Recurse -File -Filter 'winmm.dll')
                $dll = $allWinmm | Where-Object { $_.DirectoryName -match 'for-CNF' } | Select-Object -First 1
                if (-not $dll) { $dll = $allWinmm | Select-Object -First 1 }
                if (-not $dll) { throw 'Archive does not contain winmm.dll.' }
                $disabled = Join-Path $BuildDir 'winmm.dll.disabled'
                if (Test-Path -LiteralPath $disabled) { Remove-Item -LiteralPath $disabled -Force }
                Copy-Item -LiteralPath $dll.FullName -Destination (Join-Path $BuildDir 'winmm.dll') -Force

                $preserveCompanion = @()
                foreach ($cf in Get-ChildItem -LiteralPath $dll.DirectoryName -File -ErrorAction SilentlyContinue) {
                    if ($cf.Name -ieq 'winmm.dll') { continue }
                    if ($cf.Extension -in '.json','.ini','.txt') {
                        if ($cf.Extension -in '.json','.ini') { $preserveCompanion += $cf.Name }
                        $destCf = Join-Path $BuildDir $cf.Name
                        if (($preserveCompanion -contains $cf.Name) -and (Test-Path -LiteralPath $destCf)) { continue }
                        Copy-Item -LiteralPath $cf.FullName -Destination $destCf -Force
                    }
                }
            }
            default {
                throw "Archive installation is not supported for mod type '$($Mod.Type)'."
            }
        }

        if (-not $State.versions) { $State.versions = @{} }
        $State.versions[$Mod.Id] = $Version
        Write-SdkModsState $BinDir $State
        return @{ Success = $true; Version = $Version }
    } finally {
        if (Test-Path -LiteralPath $tempDir) {
            Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

function Install-SdkModFromGitHub([string]$PackageDir, [string]$BuildDir, [hashtable]$Mod, [hashtable]$State, [string]$BinDir) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $headers = @{ 'User-Agent' = 'SDK-Build-Launcher'; 'Accept' = 'application/vnd.github+json' }

    if ($Mod.Type -eq 'manual6') {
        $rawUrl = 'https://raw.githubusercontent.com/jackonick/Manual-6/main/tools/Gear-Overlay.ps1'
        $destHud = Join-Path $BinDir 'Gear-Overlay.ps1'
        Invoke-WebRequest -Uri $rawUrl -Headers @{ 'User-Agent' = 'SDK-Build-Launcher' } -OutFile $destHud -UseBasicParsing -TimeoutSec 30
        if (-not $State.versions) { $State.versions = @{} }
        $State.versions[$Mod.Id] = 'main'
        Write-SdkModsState $BinDir $State
        return @{ Success = $true; Version = 'main' }
    }

    $release = $null
    try {
        $release = Invoke-RestMethod -Uri "https://api.github.com/repos/$($Mod.Repo)/releases/latest" -Headers $headers -TimeoutSec 15
    } catch {
        $release = Invoke-RestMethod -Uri "https://api.github.com/repos/$($Mod.Repo)/releases/tags/$($Mod.DefaultTag)" -Headers $headers -TimeoutSec 15
    }

    $asset = $null
    if ($Mod.AssetPattern) {
        $asset = @($release.assets | Where-Object { $_.name -match $Mod.AssetPattern }) | Select-Object -First 1
    }
    if (-not $asset) {
        $asset = @($release.assets | Where-Object { $_.name -match '\.zip$' }) | Select-Object -First 1
    }
    if (-not $asset) {
        throw "No matching .zip release asset found for $($Mod.Name)."
    }

    $ver = ([string]$release.tag_name -replace '^[vV]', '')
    return Install-SdkModFromArchive $PackageDir $BuildDir $Mod ([string]$asset.browser_download_url) $ver $State $BinDir
}
