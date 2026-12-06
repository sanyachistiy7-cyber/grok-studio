#requires -Version 5.1
<#
.SYNOPSIS
  Grok Studio — simple shell for Grok Build.

.DESCRIPTION
  Projects, sessions, launch/stop, optional embed, screenshot, Live Assist.
  Any folder works — browse / type / drop; recents remember it. No project
  config required. No multi-tab, no FX/SFX, no boot/ignition theater.
#>
$ErrorActionPreference = 'Stop'
$script:StudioVersion = '4.2'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# ── Paths ──────────────────────────────────────────────────────────────────
$GrokHome    = Join-Path $env:USERPROFILE '.grok'
$GrokExe     = Join-Path $GrokHome 'bin\grok.exe'
$Sessions    = Join-Path $GrokHome 'sessions'
$Screenshots = Join-Path $GrokHome 'screenshots'
$ConfigPath  = Join-Path $GrokHome 'launcher.json'
$ScriptDir   = Split-Path -Parent $MyInvocation.MyCommand.Path
$LivePs1     = Join-Path $ScriptDir 'GrokLiveAssist.ps1'

# ── Native embed ───────────────────────────────────────────────────────────
# NOTE: type name bumped when P/Invoke surface changes (Add-Type caches by name).
if (-not ('GrokStudioNativeV3' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Runtime.InteropServices;

public static class GrokStudioNativeV3 {
    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] public static extern IntPtr SetParent(IntPtr hWndChild, IntPtr hWndNewParent);
    [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr hWnd, int X, int Y, int nWidth, int nHeight, bool bRepaint);
    [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hWnd, int nIndex);
    [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr hWnd, int nIndex, int dwNewLong);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern int GetClassName(IntPtr hWnd, StringBuilder lpClassName, int nMaxCount);
    [DllImport("user32.dll")] public static extern IntPtr SetFocus(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern IntPtr GetFocus();
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool fAttach);
    [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] public static extern bool EnableWindow(IntPtr hWnd, bool bEnable);
    [DllImport("user32.dll")] public static extern bool InvalidateRect(IntPtr hWnd, IntPtr lpRect, bool bErase);
    [DllImport("user32.dll")] public static extern IntPtr GetParent(IntPtr hWnd);
    [DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);

    public const int GWL_STYLE = -16;
    public const int WS_CAPTION = 0x00C00000;
    public const int WS_THICKFRAME = 0x00040000;
    public const int WS_MINIMIZEBOX = 0x00020000;
    public const int WS_MAXIMIZEBOX = 0x00010000;
    public const int WS_SYSMENU = 0x00080000;
    public const int WS_POPUP = unchecked((int)0x80000000);
    public const int WS_BORDER = 0x00800000;
    public const int WS_DLGFRAME = 0x00400000;
    public const int WS_CHILD = 0x40000000;
    public const int WS_VISIBLE = 0x10000000;
    public const int WS_CLIPSIBLINGS = 0x04000000;
    public const int WS_CLIPCHILDREN = 0x02000000;

    public static void DarkTitle(IntPtr hwnd) {
        try {
            int d = 1;
            DwmSetWindowAttribute(hwnd, 20, ref d, sizeof(int));
            DwmSetWindowAttribute(hwnd, 19, ref d, sizeof(int));
        } catch { }
    }

    public static IntPtr FindProcessWindow(int processId) {
        IntPtr preferred = IntPtr.Zero;
        IntPtr fallback = IntPtr.Zero;
        EnumWindows((hWnd, lParam) => {
            uint pid;
            GetWindowThreadProcessId(hWnd, out pid);
            if ((int)pid != processId || !IsWindowVisible(hWnd)) return true;
            var cls = new StringBuilder(256);
            GetClassName(hWnd, cls, 256);
            string c = cls.ToString();
            if (c.IndexOf("Console", StringComparison.OrdinalIgnoreCase) >= 0 ||
                c.IndexOf("CASCADIA", StringComparison.OrdinalIgnoreCase) >= 0) {
                preferred = hWnd; return false;
            }
            if (fallback == IntPtr.Zero) fallback = hWnd;
            return true;
        }, IntPtr.Zero);
        return preferred != IntPtr.Zero ? preferred : fallback;
    }

    public static void MakeChild(IntPtr hwnd, IntPtr parent) {
        int style = GetWindowLong(hwnd, GWL_STYLE);
        style &= ~(WS_CAPTION | WS_THICKFRAME | WS_MINIMIZEBOX | WS_MAXIMIZEBOX | WS_SYSMENU | WS_POPUP | WS_BORDER | WS_DLGFRAME);
        style |= WS_CHILD | WS_VISIBLE | WS_CLIPSIBLINGS | WS_CLIPCHILDREN;
        SetWindowLong(hwnd, GWL_STYLE, style);
        SetParent(hwnd, parent);
        EnableWindow(hwnd, true);
        ShowWindow(hwnd, 5);
        BringWindowToTop(hwnd);
    }

    public static void FitChild(IntPtr hwnd, int w, int h) {
        if (hwnd == IntPtr.Zero || !IsWindow(hwnd)) return;
        w = Math.Max(1, w);
        h = Math.Max(1, h);
        // bRepaint=false — continuous repaint thrash breaks conhost keyboard input
        MoveWindow(hwnd, 0, 0, w, h, false);
        InvalidateRect(hwnd, IntPtr.Zero, false);
    }

    public static void FocusChild(IntPtr hwnd) {
        if (hwnd == IntPtr.Zero || !IsWindow(hwnd)) return;
        try {
            EnableWindow(hwnd, true);
            // PS 5.1 / .NET Framework C# compiler does not support discard (out _)
            uint unusedPid;
            uint childTid = GetWindowThreadProcessId(hwnd, out unusedPid);
            uint thisTid = GetCurrentThreadId();
            bool attached = false;
            if (childTid != 0 && childTid != thisTid)
                attached = AttachThreadInput(thisTid, childTid, true);
            try {
                BringWindowToTop(hwnd);
                SetFocus(hwnd);
            } finally {
                if (attached) AttachThreadInput(thisTid, childTid, false);
            }
        } catch { }
    }
}
'@
}

