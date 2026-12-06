#requires -Version 5.1
<#
.SYNOPSIS
  Grok Build Launcher — удобный запуск Grok Build с выбором проекта и сессии.

.DESCRIPTION
  GUI: недавние проекты, избранное, поиск, список сессий, drag-and-drop,
  continue/resume, скриншот, Live Assist (экран+голос), Explorer/Terminal, CLI.
#>
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# Win32: active window bounds for screenshots
try {
    if (-not ('GrokLauncherNative' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class GrokLauncherNative {
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT lpRect);
    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
}
'@
    }
} catch {}

# ── Paths ──────────────────────────────────────────────────────────────────
$GrokHome     = Join-Path $env:USERPROFILE '.grok'
$GrokExe      = Join-Path $GrokHome 'bin\grok.exe'
$GrokIcon     = Join-Path $GrokHome 'assets\grok.ico'
$Sessions     = Join-Path $GrokHome 'sessions'
$Screenshots  = Join-Path $GrokHome 'screenshots'
$ConfigPath   = Join-Path $GrokHome 'launcher.json'
$ScriptDir    = Split-Path -Parent $MyInvocation.MyCommand.Path
$InstallCmd   = 'irm https://x.ai/cli/install.ps1 | iex'

# ── Config ─────────────────────────────────────────────────────────────────
function Get-LauncherConfig {
    $defaults = [ordered]@{
        favorites        = @()
        last_project     = $env:USERPROFILE
        continue_last    = $true
        always_approve   = $false
        close_after_open = $false
        worktree         = $false
        model            = ''
        extra_args       = ''
        window_bounds    = $null
        splitter_dist    = 0
        screenshot_delay = 2
        screenshot_prompt = 'Проанализируй скриншот экрана. Что на нём видно, ошибки, UI, текст?'
    }
    if (-not (Test-Path -LiteralPath $ConfigPath)) { return $defaults }
    try {
        $raw = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $cfg = $defaults.Clone()
        if ($null -ne $raw.favorites)        { $cfg.favorites = @($raw.favorites | ForEach-Object { [string]$_ }) }
        if ($raw.last_project)               { $cfg.last_project = [string]$raw.last_project }
        if ($null -ne $raw.continue_last)    { $cfg.continue_last = [bool]$raw.continue_last }
        if ($null -ne $raw.always_approve)   { $cfg.always_approve = [bool]$raw.always_approve }
        if ($null -ne $raw.close_after_open) { $cfg.close_after_open = [bool]$raw.close_after_open }
        if ($null -ne $raw.worktree)         { $cfg.worktree = [bool]$raw.worktree }
        if ($null -ne $raw.model)            { $cfg.model = [string]$raw.model }
        if ($null -ne $raw.extra_args)       { $cfg.extra_args = [string]$raw.extra_args }
        if ($raw.window_bounds)              { $cfg.window_bounds = $raw.window_bounds }
        if ($null -ne $raw.splitter_dist)    { $cfg.splitter_dist = [int]$raw.splitter_dist }
        if ($null -ne $raw.screenshot_delay) { $cfg.screenshot_delay = [int]$raw.screenshot_delay }
        if ($null -ne $raw.screenshot_prompt -and [string]$raw.screenshot_prompt) {
            $cfg.screenshot_prompt = [string]$raw.screenshot_prompt
        }
        return $cfg
    } catch {
        return $defaults
    }
}

function Save-LauncherConfig([hashtable]$cfg) {
    $obj = [pscustomobject]@{
        favorites         = @($cfg.favorites)
        last_project      = $cfg.last_project
        continue_last     = [bool]$cfg.continue_last
        always_approve    = [bool]$cfg.always_approve
        close_after_open  = [bool]$cfg.close_after_open
        worktree          = [bool]$cfg.worktree
        model             = [string]$cfg.model
        extra_args        = [string]$cfg.extra_args
        window_bounds     = $cfg.window_bounds
        splitter_dist     = [int]$cfg.splitter_dist
        screenshot_delay  = [int]$cfg.screenshot_delay
        screenshot_prompt = [string]$cfg.screenshot_prompt
    }
    $json = $obj | ConvertTo-Json -Depth 5
    $dir = Split-Path -Parent $ConfigPath
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [System.IO.File]::WriteAllText($ConfigPath, $json, [System.Text.UTF8Encoding]::new($false))
}

$Config = Get-LauncherConfig

