# Uninstall.ps1 - removes everything Install.ps1 set up on this machine.
# The CLInt folder itself is yours to delete afterwards (or keep -
# re-running Install.bat brings everything back).

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot                  # app\
$root = Split-Path $here -Parent       # the CLInt folder

Write-Host ""
Write-Host "  CLInt uninstall" -ForegroundColor Magenta
Write-Host "  Removing the pieces installed from: $root"
Write-Host ""

# Arrow-key chooser, same helper as Install.ps1: up/down moves, Enter picks.
function Read-Choice([string]$Prompt, [string[]]$Options, [int]$Default = 0) {
    Write-Host "  $Prompt " -ForegroundColor Cyan -NoNewline
    Write-Host "(up/down + Enter)" -ForegroundColor DarkGray
    $Options | ForEach-Object { Write-Host "" }
    $top = [Console]::CursorTop - $Options.Count
    $sel = $Default
    while ($true) {
        for ($i = 0; $i -lt $Options.Count; $i++) {
            [Console]::SetCursorPosition(0, ($top + $i))
            if ($i -eq $sel) { Write-Host "    > $($Options[$i])" -ForegroundColor Magenta -NoNewline }
            else             { Write-Host "      $($Options[$i])" -ForegroundColor DarkGray -NoNewline }
        }
        switch (([Console]::ReadKey($true)).Key) {
            'UpArrow'   { $sel = ($sel - 1 + $Options.Count) % $Options.Count }
            'DownArrow' { $sel = ($sel + 1) % $Options.Count }
            'Enter'     { [Console]::SetCursorPosition(0, ($top + $Options.Count)); return $sel }
        }
    }
}
function Read-YesNo([string]$Prompt, [bool]$DefaultYes = $true) {
    return (Read-Choice $Prompt @('Yes', 'No') $(if ($DefaultYes) { 0 } else { 1 })) -eq 0
}

if (-not (Read-YesNo 'Uninstall CLInt from this machine?')) {
    Write-Host ""
    Write-Host "  Nothing touched." -ForegroundColor Green
    Read-Host "  Press Enter to close"
    exit 0
}
Write-Host ""

# --- 1. Stop anything running ------------------------------------------
# CLInt itself (a powershell running this folder's CLInt.ps1/Launch.ps1,
# or its video player)
# and the global hotkey script. Matched by command line, not window title,
# so a hidden or minimized instance is caught too; killing the powershell
# closes its conhost window with it.
$rootRx = [regex]::Escape($root)
foreach ($p in @(Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" |
        Where-Object { $_.CommandLine -match $rootRx -and $_.CommandLine -match '(CLInt|Launch|Player)\.ps1' })) {
    try { Stop-Process -Id $p.ProcessId -Force -Confirm:$false } catch {}
    Write-Host "  Stopped running CLInt (PID $($p.ProcessId))" -ForegroundColor Green
}
# The hotkey script gets asked to quit before it gets killed: Stop-Process
# cannot touch a copy that was started elevated, and that copy would then
# keep the key working long after the uninstall said it was gone.
. (Join-Path $here 'Hotkey.ps1')
if (Test-HotkeyRunning) {
    if (Stop-HotkeyScript $root) {
        Write-Host "  Stopped the hotkey script" -ForegroundColor Green
    } else {
        Write-Host "  The hotkey script would not stop (started as administrator?)." -ForegroundColor Yellow
        Write-Host "  It goes away at your next sign-in; end AutoHotkey in Task Manager" -ForegroundColor Yellow
        Write-Host "  to be rid of it now." -ForegroundColor Yellow
    }
}