# Modern "pick any folder" dialog (Vista+ IFileDialog). Old tree dialog as fallback.
if (-not ('GrokFolderPickerV1' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public static class GrokFolderPickerV1 {
    public static string Pick(IntPtr hwndOwner, string title, string startPath) {
        IFileOpenDialog dlg = (IFileOpenDialog)new FileOpenDialog();
        try {
            uint opts;
            dlg.GetOptions(out opts);
            opts |= 0x00000020 | 0x00000040 | 0x00000008; // PICKFOLDERS | FORCEFILESYSTEM | NOCHANGEDIR
            dlg.SetOptions(opts);
            if (!string.IsNullOrEmpty(title)) dlg.SetTitle(title);
            if (!string.IsNullOrEmpty(startPath) && System.IO.Directory.Exists(startPath)) {
                IShellItem folder;
                Guid iid = new Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE");
                if (SHCreateItemFromParsingName(startPath, IntPtr.Zero, ref iid, out folder) == 0)
                    dlg.SetFolder(folder);
            }
            int hr = dlg.Show(hwndOwner);
            if (hr != 0) return null;
            IShellItem result;
            dlg.GetResult(out result);
            string path;
            result.GetDisplayName(0x80058000, out path);
            return path;
        } finally {
            Marshal.ReleaseComObject(dlg);
        }
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = true)]
    private static extern int SHCreateItemFromParsingName(
        [MarshalAs(UnmanagedType.LPWStr)] string pszPath,
        IntPtr pbc,
        ref Guid riid,
        [MarshalAs(UnmanagedType.Interface)] out IShellItem ppv);

    [ComImport, Guid("DC1C5A9C-E88A-4DDE-A5A1-60F82A20AEF7")]
    private class FileOpenDialog { }

    [ComImport, Guid("42f85136-db7e-439c-85f1-e4075d135fc8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IFileOpenDialog {
        [PreserveSig] int Show(IntPtr parent);
        void SetFileTypes(uint cFileTypes, IntPtr rgFilterSpec);
        void SetFileTypeIndex(uint iFileType);
        void GetFileTypeIndex(out uint piFileType);
        void Advise(IntPtr pfde, out uint pdwCookie);
        void Unadvise(uint dwCookie);
        void SetOptions(uint fos);
        void GetOptions(out uint pfos);
        void SetDefaultFolder(IShellItem psi);
        void SetFolder(IShellItem psi);
        void GetFolder(out IShellItem ppsi);
        void GetCurrentSelection(out IShellItem ppsi);
        void SetFileName([MarshalAs(UnmanagedType.LPWStr)] string pszName);
        void GetFileName([MarshalAs(UnmanagedType.LPWStr)] out string pszName);
        void SetTitle([MarshalAs(UnmanagedType.LPWStr)] string pszTitle);
        void SetOkButtonLabel([MarshalAs(UnmanagedType.LPWStr)] string pszText);
        void SetFileNameLabel([MarshalAs(UnmanagedType.LPWStr)] string pszLabel);
        void GetResult(out IShellItem ppsi);
        void AddPlace(IShellItem psi, int fdap);
        void SetDefaultExtension([MarshalAs(UnmanagedType.LPWStr)] string pszDefaultExtension);
        void Close(int hr);
        void SetClientGuid(ref Guid guid);
        void ClearClientData();
        void SetFilter(IntPtr pFilter);
        void GetResults(out IntPtr ppenum);
        void GetSelectedItems(out IntPtr ppsai);
    }

    [ComImport, Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IShellItem {
        void BindToHandler(IntPtr pbc, ref Guid bhid, ref Guid riid, out IntPtr ppv);
        void GetParent(out IShellItem ppsi);
        void GetDisplayName(uint sigdnName, [MarshalAs(UnmanagedType.LPWStr)] out string ppszName);
        void GetAttributes(uint sfgaoMask, out uint psfgaoAttribs);
        void Compare(IShellItem psi, uint hint, out int piOrder);
    }
}
'@
}

# ── Colors (named $UiColors via $C — avoid foreach ($c) overwriting palette) ─
# Use $script:Palette access only inside event handlers if you introduce $c loops.
$C = @{
    Bg     = [System.Drawing.Color]::FromArgb(18, 18, 22)
    Panel  = [System.Drawing.Color]::FromArgb(28, 28, 34)
    Field  = [System.Drawing.Color]::FromArgb(36, 36, 44)
    Text   = [System.Drawing.Color]::FromArgb(230, 230, 235)
    Muted  = [System.Drawing.Color]::FromArgb(140, 140, 155)
    Accent = [System.Drawing.Color]::FromArgb(99, 102, 241)
    Ok     = [System.Drawing.Color]::FromArgb(52, 211, 153)
    Bad    = [System.Drawing.Color]::FromArgb(248, 113, 113)
    Line   = [System.Drawing.Color]::FromArgb(50, 50, 60)
}

# ── Config ─────────────────────────────────────────────────────────────────
function Get-Config {
    $d = [ordered]@{
        favorites     = @()
        recents       = @()
        last_project  = $env:USERPROFILE
        continue_last = $true
        always_approve = $false
        embed_grok    = $true
        model         = ''
        splitter_left = 340
        window_bounds = $null
    }
    if (-not (Test-Path -LiteralPath $ConfigPath)) { return $d }
    try {
        $raw = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $cfg = $d.Clone()
        if ($null -ne $raw.favorites) { $cfg.favorites = @($raw.favorites | ForEach-Object { [string]$_ }) }
        if ($null -ne $raw.recents)   { $cfg.recents   = @($raw.recents   | ForEach-Object { [string]$_ }) }
        foreach ($k in @('last_project', 'model')) {
            if ($null -ne $raw.$k -and "$($raw.$k)") { $cfg[$k] = [string]$raw.$k }
        }
        foreach ($k in @('continue_last', 'always_approve', 'embed_grok')) {
            if ($null -ne $raw.$k) { $cfg[$k] = [bool]$raw.$k }
        }
        if ($null -ne $raw.splitter_left) { $cfg.splitter_left = [int]$raw.splitter_left }
        elseif ($null -ne $raw.splitter_dist) { $cfg.splitter_left = [int]$raw.splitter_dist }
        if ($raw.window_bounds) { $cfg.window_bounds = $raw.window_bounds }
        return $cfg
    } catch { return $d }
}

function Save-Config {
    $fav = @()
    if ($Config.favorites) { $fav = @($Config.favorites | ForEach-Object { [string]$_ } | Where-Object { $_ }) }
    $rec = @()
    if ($Config.recents) { $rec = @($Config.recents | ForEach-Object { [string]$_ } | Where-Object { $_ } | Select-Object -First 40) }
    $obj = [pscustomobject]@{
        favorites      = $fav
        recents        = $rec
        last_project   = [string]$Config.last_project
        continue_last  = [bool]$Config.continue_last
        always_approve = [bool]$Config.always_approve
        embed_grok     = [bool]$Config.embed_grok
        model          = [string]$Config.model
        splitter_left  = [int]$Config.splitter_left
        splitter_dist  = [int]$Config.splitter_left
        window_bounds  = $Config.window_bounds
        # keep legacy keys so old tools don't break
        worktree       = $false
        right_panel    = $false
        show_boot      = $false
        sfx_enabled    = $false
        particles_enabled = $false
        multi_tab      = $false
        ignition       = $false
        screen_tools   = $true
    }
    $dir = Split-Path -Parent $ConfigPath
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [System.IO.File]::WriteAllText($ConfigPath, ($obj | ConvertTo-Json -Depth 5), [System.Text.UTF8Encoding]::new($false))
}

$Config = Get-Config

# ── Sessions / projects ────────────────────────────────────────────────────
function Normalize-PathKey([string]$path) {
    if (-not $path) { return '' }
    try { $full = [System.IO.Path]::GetFullPath($path.Trim()) } catch { $full = $path.Trim() }
    return $full.TrimEnd('\').ToLowerInvariant()
}

function Decode-SessionGroupName([string]$name) {
    try { return [System.Uri]::UnescapeDataString($name) } catch { return $null }
}

function Test-NoisePath([string]$path) {
    if (-not $path) { return $true }
    if ($path -match '(?i)\\.grok\\(bin|worktrees?)(\\|$)') { return $true }
    if ($path -match '(?i)\\node_modules(\\|$)') { return $true }
    return $false
}

function Parse-SessionSummary([string]$summaryPath) {
    try {
        $raw = Get-Content -LiteralPath $summaryPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $id = if ($raw.info -and $raw.info.id) { [string]$raw.info.id } else { Split-Path -Leaf (Split-Path -Parent $summaryPath) }
        $title = if ($raw.generated_title) { [string]$raw.generated_title }
                 elseif ($raw.session_summary) { [string]$raw.session_summary }
                 else { $id }
        $updated = $null
        foreach ($f in @('last_active_at', 'updated_at', 'created_at')) {
            if ($raw.$f) {
                try { $updated = [datetime]::Parse([string]$raw.$f, $null, [System.Globalization.DateTimeStyles]::RoundtripKind) } catch {}
                if ($updated) { break }
            }
        }
        if (-not $updated) { $updated = (Get-Item -LiteralPath $summaryPath).LastWriteTime }
        $msgs = if ($null -ne $raw.num_chat_messages) { [int]$raw.num_chat_messages }
                elseif ($null -ne $raw.num_messages) { [int]$raw.num_messages }
                else { 0 }
        return [pscustomobject]@{ Id = $id; Title = $title; Updated = $updated; Messages = $msgs }
    } catch { return $null }
}

function Get-SessionGroupPath([string]$projectPath) {
    if (-not (Test-Path -LiteralPath $Sessions)) { return $null }
    $want = Normalize-PathKey $projectPath
    foreach ($dir in (Get-ChildItem -LiteralPath $Sessions -Directory -EA SilentlyContinue)) {
        $cwdFile = Join-Path $dir.FullName '.cwd'
        $decoded = $null
        if (Test-Path -LiteralPath $cwdFile) {
            try { $decoded = (Get-Content -LiteralPath $cwdFile -Raw -Encoding UTF8).Trim() } catch {}
        }
        if (-not $decoded) { $decoded = Decode-SessionGroupName $dir.Name }
        if ($decoded -and (Normalize-PathKey $decoded) -eq $want) { return $dir.FullName }
    }
    return $null
}

function Get-ProjectSessions([string]$projectPath, [int]$limit = 30) {
    $group = Get-SessionGroupPath $projectPath
    if (-not $group) { return @() }
    $list = [System.Collections.Generic.List[object]]::new()
    Get-ChildItem -LiteralPath $group -Directory -EA SilentlyContinue | ForEach-Object {
        $sum = Join-Path $_.FullName 'summary.json'
        if (Test-Path -LiteralPath $sum) {
            $s = Parse-SessionSummary $sum
            if ($s) { $list.Add($s) }
        }
    }
    $list | Sort-Object Updated -Descending | Select-Object -First $limit
}

function Get-LatestSessionMeta([string]$projectPath) {
    $a = @(Get-ProjectSessions $projectPath 1)
    if ($a.Count) { return $a[0] }
    return $null
}

function Format-RelativeTime([datetime]$dt) {
    if ($dt -eq [datetime]::MinValue) { return '—' }
    $local = if ($dt.Kind -eq 'Utc') { $dt.ToLocalTime() } else { $dt }
    $span = [datetime]::Now - $local
    if ($span.TotalMinutes -lt 1) { return 'now' }
    if ($span.TotalHours -lt 1) { return ('{0}m' -f [int]$span.TotalMinutes) }
    if ($span.TotalDays -lt 1) { return ('{0}h' -f [int]$span.TotalHours) }
    if ($span.TotalDays -lt 14) { return ('{0}d' -f [int]$span.TotalDays) }
    return $local.ToString('dd.MM')
}

function Resolve-ProjectPath([string]$path) {
    if (-not $path) { return '' }
    $path = $path.Trim().TrimEnd('\')
    if (-not $path) { return '' }
    try { return [System.IO.Path]::GetFullPath($path).TrimEnd('\') } catch { return $path }
}

function Remember-Project([string]$path) {
    $path = Resolve-ProjectPath $path
    if (-not $path) { return }
    $key = Normalize-PathKey $path
    $list = [System.Collections.Generic.List[string]]::new()
    $list.Add($path)
    foreach ($r in @($Config.recents)) {
        if ($r -and (Normalize-PathKey $r) -ne $key) { $list.Add([string]$r) }
    }
    if ($list.Count -gt 40) { $list.RemoveRange(40, $list.Count - 40) }
    $Config.recents = @($list)
    $Config.last_project = $path
}

function Add-ProjectItem {
    param(
        [System.Collections.Generic.List[object]]$Items,
        [hashtable]$Seen,
        [string]$Path,
        [string]$Kind,
        [int]$SortKey
    )
    if (-not $Path) { return }
    $key = Normalize-PathKey $Path
    if (-not $key -or $Seen.ContainsKey($key)) { return }
    $Seen[$key] = $true
    $exists = Test-Path -LiteralPath $Path
    $meta = if ($exists) { Get-LatestSessionMeta $Path } else { $null }
    $mod = [datetime]::MinValue
    if ($meta) { $mod = $meta.Updated }
    elseif ($exists) {
        try { $mod = (Get-Item -LiteralPath $Path).LastWriteTime } catch {}
    }
    $Items.Add([pscustomobject]@{
        Path = $Path.TrimEnd('\'); Kind = $Kind; Exists = $exists; SortKey = $SortKey
        Modified = $mod
        SessionTitle = $(if ($meta) { $meta.Title } else { '' })
    })
}

function Get-RecentProjects {
    $items = [System.Collections.Generic.List[object]]::new()
    $seen = @{}
    foreach ($f in @($Config.favorites)) {
        Add-ProjectItem -Items $items -Seen $seen -Path $f -Kind '★' -SortKey 0
    }
    foreach ($r in @($Config.recents)) {
        Add-ProjectItem -Items $items -Seen $seen -Path $r -Kind '·' -SortKey 1
    }
    if (Test-Path -LiteralPath $Sessions) {
        Get-ChildItem -LiteralPath $Sessions -Directory -EA SilentlyContinue | ForEach-Object {
            $path = $null
            $cwdFile = Join-Path $_.FullName '.cwd'
            if (Test-Path -LiteralPath $cwdFile) {
                try { $path = (Get-Content -LiteralPath $cwdFile -Raw -Encoding UTF8).Trim() } catch {}
            }
            if (-not $path) { $path = Decode-SessionGroupName $_.Name }
            if (-not $path -or $path -notmatch '^[A-Za-z]:\\' -or (Test-NoisePath $path)) { return }
            Add-ProjectItem -Items $items -Seen $seen -Path $path -Kind '◦' -SortKey 2
        }
    }
    $items | Sort-Object SortKey, @{ Expression = 'Modified'; Descending = $true } | Select-Object -First 50
}

function Quote-Arg([string]$a) {
    if ($null -eq $a) { return '""' }
    if ($a -match '[\s"]') { return '"' + ($a -replace '"', '\"') + '"' }
    return $a
}

function Capture-Screen {
    if (-not (Test-Path -LiteralPath $Screenshots)) {
        New-Item -ItemType Directory -Path $Screenshots -Force | Out-Null
    }
    $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try { $g.CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size) } finally { $g.Dispose() }
    $path = Join-Path $Screenshots ('shot-{0:yyyyMMdd-HHmmss}.png' -f (Get-Date))
    $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
    try { [System.Windows.Forms.Clipboard]::SetImage($bmp) } catch {}
    $bmp.Dispose()
    return $path
}

# ── UI helpers ─────────────────────────────────────────────────────────────
function New-Btn([string]$text, [System.Drawing.Color]$bg, [int]$w, [int]$h = 32) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $text
    $b.Size = New-Object System.Drawing.Size($w, $h)
    $b.FlatStyle = 'Flat'
    $b.FlatAppearance.BorderSize = 0
    $b.BackColor = $bg
    $b.ForeColor = $C.Text
    $b.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 9)
    $b.Cursor = [System.Windows.Forms.Cursors]::Hand
    return $b
}

function Set-Status([string]$msg, $color = $null) {
    $lblStatus.Text = $msg
    $lblStatus.ForeColor = $(if ($color) { $color } else { $C.Muted })
}

function Sync-ConfigFromUi {
    $Config.continue_last = $chkContinue.Checked
    $Config.always_approve = $chkYolo.Checked
    $Config.embed_grok = $chkEmbed.Checked
    $Config.model = $txtModel.Text.Trim()
    $Config.last_project = $txtPath.Text.Trim()
    try { $Config.splitter_left = [int]$split.SplitterDistance } catch {}
}

# ── Form ───────────────────────────────────────────────────────────────────
$form = New-Object System.Windows.Forms.Form
$form.Text = "Grok Studio  ·  $script:StudioVersion"
$form.StartPosition = 'CenterScreen'
$form.Size = New-Object System.Drawing.Size(1100, 700)
$form.MinimumSize = New-Object System.Drawing.Size(800, 520)
$form.BackColor = $C.Bg
$form.ForeColor = $C.Text
$form.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)
$form.KeyPreview = $true
$form.AllowDrop = $true

# Top bar
$pnlTop = New-Object System.Windows.Forms.Panel
$pnlTop.Dock = 'Top'
$pnlTop.Height = 88
$pnlTop.BackColor = $C.Panel
$form.Controls.Add($pnlTop)

$lblTitle = New-Object System.Windows.Forms.Label
$lblTitle.Text = 'Grok Studio'
$lblTitle.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 13)
$lblTitle.Location = New-Object System.Drawing.Point(16, 10)
$lblTitle.AutoSize = $true
$pnlTop.Controls.Add($lblTitle)

$txtPath = New-Object System.Windows.Forms.TextBox
$txtPath.Location = New-Object System.Drawing.Point(16, 42)
$txtPath.Size = New-Object System.Drawing.Size(496, 26)
$txtPath.BackColor = $C.Field
$txtPath.ForeColor = $C.Text
$txtPath.BorderStyle = 'FixedSingle'
$txtPath.Text = $(if ($Config.last_project) { $Config.last_project } else { $env:USERPROFILE })
$pnlTop.Controls.Add($txtPath)

$btnBrowse = New-Btn 'Папка' $C.Field 72 26
$btnBrowse.Location = New-Object System.Drawing.Point(520, 42)
$pnlTop.Controls.Add($btnBrowse)

$btnOpen = New-Btn 'Open' $C.Accent 80 34
$btnOpen.Location = New-Object System.Drawing.Point(600, 38)
$pnlTop.Controls.Add($btnOpen)

$btnNew = New-Btn 'New' ([System.Drawing.Color]::FromArgb(16, 185, 129)) 70 34
$btnNew.Location = New-Object System.Drawing.Point(688, 38)
$btnNew.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb(5, 150, 105)
$pnlTop.Controls.Add($btnNew)

$btnStop = New-Btn 'Stop' $C.Bad 64 34
$btnStop.Location = New-Object System.Drawing.Point(766, 38)
$btnStop.Enabled = $false
$pnlTop.Controls.Add($btnStop)

$chkContinue = New-Object System.Windows.Forms.CheckBox
$chkContinue.Text = 'Continue'
$chkContinue.ForeColor = $C.Text
$chkContinue.AutoSize = $true
$chkContinue.Location = New-Object System.Drawing.Point(850, 14)
$chkContinue.Checked = [bool]$Config.continue_last
$pnlTop.Controls.Add($chkContinue)

$chkYolo = New-Object System.Windows.Forms.CheckBox
$chkYolo.Text = 'YOLO'
$chkYolo.ForeColor = $C.Text
$chkYolo.AutoSize = $true
$chkYolo.Location = New-Object System.Drawing.Point(850, 36)
$chkYolo.Checked = [bool]$Config.always_approve
$pnlTop.Controls.Add($chkYolo)

$chkEmbed = New-Object System.Windows.Forms.CheckBox
$chkEmbed.Text = 'Embed'
$chkEmbed.ForeColor = $C.Text
$chkEmbed.AutoSize = $true
$chkEmbed.Location = New-Object System.Drawing.Point(850, 58)
$chkEmbed.Checked = [bool]$Config.embed_grok
$pnlTop.Controls.Add($chkEmbed)

$txtModel = New-Object System.Windows.Forms.TextBox
$txtModel.Location = New-Object System.Drawing.Point(960, 42)
$txtModel.Size = New-Object System.Drawing.Size(120, 24)
$txtModel.BackColor = $C.Field
$txtModel.ForeColor = $C.Text
$txtModel.BorderStyle = 'FixedSingle'
$txtModel.Text = [string]$Config.model
$txtModel.Anchor = 'Top, Right'
$pnlTop.Controls.Add($txtModel)

$lblModel = New-Object System.Windows.Forms.Label
$lblModel.Text = 'model'
$lblModel.ForeColor = $C.Muted
$lblModel.Location = New-Object System.Drawing.Point(960, 22)
$lblModel.AutoSize = $true
$lblModel.Anchor = 'Top, Right'
$pnlTop.Controls.Add($lblModel)

# Bottom bar
$pnlBot = New-Object System.Windows.Forms.Panel
$pnlBot.Dock = 'Bottom'
$pnlBot.Height = 44
$pnlBot.BackColor = $C.Panel
$form.Controls.Add($pnlBot)

$lblStatus = New-Object System.Windows.Forms.Label
$lblStatus.Text = 'Ready'
$lblStatus.ForeColor = $C.Muted
$lblStatus.Location = New-Object System.Drawing.Point(16, 12)
$lblStatus.AutoSize = $true
$pnlBot.Controls.Add($lblStatus)

$btnLive = New-Btn 'Live' ([System.Drawing.Color]::FromArgb(180, 50, 100)) 70 28
$btnLive.Location = New-Object System.Drawing.Point(400, 8)
$pnlBot.Controls.Add($btnLive)

$btnShot = New-Btn 'Shot' $C.Field 70 28
$btnShot.Location = New-Object System.Drawing.Point(478, 8)
$pnlBot.Controls.Add($btnShot)

$btnFav = New-Btn '★' $C.Field 40 28
$btnFav.Location = New-Object System.Drawing.Point(556, 8)
$pnlBot.Controls.Add($btnFav)

$btnFolder = New-Btn 'Folder' $C.Field 70 28
$btnFolder.Location = New-Object System.Drawing.Point(604, 8)
$pnlBot.Controls.Add($btnFolder)

$btnRefresh = New-Btn '↻' $C.Field 36 28
$btnRefresh.Location = New-Object System.Drawing.Point(682, 8)
$pnlBot.Controls.Add($btnRefresh)

$lblHint = New-Object System.Windows.Forms.Label
$lblHint.Text = 'Ctrl+L focus Grok · Esc stop · F8 shot · F10 live · click stage to type'
$lblHint.ForeColor = $C.Muted
$lblHint.AutoSize = $true
$lblHint.Anchor = 'Top, Right'
$pnlBot.Controls.Add($lblHint)

# Split: left lists | stage
$split = New-Object System.Windows.Forms.SplitContainer
$split.Dock = 'Fill'
$split.BackColor = $C.Line
$split.Panel1.BackColor = $C.Bg
$split.Panel2.BackColor = $C.Bg
$split.SplitterWidth = 4
$split.FixedPanel = 'Panel1'
$split.Panel1MinSize = 220
$form.Controls.Add($split)
$split.BringToFront()
$pnlTop.BringToFront()
$pnlBot.BringToFront()

# Left: projects + sessions
$splitL = New-Object System.Windows.Forms.SplitContainer
$splitL.Dock = 'Fill'
$splitL.Orientation = 'Horizontal'
$splitL.BackColor = $C.Line
$splitL.Panel1.BackColor = $C.Bg
$splitL.Panel2.BackColor = $C.Bg
$split.Panel1.Controls.Add($splitL)

$lblProj = New-Object System.Windows.Forms.Label
$lblProj.Text = 'Projects'
$lblProj.Dock = 'Top'
$lblProj.Height = 28
$lblProj.Padding = New-Object System.Windows.Forms.Padding(10, 6, 0, 0)
$lblProj.ForeColor = $C.Muted
$lblProj.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 9)
$splitL.Panel1.Controls.Add($lblProj)

$txtSearch = New-Object System.Windows.Forms.TextBox
$txtSearch.Dock = 'Top'
$txtSearch.Height = 26
$txtSearch.BackColor = $C.Field
$txtSearch.ForeColor = $C.Text
$txtSearch.BorderStyle = 'FixedSingle'
$splitL.Panel1.Controls.Add($txtSearch)
$txtSearch.BringToFront()

$lvProj = New-Object System.Windows.Forms.ListView
$lvProj.Dock = 'Fill'
$lvProj.View = 'Details'
$lvProj.FullRowSelect = $true
$lvProj.HideSelection = $false
$lvProj.MultiSelect = $false
$lvProj.HeaderStyle = 'None'
$lvProj.BackColor = $C.Bg
$lvProj.ForeColor = $C.Text
$lvProj.BorderStyle = 'None'
$lvProj.Font = New-Object System.Drawing.Font('Segoe UI', 9)
$lvProj.ShowItemToolTips = $true
$lvProj.Scrollable = $true
[void]$lvProj.Columns.Add('Name', 160)
[void]$lvProj.Columns.Add('Meta', 70)
$splitL.Panel1.Controls.Add($lvProj)
$lvProj.BringToFront()

$lblSess = New-Object System.Windows.Forms.Label
$lblSess.Text = 'Sessions'
$lblSess.Dock = 'Top'
$lblSess.Height = 28
$lblSess.Padding = New-Object System.Windows.Forms.Padding(10, 6, 0, 0)
$lblSess.ForeColor = $C.Muted
$lblSess.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 9)
$splitL.Panel2.Controls.Add($lblSess)

