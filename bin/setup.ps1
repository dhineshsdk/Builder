function Read-SdkProfile([string]$Path) {
    $values = @{}
    foreach ($line in [IO.File]::ReadAllLines($Path)) {
        if ($line -match '^\s*([a-z_][a-z_0-9]*)\s*=\s*([^;#]*)') {
            $values[$matches[1]] = $matches[2].Trim()
        }
    }
    return $values
}

function Write-SdkProfile([string]$Path, [System.Collections.IDictionary]$Values) {
    $lines = [Collections.Generic.List[string]]::new([IO.File]::ReadAllLines($Path))
    foreach ($key in $Values.Keys) {
        $pattern = '^\s*' + [regex]::Escape($key) + '\s*='
        $replacement = "$key = $($Values[$key])"
        for ($index = $lines.Count - 1; $index -ge 0; $index--) {
            if ($lines[$index] -match $pattern) { break }
        }
        if ($index -ge 0) { $lines[$index] = $replacement } else { $lines.Add($replacement) }
    }
    $encoding = [Text.UTF8Encoding]::new($false)
    $text = ($lines -join "`n") + "`n"
    if ([IO.File]::ReadAllText($Path) -ceq $text) { return }
    $temporary = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    [IO.File]::WriteAllText($temporary, $text, $encoding)
    [IO.File]::Replace($temporary, $Path, [NullString]::Value)
}

function Write-SdkGameDir([string]$Path, [string]$GameDir) {
    $encoding = [Text.UTF8Encoding]::new($false)
    $text = $GameDir.Trim() + "`n"
    if ((Test-Path -LiteralPath $Path) -and ([IO.File]::ReadAllText($Path) -ceq $text)) { return }
    $temporary = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    [IO.File]::WriteAllText($temporary, $text, $encoding)
    if (Test-Path -LiteralPath $Path) {
        [IO.File]::Replace($temporary, $Path, [NullString]::Value)
    } else {
        [IO.File]::Move($temporary, $Path)
    }
}

function Select-SdkGameDir([string]$InitialPath) {
    Add-Type -AssemblyName System.Windows.Forms
    $dialog = [Windows.Forms.FolderBrowserDialog]::new()
    $dialog.Description = 'Select the Xbox game files folder (containing game_scarlett_master.exe)'
    $dialog.ShowNewFolderButton = $false
    if ($InitialPath -and (Test-Path -LiteralPath $InitialPath)) {
        $dialog.SelectedPath = $InitialPath
    }
    if ($dialog.ShowDialog() -ne [Windows.Forms.DialogResult]::OK) { return $null }
    $chosen = $dialog.SelectedPath
    if (-not (Test-Path -LiteralPath (Join-Path $chosen 'game_scarlett_master.exe'))) {
        $nested = Join-Path $chosen 'Mygame_xbox'
        if (Test-Path -LiteralPath (Join-Path $nested 'game_scarlett_master.exe')) {
            return $nested
        }
    }
    return $chosen
}

function Get-SdkHardwareInfo {
    $gpuName = 'Unknown GPU'
    $vramGb = 0
    try {
        $regAdapters = Get-ItemProperty 'HKLM:\SYSTEM\ControlSet001\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}\0*' -ErrorAction SilentlyContinue |
            Where-Object { $_.'HardwareInformation.qwMemorySize' -gt 0 } |
            Sort-Object { $_.'HardwareInformation.qwMemorySize' } -Descending |
            Select-Object -First 1
        if ($regAdapters) {
            $gpuName = [string]$regAdapters.DriverDesc
            $vramGb = [math]::Round($regAdapters.'HardwareInformation.qwMemorySize' / 1GB)
        }
    } catch {}
    if ($vramGb -eq 0) {
        try {
            $vc = Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue |
                Where-Object { $_.AdapterCompatibility -match 'NVIDIA|AMD|Intel' } |
                Sort-Object AdapterRAM -Descending |
                Select-Object -First 1
            if ($vc) {
                $gpuName = [string]$vc.Name
                if ($vc.AdapterRAM -gt 0) { $vramGb = [math]::Round($vc.AdapterRAM / 1GB) }
            }
        } catch {}
    }

    $cpuName = 'Unknown CPU'
    try {
        $cpu = Get-CimInstance Win32_Processor -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($cpu -and $cpu.Name) {
            $cpuName = ([string]$cpu.Name -replace '\(R\)|\(TM\)|CPU|@.*$', '').Trim() -replace '\s+', ' '
        }
    } catch {}

    $ramGb = 0
    try {
        $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue
        if ($cs -and $cs.TotalPhysicalMemory -gt 0) {
            $ramGb = [math]::Round($cs.TotalPhysicalMemory / 1GB)
        }
    } catch {}

    $audioName = 'System Default Audio'
    try {
        $devs = @(Get-CimInstance Win32_SoundDevice -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'OK' })
        $pref = $devs | Where-Object { $_.Name -notmatch 'Virtual|Streaming' } | Select-Object -First 1
        if (-not $pref) { $pref = $devs | Select-Object -First 1 }
        if ($pref -and $pref.Name) { $audioName = [string]$pref.Name }
    } catch {}

    $scrW = [int][Windows.SystemParameters]::PrimaryScreenWidth
    $scrH = [int][Windows.SystemParameters]::PrimaryScreenHeight
    $shortGpu = $gpuName -replace '^NVIDIA GeForce\s+', '' -replace '^AMD Radeon\s+', ''

    return @{
        GpuName   = $gpuName
        ShortGpu  = $shortGpu
        VramGb    = $vramGb
        CpuName   = $cpuName
        RamGb     = $ramGb
        AudioName = $audioName
        ScreenW   = $scrW
        ScreenH   = $scrH
        Vendor    = if ($gpuName -match 'NVIDIA') { 'nvidia' } elseif ($gpuName -match 'AMD|Radeon') { 'amd' } else { 'other' }
    }
}

function Get-SdkCacheStats([string]$CacheDir) {
    if (-not (Test-Path -LiteralPath $CacheDir)) {
        return @{ Files = 0; SizeMB = 0; Preloaded = $false }
    }
    $files = @(Get-ChildItem -LiteralPath $CacheDir -Recurse -File -ErrorAction SilentlyContinue)
    $bytes = ($files | Measure-Object -Property Length -Sum).Sum
    if ($null -eq $bytes) { $bytes = 0 }
    $mb = [math]::Round($bytes / 1MB, 1)
    return @{ Files = $files.Count; SizeMB = $mb; Preloaded = ($mb -ge 20 -or $files.Count -ge 3) }
}

function Get-SdkRunLogs([string]$PackageDir) {
    $logsDir = Join-Path $PackageDir 'logs'
    $histDir = Join-Path $logsDir 'history'
    $allFiles = [Collections.Generic.List[IO.FileInfo]]::new()
    if (Test-Path -LiteralPath $logsDir) {
        foreach ($f in Get-ChildItem -LiteralPath $logsDir -File -Filter '*.log' -ErrorAction SilentlyContinue) {
            if ($f.Name -notmatch '\.err$') { $allFiles.Add($f) }
        }
    }
    if (Test-Path -LiteralPath $histDir) {
        foreach ($f in Get-ChildItem -LiteralPath $histDir -File -Filter '*.log' -ErrorAction SilentlyContinue) {
            $allFiles.Add($f)
        }
    }

    $runs = [Collections.Generic.List[hashtable]]::new()
    foreach ($f in ($allFiles | Sort-Object LastWriteTime -Descending | Select-Object -First 20)) {
        $console = 'Series X'
        $res = ''
        $upscaler = ''
        $sizeKb = [math]::Round($f.Length / 1KB, 1)
        try {
            $head = Get-Content -LiteralPath $f.FullName -TotalCount 25 -ErrorAction SilentlyContinue
            foreach ($line in $head) {
                if ($line -match '^console\s+(.+)$') { $console = $matches[1].Trim() }
                if ($line -match 'resolution\s+the title''s output size this run:\s+(\S+)') { $res = $matches[1].Trim() }
                if ($line -match 'upscaler=([^,\s;]+)') { $upscaler = $matches[1].Trim().ToUpperInvariant() }
            }
        } catch {}
        $label = if ($f.Name -match '^warm') { 'Shader Preload' } elseif ($f.Name -match '^bind') { 'Bind Session' } else { 'Game Session' }
        $runs.Add(@{
            FilePath = $f.FullName
            FileName = $f.Name
            DateText = $f.LastWriteTime.ToString('yyyy-MM-dd HH:mm')
            Title    = $label
            Console  = $console
            Res      = $res
            Upscaler = $upscaler
            SizeKB   = $sizeKb
        })
    }
    return $runs
}

