# Manual gearbox: an always-on-top, click-through gear display in the bottom-right corner of a screen,
# read from the file the layer keeps (VICTORY_MANUAL_HUD). Hidden on foot. Closes itself when the game exits.
#   big gear (R, 1-9), M = manual / A = automatic, a rev bar (green, yellow past 80 %, red past 92 %),
#   and the whole display flashes red when a downshift is refused (it would over-rev).
param([Parameter(Mandatory)][string]$File, [int]$Screen = 0, [int]$WaitSeconds = 900)
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class GearWin {
    [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int i);
    [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr h, int i, int v);
    public static void ClickThrough(IntPtr h) {
        SetWindowLong(h, -20, GetWindowLong(h, -20) | 0x80000 | 0x20 | 0x80 | 0x8000000);
    }
}
'@
$deadline = (Get-Date).AddSeconds($WaitSeconds)
$game = $null
while (-not $game -and (Get-Date) -lt $deadline) {
    $game = Get-Process | Where-Object { $_.Name -match 'victory' } | Select-Object -First 1
    if (-not $game) { Start-Sleep -Seconds 1 }
}
if (-not $game) { exit 0 }
$bounds = if ($Screen -lt 1) { [System.Windows.Forms.Screen]::PrimaryScreen.Bounds } else { (([System.Windows.Forms.Screen]::AllScreens | Where-Object { $_.DeviceName -like "*DISPLAY$Screen" } | Select-Object -First 1), [System.Windows.Forms.Screen]::PrimaryScreen | Where-Object { $_ } | Select-Object -First 1).Bounds }

$W = 150; $H = 120
$form = New-Object System.Windows.Forms.Form
$form.FormBorderStyle = 'None'; $form.ShowInTaskbar = $false; $form.TopMost = $true
$form.StartPosition = 'Manual'; $form.BackColor = [System.Drawing.Color]::Black; $form.Opacity = 0.0
$form.Size = New-Object System.Drawing.Size($W, $H)
$form.Location = New-Object System.Drawing.Point(($bounds.Right - $W - 40), ($bounds.Bottom - $H - 200))
$type = $form.GetType()
$type.GetProperty('DoubleBuffered', [Reflection.BindingFlags]'NonPublic,Instance').SetValue($form, $true, $null)
$form.Add_Shown({ [GearWin]::ClickThrough($form.Handle) })

$state = @{ Driving = $false; Manual = $false; Gear = 'N'; Revs = 0.0; Rpm = 0; Refused = $false; Clutch = $false; Last = '' }
$bigFont = New-Object System.Drawing.Font('Consolas', 44, [System.Drawing.FontStyle]::Bold)
$smallFont = New-Object System.Drawing.Font('Consolas', 11, [System.Drawing.FontStyle]::Bold)
$form.Add_Paint({
    param($sender, $e)
    $g = $e.Graphics
    $g.SmoothingMode = 'AntiAlias'; $g.TextRenderingHint = 'AntiAliasGridFit'
    $bg = if ($state.Refused) { [System.Drawing.Color]::FromArgb(140, 0, 0) } else { [System.Drawing.Color]::Black }
    $g.Clear($bg)
    $white = [System.Drawing.Brushes]::White
    $gearBrush = if ($state.Clutch) { [System.Drawing.Brushes]::Gold } else { $white }
    $g.DrawString($state.Gear, $bigFont, $gearBrush, 12, 4)
    $mode = if ($state.Manual) { 'MANUAL' } else { 'AUTO' }
    $modeBrush = if ($state.Manual) { [System.Drawing.Brushes]::Gold } else { [System.Drawing.Brushes]::Gray }
    $g.DrawString($mode, $smallFont, $modeBrush, 80, 14)
    $g.DrawString(('{0,5}' -f $state.Rpm), $smallFont, $white, 80, 40)
    $g.DrawString('RPM', $smallFont, [System.Drawing.Brushes]::Gray, 104, 58)
    # Rev bar along the bottom.
    $x = 12; $y = 92; $bw = $W - 24; $bh = 14
    $g.FillRectangle([System.Drawing.Brushes]::DimGray, $x, $y, $bw, $bh)
    $share = [Math]::Max(0.0, [Math]::Min(1.0, $state.Revs))
    $colour = if ($state.Revs -ge 0.92) { [System.Drawing.Color]::Red } elseif ($state.Revs -ge 0.8) { [System.Drawing.Color]::Gold } else { [System.Drawing.Color]::LimeGreen }
    $brush = New-Object System.Drawing.SolidBrush($colour)
    $g.FillRectangle($brush, $x, $y, [int]($bw * $share), $bh)
    $brush.Dispose()
})

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 50
$timer.Add_Tick({
    if ($game.HasExited) { $timer.Stop(); $form.Close(); return }
    $line = $null
    try { $line = [System.IO.File]::ReadAllText($File).Trim() } catch { }
    if (-not $line -or $line -eq $state.Last) { return }
    $state.Last = $line
    $f = $line -split ' '
    if ($f.Count -lt 6) { return }
    $state.Driving = $f[0] -eq '1'; $state.Manual = $f[1] -eq '1'; $state.Gear = $f[2]
    $state.Revs = [double]::Parse($f[3], [cultureinfo]::InvariantCulture); $state.Rpm = [int]$f[4]; $state.Refused = $f[5] -eq '1'
    $state.Clutch = $f.Count -ge 7 -and $f[6] -eq '1'
    $form.Opacity = if ($state.Driving) { 0.8 } else { 0.0 }
    $form.Invalidate()
})
$timer.Start()
[System.Windows.Forms.Application]::Run($form)