$lvSess = New-Object System.Windows.Forms.ListView
$lvSess.Dock = 'Fill'
$lvSess.View = 'Details'
$lvSess.FullRowSelect = $true
$lvSess.HideSelection = $false
$lvSess.MultiSelect = $false
$lvSess.HeaderStyle = 'None'
$lvSess.BackColor = $C.Bg
$lvSess.ForeColor = $C.Text
$lvSess.BorderStyle = 'None'
$lvSess.Font = New-Object System.Drawing.Font('Segoe UI', 9)
$lvSess.ShowItemToolTips = $true
$lvSess.Scrollable = $true
[void]$lvSess.Columns.Add('Session', 160)
[void]$lvSess.Columns.Add('Meta', 70)
$splitL.Panel2.Controls.Add($lvSess)
$lvSess.BringToFront()

# Stage
$pnlStage = New-Object System.Windows.Forms.Panel
$pnlStage.Dock = 'Fill'
$pnlStage.BackColor = $C.Bg
$split.Panel2.Controls.Add($pnlStage)

$lblEmpty = New-Object System.Windows.Forms.Label
$lblEmpty.Text = "Папка — любая директория (не нужна .grok)`r`nOpen — Grok в ней  ·  New — создать пустую`r`nМожно вставить путь или перетащить папку"
$lblEmpty.ForeColor = $C.Muted
$lblEmpty.TextAlign = 'MiddleCenter'
$lblEmpty.Dock = 'Fill'
$lblEmpty.Font = New-Object System.Drawing.Font('Segoe UI', 12)
$pnlStage.Controls.Add($lblEmpty)

