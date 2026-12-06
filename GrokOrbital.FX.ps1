#requires -Version 5.1
# Premium FX for Grok Studio — SFX, particles, toasts (dot-sourced)
if ($script:OrbitalFxLoaded) { return }
$script:OrbitalFxLoaded = $true

if (-not ('OrbitalFxNativeV2' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;

public static class OrbitalFxNativeV2 {
    [DllImport("winmm.dll", SetLastError = true)]
    public static extern bool PlaySound(byte[] pszSound, IntPtr hmod, uint fdwSound);

    public const uint SND_ASYNC = 0x0001;
    public const uint SND_MEMORY = 0x0004;
    public const uint SND_NODEFAULT = 0x0002;

    public static byte[] MakeTone(int hz, int ms, int volume) {
        int sampleRate = 22050;
        int samples = Math.Max(1, sampleRate * ms / 1000);
        byte[] pcm = new byte[samples * 2];
        double fade = Math.Min(samples / 10.0, sampleRate * 0.02);
        if (volume > 12000) volume = 12000;
        if (volume < 0) volume = 0;
        for (int i = 0; i < samples; i++) {
            double env = 1.0;
            if (i < fade) env = i / fade;
            else if (i > samples - fade) env = (samples - i) / fade;
            short s = (short)(volume * env * Math.Sin(2 * Math.PI * hz * i / sampleRate));
            pcm[i * 2] = (byte)(s & 0xFF);
            pcm[i * 2 + 1] = (byte)((s >> 8) & 0xFF);
        }
        using (var msStream = new MemoryStream())
        using (var w = new BinaryWriter(msStream)) {
            w.Write(System.Text.Encoding.ASCII.GetBytes("RIFF"));
            w.Write(36 + pcm.Length);
            w.Write(System.Text.Encoding.ASCII.GetBytes("WAVEfmt "));
            w.Write(16);
            w.Write((short)1);
            w.Write((short)1);
            w.Write(sampleRate);
            w.Write(sampleRate * 2);
            w.Write((short)2);
            w.Write((short)16);
            w.Write(System.Text.Encoding.ASCII.GetBytes("data"));
            w.Write(pcm.Length);
            w.Write(pcm);
            w.Flush();
            return msStream.ToArray();
        }
    }

    public static void PlayTone(int hz, int ms, int volume) {
        try {
            byte[] wav = MakeTone(hz, ms, volume);
            PlaySound(wav, IntPtr.Zero, SND_ASYNC | SND_MEMORY | SND_NODEFAULT);
        } catch { }
    }
}
'@
}

# If an old type with short volume was already loaded this session, still call with [int]
function Invoke-OrbitalTone([int]$Hz, [int]$Ms, [int]$Volume) {
    try {
        [OrbitalFxNativeV2]::PlayTone([int]$Hz, [int]$Ms, [int]$Volume)
    } catch {}
}

$script:SfxEnabled = $true
$script:ParticlesEnabled = $true
$script:Particles = New-Object System.Collections.Generic.List[object]
$script:Toasts = New-Object System.Collections.Generic.List[object]
$script:MaxParticles = 120

function Set-OrbitalSfx([bool]$on) { $script:SfxEnabled = $on }
function Set-OrbitalParticles([bool]$on) { $script:ParticlesEnabled = $on }

function Play-OrbitalSfx([string]$name) {
    if (-not $script:SfxEnabled) { return }
    try {
        switch ($name) {
            'boot' {
                Invoke-OrbitalTone 220 60 4000
                Start-Sleep -Milliseconds 50
                Invoke-OrbitalTone 330 60 4500
                Start-Sleep -Milliseconds 50
                Invoke-OrbitalTone 440 90 5000
                Start-Sleep -Milliseconds 60
                Invoke-OrbitalTone 660 140 5500
            }
            'click'  { Invoke-OrbitalTone 920 28 3500 }
            'hover'  { Invoke-OrbitalTone 1400 12 1800 }
            'launch' {
                Invoke-OrbitalTone 180 80 5000
                Start-Sleep -Milliseconds 70
                Invoke-OrbitalTone 280 80 5500
                Start-Sleep -Milliseconds 70
                Invoke-OrbitalTone 420 80 6000
                Start-Sleep -Milliseconds 80
                Invoke-OrbitalTone 840 200 7000
            }
            'tick'   { Invoke-OrbitalTone 600 40 4000 }
            'success'{ Invoke-OrbitalTone 523 70 5000; Start-Sleep -Milliseconds 40; Invoke-OrbitalTone 784 120 5500 }
            'error'  { Invoke-OrbitalTone 200 100 6000; Start-Sleep -Milliseconds 40; Invoke-OrbitalTone 140 160 5000 }
            'whoosh' { Invoke-OrbitalTone 300 30 3000; Start-Sleep -Milliseconds 20; Invoke-OrbitalTone 500 30 2500; Start-Sleep -Milliseconds 20; Invoke-OrbitalTone 800 40 2000 }
            'toast'  { Invoke-OrbitalTone 1100 35 2800 }
            default  { Invoke-OrbitalTone 700 40 3000 }
        }
    } catch {}
}

function Add-OrbitalParticle {
    param(
        [float]$X, [float]$Y,
        [System.Drawing.Color]$Color,
        [float]$Life = 1.0,
        [float]$Size = 2.5
    )
    if (-not $script:ParticlesEnabled) { return }
    if ($script:Particles.Count -ge $script:MaxParticles) {
        $script:Particles.RemoveAt(0)
    }
    $ang = (Get-Random -Minimum 0 -Maximum 628) / 100.0
    $spd = (Get-Random -Minimum 20 -Maximum 120) / 100.0
    $script:Particles.Add([pscustomobject]@{
        X = $X; Y = $Y
        VX = [float]([Math]::Cos($ang) * $spd)
        VY = [float]([Math]::Sin($ang) * $spd - 0.4)
        Life = $Life
        MaxLife = $Life
        Size = $Size
        R = $Color.R; G = $Color.G; B = $Color.B
    })
}

function Update-OrbitalParticles([float]$dt = 0.05) {
    if ($script:Particles.Count -eq 0) { return $false }
    for ($i = $script:Particles.Count - 1; $i -ge 0; $i--) {
        $p = $script:Particles[$i]
        $p.X += $p.VX
        $p.Y += $p.VY
        $p.VY += 0.08
        $p.Life -= $dt
        if ($p.Life -le 0) { $script:Particles.RemoveAt($i) }
    }
    return ($script:Particles.Count -gt 0)
}

function Draw-OrbitalParticles {
    param([Parameter(Mandatory)][System.Drawing.Graphics]$Graphics)
    if ($script:Particles.Count -eq 0) { return }
    try {
        $Graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $plist = $null
        try { $plist = $script:Particles.ToArray() } catch { return }
        foreach ($p in $plist) {
            $life = [double]$p.Life
            $maxLife = [double]$p.MaxLife
            if ($maxLife -le 0) { continue }
            $t = $life / $maxLife
            if ($t -le 0) { continue }
            $a = [Math]::Max(1, [Math]::Min(255, [int](255 * $t * $t)))
            $sz = [single]([Math]::Max(0.5, ([double]$p.Size) * (0.5 + $t)))
            $x = [single]([double]$p.X - $sz)
            $y = [single]([double]$p.Y - $sz)
            $d = [single]($sz * 2)
            $brush = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb($a, [int]$p.R, [int]$p.G, [int]$p.B))
            $Graphics.FillEllipse($brush, $x, $y, $d, $d)
            $brush.Dispose()
        }
    } catch {}
}