# ── Helpers ────────────────────────────────────────────────────────────────
function Test-NoisePath([string]$path) {
    if (-not $path) { return $true }
    $p = $path.TrimEnd('\')
    if ($p -match '(?i)\\.grok\\bin$') { return $true }
    if ($p -match '(?i)\\.grok\\worktrees?(\\|$)') { return $true }
    if ($p -match '(?i)\\node_modules(\\|$)') { return $true }
    if ($p -match '(?i)\\AppData\\Local\\Temp(\\|$)') { return $true }
    if ($p -match '(?i)\\Temp\\grok') { return $true }
    return $false
}

function Normalize-PathKey([string]$path) {
    if (-not $path) { return '' }
    try {
        $full = [System.IO.Path]::GetFullPath($path.Trim())
    } catch {
        $full = $path.Trim()
    }
    return $full.TrimEnd('\').ToLowerInvariant()
}

function Decode-SessionGroupName([string]$name) {
    try {
        return [System.Uri]::UnescapeDataString($name)
    } catch {
        return $null
    }
}

function Get-SessionGroupPath([string]$projectPath) {
    if (-not (Test-Path -LiteralPath $Sessions)) { return $null }
    $want = Normalize-PathKey $projectPath
    if (-not $want) { return $null }

    foreach ($dir in (Get-ChildItem -LiteralPath $Sessions -Directory -ErrorAction SilentlyContinue)) {
        $cwdFile = Join-Path $dir.FullName '.cwd'
        $decoded = $null
        if (Test-Path -LiteralPath $cwdFile) {
            try { $decoded = (Get-Content -LiteralPath $cwdFile -Raw -Encoding UTF8).Trim() } catch {}
        }
        if (-not $decoded) { $decoded = Decode-SessionGroupName $dir.Name }
        if (-not $decoded) { continue }
        if ((Normalize-PathKey $decoded) -eq $want) { return $dir.FullName }
    }
    return $null
}

function Parse-SessionSummary([string]$summaryPath) {
    try {
        $raw = Get-Content -LiteralPath $summaryPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $id = $null
        if ($raw.info -and $raw.info.id) { $id = [string]$raw.info.id }
        if (-not $id) { $id = Split-Path -Leaf (Split-Path -Parent $summaryPath) }

        $title = $null
        if ($raw.generated_title) { $title = [string]$raw.generated_title }
        elseif ($raw.session_summary) { $title = [string]$raw.session_summary }
        if (-not $title) { $title = $id.Substring(0, [Math]::Min(8, $id.Length)) }

        $updated = $null
        foreach ($field in @('last_active_at', 'updated_at', 'created_at')) {
            if ($raw.$field) {
                try { $updated = [datetime]::Parse([string]$raw.$field, $null, [System.Globalization.DateTimeStyles]::RoundtripKind) } catch {}
                if ($updated) { break }
            }
        }
        if (-not $updated) {
            $updated = (Get-Item -LiteralPath $summaryPath).LastWriteTime
        }

        $msgs = 0
        if ($null -ne $raw.num_chat_messages) { $msgs = [int]$raw.num_chat_messages }
        elseif ($null -ne $raw.num_messages) { $msgs = [int]$raw.num_messages }

        $model = if ($raw.current_model_id) { [string]$raw.current_model_id } else { '' }
        $turn = if ($raw.last_turn_summary) { [string]$raw.last_turn_summary } else { '' }

        return [pscustomobject]@{
            Id       = $id
            Title    = $title
            Updated  = $updated
            Messages = $msgs
            Model    = $model
            Preview  = $turn
            Path     = Split-Path -Parent $summaryPath
        }
    } catch {
        return $null
    }
}

function Get-ProjectSessions([string]$projectPath, [int]$limit = 40) {
    $group = Get-SessionGroupPath $projectPath
    if (-not $group) { return @() }

    $list = [System.Collections.Generic.List[object]]::new()
    Get-ChildItem -LiteralPath $group -Directory -ErrorAction SilentlyContinue | ForEach-Object {
        $sum = Join-Path $_.FullName 'summary.json'
        if (-not (Test-Path -LiteralPath $sum)) { return }
        $s = Parse-SessionSummary $sum
        if ($s) { $list.Add($s) }
    }
    $list | Sort-Object Updated -Descending | Select-Object -First $limit
}

function Get-LatestSessionMeta([string]$projectPath) {
    $all = @(Get-ProjectSessions $projectPath 1)
    if ($all.Count -gt 0) { return $all[0] }
    return $null
}

function Get-GrokVersion {
    if (-not (Test-Path -LiteralPath $GrokExe)) { return 'не установлен' }
    try {
        $out = & $GrokExe --version 2>&1 | Out-String
        if ($out -match 'grok\s+([\d.]+)') { return $Matches[1] }
        $t = $out.Trim() -replace '\s+', ' '
        return $t.Substring(0, [Math]::Min(40, $t.Length))
    } catch { return '?' }
}

function Get-RecentProjects {
    $items = [System.Collections.Generic.List[object]]::new()
    $seen  = @{}

    foreach ($f in @($Config.favorites)) {
        if (-not $f) { continue }
        $key = Normalize-PathKey $f
        if (-not $key -or $seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        $exists = Test-Path -LiteralPath $f
        $meta = if ($exists) { Get-LatestSessionMeta $f } else { $null }
        $items.Add([pscustomobject]@{
            Path         = $f.TrimEnd('\')
            Kind         = '★ избранное'
            Modified     = if ($meta) { $meta.Updated } elseif ($exists) { (Get-Item -LiteralPath $f).LastWriteTime } else { [datetime]::MinValue }
            Exists       = $exists
            SortKey      = 0
            SessionTitle = if ($meta) { $meta.Title } else { '' }
            SessionMsgs  = if ($meta) { $meta.Messages } else { 0 }
            SessionId    = if ($meta) { $meta.Id } else { '' }
        })
    }

    if (Test-Path -LiteralPath $Sessions) {
        Get-ChildItem -LiteralPath $Sessions -Directory -ErrorAction SilentlyContinue | ForEach-Object {
            $cwdFile = Join-Path $_.FullName '.cwd'
            $path = $null
            if (Test-Path -LiteralPath $cwdFile) {
                try { $path = (Get-Content -LiteralPath $cwdFile -Raw -Encoding UTF8).Trim() } catch {}
            }
            if (-not $path) { $path = Decode-SessionGroupName $_.Name }
            if (-not $path -or $path -notmatch '^[A-Za-z]:\\') { return }
            if (Test-NoisePath $path) { return }

            $key = Normalize-PathKey $path
            if ($seen.ContainsKey($key)) {
                # refresh meta for favorites already added
                for ($i = 0; $i -lt $items.Count; $i++) {
                    if ((Normalize-PathKey $items[$i].Path) -eq $key) {
                        $meta = Get-LatestSessionMeta $path
                        if ($meta -and $meta.Updated -gt $items[$i].Modified) {
                            $items[$i].Modified = $meta.Updated
                            $items[$i].SessionTitle = $meta.Title
                            $items[$i].SessionMsgs = $meta.Messages
                            $items[$i].SessionId = $meta.Id
                        }
                        break
                    }
                }
                return
            }
            $seen[$key] = $true
            $exists = Test-Path -LiteralPath $path
            $meta = Get-LatestSessionMeta $path
            $items.Add([pscustomobject]@{
                Path         = $path.TrimEnd('\')
                Kind         = 'недавний'
                Modified     = if ($meta) { $meta.Updated } else { $_.LastWriteTime }
                Exists       = $exists
                SortKey      = 1
                SessionTitle = if ($meta) { $meta.Title } else { '' }
                SessionMsgs  = if ($meta) { $meta.Messages } else { 0 }
                SessionId    = if ($meta) { $meta.Id } else { '' }
            })
        }
    }

    $items | Sort-Object SortKey, @{ Expression = 'Modified'; Descending = $true } | Select-Object -First 60
}

function Split-ArgString([string]$s) {
    $result = [System.Collections.Generic.List[string]]::new()
    if ([string]::IsNullOrWhiteSpace($s)) { return $result }
    $re = [regex]::new('(?:"([^"]*)")|(\S+)')
    foreach ($m in $re.Matches($s.Trim())) {
        if ($m.Groups[1].Success) { $result.Add($m.Groups[1].Value) }
        else { $result.Add($m.Groups[2].Value) }
    }
    return $result
}

function Quote-Arg([string]$a) {
    if ($a -match '[\s"]') { return '"' + ($a -replace '"', '\"') + '"' }
    return $a
}

function Start-GrokInProject {
    param(
        [Parameter(Mandatory)][string]$ProjectPath,
        [switch]$ContinueLast,
        [string]$ResumeId = '',
        [switch]$AlwaysApprove,
        [switch]$Worktree,
        [string]$Model = '',
        [string]$ExtraArgs = '',
        [string]$Prompt = ''
    )

    if (-not (Test-Path -LiteralPath $GrokExe)) {
        $r = [System.Windows.Forms.MessageBox]::Show(
            "Grok Build не найден:`n$GrokExe`n`nОткрыть инструкцию установки?",
            'Grok Launcher', 'YesNo', 'Error')
        if ($r -eq 'Yes') {
            Start-Process 'https://docs.x.ai/docs/cli'
        }
        return $false
    }
    if (-not (Test-Path -LiteralPath $ProjectPath)) {
        [System.Windows.Forms.MessageBox]::Show(
            "Папка не существует:`n$ProjectPath",
            'Grok Launcher', 'OK', 'Warning') | Out-Null
        return $false
    }

    $argList = [System.Collections.Generic.List[string]]::new()
    if ($ResumeId) {
        $argList.Add('-r')
        $argList.Add($ResumeId)
    } elseif ($ContinueLast) {
        $argList.Add('-c')
    }
    if ($AlwaysApprove) { $argList.Add('--yolo') }
    if ($Worktree)      { $argList.Add('-w') }
    if ($Model -and $Model.Trim()) {
        $argList.Add('-m')
        $argList.Add($Model.Trim())
    }
    foreach ($a in (Split-ArgString $ExtraArgs)) { $argList.Add($a) }
    if ($Prompt -and $Prompt.Trim()) { $argList.Add($Prompt.Trim()) }

    $argsJoined = ($argList | ForEach-Object { Quote-Arg $_ }) -join ' '

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $GrokExe
    $psi.Arguments = $argsJoined
    $psi.WorkingDirectory = $ProjectPath
    $psi.UseShellExecute = $true
    $psi.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Maximized
    [void][System.Diagnostics.Process]::Start($psi)

    $Config.last_project = $ProjectPath
    Save-LauncherConfig $Config
    return $true
}

# ── Screenshots ────────────────────────────────────────────────────────────
function Get-CaptureBounds {
    param(
        [ValidateSet('Virtual', 'Primary', 'ActiveWindow')]
        [string]$Mode = 'Virtual'
    )
    switch ($Mode) {
        'Primary' {
            return [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
        }
        'ActiveWindow' {
            if ('GrokLauncherNative' -as [type]) {
                $hwnd = [GrokLauncherNative]::GetForegroundWindow()
                if ($hwnd -ne [IntPtr]::Zero) {
                    $rect = New-Object GrokLauncherNative+RECT
                    if ([GrokLauncherNative]::GetWindowRect($hwnd, [ref]$rect)) {
                        $w = $rect.Right - $rect.Left
                        $h = $rect.Bottom - $rect.Top
                        if ($w -gt 16 -and $h -gt 16) {
                            return [System.Drawing.Rectangle]::new($rect.Left, $rect.Top, $w, $h)
                        }
                    }
                }
            }
            return [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
        }
        default {
            return [System.Windows.Forms.SystemInformation]::VirtualScreen
        }
    }
}

function Capture-ScreenBitmap {
    param([Parameter(Mandatory)][System.Drawing.Rectangle]$Bounds)
    if ($Bounds.Width -lt 1 -or $Bounds.Height -lt 1) {
        throw "Некорректная область скриншота: $Bounds"
    }
    $bmp = New-Object System.Drawing.Bitmap $Bounds.Width, $Bounds.Height
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try {
        $g.CopyFromScreen($Bounds.Location, [System.Drawing.Point]::Empty, $Bounds.Size)
    } finally {
        $g.Dispose()
    }
    return $bmp
}

function Select-ScreenRegion {
    # Full virtual-screen overlay; drag a rectangle. Esc cancels.
    $vs = [System.Windows.Forms.SystemInformation]::VirtualScreen
    $overlay = New-Object System.Windows.Forms.Form
    $overlay.FormBorderStyle = 'None'
    $overlay.StartPosition = 'Manual'
    $overlay.Bounds = $vs
    $overlay.TopMost = $true
    $overlay.ShowInTaskbar = $false
    $overlay.BackColor = [System.Drawing.Color]::Black
    $overlay.Opacity = 0.25
    $overlay.Cursor = [System.Windows.Forms.Cursors]::Cross
    $overlay.KeyPreview = $true
    $overlay.DoubleBuffered = $true

    $state = @{
        Dragging = $false
        Start    = [System.Drawing.Point]::Empty
        Current  = [System.Drawing.Point]::Empty
        Result   = $null
    }

    $overlay.Add_KeyDown({
        param($s, $e)
        if ($e.KeyCode -eq 'Escape') { $overlay.DialogResult = 'Cancel'; $overlay.Close() }
    })
    $overlay.Add_MouseDown({
        param($s, $e)
        if ($e.Button -eq 'Left') {
            $state.Dragging = $true
            $state.Start = $e.Location
            $state.Current = $e.Location
        }
    })
    $overlay.Add_MouseMove({
        param($s, $e)
        if ($state.Dragging) {
            $state.Current = $e.Location
            $overlay.Invalidate()
        }
    })
    $overlay.Add_MouseUp({
        param($s, $e)
        if ($e.Button -eq 'Left' -and $state.Dragging) {
            $state.Dragging = $false
            $x1 = [Math]::Min($state.Start.X, $state.Current.X)
            $y1 = [Math]::Min($state.Start.Y, $state.Current.Y)
            $x2 = [Math]::Max($state.Start.X, $state.Current.X)
            $y2 = [Math]::Max($state.Start.Y, $state.Current.Y)
            $w = $x2 - $x1; $h = $y2 - $y1
            if ($w -ge 8 -and $h -ge 8) {
                # Convert client coords to screen (overlay is at VirtualScreen origin)
                $state.Result = [System.Drawing.Rectangle]::new(
                    $vs.Left + $x1, $vs.Top + $y1, $w, $h)
                $overlay.DialogResult = 'OK'
            }
            $overlay.Close()
        }
    })
    $overlay.Add_Paint({
        param($s, $e)
        if (-not $state.Dragging) { return }
        $x1 = [Math]::Min($state.Start.X, $state.Current.X)
        $y1 = [Math]::Min($state.Start.Y, $state.Current.Y)
        $w = [Math]::Abs($state.Current.X - $state.Start.X)
        $h = [Math]::Abs($state.Current.Y - $state.Start.Y)
        $rect = [System.Drawing.Rectangle]::new($x1, $y1, $w, $h)
        $e.Graphics.DrawRectangle([System.Drawing.Pens]::Lime, $rect)
        $brush = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(40, 99, 102, 241))
        $e.Graphics.FillRectangle($brush, $rect)
        $brush.Dispose()
    })

    $dr = $overlay.ShowDialog()
    $overlay.Dispose()
    if ($dr -eq 'OK' -and $state.Result) { return $state.Result }
    return $null
}

function Save-ScreenshotBitmap {
    param([Parameter(Mandatory)][System.Drawing.Bitmap]$Bitmap)
    if (-not (Test-Path -LiteralPath $Screenshots)) {
        New-Item -ItemType Directory -Path $Screenshots -Force | Out-Null
    }
    $path = Join-Path $Screenshots ('shot-{0:yyyyMMdd-HHmmss}.png' -f (Get-Date))
    $Bitmap.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
    try {
        [System.Windows.Forms.Clipboard]::SetImage($Bitmap)
    } catch {
        # clipboard can be locked by another app
    }
    return $path
}

function Invoke-Screenshot {
    param(
        [ValidateSet('Virtual', 'Primary', 'ActiveWindow', 'Region')]
        [string]$Mode = 'Virtual',
        [switch]$WithDelay,
        [switch]$OpenGrok,
        [switch]$HideLauncher
    )

    $delaySec = [Math]::Max(0, [int]$Config.screenshot_delay)
    if (-not $WithDelay) { $delaySec = 0 }

    $prevState = $form.WindowState
    $hidden = $false
    try {
        if ($HideLauncher -or $WithDelay -or $Mode -eq 'Region') {
            $form.WindowState = 'Minimized'
            $form.Hide()
            $hidden = $true
            [System.Windows.Forms.Application]::DoEvents()
            Start-Sleep -Milliseconds 350
        }

        if ($delaySec -gt 0) {
            Start-Sleep -Seconds $delaySec
        }

        $bounds = $null
        if ($Mode -eq 'Region') {
            $bounds = Select-ScreenRegion
            if (-not $bounds) { return $null }
        } else {
            $bounds = Get-CaptureBounds -Mode $Mode
        }

        $bmp = Capture-ScreenBitmap -Bounds $bounds
        try {
            $path = Save-ScreenshotBitmap -Bitmap $bmp
        } finally {
            $bmp.Dispose()
        }
    } finally {
        if ($hidden) {
            $form.Show()
            $form.WindowState = $prevState
            $form.Activate()
        }
    }

    $script:LastScreenshot = $path

    $openNow = [bool]$OpenGrok
    if (-not $openNow) {
        $msg = "Скриншот сохранён:`n$path`n`nКартинка также в буфере обмена.`nВ Grok вставьте: Alt+V`n`nОткрыть Grok с этим скрином?"
        $r = [System.Windows.Forms.MessageBox]::Show($msg, 'Скриншот', 'YesNo', 'Information')
        $openNow = ($r -eq 'Yes')
    }

    if ($openNow) {
        $basePrompt = if ($Config.screenshot_prompt) { $Config.screenshot_prompt } else {
            'Проанализируй скриншот экрана.'
        }
        # @file for attach; clipboard image for Alt+V paste in Grok.
        $prompt = "$basePrompt`n`nСкриншот: @$path"
        $proj = $txtPath.Text.Trim()
        if (-not $proj) { $proj = $Config.last_project }
        if (-not $proj) { $proj = $env:USERPROFILE }
        Sync-ConfigFromUi
        $ok = Start-GrokInProject `
            -ProjectPath $proj `
            -ContinueLast:$chkContinue.Checked `
            -AlwaysApprove:$chkYolo.Checked `
            -Worktree:$chkWorktree.Checked `
            -Model $txtModel.Text `
            -ExtraArgs $txtExtra.Text `
            -Prompt $prompt
        if ($ok -and $chkClose.Checked) { $form.Close() }
    }
    return $path
}

function Open-ScreenshotsFolder {
    if (-not (Test-Path -LiteralPath $Screenshots)) {
        New-Item -ItemType Directory -Path $Screenshots -Force | Out-Null
    }
    Start-Process explorer.exe -ArgumentList "`"$Screenshots`""
}

function Open-InExplorer([string]$path) {
    if (-not $path) { return }
    if (Test-Path -LiteralPath $path) {
        Start-Process explorer.exe -ArgumentList "`"$path`""
    } else {
        [System.Windows.Forms.MessageBox]::Show("Папка не существует:`n$path", 'Grok Launcher', 'OK', 'Warning') | Out-Null
    }
}

function Open-InTerminal([string]$path) {
    if (-not $path -or -not (Test-Path -LiteralPath $path)) {
        [System.Windows.Forms.MessageBox]::Show("Папка не существует:`n$path", 'Grok Launcher', 'OK', 'Warning') | Out-Null
        return
    }
    $wt = Get-Command wt.exe -ErrorAction SilentlyContinue
    if ($wt) {
        Start-Process wt.exe -ArgumentList @('-d', $path)
        return
    }
    Start-Process powershell.exe -ArgumentList @('-NoExit', '-NoLogo', '-Command', "Set-Location -LiteralPath '$($path.Replace("'","''"))'")
}

function Format-RelativeTime([datetime]$dt) {
    if ($dt -eq [datetime]::MinValue) { return '—' }
    # compare in local time
    $local = if ($dt.Kind -eq 'Utc') { $dt.ToLocalTime() } else { $dt }
    $span = [datetime]::Now - $local
    if ($span.TotalSeconds -lt 0) { $span = [TimeSpan]::Zero }
    if ($span.TotalMinutes -lt 1)  { return 'только что' }
    if ($span.TotalHours -lt 1)    { return ('{0} мин. назад' -f [int]$span.TotalMinutes) }
    if ($span.TotalDays -lt 1)     { return ('{0} ч. назад' -f [int]$span.TotalHours) }
    if ($span.TotalDays -lt 14)    { return ('{0} дн. назад' -f [int]$span.TotalDays) }
    return $local.ToString('dd.MM.yyyy')
}

function Format-SessionSubtitle($meta) {
    if (-not $meta -or -not $meta.SessionTitle) { return '—' }
    $msgs = if ($meta.SessionMsgs) { " · $($meta.SessionMsgs) сообщ." } else { '' }
    $t = $meta.SessionTitle
    if ($t.Length -gt 48) { $t = $t.Substring(0, 45) + '…' }
    return "$t$msgs"
}

# ── Colors ─────────────────────────────────────────────────────────────────
$C = @{
    Bg       = [System.Drawing.Color]::FromArgb(18, 18, 22)
    Panel    = [System.Drawing.Color]::FromArgb(28, 28, 34)
    Panel2   = [System.Drawing.Color]::FromArgb(36, 36, 44)
    Border   = [System.Drawing.Color]::FromArgb(55, 55, 68)
    Text     = [System.Drawing.Color]::FromArgb(230, 230, 235)
    Muted    = [System.Drawing.Color]::FromArgb(140, 140, 155)
    Accent   = [System.Drawing.Color]::FromArgb(99, 102, 241)
    Accent2  = [System.Drawing.Color]::FromArgb(129, 140, 248)
    Success  = [System.Drawing.Color]::FromArgb(52, 211, 153)
    Danger   = [System.Drawing.Color]::FromArgb(248, 113, 113)
    RowAlt   = [System.Drawing.Color]::FromArgb(24, 24, 30)
    Select   = [System.Drawing.Color]::FromArgb(55, 48, 90)
}

function New-Btn([string]$text, [System.Drawing.Color]$bg, [int]$w = 120, [int]$h = 34) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $text
    $b.Size = New-Object System.Drawing.Size($w, $h)
    $b.FlatStyle = 'Flat'
    $b.FlatAppearance.BorderSize = 0
    $b.BackColor = $bg
    $b.ForeColor = $C.Text
    $b.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 9)
    $b.Cursor = [System.Windows.Forms.Cursors]::Hand
    $b.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb(
        [Math]::Min(255, $bg.R + 20),
        [Math]::Min(255, $bg.G + 20),
        [Math]::Min(255, $bg.B + 20)
    )
    return $b
}

function Style-ListView($lv) {
    $lv.View = 'Details'
    $lv.FullRowSelect = $true
    $lv.MultiSelect = $false
    $lv.HideSelection = $false
    $lv.BorderStyle = 'None'
    $lv.BackColor = $C.Panel
    $lv.ForeColor = $C.Text
    $lv.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)
    $lv.HeaderStyle = 'Nonclickable'
    $lv.OwnerDraw = $true
    $lv.AllowDrop = $true

    $lv.Add_DrawColumnHeader({
        param($s, $e)
        $e.Graphics.FillRectangle((New-Object System.Drawing.SolidBrush $C.Panel2), $e.Bounds)
        $sf = New-Object System.Drawing.StringFormat
        $sf.LineAlignment = 'Center'
        $e.Graphics.DrawString($e.Header.Text, $s.Font, (New-Object System.Drawing.SolidBrush $C.Muted),
            (New-Object System.Drawing.RectangleF(($e.Bounds.X + 8), $e.Bounds.Y, $e.Bounds.Width, $e.Bounds.Height)), $sf)
    })
    $lv.Add_DrawItem({ param($s, $e) $e.DrawDefault = $false })
    $lv.Add_DrawSubItem({
        param($s, $e)
        $selected = $e.Item.Selected
        $bg = if ($selected) { $C.Select } elseif ($e.ItemIndex % 2 -eq 1) { $C.RowAlt } else { $C.Panel }
        $e.Graphics.FillRectangle((New-Object System.Drawing.SolidBrush $bg), $e.Bounds)
        $tag = $e.Item.Tag
        $missing = $false
        if ($tag -and ($tag.PSObject.Properties.Name -contains 'Exists') -and (-not $tag.Exists)) { $missing = $true }
        $color = if ($missing) { $C.Danger } elseif ($e.ColumnIndex -eq 0) { $C.Text } else { $C.Muted }
        $sf = New-Object System.Drawing.StringFormat
        $sf.LineAlignment = 'Center'
        $sf.Trimming = 'EllipsisCharacter'
        $pad = if ($e.ColumnIndex -eq 0) { 10 } else { 6 }
        $rect = New-Object System.Drawing.RectangleF(($e.Bounds.X + $pad), $e.Bounds.Y, ($e.Bounds.Width - $pad - 4), $e.Bounds.Height)
        $e.Graphics.DrawString($e.SubItem.Text, $s.Font, (New-Object System.Drawing.SolidBrush $color), $rect, $sf)
    })
}

# ── Form ───────────────────────────────────────────────────────────────────
$form = New-Object System.Windows.Forms.Form
$form.Text = 'Grok Build Launcher'
$form.StartPosition = 'CenterScreen'
$form.Size = New-Object System.Drawing.Size(980, 640)
$form.MinimumSize = New-Object System.Drawing.Size(760, 520)
$form.BackColor = $C.Bg
$form.ForeColor = $C.Text
$form.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)
$form.AllowDrop = $true
$form.KeyPreview = $true
if (Test-Path -LiteralPath $GrokIcon) {
    try { $form.Icon = New-Object System.Drawing.Icon($GrokIcon) } catch {}
}

# Restore window bounds
if ($Config.window_bounds) {
    try {
        $wb = $Config.window_bounds
        $x = [int]$wb.x; $y = [int]$wb.y; $w = [int]$wb.w; $h = [int]$wb.h
        if ($w -ge 640 -and $h -ge 440) {
            $form.StartPosition = 'Manual'
            # keep on-screen
            $va = [System.Windows.Forms.Screen]::FromPoint([System.Drawing.Point]::new($x, $y)).WorkingArea
            if ($x -lt $va.Left - 50 -or $x -gt $va.Right - 50) { $x = $va.Left + 40 }
            if ($y -lt $va.Top - 50 -or $y -gt $va.Bottom - 50) { $y = $va.Top + 40 }
            $form.Bounds = New-Object System.Drawing.Rectangle($x, $y, $w, $h)
        }
        if ($wb.maximized) { $form.WindowState = 'Maximized' }
    } catch {}
}

# Header
$pnlHeader = New-Object System.Windows.Forms.Panel
$pnlHeader.Dock = 'Top'
$pnlHeader.Height = 72
$pnlHeader.BackColor = $C.Panel
$form.Controls.Add($pnlHeader)

$lblTitle = New-Object System.Windows.Forms.Label
$lblTitle.Text = 'Grok Build'
$lblTitle.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 16)
$lblTitle.ForeColor = $C.Text
$lblTitle.Location = New-Object System.Drawing.Point(20, 12)
$lblTitle.AutoSize = $true
$pnlHeader.Controls.Add($lblTitle)

$lblSub = New-Object System.Windows.Forms.Label
$lblSub.Name = 'lblSub'
$ver = Get-GrokVersion
$lblSub.Text = "Версия $ver  ·  проект, сессия, запуск"
$lblSub.ForeColor = if ($ver -eq 'не установлен') { $C.Danger } else { $C.Muted }
$lblSub.Location = New-Object System.Drawing.Point(22, 42)
$lblSub.AutoSize = $true
$pnlHeader.Controls.Add($lblSub)

$btnInstall = New-Btn 'Установить' $C.Danger 100 32
$btnInstall.Location = New-Object System.Drawing.Point(520, 20)
$btnInstall.Anchor = 'Top, Right'
$btnInstall.Visible = -not (Test-Path -LiteralPath $GrokExe)
$pnlHeader.Controls.Add($btnInstall)

$btnUpdate = New-Btn 'Обновить CLI' $C.Panel2 110 32
$btnUpdate.Location = New-Object System.Drawing.Point(840, 20)
$btnUpdate.Anchor = 'Top, Right'
$btnUpdate.FlatAppearance.BorderSize = 1
$btnUpdate.FlatAppearance.BorderColor = $C.Border
$pnlHeader.Controls.Add($btnUpdate)

# Options bar
$pnlOpts = New-Object System.Windows.Forms.Panel
$pnlOpts.Dock = 'Top'
$pnlOpts.Height = 40
$pnlOpts.BackColor = $C.Bg
$form.Controls.Add($pnlOpts)

$chkContinue = New-Object System.Windows.Forms.CheckBox
$chkContinue.Text = 'Продолжить последнюю (-c)'
$chkContinue.ForeColor = $C.Text
$chkContinue.AutoSize = $true
$chkContinue.Location = New-Object System.Drawing.Point(22, 10)
$chkContinue.Checked = [bool]$Config.continue_last
$pnlOpts.Controls.Add($chkContinue)

$chkYolo = New-Object System.Windows.Forms.CheckBox
$chkYolo.Text = 'Always-approve (--yolo)'
$chkYolo.ForeColor = $C.Text
$chkYolo.AutoSize = $true
$chkYolo.Location = New-Object System.Drawing.Point(240, 10)
$chkYolo.Checked = [bool]$Config.always_approve
$pnlOpts.Controls.Add($chkYolo)

$chkWorktree = New-Object System.Windows.Forms.CheckBox
$chkWorktree.Text = 'Worktree (-w)'
$chkWorktree.ForeColor = $C.Text
$chkWorktree.AutoSize = $true
$chkWorktree.Location = New-Object System.Drawing.Point(440, 10)
$chkWorktree.Checked = [bool]$Config.worktree
$pnlOpts.Controls.Add($chkWorktree)

$chkClose = New-Object System.Windows.Forms.CheckBox
$chkClose.Text = 'Закрыть после запуска'
$chkClose.ForeColor = $C.Text
$chkClose.AutoSize = $true
$chkClose.Location = New-Object System.Drawing.Point(580, 10)
$chkClose.Checked = [bool]$Config.close_after_open
$pnlOpts.Controls.Add($chkClose)

# Path + search row
$pnlPath = New-Object System.Windows.Forms.Panel
$pnlPath.Dock = 'Top'
$pnlPath.Height = 88
$pnlPath.BackColor = $C.Bg
$form.Controls.Add($pnlPath)

$lblSearch = New-Object System.Windows.Forms.Label
$lblSearch.Text = 'Поиск'
$lblSearch.ForeColor = $C.Muted
$lblSearch.Location = New-Object System.Drawing.Point(22, 6)
$lblSearch.AutoSize = $true
$pnlPath.Controls.Add($lblSearch)

$txtSearch = New-Object System.Windows.Forms.TextBox
$txtSearch.Location = New-Object System.Drawing.Point(22, 24)
$txtSearch.Size = New-Object System.Drawing.Size(220, 26)
$txtSearch.BackColor = $C.Panel2
$txtSearch.ForeColor = $C.Text
$txtSearch.BorderStyle = 'FixedSingle'
$txtSearch.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)
$pnlPath.Controls.Add($txtSearch)

$lblPath = New-Object System.Windows.Forms.Label
$lblPath.Text = 'Папка проекта'
$lblPath.ForeColor = $C.Muted
$lblPath.Location = New-Object System.Drawing.Point(256, 6)
$lblPath.AutoSize = $true
$pnlPath.Controls.Add($lblPath)

$txtPath = New-Object System.Windows.Forms.TextBox
$txtPath.Location = New-Object System.Drawing.Point(256, 24)
$txtPath.Size = New-Object System.Drawing.Size(400, 26)
$txtPath.Anchor = 'Top, Left, Right'
$txtPath.BackColor = $C.Panel2
$txtPath.ForeColor = $C.Text
$txtPath.BorderStyle = 'FixedSingle'
$txtPath.Font = New-Object System.Drawing.Font('Cascadia Mono', 9.5)
if ($Config.last_project) { $txtPath.Text = $Config.last_project }
$pnlPath.Controls.Add($txtPath)

$btnBrowse = New-Btn 'Папка…' $C.Panel2 90 28
$btnBrowse.Location = New-Object System.Drawing.Point(666, 23)
$btnBrowse.Anchor = 'Top, Right'
$btnBrowse.FlatAppearance.BorderSize = 1
$btnBrowse.FlatAppearance.BorderColor = $C.Border
$pnlPath.Controls.Add($btnBrowse)

$btnOpenLast = New-Btn 'Последний' $C.Panel2 100 28
$btnOpenLast.Location = New-Object System.Drawing.Point(764, 23)
$btnOpenLast.Anchor = 'Top, Right'
$btnOpenLast.FlatAppearance.BorderSize = 1
$btnOpenLast.FlatAppearance.BorderColor = $C.Border
$btnOpenLast.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 8.5)
$pnlPath.Controls.Add($btnOpenLast)

$btnOpen = New-Btn 'Открыть Grok' $C.Accent 120 28
$btnOpen.Location = New-Object System.Drawing.Point(872, 23)
$btnOpen.Anchor = 'Top, Right'
$pnlPath.Controls.Add($btnOpen)

# Advanced row inside path panel
$lblModel = New-Object System.Windows.Forms.Label
$lblModel.Text = 'Модель (-m)'
$lblModel.ForeColor = $C.Muted
$lblModel.Location = New-Object System.Drawing.Point(22, 56)
$lblModel.AutoSize = $true
$pnlPath.Controls.Add($lblModel)

$txtModel = New-Object System.Windows.Forms.TextBox
$txtModel.Location = New-Object System.Drawing.Point(110, 54)
$txtModel.Size = New-Object System.Drawing.Size(140, 24)
$txtModel.BackColor = $C.Panel2
$txtModel.ForeColor = $C.Text
$txtModel.BorderStyle = 'FixedSingle'
$txtModel.Font = New-Object System.Drawing.Font('Cascadia Mono', 9)
$txtModel.Text = [string]$Config.model
$pnlPath.Controls.Add($txtModel)

$lblExtra = New-Object System.Windows.Forms.Label
$lblExtra.Text = 'Доп. аргументы'
$lblExtra.ForeColor = $C.Muted
$lblExtra.Location = New-Object System.Drawing.Point(265, 56)
$lblExtra.AutoSize = $true
$pnlPath.Controls.Add($lblExtra)

$txtExtra = New-Object System.Windows.Forms.TextBox
$txtExtra.Location = New-Object System.Drawing.Point(370, 54)
$txtExtra.Size = New-Object System.Drawing.Size(400, 24)
$txtExtra.Anchor = 'Top, Left, Right'
$txtExtra.BackColor = $C.Panel2
$txtExtra.ForeColor = $C.Text
$txtExtra.BorderStyle = 'FixedSingle'
$txtExtra.Font = New-Object System.Drawing.Font('Cascadia Mono', 9)
$txtExtra.Text = [string]$Config.extra_args
$pnlPath.Controls.Add($txtExtra)

$lblExtraHint = New-Object System.Windows.Forms.Label
$lblExtraHint.Text = 'напр. --reasoning-effort high'
$lblExtraHint.ForeColor = $C.Muted
$lblExtraHint.Location = New-Object System.Drawing.Point(780, 56)
$lblExtraHint.AutoSize = $true
$lblExtraHint.Anchor = 'Top, Right'
$pnlPath.Controls.Add($lblExtraHint)

# Bottom bar (add before fill)
$pnlBottom = New-Object System.Windows.Forms.Panel
$pnlBottom.Dock = 'Bottom'
$pnlBottom.Height = 52
$pnlBottom.BackColor = $C.Panel
$form.Controls.Add($pnlBottom)

$btnFav = New-Btn '★ В избранное' $C.Panel2 120 32
$btnFav.Location = New-Object System.Drawing.Point(16, 10)
$btnFav.FlatAppearance.BorderSize = 1
$btnFav.FlatAppearance.BorderColor = $C.Border
$pnlBottom.Controls.Add($btnFav)

$btnUnfav = New-Btn 'Убрать ★' $C.Panel2 90 32
$btnUnfav.Location = New-Object System.Drawing.Point(144, 10)
$btnUnfav.FlatAppearance.BorderSize = 1
$btnUnfav.FlatAppearance.BorderColor = $C.Border
$pnlBottom.Controls.Add($btnUnfav)

$btnExplorer = New-Btn 'Explorer' $C.Panel2 90 32
$btnExplorer.Location = New-Object System.Drawing.Point(244, 10)
$btnExplorer.FlatAppearance.BorderSize = 1
$btnExplorer.FlatAppearance.BorderColor = $C.Border
$pnlBottom.Controls.Add($btnExplorer)

$btnTerminal = New-Btn 'Terminal' $C.Panel2 90 32
$btnTerminal.Location = New-Object System.Drawing.Point(342, 10)
$btnTerminal.FlatAppearance.BorderSize = 1
$btnTerminal.FlatAppearance.BorderColor = $C.Border
$pnlBottom.Controls.Add($btnTerminal)

$btnHome = New-Btn 'Домашняя' $C.Panel2 100 32
$btnHome.Location = New-Object System.Drawing.Point(440, 10)
$btnHome.FlatAppearance.BorderSize = 1
$btnHome.FlatAppearance.BorderColor = $C.Border
$pnlBottom.Controls.Add($btnHome)

$btnClean = New-Btn 'Очистить «нет»' $C.Panel2 110 32
$btnClean.Location = New-Object System.Drawing.Point(548, 10)
$btnClean.FlatAppearance.BorderSize = 1
$btnClean.FlatAppearance.BorderColor = $C.Border
$pnlBottom.Controls.Add($btnClean)

$btnShot = New-Btn 'Скрин ▼' $C.Success 100 32
$btnShot.Location = New-Object System.Drawing.Point(666, 10)
$btnShot.ForeColor = [System.Drawing.Color]::FromArgb(18, 18, 22)
$pnlBottom.Controls.Add($btnShot)

$btnLive = New-Btn '● Live' $C.Danger 90 32
$btnLive.Location = New-Object System.Drawing.Point(774, 10)
$btnLive.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 9)
$pnlBottom.Controls.Add($btnLive)