# ── State ──────────────────────────────────────────────────────────────────
$script:GrokProcess = $null
$script:GrokHwnd = [IntPtr]::Zero
$script:Embedded = $false
$script:IsClosing = $false
$script:EmbedSize = $null   # last Fit-Embed size — avoid MoveWindow spam
$script:LastFocusNudge = [datetime]::MinValue

function Fit-ListColumns {
    # Stretch columns to client width so names aren't clipped by a fixed 260px col.
    foreach ($pair in @(
        @{ Lv = $lvProj; Meta = 56 },
        @{ Lv = $lvSess; Meta = 72 }
    )) {
        $lv = $pair.Lv
        if (-not $lv -or $lv.IsDisposed -or $lv.Columns.Count -lt 1) { continue }
        $w = [int]$lv.ClientSize.Width
        if ($w -lt 40) { continue }
        # Leave room for vertical scrollbar when it appears
        $pad = 4
        if ($lv.Items.Count -gt 0) {
            try {
                # approximate: if content taller than client, scrollbar will show
                $itemH = 18
                if (($lv.Items.Count * $itemH) -gt $lv.ClientSize.Height) { $pad = 20 }
            } catch {}
        }
        $avail = [Math]::Max(40, $w - $pad)
        if ($lv.Columns.Count -ge 2) {
            $metaW = [Math]::Min([int]$pair.Meta, [Math]::Max(48, [int]($avail * 0.28)))
            $nameW = [Math]::Max(48, $avail - $metaW)
            $lv.Columns[0].Width = $nameW
            $lv.Columns[1].Width = $metaW
        } else {
            $lv.Columns[0].Width = $avail
        }
    }
}

