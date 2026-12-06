#requires -Version 5.1
<#
.SYNOPSIS
  Grok Live Assist — screen frame + text → Grok.

.DESCRIPTION
  Simple: preview, type instruction, send frame. Always a NEW session
  (never -c — does not freeze Studio).
#>
param(
    [string]$ProjectPath = $env:USERPROFILE,
    [switch]$AlwaysApprove,
    [string]$Model = '',
    [string]$GrokExe = '',
    [string]$GrokHome = ''
)

$ErrorActionPreference = 'Continue'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

if (-not $GrokHome) { $GrokHome = Join-Path $env:USERPROFILE '.grok' }
if (-not $GrokExe)  { $GrokExe  = Join-Path $GrokHome 'bin\grok.exe' }
$Screenshots = Join-Path $GrokHome 'screenshots'
$LiveLatest  = Join-Path $Screenshots 'live-latest.png'

# ── Capture ────────────────────────────────────────────────────────────────
function Capture-Primary {
    $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try { $g.CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size) } finally { $g.Dispose() }
    return $bmp
}

function Capture-Scaled([int]$MaxW, [int]$MaxH) {
    $src = Capture-Primary
    try {
        if ($MaxW -lt 32) { $MaxW = 32 }
        if ($MaxH -lt 32) { $MaxH = 32 }
        $scale = [Math]::Min($MaxW / [double]$src.Width, $MaxH / [double]$src.Height)
        if ($scale -gt 1) { $scale = 1 }
        $nw = [Math]::Max(1, [int]($src.Width * $scale))
        $nh = [Math]::Max(1, [int]($src.Height * $scale))
        $dst = New-Object System.Drawing.Bitmap $nw, $nh
        $g = [System.Drawing.Graphics]::FromImage($dst)
        try {
            $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::Low
            $g.DrawImage($src, 0, 0, $nw, $nh)
        } finally { $g.Dispose() }
        return $dst
    } finally { $src.Dispose() }
}

function Save-Frame {
    if (-not (Test-Path -LiteralPath $Screenshots)) {
        New-Item -ItemType Directory -Path $Screenshots -Force | Out-Null
    }
    $bmp = Capture-Primary
    try {
        $bmp.Save($LiveLatest, [System.Drawing.Imaging.ImageFormat]::Png)
        $path = Join-Path $Screenshots ('live-{0:yyyyMMdd-HHmmss}.png' -f (Get-Date))
        $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
        return $path
    } finally { $bmp.Dispose() }
}

function Quote-Arg([string]$a) {
    if ($null -eq $a) { return '""' }
    if ($a -match '[\s"]') { return '"' + ($a -replace '"', '\"') + '"' }
    return $a
}

function Start-GrokHeadless([string]$Prompt) {
    if (-not (Test-Path -LiteralPath $GrokExe)) { throw "Grok not found: $GrokExe" }
    $promptFile = Join-Path $env:TEMP ("grok-live-{0:yyyyMMddHHmmss}-{1}.txt" -f (Get-Date), [guid]::NewGuid().ToString('N').Substring(0, 6))
    [System.IO.File]::WriteAllText($promptFile, $Prompt, [System.Text.UTF8Encoding]::new($false))

    $list = [System.Collections.Generic.List[string]]::new()
    # NEVER -c: new session only — does not lock Studio
    if ($AlwaysApprove) { $list.Add('--yolo') }
    if ($Model -and $Model.Trim()) { $list.Add('-m'); $list.Add($Model.Trim()) }
    $list.Add('--prompt-file'); $list.Add($promptFile)
    $list.Add('--output-format'); $list.Add('plain')

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $GrokExe
    $psi.Arguments = (($list | ForEach-Object { Quote-Arg $_ }) -join ' ')
    $psi.WorkingDirectory = $ProjectPath
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    $p = New-Object System.Diagnostics.Process
    $p.StartInfo = $psi
    [void]$p.Start()
    $outB = New-Object System.Text.StringBuilder
    $errB = New-Object System.Text.StringBuilder
    $p.add_OutputDataReceived({ param($s, $e) if ($null -ne $e.Data) { [void]$outB.AppendLine($e.Data) } })
    $p.add_ErrorDataReceived({ param($s, $e) if ($null -ne $e.Data) { [void]$errB.AppendLine($e.Data) } })
    $p.BeginOutputReadLine()
    $p.BeginErrorReadLine()
    return [pscustomobject]@{
        Process = $p; Out = $outB; Err = $errB; PromptFile = $promptFile; Started = [datetime]::UtcNow
    }
}