$cmShot = New-Object System.Windows.Forms.ContextMenuStrip
$cmShot.BackColor = $C.Panel2
$cmShot.ForeColor = $C.Text
$miShotAll      = $cmShot.Items.Add('Все мониторы')
$miShotPrimary  = $cmShot.Items.Add('Основной монитор')
$miShotWindow   = $cmShot.Items.Add('Активное окно')
$miShotRegion   = $cmShot.Items.Add('Область (выделить мышью)')
[void]$cmShot.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$miShotDelay    = $cmShot.Items.Add('Через 2 сек — все мониторы')
$miShotGrok     = $cmShot.Items.Add('Скрин → Grok (все мониторы)')
$miShotGrokDelay = $cmShot.Items.Add('Через 2 сек → Grok')
[void]$cmShot.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$miShotFolder   = $cmShot.Items.Add('Папка скриншотов')
$miShotSnip     = $cmShot.Items.Add('Windows Snipping Tool…')

$lblHint = New-Object System.Windows.Forms.Label
$lblHint.Text = 'F8 скрин  ·  F10 Live  ·  Enter открыть  ·  Ctrl+F поиск  ·  Esc'
$lblHint.ForeColor = $C.Muted
$lblHint.AutoSize = $true
$lblHint.Anchor = 'Top, Right'
$lblHint.Location = New-Object System.Drawing.Point(780, 18)
$pnlBottom.Controls.Add($lblHint)