function Show-SdkSetup([hashtable]$Profile, [hashtable]$Options, [bool]$LaunchAfterSaving, [string]$GameDir = '') {
    Add-Type -AssemblyName PresentationFramework
    Add-Type -AssemblyName System.Windows.Forms
    . (Join-Path $PSScriptRoot 'updater.ps1')
    . (Join-Path $PSScriptRoot 'mods.ps1')

    $packageRoot = Split-Path -Parent $PSScriptRoot
    $updateConfig = Read-SdkUpdateConfig $PSScriptRoot
    $buildsConfig = Read-SdkBuilds $PSScriptRoot
    $modsState = Read-SdkModsState $PSScriptRoot
    $hw = Get-SdkHardwareInfo

    $xaml = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'launcher.xaml'))
    $form = [Windows.Markup.XamlReader]::Parse($xaml)

    $form.FindName('TitleBar').add_MouseLeftButtonDown({
        if ($_.ClickCount -eq 2) {
            $form.WindowState = if ($form.WindowState -eq 'Maximized') { 'Normal' } else { 'Maximized' }
        } elseif ($_.ChangedButton -eq 'Left' -and $_.ButtonState -eq 'Pressed') {
            $form.DragMove()
        }
    })
    $form.FindName('BtnMin').add_Click({ $form.WindowState = 'Minimized' })
    $form.FindName('BtnMax').add_Click({
        $form.WindowState = if ($form.WindowState -eq 'Maximized') { 'Normal' } else { 'Maximized' }
    })
    $form.FindName('BtnClose').add_Click({ $form.DialogResult = $false })

    $versionBadge = $form.FindName('VersionBadge')

    # Rail navigation & Panels
    $navHome = $form.FindName('NavHome')
    $navSettings = $form.FindName('NavSettings')
    $navKeys = $form.FindName('NavKeys')
    $navSaves = $form.FindName('NavSaves')
    $navMods = $form.FindName('NavMods')
    $navBuilds = $form.FindName('NavBuilds')
    $navStats = $form.FindName('NavStats')
    $navOutput = $form.FindName('NavOutput')
    $navAbout = $form.FindName('NavAbout')

    $panelHome = $form.FindName('PanelHome')
    $panelSettings = $form.FindName('PanelSettings')
    $panelKeys = $form.FindName('PanelKeys')
    $panelSaves = $form.FindName('PanelSaves')
    $panelMods = $form.FindName('PanelMods')
    $panelBuilds = $form.FindName('PanelBuilds')
    $panelStats = $form.FindName('PanelStats')
    $panelOutput = $form.FindName('PanelOutput')
    $panelAbout = $form.FindName('PanelAbout')

    $subDisplay = $form.FindName('SubDisplay')
    $subQuality = $form.FindName('SubQuality')
    $subSystem = $form.FindName('SubSystem')
    $panelDisplay = $form.FindName('PanelDisplay')
    $panelQuality = $form.FindName('PanelQuality')
    $panelSystem = $form.FindName('PanelSystem')
    $display = $form.FindName('ListDisplay')
    $quality = $form.FindName('ListQuality')
    $system = $form.FindName('ListSystem')

    $listKeys = $form.FindName('ListKeys')
    $listSaves = $form.FindName('ListSaves')
    $listMods = $form.FindName('ListMods')
    $listBuilds = $form.FindName('ListBuilds')
    $listStats = $form.FindName('ListStats')

    $brushes = [Windows.Media.BrushConverter]::new()
    $cardBgBrush = $brushes.ConvertFromString('#7A18152E')
    $cardBorderBrush = $brushes.ConvertFromString('#26FFFFFF')
    $cardHoverBgBrush = $brushes.ConvertFromString('#A8241E42')
    $cardHoverBorderBrush = $brushes.ConvertFromString('#99FF6BC5')

    $switchSub = {
        param([string]$Sub)
        $panelDisplay.Visibility = if ($Sub -eq 'display') { 'Visible' } else { 'Collapsed' }
        $panelQuality.Visibility = if ($Sub -eq 'quality') { 'Visible' } else { 'Collapsed' }
        $panelSystem.Visibility = if ($Sub -eq 'system') { 'Visible' } else { 'Collapsed' }
    }
    $subDisplay.add_Checked({ & $switchSub 'display' })
    $subQuality.add_Checked({ & $switchSub 'quality' })
    $subSystem.add_Checked({ & $switchSub 'system' })

    function New-SdkRow($List, [string]$Label, [string]$Hint, $Control) {
        $rowBorder = [Windows.Controls.Border]::new()
        $rowBorder.CornerRadius = [Windows.CornerRadius]::new(12)
        $rowBorder.Padding = [Windows.Thickness]::new(16,11,16,11)
        $rowBorder.Margin = [Windows.Thickness]::new(0,0,8,9)
        $rowBorder.Background = $cardBgBrush
        $rowBorder.BorderThickness = [Windows.Thickness]::new(1)
        $rowBorder.BorderBrush = $cardBorderBrush
        $rowBorder.add_MouseEnter({
            $this.Background = $cardHoverBgBrush
            $this.BorderBrush = $cardHoverBorderBrush
        })
        $rowBorder.add_MouseLeave({
            $this.Background = $cardBgBrush
            $this.BorderBrush = $cardBorderBrush
        })

        $grid = [Windows.Controls.Grid]::new()
        foreach ($weight in 46,54) {
            $column = [Windows.Controls.ColumnDefinition]::new()
            $column.Width = [Windows.GridLength]::new($weight, 'Star')
            $grid.ColumnDefinitions.Add($column)
        }

        $labelStack = [Windows.Controls.StackPanel]::new()
        $labelStack.VerticalAlignment = 'Center'
        $labelStack.Margin = [Windows.Thickness]::new(0,0,14,0)
        $name = [Windows.Controls.TextBlock]::new()
        $name.Text = $Label
        $name.Foreground = $brushes.ConvertFromString('#F5F0FF')
        $name.FontSize = 13.5
        $name.FontWeight = 'SemiBold'
        [void]$labelStack.Children.Add($name)

        if ($Hint) {
            $sub = [Windows.Controls.TextBlock]::new()
            $sub.Text = $Hint
            $sub.Foreground = $brushes.ConvertFromString('#9E92B8')
            $sub.FontSize = 11.5
            $sub.TextWrapping = 'Wrap'
            $sub.Margin = [Windows.Thickness]::new(0,2,0,0)
            [void]$labelStack.Children.Add($sub)
        }

        [Windows.Controls.Grid]::SetColumn($labelStack, 0)
        [void]$grid.Children.Add($labelStack)
        [Windows.Controls.Grid]::SetColumn($Control, 1)
        [void]$grid.Children.Add($Control)

        $rowBorder.Child = $grid
        [void]$List.Children.Add($rowBorder)
        return $rowBorder
    }

    function Add-SdkChoice($List, [string]$Label, [string]$Value, [System.Collections.IDictionary]$Choices, [string]$Hint = '') {
        $choice = [Windows.Controls.ComboBox]::new()
        $choice.VerticalAlignment = 'Center'
        $choice.FontSize = 13
        [Windows.Automation.AutomationProperties]::SetName($choice,$Label)
        $items = [ordered]@{}
        foreach ($k in $Choices.Keys) { $items[$k] = $Choices[$k] }
        if (-not $Value -and $items.Contains('default')) { $Value = 'default' }
        if ($Value -and !$items.Contains($Value)) { $items[$Value] = $Value }
        $keys = @($items.Keys)
        $selection = 0
        for ($i = 0; $i -lt $keys.Count; $i++) {
            [void]$choice.Items.Add([string]$items[$keys[$i]])
            if ($keys[$i] -eq $Value) { $selection = $i }
        }
        $choice.SelectedIndex = $selection
        $row = New-SdkRow $List $Label $Hint $choice
        return @{ Control = $choice; Keys = $keys; Row = $row; SearchText = ($Label + ' ' + $Hint).ToLowerInvariant() }
    }

    $qualityGroups = [Collections.Generic.List[object]]::new()
    function Add-SdkQualityGroup($List, [string]$Title) {
        $header = [Windows.Controls.TextBlock]::new()
        $header.Text = $Title
        $header.Foreground = $brushes.ConvertFromString('#5CF2E8')
        $header.FontSize = 11
        $header.FontWeight = 'Bold'
        $topMargin = if ($List.Children.Count -eq 0) { 2 } else { 14 }
        $header.Margin = [Windows.Thickness]::new(4,$topMargin,8,8)
        [void]$List.Children.Add($header)
        $group = @{ Title = $Title; Header = $header; Items = [Collections.Generic.List[object]]::new() }
        [void]$qualityGroups.Add($group)
        return $group
    }

    $profileFields = [ordered]@{}
    $runtimeFields = [ordered]@{}
    function Add-SdkQualityItem($Group, [string]$Key, [string]$Label, [System.Collections.IDictionary]$Choices, [string]$Hint = '') {
        $entry = Add-SdkChoice $quality $Label $Profile[$Key] $Choices $Hint
        $entry.SearchText = ($Label + ' ' + $Hint + ' ' + $Key + ' ' + $Group.Title).ToLowerInvariant()
        $profileFields[$Key] = $entry
        [void]$Group.Items.Add($entry)
    }

    $resolution = [ordered]@{}
    foreach ($size in '1920x1080','1664x936','1280x720','2560x1440','2560x1600','2880x1800','3440x1440','3840x2160','3840x2400','5120x1440','5120x2160','7680x2160') {
        $resolution[$size] = $size.Replace('x', ' x ')
    }
    $fps = [ordered]@{}
    foreach ($rate in 25,26,27,28,29,30,40,60) { $fps[[string]$rate] = "$rate FPS" }
    $profileFields.resolution = Add-SdkChoice $display 'Output resolution' $Profile.resolution $resolution 'Final display size sent to the window'
    $profileFields.frame_rate = Add-SdkChoice $display 'Rendered frame cap' $Profile.frame_rate $fps
    $profileFields.fullscreen = Add-SdkChoice $display 'Window mode' $Profile.fullscreen ([ordered]@{default='Windowed (default)';off='Windowed';on='Borderless fullscreen'})
    $profileFields.frame_generation = Add-SdkChoice $display 'Frame generation' $Profile.frame_generation ([ordered]@{off='Off';'2x'='2x';default='Default'}) 'Interpolate extra frames beyond rendered cap'
    $profileFields.frame_generator = Add-SdkChoice $display 'Frame generator' $Profile.frame_generator ([ordered]@{default='Automatic';dlss='NVIDIA DLSS';fsr='AMD FSR';mvfg='Motion-vector frame generation'})

    $qLevels = [ordered]@{default='Default';low='Low';medium='Medium';high='High';ultra='Ultra'}
    $onOff = [ordered]@{default='Default';off='Off';on='On'}
    $zeroToThree = [ordered]@{default='Default';'0'='0';'1'='1';'2'='2';'3'='3'}
    $lodStd = [ordered]@{default='Default';'0.25'='0.25x';'0.5'='0.5x';'0.75'='0.75x';'1'='1x';'1.5'='1.5x';'2'='2x';'4'='4x'}

    $gCore = Add-SdkQualityGroup $quality 'CORE & UPSCALING'
    Add-SdkQualityItem $gCore 'upscaler' 'Upscaler' ([ordered]@{dlss='NVIDIA DLSS';'dlss-rr'='DLSS Ray Reconstruction';fsr='AMD FSR';off='Off';default='Default'}) 'Spatial/temporal upscaling method'
    Add-SdkQualityItem $gCore 'upscaler_mode' 'Render mode' ([ordered]@{native='Native (DLAA with DLSS)';'ultra quality'='Ultra Quality';quality='Quality';balanced='Balanced';performance='Performance';'ultra performance'='Ultra Performance';default='Default'}) 'Internal render scale under DLSS/FSR'
    Add-SdkQualityItem $gCore 'upscaler_sharpening' 'Upscaler sharpening' ([ordered]@{default='Default';off='Off';'0.1'='0.1';'0.2'='0.2';'0.3'='0.3';'0.4'='0.4';'0.5'='0.5';'0.6'='0.6';'0.7'='0.7';'0.8'='0.8';'0.9'='0.9';'1'='1.0'}) 'FSR / NVIDIA Image Scaling sharpening'
    Add-SdkQualityItem $gCore 'scaling_mode' 'Title render scale' ([ordered]@{default='Default';'1/1'='1/1 (100%)';'1/2'='1/2 (50%)';'2/3'='2/3 (67%)';'3/4'='3/4 (75%)';'4/5'='4/5 (80%)';'5/6'='5/6 (83%)';'7/8'='7/8 (88%)';'9/10'='9/10 (90%)';'11/12'='11/12 (92%)';'14/15'='14/15 (93%)';'29/30'='29/30 (97%)'}) 'Used when DLSS/FSR upscaling is off'
    Add-SdkQualityItem $gCore 'taa' 'Temporal anti-aliasing (TAA)' ([ordered]@{default='Default';'0'='0 (Off)';'1'='1 (Title default)';'2'='2'}) 'Title temporal anti-aliasing level'
    Add-SdkQualityItem $gCore 'graphics' 'Graphics preset' ([ordered]@{default='Default';ultra='Ultra'}) 'Overall quality override'
    Add-SdkQualityItem $gCore 'ray_tracing' 'Ray tracing' ([ordered]@{default='Default';full='Full';reduced='Reduced';off='Off'}) 'Master ray-traced lighting & shadows mode'
    Add-SdkQualityItem $gCore 'reflex' 'NVIDIA Reflex' ([ordered]@{on='On';off='Off';boost='On + Boost';default='Default'}) 'Low-latency frame pacing (NVIDIA)'

    $gLight = Add-SdkQualityGroup $quality 'LIGHTING & RAY TRACING'
    Add-SdkQualityItem $gLight 'lighting_quality' 'Lighting quality' $qLevels 'Overall scene lighting quality'
    Add-SdkQualityItem $gLight 'global_illumination_quality' 'Global illumination' $qLevels 'Indirect bounce lighting quality'
    Add-SdkQualityItem $gLight 'reflection_quality' 'Reflection quality' $qLevels 'World & surface reflection detail'
    Add-SdkQualityItem $gLight 'mirror_quality' 'Mirror quality' $qLevels 'Planar mirror reflection quality'
    Add-SdkQualityItem $gLight 'bvh_quality' 'Ray-tracing structure (BVH)' $qLevels 'Ray-tracing acceleration structure detail'
    Add-SdkQualityItem $gLight 'rt_directional_shadows' 'Ray-traced sun shadows' $qLevels 'Sun ray-traced shadow precision'
    Add-SdkQualityItem $gLight 'rt_local_shadows' 'Ray-traced local shadows' $qLevels 'Local light ray-traced shadow precision'
    Add-SdkQualityItem $gLight 'rt_lod_light_shadows' 'Ray-traced distant lights' $onOff 'Distant light ray-traced shadows'
    Add-SdkQualityItem $gLight 'rt_dynamic_shadows' 'Ray-traced moving shadows' $onOff 'Dynamic moving-object RT shadows'
    Add-SdkQualityItem $gLight 'ssro_sample_count' 'Screen-space samples (SSRO)' ([ordered]@{default='Default';'1'='1';'2'='2';'4'='4';'8'='8'}) 'Samples for screen-space reflection & occlusion'
    Add-SdkQualityItem $gLight 'alpha_transmission' 'Light through thin surfaces' $qLevels 'Foliage & cloth light transmission'
    Add-SdkQualityItem $gLight 'subsurface_scatter_quality' 'Subsurface scattering' $qLevels 'Skin and translucent material shading'
    Add-SdkQualityItem $gLight 'timecycle_quality' 'Time-of-day quality' $qLevels 'Atmospheric & timecycle transition quality'

    $gShadow = Add-SdkQualityGroup $quality 'SHADOWS'
    Add-SdkQualityItem $gShadow 'directional_shadow_quality' 'Sun shadow quality' $qLevels 'Directional sunlight shadow maps'
    Add-SdkQualityItem $gShadow 'local_shadow_quality' 'Local shadow quality' $qLevels 'Point & spot light shadow resolution'
    Add-SdkQualityItem $gShadow 'shadow_soft_shadows' 'Soft shadows' $qLevels 'Shadow edge softening quality'
    Add-SdkQualityItem $gShadow 'shadow_alpha_shadow_quality' 'See-through shadow quality' $qLevels 'Alpha-tested surface shadow detail'
    Add-SdkQualityItem $gShadow 'shadow_alpha_tinted_shadows' 'Tinted see-through shadows' $onOff 'Colored shadows through translucent glass'
    Add-SdkQualityItem $gShadow 'shadow_grass_shadows' 'Grass shadows' $qLevels 'Foliage & grass shadow casting'
    Add-SdkQualityItem $gShadow 'shadow_long_shadows' 'Long shadows' $onOff 'Extended sunset/sunrise shadow length'
    Add-SdkQualityItem $gShadow 'shadow_particle_shadows' 'Particle shadows' $onOff 'Shadows cast by smoke & particles'
    Add-SdkQualityItem $gShadow 'directional_screen_space_shadow_quality' 'Sun screen-space shadows' $zeroToThree 'Contact shadows from sunlight (0-3)'
    Add-SdkQualityItem $gShadow 'world_height_shadow_quality' 'Height-map shadow quality' $zeroToThree 'Distant terrain height-map shadows (0-3)'

    $gTex = Add-SdkQualityGroup $quality 'TEXTURES & STREAMING'
    Add-SdkQualityItem $gTex 'texture_detail' 'Texture detail (VRAM)' ([ordered]@{default='Default';full='Full';'1 level down'='1 level down';'2 levels down'='2 levels down'}) 'Step down streamed mip levels to save VRAM'
    Add-SdkQualityItem $gTex 'texture_quality' 'Texture quality' $qLevels 'General texture resolution level'
    Add-SdkQualityItem $gTex 'texture_streaming_quality' 'Texture streaming quality' $qLevels 'Streaming priority & pool quality'
    Add-SdkQualityItem $gTex 'manual_mip_bias' 'Texture level bias (mip)' ([ordered]@{default='Default';'-2'='-2 (Sharpest)';'-1'='-1 (Sharper)';'-0.5'='-0.5';'0'='0';'0.5'='0.5';'1'='1 (Blurrier)'}) 'Below 0 sharper, above 0 blurrier'
    Add-SdkQualityItem $gTex 'max_tex_upgrades_per_frame' 'Texture upgrades / frame' ([ordered]@{default='Default';'1'='1';'2'='2';'5'='5';'10'='10';'20'='20';'40'='40'}) 'Max streamer texture upgrades per frame'
    Add-SdkQualityItem $gTex 'ped_max_texture_quality' 'People texture limit' $qLevels 'Max texture quality for pedestrians'
    Add-SdkQualityItem $gTex 'ped_prop_max_texture_quality' 'People props texture limit' $qLevels 'Max texture quality for character props'
    Add-SdkQualityItem $gTex 'vehicle_max_texture_quality' 'Vehicle texture limit' $qLevels 'Max texture quality for vehicles'
    Add-SdkQualityItem $gTex 'weapon_max_texture_quality' 'Weapon texture limit' $qLevels 'Max texture quality for weapons'
    Add-SdkQualityItem $gTex 'decoration_resolution_shift' 'Decoration texture shift' $zeroToThree 'Power-of-two downscale shift (0-3)'

    $gWater = Add-SdkQualityGroup $quality 'WATER & VOLUMETRICS'
    Add-SdkQualityItem $gWater 'volumetrics_quality' 'Volumetrics quality' $qLevels 'Fog & light shaft quality'
    Add-SdkQualityItem $gWater 'volumetrics_lighting_quality' 'Volumetric lighting quality' $qLevels 'Lighting resolution inside fog & clouds'
    Add-SdkQualityItem $gWater 'volumetrics_raymarch_resolution_unclamped' 'Volumetric full resolution' $onOff 'Unclamped volumetric ray marching'
    Add-SdkQualityItem $gWater 'water_quality' 'Water quality' $qLevels 'Overall water rendering quality'
    Add-SdkQualityItem $gWater 'water_lighting_quality' 'Water lighting quality' $qLevels 'Refraction & lighting on water surfaces'
    Add-SdkQualityItem $gWater 'water_simulation_quality' 'Water simulation quality' $qLevels 'Fluid & ocean simulation fidelity'
    Add-SdkQualityItem $gWater 'water_surface_wave_sim_quality' 'Water wave simulation' $qLevels 'Surface wave displacement detail'
    Add-SdkQualityItem $gWater 'water_tessellation_quality' 'Water tessellation' $qLevels 'Water mesh geometric subdivision'
    Add-SdkQualityItem $gWater 'water_reflection_ssr' 'Water screen-space reflection' $onOff 'SSR reflections on water surfaces'
    Add-SdkQualityItem $gWater 'water_reflection_res_x' 'Water reflection width' ([ordered]@{default='Default';'256'='256 px';'512'='512 px';'1024'='1024 px';'2048'='2048 px'}) 'Horizontal water reflection target size'
    Add-SdkQualityItem $gWater 'water_reflection_res_y' 'Water reflection height' ([ordered]@{default='Default';'128'='128 px';'256'='256 px';'512'='512 px';'1024'='1024 px'}) 'Vertical water reflection target size'

    $gWorld = Add-SdkQualityGroup $quality 'WORLD, DETAIL & EFFECTS'
    Add-SdkQualityItem $gWorld 'tessellation' 'Tessellation' $qLevels 'Surface geometric tessellation level'
    Add-SdkQualityItem $gWorld 'pom_quality' 'Parallax occlusion (POM)' $qLevels 'Surface depth & relief mapping'
    Add-SdkQualityItem $gWorld 'particle_quality' 'Particle quality' $qLevels 'Smoke, sparks, and weather particle density'
    Add-SdkQualityItem $gWorld 'decal_quality' 'Decal quality' $qLevels 'Tire marks, bullet holes, and surface decals'
    Add-SdkQualityItem $gWorld 'deepsurface_quality' 'Deep surface deformation' $qLevels 'Sand, mud, and deformable terrain detail'
    Add-SdkQualityItem $gWorld 'tree_quality' 'Tree quality' $qLevels 'Foliage & tree canopy quality'
    Add-SdkQualityItem $gWorld 'tree_tessellation_enabled' 'Tree tessellation' $onOff 'Geometric tessellation on trees'
    Add-SdkQualityItem $gWorld 'imposter_quality' 'Imposter quality' $qLevels 'Distant flat object stand-in quality'
    Add-SdkQualityItem $gWorld 'fur_display_quality' 'Fur display quality' $qLevels 'Animal & garment fur rendering'
    Add-SdkQualityItem $gWorld 'hair_simulation_quality' 'Hair simulation quality' $qLevels 'Strand physics & hair movement'
    Add-SdkQualityItem $gWorld 'hair_gpu_memory_budget' 'Hair GPU memory budget' $qLevels 'VRAM pool allocated for hair strands'
    Add-SdkQualityItem $gWorld 'damage_models_enabled' 'Damage models' $onOff 'Vehicle & prop deformation models'
    Add-SdkQualityItem $gWorld 'lens_flares_screen_res_div_exponent' 'Lens flare resolution shift' ([ordered]@{default='Default';'0'='0 (Full)';'1'='1 (1/2)';'2'='2 (1/4)';'3'='3 (1/8)';'4'='4 (1/16)'}) 'Screen divisor exponent for lens flares'

    $gPost = Add-SdkQualityGroup $quality 'POST-PROCESSING & MOTION BLUR'
    Add-SdkQualityItem $gPost 'motion_blur' 'Motion blur' $onOff 'Camera & object motion blur'
    Add-SdkQualityItem $gPost 'motion_blur_limit' 'Motion blur limit' ([ordered]@{default='Default';'4'='4';'8'='8';'12'='12';'16'='16 (Default)';'24'='24';'32'='32'}) 'Max blur streak length'
    Add-SdkQualityItem $gPost 'motion_blur_scale' 'Motion blur scale' ([ordered]@{default='Default';'0.25'='0.25x';'0.5'='0.5x';'0.75'='0.75x';'1'='1x';'1.5'='1.5x';'2'='2x'}) 'Strength multiplier on blur length'
    $gammaChoices = [ordered]@{default='Default (15 / 2.4)'}
    foreach ($gv in 0..30) { $gammaChoices[[string]$gv] = "$gv ($([math]::Round($gv * 0.0533 + 1.6, 2)))" }
    Add-SdkQualityItem $gPost 'gamma' 'Gamma' $gammaChoices 'Picture gamma (title default is 15 = 2.4)'
    Add-SdkQualityItem $gPost 'sharpen_intensity' 'Sharpening strength (adv.)' ([ordered]@{default='Default';'0'='0';'0.25'='0.25';'0.5'='0.5';'0.75'='0.75';'1'='1.0';'1.25'='1.25';'1.5'='1.5';'2'='2.0'}) 'Advanced sharpening intensity'

    $gLod = Add-SdkQualityGroup $quality 'DRAW DISTANCE, LOD & ADVANCED GPU'
    Add-SdkQualityItem $gLod 'lod_scale' 'Object detail distance' $lodStd 'Distance scale for general object LOD'
    Add-SdkQualityItem $gLod 'grass_lod' 'Grass detail distance' $lodStd 'Distance scale for grass rendering'
    Add-SdkQualityItem $gLod 'vehicle_lod_bias' 'Vehicle detail bias' ([ordered]@{default='Default';'-1'='-1';'-0.5'='-0.5';'0'='0';'0.5'='0.5';'1'='1'}) 'LOD distance bias for vehicles'
    Add-SdkQualityItem $gLod 'vehicle_hd_count' 'High-detail vehicles' ([ordered]@{default='Default';'0'='0';'1'='1';'2'='2';'3'='3';'4'='4';'6'='6';'8'='8'}) 'Max vehicles in high detail at once'
    Add-SdkQualityItem $gLod 'small_cull_threshold' 'Small object cull size' ([ordered]@{default='Default';'0'='0 (Draw all)';'0.5'='0.5';'1'='1';'2'='2';'4'='4'}) 'Minimum screen size before culling'
    Add-SdkQualityItem $gLod 'tex_lod_scale_global' 'Texture distance (all)' $lodStd 'Global texture LOD distance scale'
    Add-SdkQualityItem $gLod 'tex_lod_scale_mat_high' 'Texture distance (high mat.)' ([ordered]@{default='Default';'0.0625'='0.0625x';'0.125'='0.125x';'0.1875'='0.1875x';'0.25'='0.25x';'0.375'='0.375x';'0.5'='0.5x';'1'='1x'}) 'High-detail materials distance scale'
    Add-SdkQualityItem $gLod 'tex_lod_scale_mat_med' 'Texture distance (medium mat.)' ([ordered]@{default='Default';'0.125'='0.125x';'0.25'='0.25x';'0.375'='0.375x';'0.5'='0.5x';'0.75'='0.75x';'1'='1x';'2'='2x'}) 'Medium-detail materials distance scale'
    Add-SdkQualityItem $gLod 'tex_lod_scale_mat_low' 'Texture distance (low mat.)' $lodStd 'Low-detail materials distance scale'
    Add-SdkQualityItem $gLod 'tex_lod_scale_buildings' 'Texture distance (buildings)' $lodStd 'Building texture distance scale'
    Add-SdkQualityItem $gLod 'tex_lod_scale_objects' 'Texture distance (objects)' $lodStd 'Object texture distance scale'
    Add-SdkQualityItem $gLod 'tex_lod_scale_hd' 'Texture distance (HD models)' $lodStd 'High-detail models distance scale'
    Add-SdkQualityItem $gLod 'tex_lod_scale_orphan_hd' 'Texture distance (lone HD)' $lodStd 'Unparented HD models distance scale'
    Add-SdkQualityItem $gLod 'tex_lod_scale_lod' 'Texture distance (distant)' ([ordered]@{default='Default';'0.5'='0.5x';'1'='1x';'1.5'='1.5x';'2'='2x';'3'='3x';'4'='4x';'8'='8x'}) 'Distant model LOD texture distance'
    Add-SdkQualityItem $gLod 'tex_lod_scale_slod1' 'Texture distance (far 1)' ([ordered]@{default='Default';'1'='1x';'2'='2x';'3'='3x';'4'='4x';'6'='6x';'8'='8x';'16'='16x'}) 'Far models level 1 distance scale'
    Add-SdkQualityItem $gLod 'tex_lod_scale_slod2' 'Texture distance (far 2)' ([ordered]@{default='Default';'2'='2x';'4'='4x';'6'='6x';'8'='8x';'12'='12x';'16'='16x';'32'='32x'}) 'Far models level 2 distance scale'
    Add-SdkQualityItem $gLod 'tex_lod_scale_slod3' 'Texture distance (far 3)' ([ordered]@{default='Default';'4'='4x';'8'='8x';'12'='12x';'16'='16x';'24'='24x';'32'='32x';'64'='64x'}) 'Far models level 3 distance scale'
    Add-SdkQualityItem $gLod 'tex_lod_scale_slod4' 'Texture distance (far 4)' ([ordered]@{default='Default';'8'='8x';'16'='16x';'24'='24x';'32'='32x';'48'='48x';'64'='64x';'128'='128x'}) 'Far models level 4 distance scale'
    Add-SdkQualityItem $gLod 'vrs_enabled' 'Variable-rate shading (VRS)' $onOff 'Hardware variable-rate shading'
    Add-SdkQualityItem $gLod 'async_compute_enabled' 'Asynchronous compute' $onOff 'Run work on async compute queue'
    Add-SdkQualityItem $gLod 'transfer_queues_enabled' 'Transfer queues' $onOff 'Use dedicated GPU transfer queues'
    Add-SdkQualityItem $gLod 'map_msaa' 'Map multisampling' $onOff 'MSAA on in-game map rendering'
    Add-SdkQualityItem $gLod 'graphics_quality_preset' 'Graphics quality preset #' $zeroToThree 'Title internal preset index (0-3)'

    $qualitySearch = $form.FindName('QualitySearch')
    $qualitySearchHint = $form.FindName('QualitySearchHint')
    $qualitySearchClear = $form.FindName('QualitySearchClear')
    $qualitySearch.add_TextChanged({
        $q = $qualitySearch.Text.Trim().ToLowerInvariant()
        $hasText = $qualitySearch.Text.Length -gt 0
        $qualitySearchHint.Visibility = if ($hasText) { 'Collapsed' } else { 'Visible' }
        $qualitySearchClear.Visibility = if ($hasText) { 'Visible' } else { 'Collapsed' }
        foreach ($grp in $qualityGroups) {
            $visibleCount = 0
            foreach ($item in $grp.Items) {
                $match = (-not $q) -or ($item.SearchText.Contains($q))
                $item.Row.Visibility = if ($match) { 'Visible' } else { 'Collapsed' }
                if ($match) { $visibleCount++ }
            }
            $grp.Header.Visibility = if ($visibleCount -gt 0) { 'Visible' } else { 'Collapsed' }
        }
    })
    $qualitySearchClear.add_Click({ $qualitySearch.Text = '' })

    function Add-SdkFolderChoice($List, [string]$Label, [string]$Value, [string]$Hint = '') {
        $panel = [Windows.Controls.Grid]::new()
        $colText = [Windows.Controls.ColumnDefinition]::new()
        $colText.Width = [Windows.GridLength]::new(1, 'Star')
        $colBtn = [Windows.Controls.ColumnDefinition]::new()
        $colBtn.Width = [Windows.GridLength]::Auto
        $panel.ColumnDefinitions.Add($colText)
        $panel.ColumnDefinitions.Add($colBtn)
        $panel.VerticalAlignment = 'Center'

        $box = [Windows.Controls.TextBox]::new()
        $box.Text = $Value
        $box.Height = 36
        $box.VerticalContentAlignment = 'Center'
        [Windows.Automation.AutomationProperties]::SetName($box,$Label)
        [Windows.Controls.Grid]::SetColumn($box,0)
        [void]$panel.Children.Add($box)

        $browse = [Windows.Controls.Button]::new()
        $browse.Content = 'Browse...'
        $browse.Height = 36
        $browse.Padding = [Windows.Thickness]::new(14,0,14,0)
        $browse.Margin = [Windows.Thickness]::new(8,0,0,0)
        $browse.add_Click({
            $picked = Select-SdkGameDir $box.Text.Trim()
            if ($picked) {
                if (-not (Test-Path -LiteralPath (Join-Path $picked 'game_scarlett_master.exe'))) {
                    [Windows.MessageBox]::Show("Could not find game_scarlett_master.exe in:`n$picked", 'SDK Build Launcher', 'OK', 'Warning') | Out-Null
                    return
                }
                $box.Text = $picked
            }
        })
        [Windows.Controls.Grid]::SetColumn($browse,1)
        [void]$panel.Children.Add($browse)

        $null = New-SdkRow $List $Label $Hint $panel
        return $box
    }

    $runtimeFields.console = Add-SdkChoice $system 'Console target' $Options.console ([ordered]@{'series-x'='Series X';'series-s'='Series S'}) 'Xbox hardware profile to emulate'
    $runtimeFields.keyboard = Add-SdkChoice $system 'Keyboard and mouse' $Options.keyboard ([ordered]@{on='Enabled';off='Disabled'})
    $runtimeFields.menyoo = Add-SdkChoice $system 'Menyoo mod menu' $Options.menyoo ([ordered]@{on='Enabled';off='Disabled'})
    $runtimeFields.shader_wait = Add-SdkChoice $system 'Shader warm-up' $Options.shader_wait ([ordered]@{full='Wait for pipelines';skip='Continue while pipelines compile'}) 'Wait before frame render or compile in background'
    $runtimeFields.recording_threads = Add-SdkChoice $system 'Recording threads' $Options.recording_threads ([ordered]@{default='Default';'5'='5';'6'='6';'7'='7';'8'='8'})
    $budgets = [ordered]@{default='Console default';'3000'='3000 MiB';'4000'='4000 MiB';'5000'='5000 MiB';'5500'='5500 MiB';'5800'='5800 MiB';'6200'='6200 MiB'}
    if (-not $budgets.Contains($Options.stream_budget)) { $budgets[$Options.stream_budget] = "$($Options.stream_budget) MiB" }
    $runtimeFields.stream_budget = Add-SdkChoice $system 'Streaming budget' $Options.stream_budget $budgets 'Memory pool allocated for world streaming'
    $gameDirBox = Add-SdkFolderChoice $system 'Game files folder' $GameDir 'Folder containing game_scarlett_master.exe'

    # Launcher updates card inside Settings -> Game & System
    $updatePanel = [Windows.Controls.StackPanel]::new()
    $updateTop = [Windows.Controls.Grid]::new()
    $uColText = [Windows.Controls.ColumnDefinition]::new()
    $uColText.Width = [Windows.GridLength]::new(1, 'Star')
    $uColBtn = [Windows.Controls.ColumnDefinition]::new()
    $uColBtn.Width = [Windows.GridLength]::Auto
    $updateTop.ColumnDefinitions.Add($uColText)
    $updateTop.ColumnDefinitions.Add($uColBtn)

    $repoBox = [Windows.Controls.TextBox]::new()
    $repoBox.Text = $updateConfig.repo
    $repoBox.Height = 36
    $repoBox.VerticalContentAlignment = 'Center'
    [Windows.Automation.AutomationProperties]::SetName($repoBox, 'GitHub repository')
    [Windows.Controls.Grid]::SetColumn($repoBox, 0)
    [void]$updateTop.Children.Add($repoBox)

    $checkBtn = [Windows.Controls.Button]::new()
    $checkBtn.Content = 'Check for Updates'
    $checkBtn.Height = 36
    $checkBtn.Padding = [Windows.Thickness]::new(14,0,14,0)
    $checkBtn.Margin = [Windows.Thickness]::new(8,0,0,0)
    [Windows.Controls.Grid]::SetColumn($checkBtn, 1)
    [void]$updateTop.Children.Add($checkBtn)
    [void]$updatePanel.Children.Add($updateTop)

    $updateStatus = [Windows.Controls.TextBlock]::new()
    $updateStatus.Text = "Current launcher version: v$($updateConfig.version)"
    $updateStatus.Foreground = $brushes.ConvertFromString('#9E92B8')
    $updateStatus.FontSize = 11.5
    $updateStatus.TextWrapping = 'Wrap'
    $updateStatus.Margin = [Windows.Thickness]::new(0,6,0,0)
    [void]$updatePanel.Children.Add($updateStatus)

    $flushUi = {
        [Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([Action]{}, [Windows.Threading.DispatcherPriority]::Background)
    }

    $checkBtn.add_Click({
        $checkBtn.IsEnabled = $false
        try {
            $normRepo = Normalize-SdkRepo $repoBox.Text
            if (-not $normRepo) {
                [Windows.MessageBox]::Show("Enter a GitHub repository first (for example: owner/repo).", 'SDK Launcher', 'OK', 'Information') | Out-Null
                return
            }
            $repoBox.Text = $normRepo
            $updateConfig.repo = $normRepo
            Write-SdkUpdateConfig $PSScriptRoot $updateConfig

            $updateStatus.Foreground = $brushes.ConvertFromString('#5CF2E8')
            $updateStatus.Text = 'Checking GitHub Releases...'
            & $flushUi

            $rel = Get-SdkLatestRelease $normRepo
            if ((Compare-SdkVersion $updateConfig.version $rel.Version) -le 0) {
                $updateStatus.Foreground = $brushes.ConvertFromString('#4CF5A2')
                $updateStatus.Text = "Up to date (v$($updateConfig.version))"
                return
            }

            $notes = ($rel.Notes -replace '\r?\n', "`n").Trim()
            if ($notes.Length -gt 400) { $notes = $notes.Substring(0, 400).TrimEnd() + '...' }
            $prompt = "Update available: v$($rel.Version) (current: v$($updateConfig.version))`nPackage: $($rel.AssetName)`n"
            if ($notes) { $prompt += "`nRelease notes:`n$notes`n" }
            $prompt += "`nDownload and install now? (Your game-dir.txt, options.ini, and data\ will be kept safe.)"

            $answer = [Windows.MessageBox]::Show($prompt, 'SDK Launcher Update Available', 'YesNo', 'Question')
            if ($answer -ne 'Yes') {
                $updateStatus.Foreground = $brushes.ConvertFromString('#FFB8DC')
                $updateStatus.Text = "Update available: v$($rel.Version)"
                return
            }

            $updateStatus.Foreground = $brushes.ConvertFromString('#5CF2E8')
            $updateStatus.Text = "Downloading & installing v$($rel.Version)..."
            & $flushUi

            $null = Install-SdkUpdate $packageRoot $rel.DownloadUrl $rel.Version $normRepo
            $updateConfig.version = $rel.Version
            $updateStatus.Foreground = $brushes.ConvertFromString('#4CF5A2')
            $updateStatus.Text = "Installed v$($rel.Version). Reopen launcher to apply."
            [Windows.MessageBox]::Show("Updated to v$($rel.Version)!`nThe launcher will now close so you can reopen the updated version.", 'SDK Launcher', 'OK', 'Information') | Out-Null
            $form.DialogResult = $false
        } catch {
            $msg = $_.Exception.Message
            $updateStatus.Foreground = $brushes.ConvertFromString('#FF8A9A')
            $updateStatus.Text = "Update check failed: $msg"
            [Windows.MessageBox]::Show($msg, 'SDK Launcher Update Error', 'OK', 'Warning') | Out-Null
        } finally {
            $checkBtn.IsEnabled = $true
        }
    })
    $null = New-SdkRow $system 'Launcher updates' 'GitHub repo (owner/repo) for launcher & bin updates' $updatePanel

    # Home controls & cards
    $heroBadgeBorder = $form.FindName('HeroBadgeBorder')
    $heroBadgeDot = $form.FindName('HeroBadgeDot')
    $heroBadgeText = $form.FindName('HeroBadgeText')
    $heroSubtitle = $form.FindName('HeroSubtitle')
    $homeBuild = $form.FindName('HomeBuild')
    $homeConsole = $form.FindName('HomeConsole')
    $homeResolution = $form.FindName('HomeResolution')
    $homeFps = $form.FindName('HomeFps')
    $btnDetectBest = $form.FindName('BtnDetectBest')
    $btnHomePlay = $form.FindName('BtnHomePlay')
    $btnQuickPreload = $form.FindName('BtnQuickPreload')
    $btnFullPreload = $form.FindName('BtnFullPreload')
    $btnSaveSettings = $form.FindName('BtnSaveSettings')

    $homeCallout = $form.FindName('HomeCallout')
    $homeCalloutDot = $form.FindName('HomeCalloutDot')
    $homeCalloutText = $form.FindName('HomeCalloutText')
    $btnHomeCallout = $form.FindName('BtnHomeCallout')

    $cardLastMain = $form.FindName('CardLastMain')
    $cardLastSub = $form.FindName('CardLastSub')
    $cardBuildMain = $form.FindName('CardBuildMain')
    $cardBuildSub = $form.FindName('CardBuildSub')
    $cardPcMain = $form.FindName('CardPcMain')
    $cardPcSub = $form.FindName('CardPcSub')
    $cardAudioMain = $form.FindName('CardAudioMain')
    $btnOpenSound = $form.FindName('BtnOpenSound')
    $recentRunsCount = $form.FindName('RecentRunsCount')
    $btnHomeLogsFolder = $form.FindName('BtnHomeLogsFolder')
    $homeRecentRuns = $form.FindName('HomeRecentRuns')

    # Hardware display
    $cardPcMain.Text = if ($hw.VramGb -gt 0) { "$($hw.ShortGpu) ($($hw.VramGb) GB)" } else { $hw.ShortGpu }
    $cardPcSub.Text = "$($hw.CpuName) • $($hw.RamGb) GB RAM"
    $cardAudioMain.Text = $hw.AudioName
    $form.FindName('AboutPcInfo').Text = "GPU: $($hw.GpuName) ($($hw.VramGb) GB VRAM)`nCPU: $($hw.CpuName) • System RAM: $($hw.RamGb) GB`nPrimary Display: $($hw.ScreenW) x $($hw.ScreenH) • Audio: $($hw.AudioName)"
    $btnOpenSound.add_Click({ Start-Process 'ms-settings:sound' })

    # Populate Home Quick Pickers
    $syncing = $false
    foreach ($item in $runtimeFields.console.Control.Items) { [void]$homeConsole.Items.Add($item) }
    foreach ($item in $profileFields.resolution.Control.Items) { [void]$homeResolution.Items.Add($item) }
    foreach ($item in $profileFields.frame_rate.Control.Items) { [void]$homeFps.Items.Add($item) }

    $syncHomeBuildDropdown = {
        $syncing = $true
        try {
            $homeBuild.Items.Clear()
            $selIdx = 0
            for ($i = 0; $i -lt $buildsConfig.builds.Count; $i++) {
                $b = $buildsConfig.builds[$i]
                [void]$homeBuild.Items.Add($b.name)
                if ($b.id -eq $buildsConfig.activeBuild) { $selIdx = $i }
            }
            if ($homeBuild.Items.Count -gt 0) { $homeBuild.SelectedIndex = $selIdx }
        } finally {
            $syncing = $false
        }
    }

    # Output & Stats elements
    $outputPicker = $form.FindName('OutputLogPicker')
    $outputText = $form.FindName('OutputLogText')
    $btnOutputRefresh = $form.FindName('BtnOutputRefresh')
    $btnOutputCopy = $form.FindName('BtnOutputCopy')
    $btnOutputOpen = $form.FindName('BtnOutputOpen')
    $script:outputLogPaths = @()

    $loadOutputLog = {
        param([string]$TargetPath = '')
        $logsDir = Join-Path $packageRoot 'logs'
        $histDir = Join-Path $logsDir 'history'
        $items = [Collections.Generic.List[hashtable]]::new()
        if (Test-Path -LiteralPath $logsDir) {
            foreach ($f in (Get-ChildItem -LiteralPath $logsDir -File -Filter '*.log*' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)) {
                $items.Add(@{ Label = $f.Name; Path = $f.FullName })
            }
        }
        if (Test-Path -LiteralPath $histDir) {
            foreach ($f in (Get-ChildItem -LiteralPath $histDir -File -Filter '*.log' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)) {
                $items.Add(@{ Label = "history\$($f.Name)"; Path = $f.FullName })
            }
        }
        $outputPicker.Items.Clear()
        $script:outputLogPaths = @()
        $pickIdx = 0
        for ($i = 0; $i -lt $items.Count; $i++) {
            [void]$outputPicker.Items.Add($items[$i].Label)
            $script:outputLogPaths += $items[$i].Path
            if ($TargetPath -and ($items[$i].Path -ieq $TargetPath)) { $pickIdx = $i }
        }
        if ($outputPicker.Items.Count -gt 0) {
            $outputPicker.SelectedIndex = $pickIdx
        } else {
            $outputText.Text = 'No logs recorded yet. Launch the game or run a shader preload first.'
        }
    }
    $outputPicker.add_SelectionChanged({
        $idx = $outputPicker.SelectedIndex
        if ($idx -ge 0 -and $idx -lt $script:outputLogPaths.Count) {
            $p = $script:outputLogPaths[$idx]
            if (Test-Path -LiteralPath $p) {
                $tail = Get-Content -LiteralPath $p -Tail 600 -ErrorAction SilentlyContinue
                $outputText.Text = ($tail -join "`r`n")
                $outputText.ScrollToEnd()
            }
        }
    })
    $btnOutputRefresh.add_Click({ & $loadOutputLog })
    $btnOutputCopy.add_Click({
        if ($outputText.Text) {
            [Windows.Clipboard]::SetText($outputText.Text)
            [Windows.MessageBox]::Show('Log output copied to clipboard.', 'SDK Launcher', 'OK', 'Information') | Out-Null
        }
    })
    $btnOutputOpen.add_Click({
        $idx = $outputPicker.SelectedIndex
        if ($idx -ge 0 -and $idx -lt $script:outputLogPaths.Count) {
            Start-Process 'notepad.exe' -ArgumentList ('"' + $script:outputLogPaths[$idx] + '"')
        }
    })

    $openLogInOutput = {
        param([string]$LogPath)
        $navOutput.IsChecked = $true
        & $loadOutputLog $LogPath
    }

    $openLogsFolder = {
        $lDir = Join-Path $packageRoot 'logs'
        New-Item -ItemType Directory -Path $lDir -Force | Out-Null
        Start-Process 'explorer.exe' -ArgumentList ('"' + $lDir + '"')
    }
    $btnHomeLogsFolder.add_Click($openLogsFolder)
    $form.FindName('BtnStatsLogs').add_Click($openLogsFolder)

    $statsTotalRuns = $form.FindName('StatsTotalRuns')
    $statsLastBuild = $form.FindName('StatsLastBuild')
    $statsCacheSize = $form.FindName('StatsCacheSize')
    $statsSavesCount = $form.FindName('StatsSavesCount')

    $refreshDashboard = {
        $syncing = $true
        try {
            $homeConsole.SelectedIndex = $runtimeFields.console.Control.SelectedIndex
            $homeResolution.SelectedIndex = $profileFields.resolution.Control.SelectedIndex
            $homeFps.SelectedIndex = $profileFields.frame_rate.Control.SelectedIndex
        } finally {
            $syncing = $false
        }

        $curBuild = Get-SdkActiveBuild $buildsConfig
        $versionBadge.Text = "build $($curBuild.version)"
        $cacheDir = Resolve-SdkBuildCacheDir $packageRoot $curBuild
        $cacheStats = Get-SdkCacheStats $cacheDir
        $buildInstalled = Test-SdkBuildInstalled $packageRoot $curBuild
        $supportsPrecompile = $buildInstalled -and (Test-SdkSupportsPrecompile (Resolve-SdkBuildDir $packageRoot $curBuild))
        $btnQuickPreload.Visibility = if ($LaunchAfterSaving -and $supportsPrecompile) { 'Visible' } else { 'Collapsed' }
        $btnFullPreload.Visibility = if ($LaunchAfterSaving -and $supportsPrecompile) { 'Visible' } else { 'Collapsed' }
        $currentDir = $gameDirBox.Text.Trim()
        $gameFilesOk = $currentDir -and (Test-Path -LiteralPath (Join-Path $currentDir 'game_scarlett_master.exe'))

        $conLabel = [string]$runtimeFields.console.Control.SelectedItem
        $resLabel = [string]$profileFields.resolution.Control.SelectedItem
        $upLabel = [string]$profileFields.upscaler.Control.SelectedItem
        $fgKey = $profileFields.frame_generation.Keys[$profileFields.frame_generation.Control.SelectedIndex]
        $fgLabel = if ($fgKey -eq 'off') { 'FG Off' } else { "FG $fgKey" }
        $heroSubtitle.Text = "$conLabel  •  $resLabel  •  $upLabel  •  $fgLabel"

        $cardBuildMain.Text = "$($curBuild.name) v$($curBuild.version)"
        $cardBuildSub.Text = if ($cacheStats.Preloaded) { "$($cacheStats.SizeMB) MB shader cache" } elseif (-not $supportsPrecompile) { 'Compiles on first Play' } else { 'Never preloaded' }

        if (-not $gameFilesOk) {
            $heroBadgeBorder.Background = $brushes.ConvertFromString('#403A1822')
            $heroBadgeBorder.BorderBrush = $brushes.ConvertFromString('#66FF6B7B')
            $heroBadgeDot.Fill = $brushes.ConvertFromString('#FF6B7B')
            $heroBadgeText.Foreground = $brushes.ConvertFromString('#FFA4B0')
            $heroBadgeText.Text = 'Game files folder needed'

            $homeCallout.Background = $brushes.ConvertFromString('#36331922')
            $homeCallout.BorderBrush = $brushes.ConvertFromString('#66FF6B7B')
            $homeCalloutDot.Fill = $brushes.ConvertFromString('#FF6B7B')
            $homeCalloutText.Text = 'Point the launcher to your Xbox game files folder (containing game_scarlett_master.exe) before playing.'
            $btnHomeCallout.Content = 'Set folder'
            $btnHomeCallout.Tag = 'setdir'
        } elseif (-not $buildInstalled) {
            $heroBadgeBorder.Background = $brushes.ConvertFromString('#403A2818')
            $heroBadgeBorder.BorderBrush = $brushes.ConvertFromString('#66FFB86C')
            $heroBadgeDot.Fill = $brushes.ConvertFromString('#FFB86C')
            $heroBadgeText.Foreground = $brushes.ConvertFromString('#FFD29E')
            $heroBadgeText.Text = 'Build not installed'

            $homeCallout.Background = $brushes.ConvertFromString('#362A1B14')
            $homeCallout.BorderBrush = $brushes.ConvertFromString('#55FFB86C')
            $homeCalloutDot.Fill = $brushes.ConvertFromString('#FFB86C')
            $homeCalloutText.Text = "$($curBuild.name) is not installed yet. Open Builds to install it or switch to an installed build."
            $btnHomeCallout.Content = 'Open Builds'
            $btnHomeCallout.Tag = 'builds'
        } elseif (-not $cacheStats.Preloaded) {
            $heroBadgeBorder.Background = $brushes.ConvertFromString('#403A2818')
            $heroBadgeBorder.BorderBrush = $brushes.ConvertFromString('#66FFB86C')
            $heroBadgeDot.Fill = $brushes.ConvertFromString('#FFB86C')
            $heroBadgeText.Foreground = $brushes.ConvertFromString('#FFD29E')
            $homeCallout.Background = $brushes.ConvertFromString('#362A1B14')
            $homeCallout.BorderBrush = $brushes.ConvertFromString('#55FFB86C')
            $homeCalloutDot.Fill = $brushes.ConvertFromString('#FFB86C')
            if ($supportsPrecompile) {
                $heroBadgeText.Text = 'Preload recommended'
                $homeCalloutText.Text = 'This build has not warmed its shader cache yet. Run Full preload once to reduce in-game compile stutter.'
                $btnHomeCallout.Content = 'Full preload'
                $btnHomeCallout.Tag = 'preload'
            } else {
                $heroBadgeText.Text = 'First-run shader build on Play'
                $homeCalloutText.Text = "$($curBuild.name) builds its shader cache automatically on your first Play (several minutes once, then fast)."
                $btnHomeCallout.Content = 'Play now'
                $btnHomeCallout.Tag = 'play'
            }
        } else {
            $heroBadgeBorder.Background = $brushes.ConvertFromString('#40142C24')
            $heroBadgeBorder.BorderBrush = $brushes.ConvertFromString('#554CF5A2')
            $heroBadgeDot.Fill = $brushes.ConvertFromString('#4CF5A2')
            $heroBadgeText.Foreground = $brushes.ConvertFromString('#9CF7C9')
            $heroBadgeText.Text = 'Ready to play'

            $homeCallout.Background = $brushes.ConvertFromString('#2B142B24')
            $homeCallout.BorderBrush = $brushes.ConvertFromString('#444CF5A2')
            $homeCalloutDot.Fill = $brushes.ConvertFromString('#4CF5A2')
            $homeCalloutText.Text = "$($curBuild.name) is ready ($($cacheStats.SizeMB) MB shader cache). Press Play to launch."
            if ($supportsPrecompile) {
                $btnHomeCallout.Content = 'Quick preload'
                $btnHomeCallout.Tag = 'quick'
            } else {
                $btnHomeCallout.Content = 'Play now'
                $btnHomeCallout.Tag = 'play'
            }
        }

        $runs = Get-SdkRunLogs $packageRoot
        $recentRunsCount.Text = [string]$runs.Count
        $homeRecentRuns.Children.Clear()
        $listStats.Children.Clear()

        if ($runs.Count -gt 0) {
            $last = $runs[0]
            $cardLastMain.Text = $last.Title
            $cardLastSub.Text = "$($last.Console) • $($last.DateText)"
        } else {
            $cardLastMain.Text = 'No runs yet'
            $cardLastSub.Text = 'Launch once to record stats'
        }

        $statsTotalRuns.Text = [string]$runs.Count
        $statsLastBuild.Text = $curBuild.name
        $statsCacheSize.Text = "$($cacheStats.SizeMB) MB"
        $savesRoot = Join-Path $packageRoot 'data\7952987A\saves'
        $saveSlots = if (Test-Path -LiteralPath $savesRoot) { @(Get-ChildItem -LiteralPath $savesRoot -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'SARC|SettingsProfile' }) } else { @() }
        $statsSavesCount.Text = [string]$saveSlots.Count

        $idxRun = 0
        foreach ($r in $runs) {
            $rCard = [Windows.Controls.Border]::new()
            $rCard.CornerRadius = [Windows.CornerRadius]::new(11)
            $rCard.Background = $cardBgBrush
            $rCard.BorderBrush = $cardBorderBrush
            $rCard.BorderThickness = [Windows.Thickness]::new(1)
            $rCard.Padding = [Windows.Thickness]::new(14,10,14,10)
            $rCard.Margin = [Windows.Thickness]::new(0,0,0,8)

            $dock = [Windows.Controls.DockPanel]::new()
            $dock.LastChildFill = $false
            $left = [Windows.Controls.StackPanel]::new()
            $t1 = [Windows.Controls.TextBlock]::new()
            $t1.Text = "$($r.DateText)  —  $($r.Title)"
            $t1.Foreground = $brushes.ConvertFromString('#FFFFFF')
            $t1.FontSize = 13
            $t1.FontWeight = 'SemiBold'
            $t2 = [Windows.Controls.TextBlock]::new()
            $metaParts = @($r.Console)
            if ($r.Res) { $metaParts += $r.Res }
            if ($r.Upscaler) { $metaParts += $r.Upscaler }
            $metaParts += "$($r.SizeKB) KB ($($r.FileName))"
            $t2.Text = ($metaParts -join '  •  ')
            $t2.Foreground = $brushes.ConvertFromString('#9E92B8')
            $t2.FontSize = 11.5
            $t2.Margin = [Windows.Thickness]::new(0,2,0,0)
            [void]$left.Children.Add($t1)
            [void]$left.Children.Add($t2)
            [Windows.Controls.DockPanel]::SetDock($left, 'Left')
            [void]$dock.Children.Add($left)

            $rightBtns = [Windows.Controls.StackPanel]::new()
            $rightBtns.Orientation = 'Horizontal'
            $rightBtns.VerticalAlignment = 'Center'
            $btnOpen = [Windows.Controls.Button]::new()
            $btnOpen.Content = 'Open log'
            $btnOpen.Padding = [Windows.Thickness]::new(10,5,10,5)
            $btnOpen.Margin = [Windows.Thickness]::new(0,0,6,0)
            $btnOpen.Tag = $r.FilePath
            $btnOpen.add_Click({ Start-Process 'notepad.exe' -ArgumentList ('"' + $this.Tag + '"') })
            $btnShow = [Windows.Controls.Button]::new()
            $btnShow.Content = 'Show'
            $btnShow.Padding = [Windows.Thickness]::new(10,5,10,5)
            $btnShow.Tag = $r.FilePath
            $btnShow.add_Click({ & $openLogInOutput $this.Tag })
            [void]$rightBtns.Children.Add($btnOpen)
            [void]$rightBtns.Children.Add($btnShow)
            [Windows.Controls.DockPanel]::SetDock($rightBtns, 'Right')
            [void]$dock.Children.Add($rightBtns)

            $rCard.Child = $dock
            if ($idxRun -lt 6) {
                [void]$homeRecentRuns.Children.Add($rCard)
            }
            # Clone summary row for Stats list
            $sCard = [Windows.Controls.Border]::new()
            $sCard.CornerRadius = [Windows.CornerRadius]::new(11)
            $sCard.Background = $cardBgBrush
            $sCard.BorderBrush = $cardBorderBrush
            $sCard.BorderThickness = [Windows.Thickness]::new(1)
            $sCard.Padding = [Windows.Thickness]::new(14,10,14,10)
            $sCard.Margin = [Windows.Thickness]::new(0,0,8,8)
            $sTxt = [Windows.Controls.TextBlock]::new()
            $sTxt.Text = "$($r.DateText)  |  $($r.Title)  |  $($metaParts -join ' • ')"
            $sTxt.Foreground = $brushes.ConvertFromString('#E4DCF5')
            $sTxt.FontSize = 12.5
            $sCard.Child = $sTxt
            [void]$listStats.Children.Add($sCard)
            $idxRun++
        }
    }

    # 2-way sync handlers
    $homeConsole.add_SelectionChanged({
        if ($syncing -or $homeConsole.SelectedIndex -lt 0) { return }
        $runtimeFields.console.Control.SelectedIndex = $homeConsole.SelectedIndex
    })
    $homeResolution.add_SelectionChanged({
        if ($syncing -or $homeResolution.SelectedIndex -lt 0) { return }
        $profileFields.resolution.Control.SelectedIndex = $homeResolution.SelectedIndex
    })
    $homeFps.add_SelectionChanged({
        if ($syncing -or $homeFps.SelectedIndex -lt 0) { return }
        $profileFields.frame_rate.Control.SelectedIndex = $homeFps.SelectedIndex
    })
    $runtimeFields.console.Control.add_SelectionChanged({ if (-not $syncing) { & $refreshDashboard } })
    $profileFields.resolution.Control.add_SelectionChanged({ if (-not $syncing) { & $refreshDashboard } })
    $profileFields.frame_rate.Control.add_SelectionChanged({ if (-not $syncing) { & $refreshDashboard } })
    $profileFields.upscaler.Control.add_SelectionChanged({ if (-not $syncing) { & $refreshDashboard } })
    $profileFields.frame_generation.Control.add_SelectionChanged({ if (-not $syncing) { & $refreshDashboard } })
    $gameDirBox.add_TextChanged({ if (-not $syncing) { & $refreshDashboard } })

    # Helper to select a ComboBox option by key
    $selectByKey = {
        param($Field, [string]$Key)
        for ($i = 0; $i -lt $Field.Keys.Count; $i++) {
            if ($Field.Keys[$i] -eq $Key) {
                $Field.Control.SelectedIndex = $i
                return
            }
        }
    }

    $btnDetectBest.add_Click({
        $targetRes = if ($hw.ScreenW -ge 3400 -and $hw.ScreenH -eq 1440) { '3440x1440' }
                     elseif ($hw.ScreenW -ge 3840 -and $hw.ScreenH -ge 2160) { '3840x2160' }
                     elseif ($hw.ScreenW -ge 2560 -and $hw.ScreenH -ge 1440) { '2560x1440' }
                     else { '1920x1080' }
        if ($hw.VramGb -gt 0 -and $hw.VramGb -lt 16 -and $targetRes -eq '3840x2160') { $targetRes = '2560x1440' }
        & $selectByKey $profileFields.resolution $targetRes
        & $selectByKey $profileFields.frame_rate '30'

        if ($hw.Vendor -eq 'nvidia') {
            & $selectByKey $profileFields.upscaler 'dlss'
            & $selectByKey $profileFields.frame_generator 'dlss'
            & $selectByKey $profileFields.reflex 'on'
            & $selectByKey $profileFields.upscaler_mode 'quality'
        } elseif ($hw.Vendor -eq 'amd') {
            & $selectByKey $profileFields.upscaler 'fsr'
            & $selectByKey $profileFields.frame_generator 'fsr'
            & $selectByKey $profileFields.reflex 'off'
            & $selectByKey $profileFields.upscaler_mode 'quality'
        }
        & $selectByKey $profileFields.frame_generation '2x'

        $budgetKey = if ($hw.VramGb -ge 16) { '6200' } elseif ($hw.VramGb -ge 12) { '5800' } elseif ($hw.VramGb -ge 8) { '4000' } else { '3000' }
        & $selectByKey $runtimeFields.stream_budget $budgetKey
        & $selectByKey $runtimeFields.console $(if ($hw.VramGb -ge 8 -or $hw.VramGb -eq 0) { 'series-x' } else { 'series-s' })

        & $refreshDashboard
        [Windows.MessageBox]::Show("Applied recommended settings for $($hw.ShortGpu) ($($hw.VramGb) GB VRAM) at ${targetRes}:`n• Upscaler: $($profileFields.upscaler.Control.SelectedItem) ($($profileFields.upscaler_mode.Control.SelectedItem))`n• Frame Cap: 30 FPS + 2x Frame Gen`n• Streaming Budget: $budgetKey MiB", 'Detect Best Settings', 'OK', 'Information') | Out-Null
    })

    # Keys Tab (bindings.ini editor)
    $script:keyBoxes = [Collections.Generic.List[hashtable]]::new()
    $getActiveBindingsPath = {
        $cur = Get-SdkActiveBuild $buildsConfig
        $bDir = Resolve-SdkBuildDir $packageRoot $cur
        $p = Join-Path $bDir 'bindings.ini'
        if (-not (Test-Path -LiteralPath $p)) { $p = Join-Path $PSScriptRoot 'bindings.ini' }
        return $p
    }
    $renderKeys = {
        $listKeys.Children.Clear()
        $script:keyBoxes.Clear()
        $bPath = & $getActiveBindingsPath
        if (-not (Test-Path -LiteralPath $bPath)) {
            $empty = [Windows.Controls.TextBlock]::new()
            $empty.Text = "bindings.ini not found at $bPath"
            $empty.Foreground = $brushes.ConvertFromString('#FF8A9A')
            [void]$listKeys.Children.Add($empty)
            return
        }
        foreach ($line in [IO.File]::ReadAllLines($bPath)) {
            $trim = $line.Trim()
            if (-not $trim -or $trim.StartsWith('#') -or $trim.StartsWith(';')) { continue }
            $parts = $trim -split '=', 2
            if ($parts.Count -ne 2) { continue }
            $k = $parts[0].Trim()
            $v = $parts[1].Trim()
            $tb = [Windows.Controls.TextBox]::new()
            $tb.Text = $v
            $tb.Height = 34
            $tb.VerticalContentAlignment = 'Center'
            $null = New-SdkRow $listKeys $k "Key / option in $(Split-Path -Leaf $bPath)" $tb
            $script:keyBoxes.Add(@{ Key = $k; Box = $tb })
        }
    }
    $form.FindName('BtnKeysSave').add_Click({
        $bPath = & $getActiveBindingsPath
        if (-not (Test-Path -LiteralPath $bPath)) { return }
        $lines = [Collections.Generic.List[string]]::new([IO.File]::ReadAllLines($bPath))
        foreach ($item in $script:keyBoxes) {
            $pat = '^\s*' + [regex]::Escape($item.Key) + '\s*='
            $rep = "$($item.Key) = $($item.Box.Text.Trim())"
            for ($i = $lines.Count - 1; $i -ge 0; $i--) {
                if ($lines[$i] -match $pat) { $lines[$i] = $rep; break }
            }
        }
        [IO.File]::WriteAllText($bPath, ($lines -join "`n") + "`n", [Text.UTF8Encoding]::new($false))
        [Windows.MessageBox]::Show("Saved bindings to:`n$bPath", 'Keys Saved', 'OK', 'Information') | Out-Null
    })
    $form.FindName('BtnKeysReset').add_Click({
        $defaultsMap = @{
            MoveUp='W'; MoveLeft='A'; MoveDown='S'; MoveRight='D'
            RT='Mouse1'; LT='Mouse2'; Sprint='Shift'; SprintMode='tap'
            X='Space'; Y='F'; B='R'; RB='Q'; LB='Tab, WheelUp, WheelDown'
            LS='Ctrl, C'; RS='Mouse3'; DpadRight='E'; DpadLeft='G, Left'
            DpadUp='Up'; DpadDown='Down'; View='V'; Menu='Esc'; A='Enter'
            Sensitivity='0.045'; NativeAim='1'; InvertY='0'; MenuMouse='1'
        }
        foreach ($item in $script:keyBoxes) {
            if ($defaultsMap.ContainsKey($item.Key)) { $item.Box.Text = $defaultsMap[$item.Key] }
        }
    })

    # Saves Tab
    $savesRoot = Join-Path $packageRoot 'data\7952987A\saves'
    $renderSaves = {
        $listSaves.Children.Clear()
        if (-not (Test-Path -LiteralPath $savesRoot)) {
            $empty = [Windows.Controls.TextBlock]::new()
            $empty.Text = 'No saves folder found yet. Play and save in-game first.'
            $empty.Foreground = $brushes.ConvertFromString('#9E92B8')
            [void]$listSaves.Children.Add($empty)
            return
        }
        $files = @(Get-ChildItem -LiteralPath $savesRoot -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.DirectoryName -notmatch '\\$' -and $_.Name -notmatch '\.(bak|tmp)$' } | Sort-Object LastWriteTime -Descending)
        $primary = @($files | Where-Object { $_.FullName -notmatch '\\(Player|SARC|SettingsProfile)[^\\]*\\' })
        if ($primary.Count -eq 0) { $primary = $files | Select-Object -First 30 }
        foreach ($sf in $primary) {
            $card = [Windows.Controls.Border]::new()
            $card.CornerRadius = [Windows.CornerRadius]::new(11)
            $card.Background = $cardBgBrush
            $card.BorderBrush = $cardBorderBrush
            $card.BorderThickness = [Windows.Thickness]::new(1)
            $card.Padding = [Windows.Thickness]::new(14,10,14,10)
            $card.Margin = [Windows.Thickness]::new(0,0,8,8)
            $dock = [Windows.Controls.DockPanel]::new()
            $t1 = [Windows.Controls.TextBlock]::new()
            $t1.Text = $sf.Name
            $t1.Foreground = $brushes.ConvertFromString('#FFFFFF')
            $t1.FontSize = 13
            $t1.FontWeight = 'SemiBold'
            [Windows.Controls.DockPanel]::SetDock($t1, 'Left')
            $t2 = [Windows.Controls.TextBlock]::new()
            $t2.Text = "$($sf.LastWriteTime.ToString('yyyy-MM-dd HH:mm'))  •  $([math]::Round($sf.Length / 1KB, 1)) KB"
            $t2.Foreground = $brushes.ConvertFromString('#5CF2E8')
            $t2.FontSize = 12
            $t2.HorizontalAlignment = 'Right'
            [Windows.Controls.DockPanel]::SetDock($t2, 'Right')
            [void]$dock.Children.Add($t1)
            [void]$dock.Children.Add($t2)
            $card.Child = $dock
            [void]$listSaves.Children.Add($card)
        }
    }
    $form.FindName('BtnSavesFolder').add_Click({
        New-Item -ItemType Directory -Path $savesRoot -Force | Out-Null
        Start-Process 'explorer.exe' -ArgumentList ('"' + $savesRoot + '"')
    })
    $form.FindName('BtnSavesBackup').add_Click({
        if (-not (Test-Path -LiteralPath $savesRoot)) {
            [Windows.MessageBox]::Show('No saves folder found to back up.', 'Save Backup', 'OK', 'Information') | Out-Null
            return
        }
        $backupDir = Join-Path $packageRoot 'data\7952987A\backups'
        New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
        $zipOut = Join-Path $backupDir ("saves-" + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.zip')
        Compress-Archive -LiteralPath $savesRoot -DestinationPath $zipOut -Force
        [Windows.MessageBox]::Show("Saves backed up to:`n$zipOut", 'Save Backup', 'OK', 'Information') | Out-Null
    })

    # Mods Tab
    $modsBuildNote = $form.FindName('ModsBuildNote')
    $renderMods = $null
    $renderMods = {
        $listMods.Children.Clear()
        $curBuild = Get-SdkActiveBuild $buildsConfig
        $bDir = Resolve-SdkBuildDir $packageRoot $curBuild
        $modsBuildNote.Text = "Managing mods for active build: $($curBuild.name) ($($curBuild.path))"

        $catalog = Get-SdkModCatalog
        $keroseneOn = $false
        $swapOn = $false
        $statuses = @{}
        foreach ($m in $catalog) {
            $st = Get-SdkModStatus $packageRoot $bDir $m $modsState
            $statuses[$m.Id] = $st
            if ($m.Id -eq 'kerosene' -and $st.Enabled) { $keroseneOn = $true }
            if ($m.Id -eq 'protagonist-swap' -and $st.Enabled) { $swapOn = $true }
        }
        if ($keroseneOn -and $swapOn) {
            $warn = [Windows.Controls.Border]::new()
            $warn.CornerRadius = [Windows.CornerRadius]::new(10)
            $warn.Background = $brushes.ConvertFromString('#36332214')
            $warn.BorderBrush = $brushes.ConvertFromString('#66FFB86C')
            $warn.BorderThickness = [Windows.Thickness]::new(1)
            $warn.Padding = [Windows.Thickness]::new(14,10,14,10)
            $warn.Margin = [Windows.Thickness]::new(0,0,8,10)
            $wt = [Windows.Controls.TextBlock]::new()
            $wt.Text = 'Note: Both Kerosene and Protagonist Swap Mod default to F5. Change Kerosene''s hotkey in-game (Menu Settings > Hotkeys) if using both.'
            $wt.Foreground = $brushes.ConvertFromString('#FFD49E')
            $wt.FontSize = 12
            $wt.TextWrapping = 'Wrap'
            $warn.Child = $wt
            [void]$listMods.Children.Add($warn)
        }

        foreach ($m in $catalog) {
            $st = $statuses[$m.Id]
            $card = [Windows.Controls.Border]::new()
            $card.CornerRadius = [Windows.CornerRadius]::new(12)
            $card.Background = $cardBgBrush
            $card.BorderBrush = if ($st.Enabled) { $brushes.ConvertFromString('#664CF5A2') } else { $cardBorderBrush }
            $card.BorderThickness = [Windows.Thickness]::new(1)
            $card.Padding = [Windows.Thickness]::new(16,12,16,12)
            $card.Margin = [Windows.Thickness]::new(0,0,8,10)

            $dock = [Windows.Controls.DockPanel]::new()
            $dock.LastChildFill = $true

            $btnPanel = [Windows.Controls.StackPanel]::new()
            $btnPanel.Orientation = 'Horizontal'
            $btnPanel.VerticalAlignment = 'Center'
            $btnPanel.Margin = [Windows.Thickness]::new(12,0,0,0)

            $instBtn = [Windows.Controls.Button]::new()
            $instBtn.Content = if ($st.Installed) { 'Update / Reinstall' } else { 'Install' }
            $instBtn.Height = 34
            $instBtn.Padding = [Windows.Thickness]::new(12,0,12,0)
            $instBtn.Margin = [Windows.Thickness]::new(0,0,8,0)
            [void]$btnPanel.Children.Add($instBtn)

            $togBtn = [Windows.Controls.Button]::new()
            $togBtn.Content = if ($st.Enabled) { 'Disable' } else { 'Enable' }
            $togBtn.IsEnabled = $st.Installed
            $togBtn.Height = 34
            $togBtn.Padding = [Windows.Thickness]::new(12,0,12,0)
            $togBtn.Margin = [Windows.Thickness]::new(0,0,8,0)
            [void]$btnPanel.Children.Add($togBtn)

            $urlBtn = [Windows.Controls.Button]::new()
            $urlBtn.Content = 'GitHub'
            $urlBtn.Height = 34
            $urlBtn.Padding = [Windows.Thickness]::new(10,0,10,0)
            $urlBtn.Tag = $m.Url
            $urlBtn.add_Click({ Start-Process $this.Tag })
            [void]$btnPanel.Children.Add($urlBtn)

            [Windows.Controls.DockPanel]::SetDock($btnPanel, 'Right')
            [void]$dock.Children.Add($btnPanel)

            $info = [Windows.Controls.StackPanel]::new()
            $topRow = [Windows.Controls.StackPanel]::new()
            $topRow.Orientation = 'Horizontal'
            $nameTxt = [Windows.Controls.TextBlock]::new()
            $nameTxt.Text = $m.Name
            $nameTxt.Foreground = $brushes.ConvertFromString('#FFFFFF')
            $nameTxt.FontSize = 14.5
            $nameTxt.FontWeight = 'Bold'
            [void]$topRow.Children.Add($nameTxt)

            $hkPill = [Windows.Controls.Border]::new()
            $hkPill.CornerRadius = [Windows.CornerRadius]::new(6)
            $hkPill.Padding = [Windows.Thickness]::new(7,2,7,2)
            $hkPill.Margin = [Windows.Thickness]::new(8,0,0,0)
            $hkPill.Background = $brushes.ConvertFromString('#24FFFFFF')
            $hkTxt = [Windows.Controls.TextBlock]::new()
            $hkTxt.Text = $m.Hotkey
            $hkTxt.Foreground = $brushes.ConvertFromString('#5CF2E8')
            $hkTxt.FontSize = 10.5
            $hkTxt.FontWeight = 'SemiBold'
            $hkPill.Child = $hkTxt
            [void]$topRow.Children.Add($hkPill)

            $stPill = [Windows.Controls.Border]::new()
            $stPill.CornerRadius = [Windows.CornerRadius]::new(6)
            $stPill.Padding = [Windows.Thickness]::new(7,2,7,2)
            $stPill.Margin = [Windows.Thickness]::new(8,0,0,0)
            $stPill.BorderThickness = [Windows.Thickness]::new(1)
            $stTxt = [Windows.Controls.TextBlock]::new()
            $stTxt.FontSize = 10.5
            $stTxt.FontWeight = 'SemiBold'
            if ($st.Enabled) {
                $stPill.Background = $brushes.ConvertFromString('#18312B')
                $stPill.BorderBrush = $brushes.ConvertFromString('#35735F')
                $stTxt.Foreground = $brushes.ConvertFromString('#4CF5A2')
                $stTxt.Text = if ($st.Version) { "Active • v$($st.Version)" } else { 'Active' }
            } elseif ($st.Installed) {
                $stPill.Background = $brushes.ConvertFromString('#2A2238')
                $stPill.BorderBrush = $brushes.ConvertFromString('#5C4E85')
                $stTxt.Foreground = $brushes.ConvertFromString('#D8CAFF')
                $stTxt.Text = 'Disabled'
            } else {
                $stPill.Background = $brushes.ConvertFromString('#2D2028')
                $stPill.BorderBrush = $brushes.ConvertFromString('#7C486C')
                $stTxt.Foreground = $brushes.ConvertFromString('#FFB8DC')
                $stTxt.Text = 'Not Installed'
            }
            $stPill.Child = $stTxt
            [void]$topRow.Children.Add($stPill)
            [void]$info.Children.Add($topRow)

            $descTxt = [Windows.Controls.TextBlock]::new()
            $descTxt.Text = $m.Desc
            $descTxt.Foreground = $brushes.ConvertFromString('#C8BEDC')
            $descTxt.FontSize = 12
            $descTxt.TextWrapping = 'Wrap'
            $descTxt.Margin = [Windows.Thickness]::new(0,4,0,2)
            [void]$info.Children.Add($descTxt)

            $noteTxt = [Windows.Controls.TextBlock]::new()
            $noteTxt.Text = $st.Note
            $noteTxt.Foreground = $brushes.ConvertFromString('#8E82A6')
            $noteTxt.FontSize = 11.5
            $noteTxt.TextWrapping = 'Wrap'
            [void]$info.Children.Add($noteTxt)

            [void]$dock.Children.Add($info)
            $card.Child = $dock
            [void]$listMods.Children.Add($card)

            $ctx = @{ Mod = $m; Status = $st; NoteBlock = $noteTxt; InstBtn = $instBtn; BuildDir = $bDir }
            $instBtn.Tag = $ctx
            $togBtn.Tag = $ctx

            $instBtn.add_Click({
                $c = $this.Tag
                $c.InstBtn.IsEnabled = $false
                try {
                    $c.NoteBlock.Foreground = $brushes.ConvertFromString('#5CF2E8')
                    $c.NoteBlock.Text = "Downloading $($c.Mod.Name) from GitHub..."
                    & $flushUi
                    $res = Install-SdkModFromGitHub $packageRoot $c.BuildDir $c.Mod $modsState $PSScriptRoot
                    if ($c.Mod.Id -eq 'menyoo') { & $selectByKey $runtimeFields.menyoo 'on' }
                    if ($c.Mod.Id -eq 'manual-6') {
                        Set-SdkModEnabled $packageRoot $c.BuildDir $c.Mod $true $modsState $PSScriptRoot
                    }
                    & $renderMods
                    [Windows.MessageBox]::Show("$($c.Mod.Name) ($($res.Version)) installed into active build.", 'Mods Manager', 'OK', 'Information') | Out-Null
                } catch {
                    $c.NoteBlock.Foreground = $brushes.ConvertFromString('#FF8A9A')
                    $c.NoteBlock.Text = "Install failed: $($_.Exception.Message)"
                    [Windows.MessageBox]::Show($_.Exception.Message, 'Mods Manager Error', 'OK', 'Warning') | Out-Null
                } finally {
                    $c.InstBtn.IsEnabled = $true
                }
            })

            $togBtn.add_Click({
                $c = $this.Tag
                $nextState = -not $c.Status.Enabled
                Set-SdkModEnabled $packageRoot $c.BuildDir $c.Mod $nextState $modsState $PSScriptRoot
                if ($c.Mod.Id -eq 'menyoo') {
                    & $selectByKey $runtimeFields.menyoo $(if ($nextState) { 'on' } else { 'off' })
                }
                & $renderMods
            })
        }
    }
    $form.FindName('BtnModsRefresh').add_Click({ & $renderMods })

    # Builds Tab
    $newBuildName = $form.FindName('NewBuildName')
    $newBuildNameHint = $form.FindName('NewBuildNameHint')
    $newBuildRepo = $form.FindName('NewBuildRepo')
    $newBuildRepoHint = $form.FindName('NewBuildRepoHint')
    $btnAddBuild = $form.FindName('BtnAddBuild')

    $newBuildName.add_TextChanged({ $newBuildNameHint.Visibility = if ($newBuildName.Text.Length -gt 0) { 'Collapsed' } else { 'Visible' } })
    $newBuildRepo.add_TextChanged({ $newBuildRepoHint.Visibility = if ($newBuildRepo.Text.Length -gt 0) { 'Collapsed' } else { 'Visible' } })

    $renderBuilds = $null
    $renderBuilds = {
        $listBuilds.Children.Clear()
        foreach ($b in $buildsConfig.builds) {
            $isActive = ($b.id -eq $buildsConfig.activeBuild)
            $isInstalled = Test-SdkBuildInstalled $packageRoot $b

            $card = [Windows.Controls.Border]::new()
            $card.CornerRadius = [Windows.CornerRadius]::new(12)
            $card.Padding = [Windows.Thickness]::new(15,12,15,12)
            $card.Margin = [Windows.Thickness]::new(0,0,8,10)
            $card.Background = $cardBgBrush
            $card.BorderThickness = [Windows.Thickness]::new(1)
            $card.BorderBrush = if ($isActive) { $brushes.ConvertFromString('#88FF72C6') } else { $cardBorderBrush }

            $stack = [Windows.Controls.StackPanel]::new()
            $headerRow = [Windows.Controls.StackPanel]::new()
            $headerRow.Orientation = 'Horizontal'
            $titleBlock = [Windows.Controls.TextBlock]::new()
            $titleBlock.Text = $b.name
            $titleBlock.Foreground = $brushes.ConvertFromString('#FFFFFF')
            $titleBlock.FontSize = 14
            $titleBlock.FontWeight = 'Bold'
            $titleBlock.VerticalAlignment = 'Center'
            [void]$headerRow.Children.Add($titleBlock)

            if ($isActive) {
                $activePill = [Windows.Controls.Border]::new()
                $activePill.CornerRadius = [Windows.CornerRadius]::new(6)
                $activePill.Padding = [Windows.Thickness]::new(7,2,7,2)
                $activePill.Margin = [Windows.Thickness]::new(8,0,0,0)
                $activePill.Background = $brushes.ConvertFromString('#33FF45A8')
                $activePill.BorderBrush = $brushes.ConvertFromString('#88FF82C4')
                $activePill.BorderThickness = [Windows.Thickness]::new(1)
                $activeTxt = [Windows.Controls.TextBlock]::new()
                $activeTxt.Text = 'ACTIVE'
                $activeTxt.Foreground = $brushes.ConvertFromString('#FFD6EB')
                $activeTxt.FontSize = 10
                $activeTxt.FontWeight = 'Bold'
                $activePill.Child = $activeTxt
                [void]$headerRow.Children.Add($activePill)
            }

            $statusPill = [Windows.Controls.Border]::new()
            $statusPill.CornerRadius = [Windows.CornerRadius]::new(6)
            $statusPill.Padding = [Windows.Thickness]::new(7,2,7,2)
            $statusPill.Margin = [Windows.Thickness]::new(8,0,0,0)
            $statusPill.BorderThickness = [Windows.Thickness]::new(1)
            $statusTxt = [Windows.Controls.TextBlock]::new()
            $statusTxt.FontSize = 10.5
            $statusTxt.FontWeight = 'SemiBold'
            if ($isInstalled) {
                $statusPill.Background = $brushes.ConvertFromString('#18312B')
                $statusPill.BorderBrush = $brushes.ConvertFromString('#35735F')
                $statusTxt.Foreground = $brushes.ConvertFromString('#4CF5A2')
                $statusTxt.Text = "Installed • v$($b.version)"
            } else {
                $statusPill.Background = $brushes.ConvertFromString('#3A281E')
                $statusPill.BorderBrush = $brushes.ConvertFromString('#8A5A3C')
                $statusTxt.Foreground = $brushes.ConvertFromString('#FFB86C')
                $statusTxt.Text = 'Not Installed'
            }
            $statusPill.Child = $statusTxt
            [void]$headerRow.Children.Add($statusPill)
            [void]$stack.Children.Add($headerRow)

            $meta = [Windows.Controls.TextBlock]::new()
            $meta.Text = "Folder: $($b.path)   •   Cache: $($b.cache)"
            $meta.Foreground = $brushes.ConvertFromString('#9E92B8')
            $meta.FontSize = 11.5
            $meta.Margin = [Windows.Thickness]::new(0,4,0,9)
            [void]$stack.Children.Add($meta)

            $controlsGrid = [Windows.Controls.Grid]::new()
            $cRepo = [Windows.Controls.ColumnDefinition]::new()
            $cRepo.Width = [Windows.GridLength]::new(1, 'Star')
            $controlsGrid.ColumnDefinitions.Add($cRepo)
            for ($ci = 0; $ci -lt 3; $ci++) {
                $cAuto = [Windows.Controls.ColumnDefinition]::new()
                $cAuto.Width = [Windows.GridLength]::Auto
                $controlsGrid.ColumnDefinitions.Add($cAuto)
            }

            $rBox = [Windows.Controls.TextBox]::new()
            $rBox.Text = $b.repo
            $rBox.Height = 34
            $rBox.VerticalContentAlignment = 'Center'
            [Windows.Automation.AutomationProperties]::SetName($rBox, "$($b.name) repository")
            [Windows.Controls.Grid]::SetColumn($rBox, 0)
            [void]$controlsGrid.Children.Add($rBox)

            $actBtn = [Windows.Controls.Button]::new()
            $actBtn.Content = if ($isInstalled) { 'Check / Update' } else { 'Install' }
            $actBtn.Height = 34
            $actBtn.Padding = [Windows.Thickness]::new(12,0,12,0)
            $actBtn.Margin = [Windows.Thickness]::new(8,0,0,0)
            [Windows.Controls.Grid]::SetColumn($actBtn, 1)
            [void]$controlsGrid.Children.Add($actBtn)

            $selBtn = [Windows.Controls.Button]::new()
            $selBtn.Content = if ($isActive) { 'Active' } else { 'Select' }
            $selBtn.IsEnabled = (-not $isActive)
            $selBtn.Height = 34
            $selBtn.Padding = [Windows.Thickness]::new(12,0,12,0)
            $selBtn.Margin = [Windows.Thickness]::new(8,0,0,0)
            [Windows.Controls.Grid]::SetColumn($selBtn, 2)
            [void]$controlsGrid.Children.Add($selBtn)

            $st = [Windows.Controls.TextBlock]::new()
            $st.FontSize = 11.5
            $st.Foreground = $brushes.ConvertFromString('#9E92B8')
            $st.TextWrapping = 'Wrap'
            $st.Margin = [Windows.Thickness]::new(0,6,0,0)
            $st.Text = if ($b.repo) { "GitHub: $($b.repo)" } else { 'Enter owner/repo to enable updates for this build.' }

            $ctx = @{ Build = $b; RepoBox = $rBox; Status = $st; ActionBtn = $actBtn }
            $actBtn.Tag = $ctx
            $selBtn.Tag = $ctx

            $selBtn.add_Click({
                $c = $this.Tag
                $buildsConfig.activeBuild = $c.Build.id
                Write-SdkBuilds $PSScriptRoot $buildsConfig
                & $syncHomeBuildDropdown
                & $refreshDashboard
                & $renderBuilds
                & $renderMods
            })

            $actBtn.add_Click({
                $c = $this.Tag
                $bItem = $c.Build
                $stBox = $c.Status
                $c.ActionBtn.IsEnabled = $false
                try {
                    $norm = Normalize-SdkRepo $c.RepoBox.Text
                    if (-not $norm) {
                        [Windows.MessageBox]::Show("Enter a GitHub repository first (e.g. owner/repo).", 'SDK Build Manager', 'OK', 'Information') | Out-Null
                        return
                    }
                    $c.RepoBox.Text = $norm
                    $bItem.repo = $norm
                    Write-SdkBuilds $PSScriptRoot $buildsConfig
                    if ($bItem.id -eq 'default') {
                        $repoBox.Text = $norm
                        $updateConfig.repo = $norm
                        Write-SdkUpdateConfig $PSScriptRoot $updateConfig
                    }

                    $stBox.Foreground = $brushes.ConvertFromString('#5CF2E8')
                    $stBox.Text = 'Checking GitHub Releases...'
                    & $flushUi

                    $rel = Get-SdkLatestRelease $norm
                    $installedNow = Test-SdkBuildInstalled $packageRoot $bItem
                    if ($installedNow -and (Compare-SdkVersion $bItem.version $rel.Version) -le 0) {
                        $stBox.Foreground = $brushes.ConvertFromString('#4CF5A2')
                        $stBox.Text = "Up to date (v$($bItem.version))"
                        return
                    }

                    $notes = ($rel.Notes -replace '\r?\n', "`n").Trim()
                    if ($notes.Length -gt 400) { $notes = $notes.Substring(0, 400).TrimEnd() + '...' }
                    $actionLabel = if ($installedNow) { 'Update available' } else { 'Ready to install' }
                    $prompt = "$($bItem.name): $actionLabel v$($rel.Version)`nPackage: $($rel.AssetName)`nTarget folder: $($bItem.path)`n"
                    if ($notes) { $prompt += "`nRelease notes:`n$notes`n" }
                    $prompt += "`nDownload and install now?"

                    $answer = [Windows.MessageBox]::Show($prompt, 'SDK Build Manager', 'YesNo', 'Question')
                    if ($answer -ne 'Yes') {
                        $stBox.Foreground = $brushes.ConvertFromString('#FFB8DC')
                        $stBox.Text = "v$($rel.Version) available."
                        return
                    }

                    $stBox.Foreground = $brushes.ConvertFromString('#5CF2E8')
                    $stBox.Text = "Downloading & installing v$($rel.Version)..."
                    & $flushUi

                    $null = Install-SdkBuildUpdate $packageRoot $bItem $rel.DownloadUrl $rel.Version
                    $bItem.version = $rel.Version
                    Write-SdkBuilds $PSScriptRoot $buildsConfig
                    if ($bItem.id -eq 'default') {
                        $updateConfig.version = $rel.Version
                        Write-SdkUpdateConfig $PSScriptRoot $updateConfig
                    }
                    & $syncHomeBuildDropdown
                    & $refreshDashboard
                    & $renderBuilds
                    [Windows.MessageBox]::Show("$($bItem.name) installed (v$($rel.Version)).", 'SDK Build Manager', 'OK', 'Information') | Out-Null
                } catch {
                    $msg = $_.Exception.Message
                    $stBox.Foreground = $brushes.ConvertFromString('#FF8A9A')
                    $stBox.Text = "Error: $msg"
                    [Windows.MessageBox]::Show($msg, 'SDK Build Manager', 'OK', 'Warning') | Out-Null
                } finally {
                    $c.ActionBtn.IsEnabled = $true
                }
            })

            if ($b.id -ne 'default') {
                $remBtn = [Windows.Controls.Button]::new()
                $remBtn.Content = 'Remove'
                $remBtn.Height = 34
                $remBtn.Padding = [Windows.Thickness]::new(10,0,10,0)
                $remBtn.Margin = [Windows.Thickness]::new(8,0,0,0)
                $remBtn.Tag = $ctx
                $remBtn.add_Click({
                    $c = $this.Tag
                    $bItem = $c.Build
                    $ans = [Windows.MessageBox]::Show("Remove '$($bItem.name)' from the build list?", 'SDK Build Manager', 'YesNo', 'Question')
                    if ($ans -ne 'Yes') { return }
                    $bDir = Resolve-SdkBuildDir $packageRoot $bItem
                    if (Test-Path -LiteralPath $bDir) {
                        $delFiles = [Windows.MessageBox]::Show("Also delete downloaded files in:`n$bDir?", 'SDK Build Manager', 'YesNo', 'Question')
                        if ($delFiles -eq 'Yes') {
                            Remove-Item -LiteralPath $bDir -Recurse -Force -ErrorAction SilentlyContinue
                        }
                    }
                    [void]$buildsConfig.builds.Remove($bItem)
                    if ($buildsConfig.activeBuild -eq $bItem.id) {
                        $buildsConfig.activeBuild = 'default'
                    }
                    Write-SdkBuilds $PSScriptRoot $buildsConfig
                    & $syncHomeBuildDropdown
                    & $refreshDashboard
                    & $renderBuilds
                    & $renderMods
                })
                [Windows.Controls.Grid]::SetColumn($remBtn, 3)
                [void]$controlsGrid.Children.Add($remBtn)
            }

            [void]$stack.Children.Add($controlsGrid)
            [void]$stack.Children.Add($st)
            $card.Child = $stack
            [void]$listBuilds.Children.Add($card)
        }
    }

    $btnAddBuild.add_Click({
        $bName = $newBuildName.Text.Trim()
        if (-not $bName) {
            [Windows.MessageBox]::Show('Enter a build name first.', 'SDK Build Manager', 'OK', 'Warning') | Out-Null
            return
        }
        try {
            $norm = Normalize-SdkRepo $newBuildRepo.Text
            if (-not $norm) {
                [Windows.MessageBox]::Show('Enter a GitHub repository (owner/repo) for this build.', 'SDK Build Manager', 'OK', 'Warning') | Out-Null
                return
            }
        } catch {
            [Windows.MessageBox]::Show($_.Exception.Message, 'SDK Build Manager', 'OK', 'Warning') | Out-Null
            return
        }
        $existingIds = @($buildsConfig.builds | ForEach-Object { $_.id })
        $newId = New-SdkBuildId $bName $existingIds
        $buildsConfig.builds.Add(@{
            id      = $newId
            name    = $bName
            version = '0.0.0'
            repo    = $norm
            path    = "builds\$newId"
            cache   = "cache\$newId"
        })
        Write-SdkBuilds $PSScriptRoot $buildsConfig
        $newBuildName.Text = ''
        $newBuildRepo.Text = ''
        & $syncHomeBuildDropdown
        & $refreshDashboard
        & $renderBuilds
    })

    $homeBuild.add_SelectionChanged({
        if ($syncing -or $homeBuild.SelectedIndex -lt 0 -or $homeBuild.SelectedIndex -ge $buildsConfig.builds.Count) { return }
        $chosen = $buildsConfig.builds[$homeBuild.SelectedIndex]
        if ($chosen.id -ne $buildsConfig.activeBuild) {
            $buildsConfig.activeBuild = $chosen.id
            Write-SdkBuilds $PSScriptRoot $buildsConfig
            & $refreshDashboard
            & $renderBuilds
            & $renderMods
        }
    })

    # Rail switcher
    $switchRail = {
        param([string]$View)
        $panelHome.Visibility = if ($View -eq 'home') { 'Visible' } else { 'Collapsed' }
        $panelSettings.Visibility = if ($View -eq 'settings') { 'Visible' } else { 'Collapsed' }
        $panelKeys.Visibility = if ($View -eq 'keys') { 'Visible' } else { 'Collapsed' }
        $panelSaves.Visibility = if ($View -eq 'saves') { 'Visible' } else { 'Collapsed' }
        $panelMods.Visibility = if ($View -eq 'mods') { 'Visible' } else { 'Collapsed' }
        $panelBuilds.Visibility = if ($View -eq 'builds') { 'Visible' } else { 'Collapsed' }
        $panelStats.Visibility = if ($View -eq 'stats') { 'Visible' } else { 'Collapsed' }
        $panelOutput.Visibility = if ($View -eq 'output') { 'Visible' } else { 'Collapsed' }
        $panelAbout.Visibility = if ($View -eq 'about') { 'Visible' } else { 'Collapsed' }

        switch ($View) {
            'home'   { & $refreshDashboard }
            'keys'   { & $renderKeys }
            'saves'  { & $renderSaves }
            'mods'   { & $renderMods }
            'builds' { & $renderBuilds }
            'stats'  { & $refreshDashboard }
            'output' { & $loadOutputLog }
        }
    }
    $navHome.add_Checked({ & $switchRail 'home' })
    $navSettings.add_Checked({ & $switchRail 'settings' })
    $navKeys.add_Checked({ & $switchRail 'keys' })
    $navSaves.add_Checked({ & $switchRail 'saves' })
    $navMods.add_Checked({ & $switchRail 'mods' })
    $navBuilds.add_Checked({ & $switchRail 'builds' })
    $navStats.add_Checked({ & $switchRail 'stats' })
    $navOutput.add_Checked({ & $switchRail 'output' })
    $navAbout.add_Checked({ & $switchRail 'about' })

    $form.FindName('BtnStatsRefresh').add_Click({ & $refreshDashboard })

    # Action completion handler
    $script:pendingAction = 'Save'
    $completeAction = {
        param([string]$ActionName)
        $chosenDir = $gameDirBox.Text.Trim()
        if ($chosenDir -and -not (Test-Path -LiteralPath (Join-Path $chosenDir 'game_scarlett_master.exe'))) {
            $nested = Join-Path $chosenDir 'Mygame_xbox'
            if (Test-Path -LiteralPath (Join-Path $nested 'game_scarlett_master.exe')) {
                $chosenDir = $nested
                $gameDirBox.Text = $chosenDir
            }
        }
        if (-not $chosenDir -or -not (Test-Path -LiteralPath (Join-Path $chosenDir 'game_scarlett_master.exe'))) {
            $navSettings.IsChecked = $true
            $subSystem.IsChecked = $true
            [Windows.MessageBox]::Show("Please select the folder containing game_scarlett_master.exe.", 'SDK Launcher', 'OK', 'Warning') | Out-Null
            return
        }
        try {
            $normRepo = Normalize-SdkRepo $repoBox.Text
            $updateConfig.repo = $normRepo
            Write-SdkUpdateConfig $PSScriptRoot $updateConfig
            $defBuild = $buildsConfig.builds | Where-Object { $_.id -eq 'default' } | Select-Object -First 1
            if ($defBuild -and $defBuild.repo -ne $normRepo) {
                $defBuild.repo = $normRepo
                Write-SdkBuilds $PSScriptRoot $buildsConfig
            }
        } catch {
            $navSettings.IsChecked = $true
            $subSystem.IsChecked = $true
            [Windows.MessageBox]::Show($_.Exception.Message, 'SDK Launcher', 'OK', 'Warning') | Out-Null
            return
        }
        if ($ActionName -in 'Play','WarmQuick','WarmFull') {
            $curBuild = Get-SdkActiveBuild $buildsConfig
            if (-not (Test-SdkBuildInstalled $packageRoot $curBuild)) {
                $navBuilds.IsChecked = $true
                [Windows.MessageBox]::Show("The active build '$($curBuild.name)' is not installed yet.`nClick Install on it or select an installed build.", 'SDK Launcher', 'OK', 'Warning') | Out-Null
                return
            }
        }
        $script:pendingAction = $ActionName
        $form.DialogResult = $true
    }

    if (-not $LaunchAfterSaving) {
        $btnHomePlay.Content = 'Save Settings'
        $btnQuickPreload.Visibility = 'Collapsed'
        $btnFullPreload.Visibility = 'Collapsed'
        $btnHomePlay.add_Click({ & $completeAction 'Save' })
    } else {
        $btnHomePlay.add_Click({ & $completeAction 'Play' })
        $btnQuickPreload.add_Click({ & $completeAction 'WarmQuick' })
        $btnFullPreload.add_Click({ & $completeAction 'WarmFull' })
    }
    $btnSaveSettings.add_Click({ & $completeAction 'Save' })

    $btnHomeCallout.add_Click({
        switch ([string]$btnHomeCallout.Tag) {
            'setdir'  { $navSettings.IsChecked = $true; $subSystem.IsChecked = $true }
            'builds'  { $navBuilds.IsChecked = $true }
            'preload' { & $completeAction 'WarmFull' }
            'quick'   { & $completeAction 'WarmQuick' }
            'play'    { & $completeAction 'Play' }
        }
    })

    & $syncHomeBuildDropdown
    & $refreshDashboard
    & $renderBuilds
    & $renderMods

    if (-not $GameDir -or -not (Test-Path -LiteralPath (Join-Path $GameDir 'game_scarlett_master.exe'))) {
        $navSettings.IsChecked = $true
        $subSystem.IsChecked = $true
    }

    if ($form.ShowDialog() -ne $true) { return }

    $profileValues = [ordered]@{}
    $optionValues = [ordered]@{}
    foreach ($key in $profileFields.Keys) {
        $item = $profileFields[$key]
        $profileValues[$key] = $item.Keys[$item.Control.SelectedIndex]
    }
    foreach ($key in $runtimeFields.Keys) {
        $item = $runtimeFields[$key]
        $optionValues[$key] = $item.Keys[$item.Control.SelectedIndex]
    }
    return @{
        Profile = $profileValues
        Options = $optionValues
        GameDir = $gameDirBox.Text.Trim()
        Play    = ($LaunchAfterSaving -and $script:pendingAction -eq 'Play')
        Action  = $script:pendingAction
    }
}