function Draw-MeshWallpaper {
    param(
        [Parameter(Mandatory)][System.Drawing.Graphics]$g,
        [int]$W,
        [int]$H,
        [double]$Time = 0
    )
    $W = [int]$W; $H = [int]$H
    if ($W -lt 2 -or $H -lt 2) { return }
    try {
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $rect = New-Object System.Drawing.Rectangle 0, 0, $W, $H
        $c1 = [System.Drawing.Color]::FromArgb(4, 4, 10)
        $c2 = [System.Drawing.Color]::FromArgb(12, 8, 28)
        $bg = New-Object System.Drawing.Drawing2D.LinearGradientBrush($rect, $c1, $c2, 120.0)
        $g.FillRectangle($bg, $rect)
        $bg.Dispose()

        # simple grid (no DrawCurve — fewer type issues)
        $colA = [System.Drawing.Color]::FromArgb(28, 0, 200, 255)
        $colB = [System.Drawing.Color]::FromArgb(18, 140, 100, 255)
        $pen = New-Object System.Drawing.Pen($colA, 1.0)
        $pen2 = New-Object System.Drawing.Pen($colB, 1.0)
        $step = 48
        for ($x = 0; $x -le $W; $x += $step) {
            $ox = [int](6 * [Math]::Sin($Time * 1.2 + $x * 0.01))
            $g.DrawLine($pen, ($x + $ox), 0, ($x - $ox), $H)
        }
        for ($y = 0; $y -le $H; $y += $step) {
            $oy = [int](6 * [Math]::Cos($Time * 0.9 + $y * 0.01))
            $g.DrawLine($pen2, 0, ($y + $oy), $W, ($y - $oy))
        }
        $pen.Dispose()
        $pen2.Dispose()

        for ($i = 0; $i -lt 3; $i++) {
            $bx = [int]($W * (0.2 + 0.3 * $i) + 40 * [Math]::Sin($Time + $i))
            $by = [int]($H * (0.3 + 0.15 * $i) + 30 * [Math]::Cos($Time * 0.7 + $i))
            $br = 80 + 20 * $i
            for ($r = [int]$br; $r -ge 10; $r -= 16) {
                $a = [Math]::Max(1, [Math]::Min(40, [int](6 + ($br - $r) / 8)))
                if ($i % 2 -eq 0) {
                    $col = [System.Drawing.Color]::FromArgb($a, 0, 180, 255)
                } else {
                    $col = [System.Drawing.Color]::FromArgb($a, 120, 80, 255)
                }
                $brs = New-Object System.Drawing.SolidBrush($col)
                $g.FillEllipse($brs, [int]($bx - $r), [int]($by - $r), [int]($r * 2), [int]($r * 2))
                $brs.Dispose()
            }
        }
    } catch {}
}