# Split: projects | sessions
$split = New-Object System.Windows.Forms.SplitContainer
$split.Dock = 'Fill'
$split.BackColor = $C.Border
$split.Panel1.BackColor = $C.Bg
$split.Panel2.BackColor = $C.Bg
$split.SplitterWidth = 6
# Min sizes applied on Load after the control has a real width
$form.Controls.Add($split)
$split.BringToFront()

# Left: projects header + list
$pnlProjHead = New-Object System.Windows.Forms.Panel
$pnlProjHead.Dock = 'Top'
$pnlProjHead.Height = 28
$pnlProjHead.BackColor = $C.Bg
$split.Panel1.Controls.Add($pnlProjHead)

$lblList = New-Object System.Windows.Forms.Label
$lblList.Text = 'ПРОЕКТЫ'
$lblList.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 8)
$lblList.ForeColor = $C.Muted
$lblList.Location = New-Object System.Drawing.Point(10, 6)
$lblList.AutoSize = $true
$pnlProjHead.Controls.Add($lblList)

$btnRefresh = New-Object System.Windows.Forms.LinkLabel
$btnRefresh.Text = 'обновить'
$btnRefresh.LinkColor = $C.Accent2
$btnRefresh.ActiveLinkColor = $C.Text
$btnRefresh.Location = New-Object System.Drawing.Point(400, 6)
$btnRefresh.Anchor = 'Top, Right'
$btnRefresh.AutoSize = $true
$pnlProjHead.Controls.Add($btnRefresh)