# --- 2. Shortcuts, startup entry and the staged icon -------------------
# GetFolderPath returns an EMPTY string when a shell folder points
# somewhere that no longer exists, and Join-Path throws on it - which
# under ErrorActionPreference 'Stop' would end this uninstall halfway
# through. Resolve Startup by hand for the same reason Install.ps1 does.
$startupDir = [Environment]::GetFolderPath('Startup')
if (-not $startupDir) { $startupDir = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Startup' }
$desktopDir = [Environment]::GetFolderPath('Desktop')
if (-not $desktopDir) { $desktopDir = Join-Path $env:USERPROFILE 'Desktop' }

$pieces = @(
    @{ Path = Join-Path $desktopDir 'CLInt.lnk';    What = 'Desktop shortcut' }
    @{ Path = Join-Path $startupDir 'CLIntKey.lnk'; What = 'Startup hotkey shortcut (pre-v0.2.18)' }
    @{ Path = Join-Path $env:LOCALAPPDATA 'CLInt';  What = 'Staged icon folder' }
)
foreach ($piece in $pieces) {
    if (Test-Path $piece.Path) {
        Remove-Item $piece.Path -Recurse -Force -Confirm:$false
        Write-Host "  Removed: $($piece.What)" -ForegroundColor Green
    }
}
$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
if ((Get-ItemProperty $runKey -Name 'CLIntKey' -ErrorAction SilentlyContinue)) {
    Remove-ItemProperty $runKey -Name 'CLIntKey' -Force
    Write-Host "  Removed: Startup hotkey entry" -ForegroundColor Green
}
if ((Get-ItemProperty $runKey -Name 'CLInt' -ErrorAction SilentlyContinue)) {
    Remove-ItemProperty $runKey -Name 'CLInt' -Force
    Write-Host "  Removed: launch-at-startup entry" -ForegroundColor Green
}

# --- 3. Motion Assistant's own config ------------------------------------
# CLInt borrows settings in Motion Assistant's profiles: the video profile,
# gyro and wattage while a film or game is up (still out if it was stopped
# just now, or crashed), and a gyro trigger slot for as long as any game uses
# one. Each has a note in data\ of what was there before, and that note is
# the only thing that knows how to undo it - so they are spent here rather
# than deleted with the rest of data\. The trigger goes last: it was borrowed
# first, so its note holds the oldest values.
$dataDir = Join-Path $root 'data'
$gaveBack = $false
$video = Join-Path $dataDir 'ma-video-restore.txt'
if (Test-Path $video) {
    try {
        $bits = ((Get-Content $video -Raw) -split "`r?`n")[0] -split "`t"
        if ($bits.Count -ge 2 -and $bits[0] -and (Test-Path -LiteralPath $bits[1])) {
            Copy-Item -LiteralPath $bits[1] -Destination $bits[0] -Force
            Remove-Item -LiteralPath $bits[1] -Force -Confirm:$false -ErrorAction SilentlyContinue
            $gaveBack = $true
        }
        Remove-Item $video -Force -Confirm:$false -ErrorAction SilentlyContinue
    } catch {}
}
foreach ($note in @(
        @{ File = 'gyro-restore.txt'; Keys = @('AutoSimulate', 'simulateType', 'customButton5', 'customButton6') }
        @{ File = 'tdp-restore.txt';  Keys = @('ACTDP', 'DCTDP', 'AutoSetTDP') }
        @{ File = 'gyro-armer.txt';   Keys = @('customButton5', 'customButton6') })) {
    $file = Join-Path $dataDir $note.File
    if (-not (Test-Path $file)) { continue }
    try {
        if (-not ('CLIntUnIni.Api' -as [type])) {
            Add-Type -Namespace CLIntUnIni -Name Api -MemberDefinition @'
[DllImport("kernel32.dll", CharSet = CharSet.Ansi, SetLastError = true)]
public static extern bool WritePrivateProfileString(string section, string key, string val, string path);
'@
        }
        # path <TAB> one value per key; an older note may name fewer keys
        $bits = ((Get-Content $file -Raw) -split "`r?`n")[0] -split "`t"
        if ($bits[0] -and (Test-Path -LiteralPath $bits[0])) {
            for ($i = 0; $i -lt $note.Keys.Count -and $i + 1 -lt $bits.Count; $i++) {
                $v = $bits[$i + 1].Trim()
                if (-not $v) { $v = [NullString]::Value }   # was absent: remove the line
                [CLIntUnIni.Api]::WritePrivateProfileString('', $note.Keys[$i], $v, $bits[0]) | Out-Null
            }
            $gaveBack = $true
        }
        Remove-Item $file -Force -Confirm:$false -ErrorAction SilentlyContinue
    } catch {}
}
if ($gaveBack) { Write-Host "  Restored: Motion Assistant's own settings" -ForegroundColor Green }

# The CLIntMARestart scheduled task (registered so CLInt can restart Motion
# Assistant when a newly chosen gyro button needs it). It was registered
# elevated, so removing it may need the same - try quietly first, then once
# via a UAC prompt, and say how to finish the job by hand if both refuse.
if (Get-ScheduledTask -TaskName 'CLIntMARestart' -ErrorAction SilentlyContinue) {
    try { Unregister-ScheduledTask -TaskName 'CLIntMARestart' -Confirm:$false -ErrorAction Stop } catch {
        try {
            Start-Process powershell -Verb RunAs -Wait -ArgumentList `
                "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $here 'MaRestartTask.ps1')`" -Remove"
        } catch {}
    }
    if (Get-ScheduledTask -TaskName 'CLIntMARestart' -ErrorAction SilentlyContinue) {
        Write-Host "  The CLIntMARestart scheduled task is still registered - remove it" -ForegroundColor Yellow
        Write-Host "  from an elevated prompt with:" -ForegroundColor Yellow
        Write-Host "      schtasks /delete /tn CLIntMARestart /f" -ForegroundColor Yellow
    } else {
        Write-Host "  Removed: Motion Assistant restart task" -ForegroundColor Green
    }
}

# --- 4. Personal data (optional) ---------------------------------------
# Settings, histories, per-game TDP, the hotkey binding, error log - the
# data\ folder, plus root leftovers from the pre-v0.2.10 flat layout.
# Kept by default so a reinstall picks up right where you left off.
Write-Host ""
if (Read-YesNo 'Also delete your settings and history?' $false) {
    Remove-Item (Join-Path $root 'data') -Recurse -Force -Confirm:$false -ErrorAction SilentlyContinue
    foreach ($f in @('settings.json', 'tdp-settings.json', 'recent.json',
                     'watch-history.json', 'menu-key.txt', 'error.log',
                     'update-available.txt')) {
        Remove-Item (Join-Path $root $f) -Force -Confirm:$false -ErrorAction SilentlyContinue
    }
    Write-Host "  Settings and history deleted." -ForegroundColor Green
} else {
    Write-Host "  Kept - a reinstall will pick them straight back up." -ForegroundColor Green
}

# --- 5. Done ------------------------------------------------------------
Write-Host ""
Write-Host "  Uninstalled. You can now delete this folder if you want" -ForegroundColor Magenta
Write-Host "  CLInt gone completely." -ForegroundColor Magenta
Write-Host ""
Write-Host "  (VLC and AutoHotkey stay - other things may use them. Remove" -ForegroundColor DarkGray
Write-Host "  them in Windows' installed-apps list if you don't want them.)" -ForegroundColor DarkGray
Write-Host ""
Write-Host "     .---."   -ForegroundColor Cyan
Write-Host "    / o o \"  -ForegroundColor Cyan
Write-Host "    | \_/ |"  -ForegroundColor Cyan
Write-Host "    |/\/\/|"  -ForegroundColor Cyan
Write-Host ""
Write-Host "  CLInt says goodbye" -ForegroundColor Magenta
Write-Host ""
Read-Host "  Press Enter to close"