function Update-ProjectList {
    $filter = $txtSearch.Text.Trim()
    $lvProj.BeginUpdate(); $lvProj.Items.Clear()
    foreach ($p in (Get-RecentProjects)) {
        if ($filter) {
            $blob = "$($p.Path) $($p.SessionTitle)".ToLowerInvariant()
            if ($blob.IndexOf($filter.ToLowerInvariant()) -lt 0) { continue }
        }
        $name = Split-Path -Leaf $p.Path
        if (-not $p.Exists) { $name = "✗ $name" }
        $item = New-Object System.Windows.Forms.ListViewItem("$($p.Kind) $name")
        $meta = Format-RelativeTime $p.Modified
        [void]$item.SubItems.Add($meta)
        $item.Tag = $p
        $tip = $p.Path
        if ($p.SessionTitle) { $tip = "$tip`r`n$($p.SessionTitle)" }
        $item.ToolTipText = $tip
        [void]$lvProj.Items.Add($item)
    }
    $lvProj.EndUpdate()
    $lblProj.Text = "Projects  ·  $($lvProj.Items.Count)"
    Fit-ListColumns
}

function Update-SessionList([string]$projectPath) {
    $lvSess.BeginUpdate(); $lvSess.Items.Clear()
    if (-not $projectPath) { $lvSess.EndUpdate(); $lblSess.Text = 'Sessions'; Fit-ListColumns; return }
    foreach ($s in (Get-ProjectSessions $projectPath)) {
        $t = [string]$s.Title
        $item = New-Object System.Windows.Forms.ListViewItem($t)
        [void]$item.SubItems.Add((Format-RelativeTime $s.Updated))
        $item.Tag = $s
        $item.ToolTipText = "$($s.Id)`r`n$($s.Messages) msg · $(Format-RelativeTime $s.Updated)"
        [void]$lvSess.Items.Add($item)
    }
    $lvSess.EndUpdate()
    $lblSess.Text = "Sessions  ·  $($lvSess.Items.Count)"
    Fit-ListColumns
}

function Show-NamePrompt {
    param(
        [string]$Title = 'New project',
        [string]$Prompt = 'Имя папки:',
        [string]$Default = ''
    )
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = $Title
    $dlg.FormBorderStyle = 'FixedDialog'
    $dlg.StartPosition = 'CenterParent'
    $dlg.ClientSize = New-Object System.Drawing.Size(420, 140)
    $dlg.MinimizeBox = $false
    $dlg.MaximizeBox = $false
    $dlg.ShowInTaskbar = $false
    $dlg.BackColor = $C.Panel
    $dlg.ForeColor = $C.Text
    $dlg.Font = New-Object System.Drawing.Font('Segoe UI', 9.5)

    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Text = $Prompt
    $lbl.Location = New-Object System.Drawing.Point(16, 14)
    $lbl.Size = New-Object System.Drawing.Size(388, 36)
    $dlg.Controls.Add($lbl)

    $tb = New-Object System.Windows.Forms.TextBox
    $tb.Location = New-Object System.Drawing.Point(16, 56)
    $tb.Size = New-Object System.Drawing.Size(388, 26)
    $tb.BackColor = $C.Field
    $tb.ForeColor = $C.Text
    $tb.BorderStyle = 'FixedSingle'
    $tb.Text = $Default
    $dlg.Controls.Add($tb)

    $ok = New-Object System.Windows.Forms.Button
    $ok.Text = 'Create'
    $ok.DialogResult = 'OK'
    $ok.Size = New-Object System.Drawing.Size(90, 28)
    $ok.Location = New-Object System.Drawing.Point(218, 98)
    $ok.FlatStyle = 'Flat'
    $ok.BackColor = $C.Accent
    $ok.ForeColor = $C.Text
    $dlg.Controls.Add($ok)
    $dlg.AcceptButton = $ok

    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = 'Cancel'
    $cancel.DialogResult = 'Cancel'
    $cancel.Size = New-Object System.Drawing.Size(90, 28)
    $cancel.Location = New-Object System.Drawing.Point(314, 98)
    $cancel.FlatStyle = 'Flat'
    $cancel.BackColor = $C.Field
    $cancel.ForeColor = $C.Text
    $dlg.Controls.Add($cancel)
    $dlg.CancelButton = $cancel

    $dlg.Add_Shown({ $tb.SelectAll(); $tb.Focus() })
    $owner = if ($form -and -not $form.IsDisposed) { $form } else { $null }
    $result = if ($owner) { $dlg.ShowDialog($owner) } else { $dlg.ShowDialog() }
    $text = $tb.Text
    $dlg.Dispose()
    if ($result -ne 'OK') { return $null }
    return $text
}