$lv = New-Object System.Windows.Forms.ListView
$lv.Dock = 'Fill'
Style-ListView $lv
[void]$lv.Columns.Add('Папка', 220)
[void]$lv.Columns.Add('Тип', 90)
[void]$lv.Columns.Add('Последняя сессия', 180)
[void]$lv.Columns.Add('Активность', 100)
$split.Panel1.Controls.Add($lv)
$lv.BringToFront()

# Right: sessions
$pnlSessHead = New-Object System.Windows.Forms.Panel
$pnlSessHead.Dock = 'Top'
$pnlSessHead.Height = 28
$pnlSessHead.BackColor = $C.Bg
$split.Panel2.Controls.Add($pnlSessHead)

$lblSess = New-Object System.Windows.Forms.Label
$lblSess.Name = 'lblSess'
$lblSess.Text = 'СЕССИИ'
$lblSess.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 8)
$lblSess.ForeColor = $C.Muted
$lblSess.Location = New-Object System.Drawing.Point(10, 6)
$lblSess.AutoSize = $true
$pnlSessHead.Controls.Add($lblSess)

$btnResume = New-Object System.Windows.Forms.LinkLabel
$btnResume.Text = 'продолжить выбранную'
$btnResume.LinkColor = $C.Accent2
$btnResume.ActiveLinkColor = $C.Text
$btnResume.Location = New-Object System.Drawing.Point(200, 6)
$btnResume.Anchor = 'Top, Right'
$btnResume.AutoSize = $true
$pnlSessHead.Controls.Add($btnResume)