# ── UI ─────────────────────────────────────────────────────────────────────
$C = @{
    Bg     = [System.Drawing.Color]::FromArgb(14, 14, 18)
    Panel  = [System.Drawing.Color]::FromArgb(26, 26, 32)
    Field  = [System.Drawing.Color]::FromArgb(36, 36, 44)
    Text   = [System.Drawing.Color]::FromArgb(230, 230, 235)
    Muted  = [System.Drawing.Color]::FromArgb(140, 140, 155)
    Accent = [System.Drawing.Color]::FromArgb(99, 102, 241)
    Ok     = [System.Drawing.Color]::FromArgb(52, 211, 153)
    Bad    = [System.Drawing.Color]::FromArgb(248, 113, 113)
    Warn   = [System.Drawing.Color]::FromArgb(251, 191, 36)
}

function New-Btn([string]$text, [System.Drawing.Color]$bg, [int]$w, [int]$h = 32) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $text; $b.Size = New-Object System.Drawing.Size($w, $h)
    $b.FlatStyle = 'Flat'; $b.FlatAppearance.BorderSize = 0
    $b.BackColor = $bg; $b.ForeColor = $C.Text
    $b.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 9)
    $b.Cursor = [System.Windows.Forms.Cursors]::Hand
    return $b
}

$form = New-Object System.Windows.Forms.Form
$form.Text = "Live Assist — $ProjectPath"
$form.StartPosition = 'CenterScreen'
$form.Size = New-Object System.Drawing.Size(960, 680)
$form.MinimumSize = New-Object System.Drawing.Size(720, 480)
$form.BackColor = $C.Bg
$form.ForeColor = $C.Text
$form.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)
$form.KeyPreview = $true

$pnlTop = New-Object System.Windows.Forms.Panel
$pnlTop.Dock = 'Top'; $pnlTop.Height = 56; $pnlTop.BackColor = $C.Panel
$form.Controls.Add($pnlTop)

$lblTitle = New-Object System.Windows.Forms.Label
$lblTitle.Text = 'Live Assist'
$lblTitle.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 13)
$lblTitle.Location = New-Object System.Drawing.Point(16, 8)
$lblTitle.AutoSize = $true
$pnlTop.Controls.Add($lblTitle)

$lblStatus = New-Object System.Windows.Forms.Label
$lblStatus.Text = 'Preview · Ctrl+Enter to send'
$lblStatus.ForeColor = $C.Muted
$lblStatus.Location = New-Object System.Drawing.Point(16, 32)
$lblStatus.AutoSize = $true
$pnlTop.Controls.Add($lblStatus)

$chkHide = New-Object System.Windows.Forms.CheckBox
$chkHide.Text = 'Hide self'
$chkHide.ForeColor = $C.Text
$chkHide.AutoSize = $true
$chkHide.Location = New-Object System.Drawing.Point(420, 18)
$chkHide.Checked = $true
$pnlTop.Controls.Add($chkHide)

$chkTop = New-Object System.Windows.Forms.CheckBox
$chkTop.Text = 'On top'
$chkTop.ForeColor = $C.Text
$chkTop.AutoSize = $true
$chkTop.Location = New-Object System.Drawing.Point(520, 18)
$pnlTop.Controls.Add($chkTop)

$btnClose = New-Btn 'Close' $C.Field 80 28
$btnClose.Location = New-Object System.Drawing.Point(860, 14)
$btnClose.Anchor = 'Top, Right'
$pnlTop.Controls.Add($btnClose)

$split = New-Object System.Windows.Forms.SplitContainer
$split.Dock = 'Fill'
$split.Orientation = 'Vertical'
$split.BackColor = $C.Panel
$split.Panel1.BackColor = $C.Bg
$split.Panel2.BackColor = $C.Bg
$form.Controls.Add($split)
$split.BringToFront()
$pnlTop.BringToFront()