function New-EmptyProject {
    # Create a brand-new empty folder and open Grok there (fresh session).
    $base = Join-Path $env:USERPROFILE 'GrokProjects'
    if (-not (Test-Path -LiteralPath $base)) {
        try { New-Item -ItemType Directory -Path $base -Force | Out-Null } catch {
            [System.Windows.Forms.MessageBox]::Show(
                "Не удалось создать базу проектов:`n$base`n$($_.Exception.Message)",
                'Grok Studio', 'OK', 'Error') | Out-Null
            return
        }
    }

    $defaultName = 'project-{0:yyyyMMdd-HHmmss}' -f (Get-Date)
    $name = Show-NamePrompt -Title 'New project' `
        -Prompt "Новая пустая папка. База:`n$base" `
        -Default $defaultName
    if ($null -eq $name) { return }
    $name = $name.Trim()
    if (-not $name) { $name = $defaultName }

    # Sanitize folder name
    foreach ($ch in [System.IO.Path]::GetInvalidFileNameChars()) {
        $name = $name.Replace([string]$ch, '-')
    }
    $name = $name.Trim().TrimEnd('.')
    if (-not $name) { $name = $defaultName }

    $path = Join-Path $base $name
    if (Test-Path -LiteralPath $path) {
        $ans = [System.Windows.Forms.MessageBox]::Show(
            "Папка уже есть:`n$path`n`nОткрыть её?",
            'Grok Studio', 'YesNo', 'Question')
        if ($ans -ne 'Yes') { return }
    } else {
        try {
            New-Item -ItemType Directory -Path $path -Force | Out-Null
        } catch {
            [System.Windows.Forms.MessageBox]::Show(
                "Не удалось создать папку:`n$path`n$($_.Exception.Message)",
                'Grok Studio', 'OK', 'Error') | Out-Null
            return
        }
    }

    Select-ProjectFolder $path
    # Fresh workspace → new session, not continue last
    $chkContinue.Checked = $false
    # Pin to favorites for easy find
    $key = Normalize-PathKey $path
    $favs = [System.Collections.Generic.List[string]]::new()
    foreach ($f in @($Config.favorites)) {
        if ($f -and (Normalize-PathKey $f) -ne $key) { $favs.Add([string]$f) }
    }
    $favs.Insert(0, $path)
    $Config.favorites = @($favs)
    Save-Config
    Update-ProjectList
    Set-Status "New project: $path" $C.Ok
    Start-Grok
}

function Show-FolderPicker([string]$StartPath) {
    $owner = [IntPtr]::Zero
    try { if ($form -and -not $form.IsDisposed) { $owner = $form.Handle } } catch {}
    if ('GrokFolderPickerV1' -as [type]) {
        try {
            return [GrokFolderPickerV1]::Pick($owner, 'Папка для Grok — любая', $StartPath)
        } catch {}
    }
    $d = New-Object System.Windows.Forms.FolderBrowserDialog
    $d.Description = 'Папка для Grok (любая, настройки не нужны)'
    $d.ShowNewFolderButton = $true
    if ($StartPath -and (Test-Path -LiteralPath $StartPath)) { $d.SelectedPath = $StartPath }
    if ($d.ShowDialog() -eq 'OK') { return $d.SelectedPath }
    return $null
}

function Select-ProjectFolder([string]$path) {
    $path = Resolve-ProjectPath $path
    if (-not $path) { return }
    $txtPath.Text = $path
    Remember-Project $path
    Save-Config
    Update-ProjectList
    Update-SessionList $path
    Set-Status "Папка: $path"
}

function Fit-Embed {
    param([switch]$Force)
    if (-not $script:Embedded) { return }
    $hwnd = $script:GrokHwnd
    if ($hwnd -eq [IntPtr]::Zero -or -not [GrokStudioNativeV3]::IsWindow($hwnd)) { return }
    $w = [int]$pnlStage.ClientSize.Width
    $h = [int]$pnlStage.ClientSize.Height
    if ($w -lt 1 -or $h -lt 1) { return }
    # Skip identical sizes — constant MoveWindow is what freezes console input over time
    if (-not $Force -and $script:EmbedSize -and
        $script:EmbedSize.W -eq $w -and $script:EmbedSize.H -eq $h) {
        return
    }
    [GrokStudioNativeV3]::FitChild($hwnd, $w, $h)
    $script:EmbedSize = @{ W = $w; H = $h }
}

function Focus-Embed {
    if (-not $script:Embedded) { return }
    $hwnd = $script:GrokHwnd
    if ($hwnd -eq [IntPtr]::Zero -or -not [GrokStudioNativeV3]::IsWindow($hwnd)) { return }
    try {
        # Drop WinForms focus first so SetFocus on foreign HWND sticks
        if ($form.ContainsFocus) {
            try { $form.ActiveControl = $null } catch {}
        }
        [GrokStudioNativeV3]::FocusChild($hwnd)
        $script:LastFocusNudge = [datetime]::UtcNow
    } catch {}
}

function Test-EmbedAlive {
    if (-not $script:Embedded) { return $false }
    $hwnd = $script:GrokHwnd
    if ($hwnd -eq [IntPtr]::Zero) { return $false }
    if (-not [GrokStudioNativeV3]::IsWindow($hwnd)) { return $false }
    return $true
}

function Stop-Grok {
    try {
        if ($script:GrokProcess -and -not $script:GrokProcess.HasExited) {
            $script:GrokProcess.Kill()
            try { $script:GrokProcess.WaitForExit(800) | Out-Null } catch {}
        }
    } catch {}
    $script:GrokProcess = $null
    $script:GrokHwnd = [IntPtr]::Zero
    $script:Embedded = $false
    $script:EmbedSize = $null
    $btnStop.Enabled = $false
    $lblEmpty.Enabled = $true
    $lblEmpty.Visible = $true
    Set-Status 'Stopped'
}