function Show-OrbitalToast {
    param(
        [System.Windows.Forms.Form]$Form,
        [string]$Title,
        [string]$Message,
        [ValidateSet('Info','Success','Warn','Error','Gold')]
        [string]$Kind = 'Info',
        [int]$Ms = 3200
    )
    $colors = @{
        Info    = [System.Drawing.Color]::FromArgb(0, 200, 255)
        Success = [System.Drawing.Color]::FromArgb(52, 220, 160)
        Warn    = [System.Drawing.Color]::FromArgb(255, 190, 70)
        Error   = [System.Drawing.Color]::FromArgb(255, 90, 110)
        Gold    = [System.Drawing.Color]::FromArgb(232, 197, 110)
    }
    $accent = $colors[$Kind]

    $toast = New-Object System.Windows.Forms.Panel
    $toast.Size = New-Object System.Drawing.Size(320, 72)
    $toast.BackColor = [System.Drawing.Color]::FromArgb(18, 18, 28)
    $toast.Anchor = 'Bottom, Right'
    $idx = $script:Toasts.Count
    $toast.Left = $Form.ClientSize.Width - 340
    $toast.Top = $Form.ClientSize.Height - 100 - ($idx * 80)
    $toast.Tag = @{ Born = [datetime]::UtcNow; Ms = $Ms; Accent = $accent }

    $toast.Add_Paint({
        param($s, $e)
        $g = $e.Graphics
        $g.SmoothingMode = 'AntiAlias'
        $acc = $s.Tag.Accent
        $g.FillRectangle((New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(22, 20, 34))), 0, 0, $s.Width, $s.Height)
        $g.FillRectangle((New-Object System.Drawing.SolidBrush $acc), 0, 8, 3, $s.Height - 16)
        $g.DrawRectangle((New-Object System.Drawing.Pen ([System.Drawing.Color]::FromArgb(60, $acc.R, $acc.G, $acc.B))), 0, 0, $s.Width - 1, $s.Height - 1)
    })

    $lt = New-Object System.Windows.Forms.Label
    $lt.Text = $Title
    $lt.ForeColor = $accent
    $lt.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 9)
    $lt.Location = New-Object System.Drawing.Point(16, 12)
    $lt.AutoSize = $true
    $lt.BackColor = [System.Drawing.Color]::Transparent
    $toast.Controls.Add($lt)

    $lm = New-Object System.Windows.Forms.Label
    $lm.Text = $Message
    $lm.ForeColor = [System.Drawing.Color]::FromArgb(200, 200, 215)
    $lm.Font = New-Object System.Drawing.Font('Segoe UI', 8.5)
    $lm.Location = New-Object System.Drawing.Point(16, 36)
    $lm.Size = New-Object System.Drawing.Size(290, 28)
    $lm.BackColor = [System.Drawing.Color]::Transparent
    $toast.Controls.Add($lm)

    $Form.Controls.Add($toast)
    $toast.BringToFront()
    $script:Toasts.Add($toast)
    Play-OrbitalSfx 'toast'
}

function Update-OrbitalToasts([System.Windows.Forms.Form]$Form) {
    if ($script:Toasts.Count -eq 0) { return }
    $now = [datetime]::UtcNow
    for ($i = $script:Toasts.Count - 1; $i -ge 0; $i--) {
        $t = $script:Toasts[$i]
        if (-not $t -or $t.IsDisposed) { $script:Toasts.RemoveAt($i); continue }
        $age = ($now - $t.Tag.Born).TotalMilliseconds
        if ($age -gt $t.Tag.Ms) {
            $Form.Controls.Remove($t)
            $t.Dispose()
            $script:Toasts.RemoveAt($i)
            continue
        }
        # restack
        $t.Left = $Form.ClientSize.Width - 340
        $t.Top = $Form.ClientSize.Height - 100 - ($i * 80)
        # fade via opacity not available on panel; leave solid
    }
}