$pic = New-Object System.Windows.Forms.PictureBox
$pic.Dock = 'Fill'
$pic.SizeMode = 'Zoom'
$pic.BackColor = [System.Drawing.Color]::Black
$split.Panel1.Controls.Add($pic)

$txtLog = New-Object System.Windows.Forms.TextBox
$txtLog.Dock = 'Fill'
$txtLog.Multiline = $true
$txtLog.ScrollBars = 'Vertical'
$txtLog.ReadOnly = $true
$txtLog.BackColor = $C.Field
$txtLog.ForeColor = $C.Text
$txtLog.BorderStyle = 'None'
$txtLog.Font = New-Object System.Drawing.Font('Consolas', 9.5)
$split.Panel2.Controls.Add($txtLog)

$pnlBot = New-Object System.Windows.Forms.Panel
$pnlBot.Dock = 'Bottom'; $pnlBot.Height = 130; $pnlBot.BackColor = $C.Panel
$form.Controls.Add($pnlBot)
$pnlBot.BringToFront()

$lblCmd = New-Object System.Windows.Forms.Label
$lblCmd.Text = 'What should Grok do?'
$lblCmd.ForeColor = $C.Muted
$lblCmd.Location = New-Object System.Drawing.Point(16, 8)
$lblCmd.AutoSize = $true
$pnlBot.Controls.Add($lblCmd)

$txtCmd = New-Object System.Windows.Forms.TextBox
$txtCmd.Multiline = $true
$txtCmd.ScrollBars = 'Vertical'
$txtCmd.Location = New-Object System.Drawing.Point(16, 30)
$txtCmd.Size = New-Object System.Drawing.Size(700, 56)
$txtCmd.Anchor = 'Top, Left, Right'
$txtCmd.BackColor = $C.Field
$txtCmd.ForeColor = $C.Text
$txtCmd.BorderStyle = 'FixedSingle'
$txtCmd.Font = New-Object System.Drawing.Font('Segoe UI', 11)
$txtCmd.Text = 'Смотри на экран: что сейчас происходит?'
$pnlBot.Controls.Add($txtCmd)

$btnSend = New-Btn 'Send' $C.Accent 100 36
$btnSend.Location = New-Object System.Drawing.Point(16, 92)
$pnlBot.Controls.Add($btnSend)

$btnSnap = New-Btn 'Frame only' $C.Field 100 36
$btnSnap.Location = New-Object System.Drawing.Point(124, 92)
$pnlBot.Controls.Add($btnSnap)

$lblHint = New-Object System.Windows.Forms.Label
$lblHint.Text = 'Ctrl+Enter send · new session (safe for Studio)'
$lblHint.ForeColor = $C.Muted
$lblHint.AutoSize = $true
$lblHint.Location = New-Object System.Drawing.Point(240, 100)
$pnlBot.Controls.Add($lblHint)

# ── State ──────────────────────────────────────────────────────────────────
$script:Busy = $false
$script:GrokRun = $null
$script:HeadlessTimeoutSec = 180
$script:PreviewOn = $true

function Set-Status([string]$msg, $color = $null) {
    $lblStatus.Text = $msg
    $lblStatus.ForeColor = $(if ($color) { $color } else { $C.Muted })
}

function Write-Log([string]$msg) {
    $line = "[{0:HH:mm:ss}] {1}" -f (Get-Date), $msg
    $txtLog.AppendText($line + "`r`n")
}

function Update-Preview {
    if (-not $script:PreviewOn) { return }
    if ($script:Busy -and $chkHide.Checked) { return }
    try {
        $w = [Math]::Max(100, $pic.ClientSize.Width)
        $h = [Math]::Max(100, $pic.ClientSize.Height)
        $frame = Capture-Scaled $w $h
        $old = $pic.Image
        $pic.Image = $frame
        if ($old) { $old.Dispose() }
    } catch {}
}

