#requires -Version 5.1
# One shortcut only: Desktop + Start Menu → «Grok Studio»
$ErrorActionPreference = 'Stop'

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$vbs  = Join-Path $here 'Start-GrokLauncher.vbs'
$ps1  = Join-Path $here 'GrokStudio.ps1'
if (-not (Test-Path -LiteralPath $ps1)) { $ps1 = Join-Path $here 'GrokLauncher.ps1' }
$ico  = Join-Path $env:USERPROFILE '.grok\assets\grok.ico'
$desktop = [Environment]::GetFolderPath('Desktop')
$startMenu = Join-Path ([Environment]::GetFolderPath('StartMenu')) 'Programs'
$lnkDesktop = Join-Path $desktop 'Grok Studio.lnk'
$lnkStart   = Join-Path $startMenu 'Grok Studio.lnk'

# Remove legacy duplicates
$legacy = @(
    (Join-Path $desktop 'Grok Projects.lnk'),
    (Join-Path $startMenu 'Grok Projects.lnk')
)
foreach ($old in $legacy) {
    if (Test-Path -LiteralPath $old) {
        Remove-Item -LiteralPath $old -Force
        Write-Host "Removed: $old" -ForegroundColor Yellow
    }
}

if (-not (Test-Path -LiteralPath $ps1)) {
    Write-Error "GrokStudio.ps1 / GrokLauncher.ps1 not found in $here"
}
if (-not (Test-Path -LiteralPath $vbs)) {
    Write-Error "Start-GrokLauncher.vbs not found in $here"
}

function New-GrokShortcut([string]$lnkPath, [string]$description) {
    $dir = Split-Path -Parent $lnkPath
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $wsh = New-Object -ComObject WScript.Shell
    $lnk = $wsh.CreateShortcut($lnkPath)
    $lnk.TargetPath = 'wscript.exe'
    $lnk.Arguments = "`"$vbs`""
    $lnk.WorkingDirectory = $here
    $lnk.Description = $description
    if (Test-Path -LiteralPath $ico) {
        $lnk.IconLocation = "$ico,0"
    }
    $lnk.Save()
    Write-Host "OK: $lnkPath" -ForegroundColor Green
}

New-GrokShortcut $lnkDesktop 'Grok Studio — проекты, сессии, Grok в центре'
New-GrokShortcut $lnkStart 'Grok Studio — проекты, сессии, Grok в центре'

Write-Host ''
Write-Host 'Один ярлык: Desktop + Пуск → «Grok Studio»' -ForegroundColor Green