function Start-Grok {
    param([string]$ResumeId = '')

    $path = Resolve-ProjectPath $txtPath.Text
    if (-not $path) {
        [System.Windows.Forms.MessageBox]::Show('Укажи путь к любой папке — настройки в ней не нужны.', 'Grok Studio', 'OK', 'Information') | Out-Null
        return
    }
    if (-not (Test-Path -LiteralPath $path)) {
        [System.Windows.Forms.MessageBox]::Show("Нет папки:`n$path", 'Grok Studio', 'OK', 'Warning') | Out-Null
        return
    }
    $txtPath.Text = $path
    Remember-Project $path
    if (-not (Test-Path -LiteralPath $GrokExe)) {
        [System.Windows.Forms.MessageBox]::Show("Grok CLI не найден:`n$GrokExe", 'Grok Studio', 'OK', 'Error') | Out-Null
        return
    }

    # One session at a time
    if ($script:GrokProcess -and -not $script:GrokProcess.HasExited) {
        $ans = [System.Windows.Forms.MessageBox]::Show(
            'Grok уже запущен. Остановить и открыть заново?',
            'Grok Studio', 'YesNo', 'Question'
        )
        if ($ans -ne 'Yes') { return }
        Stop-Grok
        Start-Sleep -Milliseconds 200
    }

    Sync-ConfigFromUi; Save-Config

    $args = [System.Collections.Generic.List[string]]::new()
    $args.Add('--cwd'); $args.Add($path)
    if ($ResumeId) { $args.Add('-r'); $args.Add($ResumeId) }
    elseif ($chkContinue.Checked) {
        # -c is "last session in this folder". Empty folder → new session, not an error.
        if (Get-LatestSessionMeta $path) { $args.Add('-c') }
    }
    if ($chkYolo.Checked) { $args.Add('--yolo') }
    if ($txtModel.Text.Trim()) { $args.Add('-m'); $args.Add($txtModel.Text.Trim()) }
    $joined = ($args | ForEach-Object { Quote-Arg $_ }) -join ' '
    $wantEmbed = $chkEmbed.Checked

    Set-Status 'Starting…' $C.Accent
    [System.Windows.Forms.Application]::DoEvents()

    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $GrokExe
        $psi.Arguments = $joined
        $psi.WorkingDirectory = $path
        $psi.UseShellExecute = $true
        $psi.WindowStyle = if ($wantEmbed) { 'Normal' } else { 'Maximized' }
        $proc = [System.Diagnostics.Process]::Start($psi)
        if (-not $proc) { throw 'Start failed' }

        $script:GrokProcess = $proc
        $btnStop.Enabled = $true
        Save-Config
        Update-ProjectList
        Update-SessionList $path

        if (-not $wantEmbed) {
            $script:Embedded = $false
            $script:GrokHwnd = [IntPtr]::Zero
            $lblEmpty.Visible = $true
            Set-Status "External  ·  pid $($proc.Id)" $C.Ok
            return
        }

        $hwnd = [IntPtr]::Zero
        $deadline = [datetime]::UtcNow.AddSeconds(8)
        while ([datetime]::UtcNow -lt $deadline) {
            if ($proc.HasExited) { throw "Grok exited ($($proc.ExitCode))" }
            try { $proc.Refresh() } catch {}
            if ($proc.MainWindowHandle -ne [IntPtr]::Zero) { $hwnd = $proc.MainWindowHandle; break }
            $hwnd = [GrokStudioNativeV3]::FindProcessWindow($proc.Id)
            if ($hwnd -ne [IntPtr]::Zero) { break }
            Start-Sleep -Milliseconds 100
            [System.Windows.Forms.Application]::DoEvents()
        }

        if ($hwnd -eq [IntPtr]::Zero) {
            $script:Embedded = $false
            $lblEmpty.Visible = $true
            Set-Status "External (no embed)  ·  pid $($proc.Id)" $C.Muted
            return
        }

        $script:GrokHwnd = $hwnd
        $script:Embedded = $true
        $script:EmbedSize = $null
        $lblEmpty.Visible = $false
        $lblEmpty.Enabled = $false
        $pnlStage.TabStop = $false
        [GrokStudioNativeV3]::MakeChild($hwnd, $pnlStage.Handle)
        Fit-Embed -Force
        # Defer focus: conhost needs a beat after SetParent
        $focusT = New-Object System.Windows.Forms.Timer
        $focusT.Interval = 120
        $focusT.Add_Tick({
            try { $focusT.Stop(); $focusT.Dispose() } catch {}
            Focus-Embed
        })
        $focusT.Start()
        Set-Status "Embedded  ·  pid $($proc.Id)  ·  click stage if keys don't work" $C.Ok
    } catch {
        Set-Status "Error: $($_.Exception.Message)" $C.Bad
        [System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Grok Studio', 'OK', 'Error') | Out-Null
    }
}

function Start-Live {
    if (-not (Test-Path -LiteralPath $LivePs1)) {
        [System.Windows.Forms.MessageBox]::Show("Нет Live:`n$LivePs1", 'Grok Studio', 'OK', 'Error') | Out-Null
        return
    }
    $proj = $txtPath.Text.Trim()
    if (-not $proj) { $proj = $Config.last_project }
    $a = @('-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $LivePs1,
           '-ProjectPath', $proj, '-GrokExe', $GrokExe, '-GrokHome', $GrokHome)
    if ($chkYolo.Checked) { $a += '-AlwaysApprove' }
    if ($txtModel.Text.Trim()) { $a += @('-Model', $txtModel.Text.Trim()) }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $psi.Arguments = (($a | ForEach-Object {
        if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ }
    }) -join ' ')
    $psi.UseShellExecute = $true
    [void][System.Diagnostics.Process]::Start($psi)
    Set-Status 'Live Assist opened (отдельная сессия)' $C.Accent
}

function Toggle-Favorite {
    $path = $txtPath.Text.Trim()
    if (-not $path) { return }
    $key = Normalize-PathKey $path
    $list = [System.Collections.Generic.List[string]]::new()
    foreach ($f in @($Config.favorites)) {
        if ($f) { $list.Add([string]$f) }
    }
    $idx = -1
    for ($i = 0; $i -lt $list.Count; $i++) {
        if ((Normalize-PathKey $list[$i]) -eq $key) { $idx = $i; break }
    }
    if ($idx -ge 0) {
        $list.RemoveAt($idx)
        Set-Status 'Removed from favorites'
    } else {
        $list.Insert(0, $path)
        Set-Status 'Added to favorites' $C.Ok
    }
    $Config.favorites = @($list)
    Save-Config
    Update-ProjectList
}

# ── Events ─────────────────────────────────────────────────────────────────
$btnBrowse.Add_Click({
    $start = Resolve-ProjectPath $txtPath.Text
    if (-not $start -or -not (Test-Path -LiteralPath $start)) { $start = $env:USERPROFILE }
    $picked = Show-FolderPicker $start
    if ($picked) { Select-ProjectFolder $picked }
})

$btnOpen.Add_Click({ Start-Grok })
$btnNew.Add_Click({ New-EmptyProject })
$btnStop.Add_Click({ Stop-Grok })
$btnLive.Add_Click({ Start-Live })
$btnShot.Add_Click({
    try {
        $p = Capture-Screen
        Set-Status "Screenshot: $p" $C.Ok
    } catch {
        Set-Status "Shot error: $($_.Exception.Message)" $C.Bad
    }
})
$btnFav.Add_Click({ Toggle-Favorite })
$btnFolder.Add_Click({
    $p = $txtPath.Text.Trim()
    if ($p -and (Test-Path -LiteralPath $p)) { Start-Process explorer.exe $p }
})
$btnRefresh.Add_Click({
    Update-ProjectList
    Update-SessionList $txtPath.Text.Trim()
    Set-Status 'Refreshed'
})

$lvProj.Add_SelectedIndexChanged({
    if ($lvProj.SelectedItems.Count -gt 0) {
        $p = [string]$lvProj.SelectedItems[0].Tag.Path
        $txtPath.Text = $p
        Remember-Project $p
        Update-SessionList $p
    }
})
$lvProj.Add_DoubleClick({
    if ($lvProj.SelectedItems.Count) {
        Select-ProjectFolder ([string]$lvProj.SelectedItems[0].Tag.Path)
        Start-Grok
    }
})
$lvSess.Add_DoubleClick({
    if ($lvSess.SelectedItems.Count) {
        Start-Grok -ResumeId ([string]$lvSess.SelectedItems[0].Tag.Id)
    }
})
function Apply-DroppedPath($e) {
    try {
        if (-not $e.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) { return }
        $files = [string[]]$e.Data.GetData([System.Windows.Forms.DataFormats]::FileDrop)
        if (-not $files -or -not $files[0]) { return }
        $p = $files[0]
        if (Test-Path -LiteralPath $p -PathType Leaf) { $p = Split-Path -Parent $p }
        if (Test-Path -LiteralPath $p -PathType Container) { Select-ProjectFolder $p }
    } catch {}
}
$onDragEnter = {
    param($s, $e)
    if ($e.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) {
        $e.Effect = [System.Windows.Forms.DragDropEffects]::Copy
    }
}
$onDragDrop = {
    param($s, $e)
    Apply-DroppedPath $e
}
foreach ($ctl in @($form, $txtPath, $lvProj, $lvSess, $pnlStage, $lblEmpty, $split.Panel2)) {
    try {
        $ctl.AllowDrop = $true
        $ctl.Add_DragEnter($onDragEnter)
        $ctl.Add_DragDrop($onDragDrop)
    } catch {}
}
$txtSearch.Add_TextChanged({ Update-ProjectList })
$txtPath.Add_KeyDown({
    param($s, $e)
    if ($e.KeyCode -eq 'Return') {
        $e.SuppressKeyPress = $true
        $p = Resolve-ProjectPath $txtPath.Text
        if ($p -and (Test-Path -LiteralPath $p)) { Select-ProjectFolder $p }
        Start-Grok
    }
})
$txtPath.Add_Leave({
    $p = Resolve-ProjectPath $txtPath.Text
    if ($p -and (Test-Path -LiteralPath $p)) {
        $txtPath.Text = $p
        Update-SessionList $p
    }
})