function Invoke-Send {
    if ($script:Busy) {
        Set-Status 'Already running…' $C.Warn
        return
    }
    if (-not (Test-Path -LiteralPath $GrokExe)) {
        [System.Windows.Forms.MessageBox]::Show("Grok not found:`n$GrokExe", 'Live Assist', 'OK', 'Error') | Out-Null
        return
    }

    $script:Busy = $true
    $btnSend.Enabled = $false
    try {
        Set-Status 'Capturing…' $C.Warn
        [System.Windows.Forms.Application]::DoEvents()

        if ($chkHide.Checked) {
            $form.Opacity = 0
            [System.Windows.Forms.Application]::DoEvents()
            Start-Sleep -Milliseconds 180
        }

        $shot = Save-Frame
        $userText = $txtCmd.Text.Trim()
        if (-not $userText) { $userText = 'Опиши, что на экране, и предложи следующий шаг.' }
        $prompt = @"
[Live Assist — кадр экрана]
Инструкция пользователя:
$userText

Скриншот: @$shot

Ответь по делу: что видишь, что важно, что делать дальше.
"@

        $form.Opacity = 1
        Write-Log "Frame: $shot"
        Write-Log ">>> $userText"
        Set-Status 'Grok thinking… (new session)' $C.Accent
        $script:GrokRun = Start-GrokHeadless -Prompt $prompt
        $timerGrok.Start()
    } catch {
        Set-Status "Error: $($_.Exception.Message)" $C.Bad
        Write-Log "ERROR: $($_.Exception.Message)"
        $form.Opacity = 1
        $script:Busy = $false
        $btnSend.Enabled = $true
    } finally {
        try { if ($form.Opacity -lt 0.5) { $form.Opacity = 1 } } catch {}
    }
}

$timerPreview = New-Object System.Windows.Forms.Timer
$timerPreview.Interval = 500
$timerPreview.Add_Tick({ Update-Preview })

$timerGrok = New-Object System.Windows.Forms.Timer
$timerGrok.Interval = 500
$timerGrok.Add_Tick({
    try {
        if (-not $script:GrokRun) { $timerGrok.Stop(); return }
        $p = $script:GrokRun.Process
        if ($null -eq $p) {
            $timerGrok.Stop(); $script:GrokRun = $null
            $script:Busy = $false; $btnSend.Enabled = $true
            Set-Status 'Process lost' $C.Bad
            return
        }
        $elapsed = 0
        try { $elapsed = ([datetime]::UtcNow - [datetime]$script:GrokRun.Started).TotalSeconds } catch {}

        if (-not $p.HasExited -and $elapsed -gt $script:HeadlessTimeoutSec) {
            Write-Log "TIMEOUT ${script:HeadlessTimeoutSec}s — kill"
            try { $p.Kill() } catch {}
            try { $p.WaitForExit(1500) | Out-Null } catch {}
            $timerGrok.Stop()
            try {
                if ($script:GrokRun.PromptFile -and (Test-Path -LiteralPath $script:GrokRun.PromptFile)) {
                    Remove-Item -LiteralPath $script:GrokRun.PromptFile -Force -EA SilentlyContinue
                }
            } catch {}
            try { $p.Dispose() } catch {}
            $script:GrokRun = $null
            $script:Busy = $false; $btnSend.Enabled = $true
            Set-Status "Timeout ${script:HeadlessTimeoutSec}s" $C.Bad
            return
        }

        if (-not $p.HasExited) {
            Set-Status ("Thinking… {0:n0}s" -f $elapsed) $C.Accent
            return
        }

        $timerGrok.Stop()
        try { $p.WaitForExit(1000) | Out-Null } catch {}
        $stdout = ''; $stderr = ''; $code = -1
        try { $stdout = $script:GrokRun.Out.ToString() } catch {}
        try { $stderr = $script:GrokRun.Err.ToString() } catch {}
        try { $code = [int]$p.ExitCode } catch {}

        if ($stdout.Trim()) {
            Write-Log "--- answer ---`r`n$($stdout.Trim())`r`n------------"
        } else {
            Write-Log '(empty answer)'
        }
        if ($stderr.Trim()) {
            $err = $stderr.Trim()
            if ($err.Length -gt 800) { $err = $err.Substring(0, 800) + '…' }
            Write-Log "stderr: $err"
        }
        Write-Log "exit=$code"

        if ($code -eq 0 -and $stdout.Trim()) {
            Set-Status 'Done. Ctrl+Enter for next.' $C.Ok
        } elseif ($code -ne 0) {
            Set-Status "exit=$code (see log)" $C.Bad
        } else {
            Set-Status 'Done (empty)' $C.Warn
        }

        try {
            if ($script:GrokRun.PromptFile -and (Test-Path -LiteralPath $script:GrokRun.PromptFile)) {
                Remove-Item -LiteralPath $script:GrokRun.PromptFile -Force -EA SilentlyContinue
            }
        } catch {}
        try { $p.Dispose() } catch {}
        $script:GrokRun = $null
        $script:Busy = $false
        $btnSend.Enabled = $true
    } catch {
        try { $timerGrok.Stop() } catch {}
        Write-Log "timer error: $($_.Exception.Message)"
        $script:GrokRun = $null
        $script:Busy = $false
        $btnSend.Enabled = $true
        Set-Status 'Wait error' $C.Bad
    }
})