$lvSess = New-Object System.Windows.Forms.ListView
$lvSess.Dock = 'Fill'
Style-ListView $lvSess
[void]$lvSess.Columns.Add('Название', 180)
[void]$lvSess.Columns.Add('Сообщ.', 60)
[void]$lvSess.Columns.Add('Модель', 80)
[void]$lvSess.Columns.Add('Когда', 90)
$split.Panel2.Controls.Add($lvSess)
$lvSess.BringToFront()

# Context menus
$cmProj = New-Object System.Windows.Forms.ContextMenuStrip
$cmProj.BackColor = $C.Panel2
$cmProj.ForeColor = $C.Text
$miOpen      = $cmProj.Items.Add('Открыть Grok')
$miContinue  = $cmProj.Items.Add('Продолжить последнюю сессию')
$miExplorer  = $cmProj.Items.Add('Открыть в Explorer')
$miTerminal  = $cmProj.Items.Add('Открыть в Terminal')
$miCopy      = $cmProj.Items.Add('Копировать путь')
[void]$cmProj.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
$miFav       = $cmProj.Items.Add('★ В избранное')
$miUnfav     = $cmProj.Items.Add('Убрать из избранного')
$lv.ContextMenuStrip = $cmProj

$cmSess = New-Object System.Windows.Forms.ContextMenuStrip
$cmSess.BackColor = $C.Panel2
$cmSess.ForeColor = $C.Text
$miSessResume = $cmSess.Items.Add('Продолжить эту сессию')
$miSessCopy   = $cmSess.Items.Add('Копировать ID')
$miSessTitle  = $cmSess.Items.Add('Копировать название')
$lvSess.ContextMenuStrip = $cmSess

# ── State / UI logic ───────────────────────────────────────────────────────
$script:AllProjects = @()
$script:SuppressPathChange = $false

function Sync-ConfigFromUi {
    $Config.continue_last    = $chkContinue.Checked
    $Config.always_approve   = $chkYolo.Checked
    $Config.close_after_open = $chkClose.Checked
    $Config.worktree         = $chkWorktree.Checked
    $Config.model            = $txtModel.Text.Trim()
    $Config.extra_args       = $txtExtra.Text.Trim()
    if ($txtPath.Text.Trim()) { $Config.last_project = $txtPath.Text.Trim() }
    if ($form.WindowState -eq 'Normal') {
        $Config.window_bounds = [pscustomobject]@{
            x = $form.Left; y = $form.Top; w = $form.Width; h = $form.Height
            maximized = $false
        }
    } else {
        $b = $form.RestoreBounds
        $Config.window_bounds = [pscustomobject]@{
            x = $b.Left; y = $b.Top; w = $b.Width; h = $b.Height
            maximized = ($form.WindowState -eq 'Maximized')
        }
    }
    try { $Config.splitter_dist = [int]$split.SplitterDistance } catch {}
}

function Update-HeaderButtons {
    $installed = Test-Path -LiteralPath $GrokExe
    $btnInstall.Visible = -not $installed
    $btnUpdate.Visible = $installed
    $ver = Get-GrokVersion
    $lblSub.Text = "Версия $ver  ·  проект, сессия, запуск"
    $lblSub.ForeColor = if ($ver -eq 'не установлен') { $C.Danger } else { $C.Muted }
    $right = $pnlHeader.ClientSize.Width - 20
    if ($btnUpdate.Visible) {
        $btnUpdate.Left = $right - $btnUpdate.Width
        $right = $btnUpdate.Left - 8
    }
    if ($btnInstall.Visible) {
        $btnInstall.Left = $right - $btnInstall.Width
    }
}

function Update-PathRowLayout {
    $right = $pnlPath.ClientSize.Width - 20
    $btnOpen.Left = $right - $btnOpen.Width
    $btnOpenLast.Left = $btnOpen.Left - $btnOpenLast.Width - 8
    $btnBrowse.Left = $btnOpenLast.Left - $btnBrowse.Width - 8
    $txtPath.Width = [Math]::Max(120, $btnBrowse.Left - $txtPath.Left - 10)
    $txtExtra.Width = [Math]::Max(100, $pnlPath.ClientSize.Width - $txtExtra.Left - 200)
    $lblExtraHint.Left = [Math]::Min($txtExtra.Right + 8, $pnlPath.ClientSize.Width - $lblExtraHint.Width - 12)
    $btnRefresh.Left = $split.Panel1.ClientSize.Width - $btnRefresh.Width - 12
    $btnResume.Left = $split.Panel2.ClientSize.Width - $btnResume.Width - 12
    $lblHint.Left = [Math]::Max(780, $pnlBottom.ClientSize.Width - $lblHint.Width - 16)

    if ($lv.Columns.Count -ge 4) {
        $w = $lv.ClientSize.Width
        $lv.Columns[0].Width = [Math]::Max(140, [int]($w * 0.32))
        $lv.Columns[1].Width = 90
        $lv.Columns[2].Width = [Math]::Max(120, [int]($w * 0.38))
        $lv.Columns[3].Width = 100
    }
    if ($lvSess.Columns.Count -ge 4) {
        $w2 = $lvSess.ClientSize.Width
        $lvSess.Columns[0].Width = [Math]::Max(120, [int]($w2 * 0.45))
        $lvSess.Columns[1].Width = 60
        $lvSess.Columns[2].Width = 90
        $lvSess.Columns[3].Width = 90
    }
}

function Update-ProjectList {
    $filter = $txtSearch.Text.Trim()
    $lv.BeginUpdate()
    $lv.Items.Clear()
    $script:AllProjects = @(Get-RecentProjects)
    foreach ($p in $script:AllProjects) {
        if ($filter) {
            $blob = "$($p.Path) $($p.SessionTitle) $($p.Kind)".ToLowerInvariant()
            if ($blob.IndexOf($filter.ToLowerInvariant()) -lt 0) { continue }
        }
        $name = Split-Path -Leaf $p.Path
        $parent = Split-Path -Parent $p.Path
        $display = if ($name) { "$name  —  $parent" } else { $p.Path }
        if (-not $p.Exists) { $display = "[нет] $display" }
        $item = New-Object System.Windows.Forms.ListViewItem($display)
        [void]$item.SubItems.Add($p.Kind)
        [void]$item.SubItems.Add((Format-SessionSubtitle $p))
        [void]$item.SubItems.Add((Format-RelativeTime $p.Modified))
        $item.Tag = $p
        $item.ToolTipText = if ($p.SessionTitle) { "$($p.Path)`n$($p.SessionTitle)" } else { $p.Path }
        [void]$lv.Items.Add($item)
    }
    $lv.EndUpdate()
    $lblList.Text = "ПРОЕКТЫ  ($($lv.Items.Count))"
    Update-PathRowLayout
}

function Update-SessionList([string]$projectPath) {
    $lvSess.BeginUpdate()
    $lvSess.Items.Clear()
    if (-not $projectPath) {
        $lblSess.Text = 'СЕССИИ'
        $lvSess.EndUpdate()
        return
    }
    $sessions = @(Get-ProjectSessions $projectPath 50)
    $name = Split-Path -Leaf $projectPath
    $lblSess.Text = "СЕССИИ · $name  ($($sessions.Count))"
    foreach ($s in $sessions) {
        $title = $s.Title
        if ($s.Preview) {
            $prev = $s.Preview
            if ($prev.Length -gt 40) { $prev = $prev.Substring(0, 37) + '…' }
            $tip = "$($s.Title)`n$($s.Preview)`n$($s.Id)"
        } else {
            $tip = "$($s.Title)`n$($s.Id)"
        }
        $item = New-Object System.Windows.Forms.ListViewItem($title)
        [void]$item.SubItems.Add([string]$s.Messages)
        [void]$item.SubItems.Add($(if ($s.Model) { $s.Model } else { '—' }))
        [void]$item.SubItems.Add((Format-RelativeTime $s.Updated))
        $item.Tag = $s
        $item.ToolTipText = $tip
        [void]$lvSess.Items.Add($item)
    }
    $lvSess.EndUpdate()
    Update-PathRowLayout
}

function Get-SelectedPath {
    if ($lv.SelectedItems.Count -gt 0) { return [string]$lv.SelectedItems[0].Tag.Path }
    return $txtPath.Text.Trim()
}

function Get-SelectedSessionId {
    if ($lvSess.SelectedItems.Count -gt 0) { return [string]$lvSess.SelectedItems[0].Tag.Id }
    return ''
}