$pnlStage.Add_Resize({ Fit-Embed })
$split.Add_SplitterMoved({
    try { $Config.splitter_left = [int]$split.SplitterDistance } catch {}
    Fit-Embed -Force
    Fit-ListColumns
})
$splitL.Add_SplitterMoved({ Fit-ListColumns })
$lvProj.Add_Resize({ Fit-ListColumns })
$lvSess.Add_Resize({ Fit-ListColumns })

# Click on empty stage chrome → give keys back to Grok (conhost often loses focus)
$pnlStage.Add_MouseDown({
    param($s, $e)
    if ($script:Embedded) { Focus-Embed }
})
$lblEmpty.Add_MouseDown({
    param($s, $e)
    if ($script:Embedded) { Focus-Embed }
})
$form.Add_Activated({
    # Returning to Studio: re-focus embed so typing works again
    if ($script:Embedded) {
        $since = ([datetime]::UtcNow - $script:LastFocusNudge).TotalMilliseconds
        if ($since -gt 400) { Focus-Embed }
    }
})

$form.Add_KeyDown({
    param($s, $e)
    # Never steal normal typing while Grok is embedded — only global hotkeys.
    if ($e.KeyCode -eq 'F5') {
        $e.SuppressKeyPress = $true
        Update-ProjectList
        Update-SessionList $txtPath.Text.Trim()
        return
    }
    if ($e.KeyCode -eq 'F8') {
        $e.SuppressKeyPress = $true
        try { Set-Status "Screenshot: $(Capture-Screen)" $C.Ok } catch {}
        return
    }
    if ($e.KeyCode -eq 'F10') {
        $e.SuppressKeyPress = $true
        Start-Live
        return
    }
    # Ctrl+Click-like: Ctrl+L focuses embedded Grok
    if ($e.Control -and $e.KeyCode -eq 'L') {
        $e.SuppressKeyPress = $true
        Focus-Embed
        Set-Status 'Focus → Grok' $C.Accent
        return
    }
    # Escape / Enter only when focus is on Studio chrome, not while typing in Grok
    $inField = $txtSearch.Focused -or $txtPath.Focused -or $txtModel.Focused
    if ($script:Embedded -and -not $inField) {
        # If a Studio control has focus, allow Enter to launch; if nothing has focus, prefer embed
        $studioHasFocus = $form.ContainsFocus -and $form.ActiveControl -ne $null
        if (-not $studioHasFocus) {
            # Keys should go to Grok; don't intercept
            return
        }
    }
    if ($e.KeyCode -eq 'Escape' -and $btnStop.Enabled -and -not $inField) {
        $e.SuppressKeyPress = $true
        Stop-Grok
        return
    }
    if ($e.KeyCode -eq 'Return' -and -not $inField -and -not $script:Embedded) {
        $e.SuppressKeyPress = $true
        Start-Grok
    }
})

$timerWatch = New-Object System.Windows.Forms.Timer
$timerWatch.Interval = 1500
$timerWatch.Add_Tick({
    if ($script:IsClosing -or $form.IsDisposed) { return }
    try {
        if ($null -eq $script:GrokProcess) { return }
        $exited = $false
        try { $exited = [bool]$script:GrokProcess.HasExited } catch { $exited = $true }
        if ($exited) {
            $code = 0
            try { $code = [int]$script:GrokProcess.ExitCode } catch {}
            $script:GrokProcess = $null
            $script:GrokHwnd = [IntPtr]::Zero
            $script:Embedded = $false
            $script:EmbedSize = $null
            $btnStop.Enabled = $false
            $lblEmpty.Enabled = $true
            $lblEmpty.Visible = $true
            Set-Status "Grok closed  ·  code $code"
            return
        }
        # Never MoveWindow every tick — only if size changed or HWND died
        if ($script:Embedded) {
            if (-not (Test-EmbedAlive)) {
                try {
                    $pid = 0
                    try { $pid = [int]$script:GrokProcess.Id } catch {}
                    if ($pid -gt 0) {
                        $nh = [GrokStudioNativeV3]::FindProcessWindow($pid)
                        if ($nh -ne [IntPtr]::Zero) {
                            $script:GrokHwnd = $nh
                            $script:EmbedSize = $null
                            [GrokStudioNativeV3]::MakeChild($nh, $pnlStage.Handle)
                            Fit-Embed -Force
                            Focus-Embed
                            Set-Status "Re-attached embed  ·  pid $pid" $C.Accent
                            return
                        }
                    }
                } catch {}
                $script:Embedded = $false
                $script:GrokHwnd = [IntPtr]::Zero
                $script:EmbedSize = $null
                $lblEmpty.Enabled = $true
                $lblEmpty.Visible = $true
                Set-Status 'Embed lost window (Grok still running external?)' $C.Muted
                return
            }
            Fit-Embed
        }
    } catch {}
})

$form.Add_Load({
    try { [GrokStudioNativeV3]::DarkTitle($form.Handle) } catch {}
    try {
        if ($Config.splitter_left -gt 200 -and $Config.splitter_left -lt 560) {
            $split.SplitterDistance = [int]$Config.splitter_left
        } else {
            $split.SplitterDistance = 340
        }
        $splitL.SplitterDistance = [int]($splitL.Height * 0.55)
    } catch {}
    try {
        if ($Config.window_bounds) {
            $b = $Config.window_bounds
            if ($null -ne $b.X) {
                $form.StartPosition = 'Manual'
                $form.Bounds = New-Object System.Drawing.Rectangle([int]$b.X, [int]$b.Y, [int]$b.Width, [int]$b.Height)
            }
        }
    } catch {}
    $lblHint.Left = [Math]::Max(400, $pnlBot.ClientSize.Width - $lblHint.PreferredWidth - 16)
    $lblHint.Top = 12
    Update-ProjectList
    Update-SessionList $txtPath.Text.Trim()
    Fit-ListColumns
    $ver = 'offline'
    if (Test-Path -LiteralPath $GrokExe) {
        try {
            $o = & $GrokExe --version 2>&1 | Out-String
            if ($o -match '([\d.]+)') { $ver = $Matches[1] } else { $ver = 'ok' }
        } catch { $ver = '?' }
    }
    Set-Status "Ready  ·  CLI $ver  ·  v$script:StudioVersion"
    $timerWatch.Start()
})

$form.Add_Resize({
    $lblHint.Left = [Math]::Max(400, $pnlBot.ClientSize.Width - $lblHint.PreferredWidth - 16)
    $txtPath.Width = [Math]::Max(200, $btnBrowse.Left - 24)
})

$form.Add_FormClosing({
    $script:IsClosing = $true
    try { $timerWatch.Stop() } catch {}
    Sync-ConfigFromUi
    try {
        if ($form.WindowState -eq 'Normal') {
            $Config.window_bounds = [pscustomobject]@{
                X = $form.Left; Y = $form.Top; Width = $form.Width; Height = $form.Height
            }
        }
    } catch {}
    Save-Config
    try {
        if ($script:GrokProcess -and -not $script:GrokProcess.HasExited) {
            $script:GrokProcess.Kill()
        }
    } catch {}
})

[void]$form.ShowDialog()