$chkTop.Add_CheckedChanged({ $form.TopMost = $chkTop.Checked })
$btnSend.Add_Click({ Invoke-Send })
$btnSnap.Add_Click({
    try {
        if ($chkHide.Checked) {
            $form.Opacity = 0
            [System.Windows.Forms.Application]::DoEvents()
            Start-Sleep -Milliseconds 150
        }
        $p = Save-Frame
        $form.Opacity = 1
        Write-Log "Saved: $p"
        Set-Status "Frame: $p" $C.Ok
    } catch {
        $form.Opacity = 1
        Write-Log "Frame error: $($_.Exception.Message)"
    }
})
$btnClose.Add_Click({ $form.Close() })

$form.Add_KeyDown({
    param($s, $e)
    if ($e.Control -and $e.KeyCode -eq 'Return') {
        $e.SuppressKeyPress = $true
        Invoke-Send
    }
})

$form.Add_Load({
    try { $split.SplitterDistance = [int]($split.Width * 0.58) } catch {}
    $timerPreview.Start()
    Update-Preview
    Write-Log "Project: $ProjectPath"
    Write-Log "Grok: $GrokExe"
    Write-Log 'Always NEW session — Studio channel safe.'
    if (-not (Test-Path -LiteralPath $GrokExe)) {
        Set-Status 'Grok not installed' $C.Bad
    } else {
        Set-Status 'Ready · Ctrl+Enter' $C.Ok
    }
})

$form.Add_FormClosing({
    param($s, $e)
    try {
        if ($null -ne $script:GrokRun -and $null -ne $script:GrokRun.Process -and -not $script:GrokRun.Process.HasExited) {
            $ans = [System.Windows.Forms.MessageBox]::Show(
                'Grok still running. Close and cancel?',
                'Live Assist', 'YesNo', 'Question'
            )
            if ($ans -ne 'Yes') { $e.Cancel = $true; return }
        }
    } catch {}
    try { $timerPreview.Stop() } catch {}
    try { $timerGrok.Stop() } catch {}
    try {
        if ($null -ne $script:GrokRun -and $null -ne $script:GrokRun.Process -and -not $script:GrokRun.Process.HasExited) {
            $script:GrokRun.Process.Kill()
        }
    } catch {}
    try {
        if ($null -ne $script:GrokRun -and $script:GrokRun.PromptFile -and (Test-Path -LiteralPath $script:GrokRun.PromptFile)) {
            Remove-Item -LiteralPath $script:GrokRun.PromptFile -Force -EA SilentlyContinue
        }
    } catch {}
    try { if ($pic.Image) { $pic.Image.Dispose(); $pic.Image = $null } } catch {}
})

$form.Add_Resize({
    $btnClose.Left = $pnlTop.ClientSize.Width - $btnClose.Width - 16
    $txtCmd.Width = [Math]::Max(200, $pnlBot.ClientSize.Width - 32)
})

try {
    [void]$form.ShowDialog()
} catch {
    try {
        [System.Windows.Forms.MessageBox]::Show("Live crashed: $($_.Exception.Message)", 'Live Assist', 'OK', 'Error') | Out-Null
    } catch {}
}