function Invoke-Open {
    param([string]$ResumeId = '')

    $path = $txtPath.Text.Trim()
    if (-not $path) {
        [System.Windows.Forms.MessageBox]::Show('Укажите папку проекта.', 'Grok Launcher', 'OK', 'Information') | Out-Null
        return
    }
    Sync-ConfigFromUi
    Save-LauncherConfig $Config

    $ok = Start-GrokInProject `
        -ProjectPath $path `
        -ContinueLast:($chkContinue.Checked -and -not $ResumeId) `
        -ResumeId $ResumeId `
        -AlwaysApprove:$chkYolo.Checked `
        -Worktree:$chkWorktree.Checked `
        -Model $txtModel.Text `
        -ExtraArgs $txtExtra.Text

    if ($ok) {
        Update-ProjectList
        if ($chkClose.Checked) { $form.Close() }
    }
}

function Invoke-OpenLast {
    if ($Config.last_project) {
        $txtPath.Text = $Config.last_project
        Invoke-Open
    }
}

function Add-Favorite([string]$path) {
    if (-not $path) { return }
    $list = [System.Collections.Generic.List[string]]::new()
    foreach ($x in @($Config.favorites)) { if ($x) { [void]$list.Add($x) } }
    $norm = $path.TrimEnd('\')
    if (-not ($list | Where-Object { $_.TrimEnd('\').Equals($norm, 'OrdinalIgnoreCase') })) {
        $list.Insert(0, $norm)
        $Config.favorites = @($list)
        Save-LauncherConfig $Config
        Update-ProjectList
    }
}

function Remove-Favorite([string]$path) {
    if (-not $path) { return }
    $norm = $path.TrimEnd('\')
    $Config.favorites = @($Config.favorites | Where-Object {
        -not $_.TrimEnd('\').Equals($norm, 'OrdinalIgnoreCase')
    })
    Save-LauncherConfig $Config
    Update-ProjectList
}

function Clear-MissingFavorites {
    $before = @($Config.favorites).Count
    $Config.favorites = @($Config.favorites | Where-Object { $_ -and (Test-Path -LiteralPath $_) })
    $removed = $before - @($Config.favorites).Count
    Save-LauncherConfig $Config
    Update-ProjectList
    $gone = @($script:AllProjects | Where-Object { -not $_.Exists }).Count
    [System.Windows.Forms.MessageBox]::Show(
        "Убрано из избранного: $removed`nНесуществующих в списке (сессии): $gone`n`nСессии Grok на диске не удалялись.",
        'Grok Launcher', 'OK', 'Information') | Out-Null
}

function Apply-DroppedPath([string]$path) {
    if (-not $path) { return }
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        $path = Split-Path -Parent $path
    }
    if (Test-Path -LiteralPath $path -PathType Container) {
        $txtPath.Text = $path
        Update-SessionList $path
        # select matching project in list if present
        foreach ($it in $lv.Items) {
            if ((Normalize-PathKey $it.Tag.Path) -eq (Normalize-PathKey $path)) {
                $it.Selected = $true
                $it.EnsureVisible()
                break
            }
        }
    }
}

# ── Events ─────────────────────────────────────────────────────────────────
$lv.Add_SelectedIndexChanged({
    if ($lv.SelectedItems.Count -gt 0) {
        $script:SuppressPathChange = $true
        $txtPath.Text = [string]$lv.SelectedItems[0].Tag.Path
        $script:SuppressPathChange = $false
        Update-SessionList $txtPath.Text
    }
})

$lv.Add_DoubleClick({
    if ($lv.SelectedItems.Count -gt 0) {
        $txtPath.Text = [string]$lv.SelectedItems[0].Tag.Path
        Invoke-Open
    }
})

$lv.Add_KeyDown({
    param($s, $e)
    if ($e.KeyCode -eq 'Enter') {
        $e.SuppressKeyPress = $true
        if ($lv.SelectedItems.Count -gt 0) {
            $txtPath.Text = [string]$lv.SelectedItems[0].Tag.Path
            Invoke-Open
        }
    }
    if ($e.KeyCode -eq 'F5') { Update-ProjectList; Update-SessionList (Get-SelectedPath) }
})

$lvSess.Add_DoubleClick({
    $id = Get-SelectedSessionId
    if ($id) { Invoke-Open -ResumeId $id }
})

$lvSess.Add_KeyDown({
    param($s, $e)
    if ($e.KeyCode -eq 'Enter') {
        $e.SuppressKeyPress = $true
        $id = Get-SelectedSessionId
        if ($id) { Invoke-Open -ResumeId $id }
    }
})

$miOpen.Add_Click({ if (Get-SelectedPath) { $txtPath.Text = Get-SelectedPath; Invoke-Open } })
$miContinue.Add_Click({
    $p = Get-SelectedPath
    if (-not $p) { return }
    $txtPath.Text = $p
    $was = $chkContinue.Checked
    $chkContinue.Checked = $true
    Invoke-Open
    $chkContinue.Checked = $was
})
$miExplorer.Add_Click({ Open-InExplorer (Get-SelectedPath) })
$miTerminal.Add_Click({ Open-InTerminal (Get-SelectedPath) })
$miCopy.Add_Click({
    $p = Get-SelectedPath
    if ($p) { [System.Windows.Forms.Clipboard]::SetText($p) }
})
$miFav.Add_Click({ Add-Favorite (Get-SelectedPath) })
$miUnfav.Add_Click({ Remove-Favorite (Get-SelectedPath) })

$miSessResume.Add_Click({
    $id = Get-SelectedSessionId
    if ($id) { Invoke-Open -ResumeId $id }
})
$miSessCopy.Add_Click({
    $id = Get-SelectedSessionId
    if ($id) { [System.Windows.Forms.Clipboard]::SetText($id) }
})
$miSessTitle.Add_Click({
    if ($lvSess.SelectedItems.Count -gt 0) {
        [System.Windows.Forms.Clipboard]::SetText([string]$lvSess.SelectedItems[0].Tag.Title)
    }
})

$btnOpen.Add_Click({ Invoke-Open })
$btnOpenLast.Add_Click({ Invoke-OpenLast })
$btnResume.Add_Click({
    $id = Get-SelectedSessionId
    if (-not $id) {
        [System.Windows.Forms.MessageBox]::Show('Выберите сессию справа.', 'Grok Launcher', 'OK', 'Information') | Out-Null
        return
    }
    Invoke-Open -ResumeId $id
})

$btnBrowse.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = 'Выберите папку проекта для Grok Build'
    $dlg.ShowNewFolderButton = $true
    if ($txtPath.Text -and (Test-Path -LiteralPath $txtPath.Text)) {
        $dlg.SelectedPath = $txtPath.Text
    } elseif ($Config.last_project -and (Test-Path -LiteralPath $Config.last_project)) {
        $dlg.SelectedPath = $Config.last_project
    }
    if ($dlg.ShowDialog() -eq 'OK') {
        $txtPath.Text = $dlg.SelectedPath
        Update-SessionList $dlg.SelectedPath
    }
})

$btnFav.Add_Click({ Add-Favorite (Get-SelectedPath) })
$btnUnfav.Add_Click({ Remove-Favorite (Get-SelectedPath) })
$btnExplorer.Add_Click({ Open-InExplorer (Get-SelectedPath) })
$btnTerminal.Add_Click({ Open-InTerminal (Get-SelectedPath) })
$btnHome.Add_Click({
    $txtPath.Text = $env:USERPROFILE
    Update-SessionList $env:USERPROFILE
    Invoke-Open
})
$btnClean.Add_Click({ Clear-MissingFavorites })

function Start-LiveAssist {
    $livePs1 = Join-Path $ScriptDir 'GrokLiveAssist.ps1'
    if (-not (Test-Path -LiteralPath $livePs1)) {
        [System.Windows.Forms.MessageBox]::Show(
            "Не найден:`n$livePs1",
            'Grok Launcher', 'OK', 'Error') | Out-Null
        return
    }
    $proj = $txtPath.Text.Trim()
    if (-not $proj) { $proj = $Config.last_project }
    if (-not $proj) { $proj = $env:USERPROFILE }
    if (-not (Test-Path -LiteralPath $proj)) {
        [System.Windows.Forms.MessageBox]::Show("Папка не существует:`n$proj", 'Grok Launcher', 'OK', 'Warning') | Out-Null
        return
    }
    Sync-ConfigFromUi
    Save-LauncherConfig $Config

    $argList = [System.Collections.Generic.List[string]]::new()
    $argList.Add('-NoLogo')
    $argList.Add('-NoProfile')
    $argList.Add('-ExecutionPolicy')
    $argList.Add('Bypass')
    $argList.Add('-File')
    $argList.Add($livePs1)
    $argList.Add('-ProjectPath')
    $argList.Add($proj)
    if ($chkContinue.Checked) { $argList.Add('-ContinueLast') }
    if ($chkYolo.Checked)     { $argList.Add('-AlwaysApprove') }
    if ($chkWorktree.Checked) { $argList.Add('-Worktree') }
    if ($txtModel.Text.Trim()) {
        $argList.Add('-Model')
        $argList.Add($txtModel.Text.Trim())
    }
    if ($txtExtra.Text.Trim()) {
        $argList.Add('-ExtraArgs')
        $argList.Add($txtExtra.Text.Trim())
    }
    $argList.Add('-GrokExe')
    $argList.Add($GrokExe)
    $argList.Add('-GrokHome')
    $argList.Add($GrokHome)

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    # Build args carefully with quotes
    $parts = foreach ($a in $argList) {
        if ($a -match '[\s"]') { '"' + ($a -replace '"', '\"') + '"' } else { $a }
    }
    $psi.Arguments = ($parts -join ' ')
    $psi.UseShellExecute = $true
    $psi.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Normal
    [void][System.Diagnostics.Process]::Start($psi)
}

$btnLive.Add_Click({ Start-LiveAssist })

$btnShot.Add_Click({
    $cmShot.Show($btnShot, 0, $btnShot.Height)
})
$miShotAll.Add_Click({ Invoke-Screenshot -Mode Virtual -HideLauncher })
$miShotPrimary.Add_Click({ Invoke-Screenshot -Mode Primary -HideLauncher })
$miShotWindow.Add_Click({
    # Don't hide first — user should switch focus; use delay so they can focus target
    $form.WindowState = 'Minimized'
    Start-Sleep -Milliseconds 400
    # Focus is whatever user had; after minimize launcher is not foreground.
    # Wait a tick then capture active window
    Start-Sleep -Milliseconds 200
    $path = $null
    try {
        $bounds = Get-CaptureBounds -Mode ActiveWindow
        $bmp = Capture-ScreenBitmap -Bounds $bounds
        try { $path = Save-ScreenshotBitmap -Bitmap $bmp } finally { $bmp.Dispose() }
    } finally {
        $form.WindowState = 'Normal'
        $form.Show(); $form.Activate()
    }
    if ($path) {
        $script:LastScreenshot = $path
        $msg = "Скриншот активного окна:`n$path`n`nВ Grok: Alt+V`n`nОткрыть Grok?"
        if ([System.Windows.Forms.MessageBox]::Show($msg, 'Скриншот', 'YesNo', 'Information') -eq 'Yes') {
            $basePrompt = if ($Config.screenshot_prompt) { $Config.screenshot_prompt } else { 'Проанализируй скриншот.' }
            $prompt = "$basePrompt`n`nСкриншот: @$path"
            $proj = $txtPath.Text.Trim(); if (-not $proj) { $proj = $Config.last_project }; if (-not $proj) { $proj = $env:USERPROFILE }
            Sync-ConfigFromUi
            Start-GrokInProject -ProjectPath $proj -ContinueLast:$chkContinue.Checked -AlwaysApprove:$chkYolo.Checked -Worktree:$chkWorktree.Checked -Model $txtModel.Text -ExtraArgs $txtExtra.Text -Prompt $prompt | Out-Null
        }
    }
})
$miShotRegion.Add_Click({ Invoke-Screenshot -Mode Region })
$miShotDelay.Add_Click({ Invoke-Screenshot -Mode Virtual -WithDelay -HideLauncher })
$miShotGrok.Add_Click({ Invoke-Screenshot -Mode Virtual -HideLauncher -OpenGrok })
$miShotGrokDelay.Add_Click({ Invoke-Screenshot -Mode Virtual -WithDelay -HideLauncher -OpenGrok })
$miShotFolder.Add_Click({ Open-ScreenshotsFolder })
$miShotSnip.Add_Click({
    try {
        Start-Process 'ms-screenclip:'
    } catch {
        try { Start-Process 'SnippingTool.exe' } catch {
            [System.Windows.Forms.MessageBox]::Show('Не удалось открыть Snipping Tool.', 'Grok Launcher', 'OK', 'Warning') | Out-Null
        }
    }
})

$btnRefresh.Add_Click({
    Update-ProjectList
    Update-SessionList (Get-SelectedPath)
})

$txtSearch.Add_TextChanged({ Update-ProjectList })

$txtPath.Add_Leave({
    if (-not $script:SuppressPathChange) {
        $p = $txtPath.Text.Trim()
        if ($p) { Update-SessionList $p }
    }
})

# Drag & drop
$form.Add_DragEnter({
    param($s, $e)
    if ($e.Data.GetDataPresent([Windows.Forms.DataFormats]::FileDrop)) {
        $e.Effect = [System.Windows.Forms.DragDropEffects]::Copy
    }
})
$form.Add_DragDrop({
    param($s, $e)
    $files = @($e.Data.GetData([Windows.Forms.DataFormats]::FileDrop))
    if ($files.Count -gt 0) { Apply-DroppedPath $files[0] }
})
$lv.Add_DragEnter({
    param($s, $e)
    if ($e.Data.GetDataPresent([Windows.Forms.DataFormats]::FileDrop)) {
        $e.Effect = [System.Windows.Forms.DragDropEffects]::Copy
    }
})
$lv.Add_DragDrop({
    param($s, $e)
    $files = @($e.Data.GetData([Windows.Forms.DataFormats]::FileDrop))
    if ($files.Count -gt 0) { Apply-DroppedPath $files[0] }
})

$btnInstall.Add_Click({
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $psi.Arguments = "-NoLogo -NoProfile -ExecutionPolicy Bypass -Command `"$InstallCmd; Write-Host ''; pause`""
    $psi.UseShellExecute = $true
    [void][System.Diagnostics.Process]::Start($psi)
    [System.Windows.Forms.MessageBox]::Show(
        "После установки нажмите «обновить» в списке или перезапустите лаунчер.",
        'Grok Launcher', 'OK', 'Information') | Out-Null
    Update-HeaderButtons
})

$btnUpdate.Add_Click({
    if (-not (Test-Path -LiteralPath $GrokExe)) {
        [System.Windows.Forms.MessageBox]::Show('Grok не установлен.', 'Grok Launcher', 'OK', 'Warning') | Out-Null
        return
    }
    $btnUpdate.Enabled = $false
    $btnUpdate.Text = '…'
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = 'powershell.exe'
        $psi.Arguments = "-NoLogo -NoProfile -ExecutionPolicy Bypass -Command `"& '$($GrokExe.Replace("'","''"))' update; Write-Host ''; pause`""
        $psi.UseShellExecute = $true
        $p = [System.Diagnostics.Process]::Start($psi)
        # poll version after a few seconds in background via timer
        $timer = New-Object System.Windows.Forms.Timer
        $timer.Interval = 3000
        $script:UpdatePolls = 0
        $timer.Add_Tick({
            $script:UpdatePolls++
            Update-HeaderButtons
            if ($script:UpdatePolls -ge 10) {
                $timer.Stop()
                $timer.Dispose()
                $btnUpdate.Enabled = $true
                $btnUpdate.Text = 'Обновить CLI'
            }
        })
        $timer.Start()
    } catch {
        $btnUpdate.Enabled = $true
        $btnUpdate.Text = 'Обновить CLI'
    }
})

$form.Add_KeyDown({
    param($s, $e)
    if ($e.KeyCode -eq 'Escape') { $form.Close() }
    if ($e.KeyCode -eq 'F8') {
        $e.SuppressKeyPress = $true
        Invoke-Screenshot -Mode Virtual -HideLauncher
    }
    if ($e.KeyCode -eq 'F10') {
        $e.SuppressKeyPress = $true
        Start-LiveAssist
    }
    if ($e.Control -and $e.Shift -and $e.KeyCode -eq 'S') {
        $e.SuppressKeyPress = $true
        Invoke-Screenshot -Mode Virtual -HideLauncher -OpenGrok
    }
    if ($e.Control -and $e.KeyCode -eq 'F') {
        $e.SuppressKeyPress = $true
        $txtSearch.Focus()
        $txtSearch.SelectAll()
    }
    if ($e.Control -and $e.KeyCode -eq 'L') {
        $e.SuppressKeyPress = $true
        Invoke-OpenLast
    }
    if ($e.Control -and $e.KeyCode -eq 'R') {
        $e.SuppressKeyPress = $true
        Update-ProjectList
        Update-SessionList (Get-SelectedPath)
    }
    if ($e.KeyCode -eq 'Enter' -and -not $lv.Focused -and -not $lvSess.Focused -and -not $txtSearch.Focused -and -not $txtExtra.Focused -and -not $txtModel.Focused) {
        # allow Enter in path to open
        if ($txtPath.Focused -or $btnOpen.Focused) {
            $e.SuppressKeyPress = $true
            Invoke-Open
        }
    }
})

$form.Add_FormClosing({
    Sync-ConfigFromUi
    Save-LauncherConfig $Config
})

$form.Add_Load({
    Update-HeaderButtons
    Update-PathRowLayout
    try {
        $split.Panel1MinSize = 220
        $split.Panel2MinSize = 200
        $maxDist = [Math]::Max(250, $split.Width - $split.Panel2MinSize - $split.SplitterWidth)
        if ($Config.splitter_dist -gt 200 -and $Config.splitter_dist -lt $maxDist) {
            $split.SplitterDistance = $Config.splitter_dist
        } else {
            $split.SplitterDistance = [Math]::Min([int]($split.Width * 0.55), $maxDist)
        }
    } catch {}
    Update-ProjectList
    if ($txtPath.Text.Trim()) {
        Update-SessionList $txtPath.Text.Trim()
        # select last project in list
        $want = Normalize-PathKey $txtPath.Text
        foreach ($it in $lv.Items) {
            if ((Normalize-PathKey $it.Tag.Path) -eq $want) {
                $it.Selected = $true
                $it.EnsureVisible()
                break
            }
        }
    }
})

$form.Add_Resize({
    Update-HeaderButtons
    Update-PathRowLayout
})

$split.Add_SplitterMoved({
    Update-PathRowLayout
})

[void]$form.ShowDialog()
