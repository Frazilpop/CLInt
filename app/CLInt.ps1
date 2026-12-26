# CLInt.ps1 - fast, gamepad-driven launcher for games and videos.
# Tabs are fully user-configurable (SETTINGS tab): any mix of Steam
# library tabs, shortcut-folder tabs, and file-browser tabs.
#
# Usage:  CLInt.ps1          (interactive menu: arrows/D-pad to move, Enter/A to launch)
#         CLInt.ps1 -List    (just print the Steam games, no menu)

param([switch]$List)

$ErrorActionPreference = 'Stop'

# Single instance: whichever way a second copy gets started (desktop
# shortcut, hotkey via CLIntKey.ahk, direct run), it defers to the
# running one - focus it, or minimize it if it's frontmost - and exits.
if (-not $List) {
    $script:instanceMutex = New-Object System.Threading.Mutex($false, 'Local\CLIntMenu')
    try { $owned = $script:instanceMutex.WaitOne(0) } catch { $owned = $true }   # abandoned mutex = ours now
    if (-not $owned) {
        Add-Type -Namespace Win32 -Name Native -MemberDefinition @'
[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
'@
        # Find the running menu by OWNER, not window title - other consoles
        # sitting in a folder named CLInt carry the identical title (see
        # Launch.ps1). The menu is the powershell running CLInt.ps1.
        $hwnd = [IntPtr]::Zero
        try {
            foreach ($p in Get-CimInstance Win32_Process -Filter "Name='powershell.exe'") {
                if ($p.ProcessId -ne $PID -and $p.CommandLine -like '*CLInt.ps1*') {
                    $wnd = (Get-Process -Id $p.ProcessId -ErrorAction SilentlyContinue).MainWindowHandle
                    if ([int64]$wnd -ne 0) { $hwnd = $wnd; break }
                }
            }
        } catch {}
        if ($hwnd -ne [IntPtr]::Zero) {
            # Minimized wins over "foreground" - see Launch.ps1.
            if ([Win32.Native]::IsIconic($hwnd)) {
                [Win32.Native]::ShowWindow($hwnd, 9) | Out-Null                  # SW_RESTORE
                [Win32.Native]::SetForegroundWindow($hwnd) | Out-Null
            } elseif ([Win32.Native]::GetForegroundWindow() -eq $hwnd) {
                [Win32.Native]::ShowWindow($hwnd, 6) | Out-Null                  # SW_MINIMIZE
            } else {
                [Win32.Native]::SetForegroundWindow($hwnd) | Out-Null
            }
        }
        exit 0
    }
}

$Host.UI.RawUI.WindowTitle = 'CLInt'   # matched by claude-gamepad.ahk, and the second half of the hotkey's window check (see clint.hwnd below)

# ------------------------------------------------------ Folder layout ---
# The app's code lives in app\, per-machine data in data\, and the root
# keeps only what a person runs (Install.bat, Uninstall.bat, Launch.ps1).
# A flat copy (the .claude\tests harness copies CLInt.ps1 on its own) has
# no app\ parent, so there the root is wherever this script sits.
$script:rootDir = if ((Split-Path $PSScriptRoot -Leaf) -eq 'app') { Split-Path $PSScriptRoot -Parent } else { $PSScriptRoot }
$script:dataDir = Join-Path $script:rootDir 'data'
if (-not (Test-Path $script:dataDir)) { New-Item -ItemType Directory -Force $script:dataDir | Out-Null }

# Announce our own console window, so the hotkey (CLIntKey.ahk) and the
# desktop shortcut (Launch.ps1) can find the menu with one existence check
# instead of scanning every process's command line. Both verify the title
# as well as the handle, so a stale file left by a crash resolves to
# nothing rather than to some unrelated window Windows has since recycled
# the handle for.
if (-not $List) { try {
    Set-Content (Join-Path $script:dataDir 'clint.hwnd') `
        ([int64](Get-Process -Id $PID).MainWindowHandle) -Encoding Ascii
} catch {} }   # read-only data folder must never stop the menu from starting

# One-time migration from older layouts. Only acts when leftovers exist:
# moves pre-v0.2.10 root data files into data\, sweeps stale root script
# copies (a ZIP overlay only adds files; git pull removes its own), and
# carries a pre-v0.2.18 Startup shortcut for the hotkey over to the
# registry Run entry that replaced it.
try {
    $legacyData = @(@('settings.json', 'tdp-settings.json', 'menu-key.txt', 'recent.json',
                      'watch-history.json', 'update-available.txt', 'error.log') |
        Where-Object { Test-Path (Join-Path $script:rootDir $_) })
    foreach ($f in $legacyData) {
        $old = Join-Path $script:rootDir $f
        if (Test-Path (Join-Path $script:dataDir $f)) { Remove-Item $old -Force }   # stale root copy; data\ wins
        else { Move-Item $old $script:dataDir -Force }
    }
    if ((Split-Path $PSScriptRoot -Leaf) -eq 'app') {
        # Resolve Startup the long way round: GetFolderPath returns an EMPTY
        # string whenever that shell folder points somewhere that no longer
        # exists, and the resulting Join-Path failure is what used to break
        # both this migration and the installer's hotkey setup.
        $startup = [Environment]::GetFolderPath('Startup')
        if (-not $startup) { $startup = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Startup' }
        $lnkPath = Join-Path $startup 'CLIntKey.lnk'
        if (Test-Path $lnkPath) {
            $ahkExe = (New-Object -ComObject WScript.Shell).CreateShortcut($lnkPath).TargetPath
            $ahkArg = "`"$(Join-Path $PSScriptRoot 'CLIntKey.ahk')`""
            if (Test-Path $ahkExe) {
                Set-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' `
                    -Name 'CLIntKey' -Value "`"$ahkExe`" $ahkArg"
            }
            Remove-Item $lnkPath -Force
            # Swap any instance running from the old path so two handlers
            # never race for the same key (#SingleInstance only replaces a
            # copy of the SAME script file).
            $running = @(Get-CimInstance Win32_Process |
                Where-Object { $_.Name -like 'AutoHotkey*' -and $_.CommandLine -match 'CLIntKey\.ahk' })
            foreach ($p in $running | Where-Object { $_.CommandLine -notmatch [regex]::Escape($PSScriptRoot) }) {
                try { Stop-Process -Id $p.ProcessId -Force -Confirm:$false } catch {}
            }
            if ($running.Count -and (Test-Path $ahkExe)) { Start-Process $ahkExe -ArgumentList $ahkArg }
        }
        foreach ($f in @('Install.ps1', 'Uninstall.ps1', 'Update.ps1', 'CLIntKey.ahk', 'CLInt.ico')) {
            Remove-Item (Join-Path $script:rootDir $f) -Force -ErrorAction SilentlyContinue
        }
    }
} catch {}   # a locked leftover must never stop the menu from starting

# App version: version.txt ships with the code and is bumped on every
# update, so the in-app corner display and the updater can compare.
$appVersion = try { (Get-Content (Join-Path $script:rootDir 'version.txt') -TotalCount 1).Trim() } catch { '?' }

# Global menu key (SETTINGS -> Menu key). Shared with Install.ps1 and
# Uninstall.ps1 so all three talk to CLIntKey.ahk the same way. A flat copy
# of CLInt.ps1 has no app\ folder to load it from - the menu still runs, the
# one row that needs it says so.
$script:hotkeyReady = $false
try {
    $hk = Join-Path $PSScriptRoot 'Hotkey.ps1'
    if (Test-Path $hk) { . $hk; $script:hotkeyReady = $true }
} catch {}

# The hotkey script now watches its own file and reloads itself when an
# update swaps it (see CLIntKey.ahk) - but the copy running on a machine
# that has just updated is, by definition, from before that existed. So
# the first CLInt start after an update still cycles a running script by
# hand, once. The v1.2.5 version of this went through a liveness
# handshake and swallowed every failure, then stamped over the evidence -
# which on at least one machine left the old script holding the key with
# nothing anywhere saying why. Hence the two rules here: any AutoHotkey
# presence at all is reason to cycle (Stop has its own cheap exits when
# every copy belongs to someone else), and a failed cycle is SAID (the
# notice) and NOT stamped, so the next start tries again instead of
# pretending it worked.
$script:hotkeyUpdateNotice = $null
try {
    $hkStamp = Join-Path $script:dataDir 'hotkey-version.txt'
    $stamped = ''
    try { $stamped = ([string](Get-Content $hkStamp -TotalCount 1 -ErrorAction SilentlyContinue)).Trim() } catch {}
    if ($script:hotkeyReady -and $appVersion -ne '?' -and $stamped -ne $appVersion) {
        $cycled = $true
        # Evidence gate: the key file or the status handshake existing is
        # what says CLInt's hotkey was ever set up here. Without it, the
        # AutoHotkey seen running is someone else's (a keyboard remapper,
        # whatever) and there is nothing of ours to cycle - or to nag
        # about failing to.
        $ours = (Get-MenuKeyName $script:rootDir) -or (Test-Path (Get-HotkeyPaths $script:rootDir).Status)
        if ($ours -and (Test-AnyAhkProcess)) {
            if (Stop-HotkeyScript $script:rootDir) {
                if ((Get-MenuKeyName $script:rootDir) -ne 'off') {
                    $err = Start-HotkeyScript $script:rootDir
                    if ($err) {
                        $cycled = $false
                        $script:hotkeyUpdateNotice = "The menu key script did not restart after the update. $err"
                    }
                }
            } else {
                $cycled = $false
                $script:hotkeyUpdateNotice = 'An older menu key script is still running and CLInt could not replace it. Sign out and back in to finish the update.'
            }
        }
        if ($cycled) { Set-Content $hkStamp $appVersion -Encoding Ascii }
    }
} catch {}

# ------------------------------------------------------------- Steam ---
function Get-SteamPath {
    $p = (Get-ItemProperty "HKCU:\Software\Valve\Steam" -ErrorAction SilentlyContinue).SteamPath
    if (-not $p) { $p = (Get-ItemProperty "HKLM:\SOFTWARE\WOW6432Node\Valve\Steam" -ErrorAction SilentlyContinue).InstallPath }
    if (-not $p) { throw "Steam installation not found in the registry." }
    return $p -replace '/', '\'
}

function Start-SteamGame($launchId) {
    # Firing steam://rungameid/ while Steam is closed boots the full Steam
    # client UI on top of the menu. Cold-start steam.exe ourselves with
    # -silent (tray only) and hand it the same URL; the launch is queued
    # until the client is ready. With Steam already up, the plain URL is
    # the fastest path and changes nothing.
    if (Get-Process steam -ErrorAction SilentlyContinue) {
        Start-Process "steam://rungameid/$launchId"
    } else {
        try {
            Start-Process (Join-Path (Get-SteamPath) 'steam.exe') `
                -ArgumentList '-silent', "steam://rungameid/$launchId"
        } catch {
            Start-Process "steam://rungameid/$launchId"   # no registry path: old behaviour
        }
    }
}

# Every library root Steam knows about - the install itself plus whatever
# libraryfolders.vdf lists. Falls back to the install when that file is
# missing or lists nothing, so a library is never scanned as empty.
function Get-SteamLibraryPaths {
    $steam = Get-SteamPath
    $vdfPath = Join-Path $steam 'steamapps\libraryfolders.vdf'
    if (Test-Path $vdfPath) {
        $vdf = Get-Content $vdfPath -Raw
        $libs = @([regex]::Matches($vdf, '"path"\s+"([^"]+)"') |
            ForEach-Object { $_.Groups[1].Value -replace '\\\\', '\' } |
            Select-Object -Unique)
        if ($libs.Count -gt 0) { return $libs }
    }
    return @($steam)
}

# Where Steam records that an app is installed. Watching this file vanish
# is how the uninstall menu knows the user went through with it.
function Get-AppManifestPath([string]$appid) {
    try {
        foreach ($lib in (Get-SteamLibraryPaths)) {
            $p = Join-Path $lib "steamapps\appmanifest_$appid.acf"
            if (Test-Path $p) { return $p }
        }
    } catch {}
    return $null
}

function Get-InstalledGames {
    $games = foreach ($lib in (Get-SteamLibraryPaths)) {
        foreach ($m in (Get-ChildItem -LiteralPath (Join-Path $lib 'steamapps') -Filter 'appmanifest_*.acf' -ErrorAction SilentlyContinue)) {
            $c = Get-Content $m.FullName -Raw
            $name  = [regex]::Match($c, '"name"\s+"([^"]+)"').Groups[1].Value
            $appid = [regex]::Match($c, '"appid"\s+"(\d+)"').Groups[1].Value
            $installdir = [regex]::Match($c, '"installdir"\s+"([^"]+)"').Groups[1].Value
            if ($name -and $appid -and $name -notmatch 'Redistributables|Steamworks Common') {
                $dir = if ($installdir) { Join-Path $lib "steamapps\common\$installdir" } else { $null }
                # Steam = a real store app, so it has playtime on record.
                # Non-Steam shortcuts below are marked $false: Steam counts
                # no time for those, and CLInt no longer counts its own.
                [pscustomobject]@{ Name = $name; AppId = $appid; LaunchId = $appid; Exe = $null; Dir = $dir; Steam = $true }
            }
        }
    }
    return @($games | Sort-Object Name)
}

# Steam keeps a userdata folder for every account that has ever signed in
# on this machine, plus non-numeric stubs ('anonymous', 'ac', '0'). Reading
# config out of all of them is how long-deleted non-Steam shortcuts come
# back from the dead - and multiply, once per stale folder. Resolve the one
# live account instead: the running client's ActiveUser, else the most
# recently logged-in account in loginusers.vdf.
$script:steamUserDir = $null
function Get-SteamUserDir {
    if ($null -ne $script:steamUserDir) { return $script:steamUserDir }
    $script:steamUserDir = ''
    $steam = Get-SteamPath
    $ids = @()
    # 0 while the client is closed, so it's a hint and not the whole answer.
    $active = (Get-ItemProperty "HKCU:\Software\Valve\Steam\ActiveProcess" -ErrorAction SilentlyContinue).ActiveUser
    if ($active) { $ids += [string]$active }
    $login = Join-Path $steam 'config\loginusers.vdf'
    if (Test-Path $login) {
        $raw = Get-Content $login -Raw
        $ids += [regex]::Matches($raw, '(?s)"(7656\d{13})"\s*\{(.*?)\}') |
            ForEach-Object {
                $ts = [regex]::Match($_.Groups[2].Value, '"Timestamp"\s+"(\d+)"').Groups[1].Value
                [pscustomobject]@{
                    # The folder is named after the 32-bit account id, which is
                    # the SteamID64 minus the base of the individual-account range.
                    Id = [string]([uint64]$_.Groups[1].Value - 76561197960265728)
                    Ts = if ($ts) { [int64]$ts } else { 0 }
                }
            } | Sort-Object Ts -Descending | ForEach-Object { $_.Id }
    }
    foreach ($id in $ids) {
        $d = Join-Path $steam "userdata\$id"
        if (Test-Path $d) { $script:steamUserDir = $d; break }
    }
    return $script:steamUserDir
}

function Get-NonSteamGames {
    # Non-Steam shortcuts live in a binary VDF: userdata\<account>\config\shortcuts.vdf.
    # steam://rungameid/ needs the 64-bit shortcut id: (appid << 32) | 0x02000000.
    $dir = Get-SteamUserDir
    if (-not $dir) { return @() }
    $vdf = Join-Path $dir 'config\shortcuts.vdf'
    if (-not (Test-Path $vdf)) { return @() }
    $raw = [System.Text.Encoding]::GetEncoding(28591).GetString([System.IO.File]::ReadAllBytes($vdf))
    $seen = @{}
    $found = foreach ($entry in ($raw -split "\x08\x08")) {
        $name = [regex]::Match($entry, "(?i)\x01appname\x00([^\x00]*)\x00").Groups[1].Value
        $idm  = [regex]::Match($entry, "(?is)\x02appid\x00(.{4})")
        if (-not $name -or -not $idm.Success) { continue }   # pre-2019 entries have no appid field
        $idBytes = [byte[]]($idm.Groups[1].Value.ToCharArray() | ForEach-Object { [byte]$_ })
        $appid = [BitConverter]::ToUInt32($idBytes, 0)
        # Entries written before Steam stored a real appid keep a zero one and
        # the client derives the id at runtime; rungameid can't launch those,
        # so they would only ever be dead rows in the list.
        if ($appid -eq 0 -or $seen.ContainsKey($appid)) { continue }
        $seen[$appid] = $true
        $exe = [regex]::Match($entry, "(?i)\x01exe\x00([^\x00]*)\x00").Groups[1].Value -replace '"', ''
        [pscustomobject]@{
            Name     = $name
            AppId    = $appid
            LaunchId = ([uint64]$appid -shl 32) -bor 0x02000000
            Exe      = $exe
            Dir      = $null
            Steam    = $false
        }
    }
    return @($found | Sort-Object Name)
}

# Steam collections (the library's groupings) live in per-account
# cloudstorage JSON: entries keyed "user-collections.<id>" whose value is
# itself stringified JSON with id, name, and the member appids in 'added'.
# Deleted collections are flagged; dynamic (filter-based) ones can't be
# evaluated offline and are skipped.
$script:steamCols = $null
function Get-SteamCollections {
    if ($null -ne $script:steamCols) { return $script:steamCols }
    $cols = @{}
    try {
        $dir = Get-SteamUserDir   # live account only - stale ones list collections that no longer exist
        foreach ($f in (Get-ChildItem -LiteralPath (Join-Path $dir 'config\cloudstorage') -Filter 'cloud-storage-namespace-*.json' -ErrorAction SilentlyContinue)) {
            try {
                foreach ($e in (Get-Content $f.FullName -Raw | ConvertFrom-Json)) {
                    $key = if ($e -is [array]) { [string]$e[0] } else { [string]$e.key }
                    if ($key -notlike 'user-collections.*') { continue }
                    $rec = if ($e -is [array]) { $e[1] } else { $e }
                    if ($rec.is_deleted -or -not $rec.value) { continue }
                    $v = $rec.value | ConvertFrom-Json
                    if (-not $v.name -or $null -ne $v.filterSpec) { continue }
                    $cols[[string]$v.id] = [pscustomobject]@{
                        Id    = [string]$v.id
                        Name  = [string]$v.name
                        Added = @(@($v.added) | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_ })
                    }
                }
            } catch {}
        }
    } catch {}
    $script:steamCols = @($cols.Values | Sort-Object Name)
    return $script:steamCols
}

# Steam's own playtime, from the live account's localconfig.vdf. Each app
# is a "<appid>" block under "apps" holding two counters, both in minutes:
# "playtime" is what the server knows about, "PlaytimeDisconnected" is time
# played offline that hasn't synced yet. By default the pair is totalled -
# otherwise an offline session looks like it never happened - but GAME
# OPTIONS > Include offline playtime can switch the offline counter off,
# for anyone who wants the tag to read exactly like Steam's own figure.
#
# The keys are matched case-INSENSITIVELY, like every VDF key: the client
# used to write "Playtime" and now writes "playtime", and a file can carry
# both spellings side by side. Matching capital-P only meant the lifetime
# counter was skipped and a stale "PlaytimeDisconnected" stood in for it -
# BallisticNG showed [11h] (the 696-minute offline counter) instead of its
# real 119 hours.
#
# Read in one regex pass: an appid is a numeric key followed by a brace, and
# every Playtime line after it belongs to that app until the next one starts.
# The counters only ever appear inside this section, so there is no need to
# find the section first.
#
# Steam flushes this file periodically rather than on every exit, so a
# just-finished session can take a moment to land. The cache is dropped
# after each game to pick up the new figure as soon as it is written.
#
# The same blocks carry "LastPlayed" - a unix timestamp, which is how Steam
# knows what to put at the top of its own recent list - so it is read in the
# same pass and cached alongside. That is the only record of a game played
# by starting Steam directly rather than through CLInt (see Get-RecentStamp),
# and the reason both caches are dropped together: a game that has just
# exited has a new figure for each.
$script:steamPlaytime = $null
$script:steamLastPlayed = $null
function Clear-SteamLocalConfigCache {
    $script:steamPlaytime = $null
    $script:steamLastPlayed = $null
}
function Read-SteamLocalConfig {
    $play = @{}; $last = @{}
    try {
        $dir = Get-SteamUserDir
        if ($dir) {
            $lc = Join-Path $dir 'config\localconfig.vdf'
            if (Test-Path $lc) {
                # ReadAllText, not Get-Content -Raw: this file runs to a few
                # hundred KB and the cmdlet's overhead on it is visible in the
                # first paint.
                $raw = [System.IO.File]::ReadAllText($lc)
                $cur = $null
                foreach ($m in [regex]::Matches($raw,
                        '"(\d+)"\s*\r?\n\s*\{|"(?i:Playtime(Disconnected)?)"\s+"(\d+)"|"(?i:LastPlayed)"\s+"(\d+)"')) {
                    if ($m.Groups[1].Success) { $cur = $m.Groups[1].Value }
                    elseif (-not $cur) { }
                    elseif ($m.Groups[4].Success) {
                        # Keep the largest: an appid can appear in more than
                        # one braced block, and only one of them is the play
                        # record. (Playtime accumulates instead - the pair of
                        # counters is meant to be totalled.)
                        $t = [int64]$m.Groups[4].Value
                        if ($t -gt [int64]$last[$cur]) { $last[$cur] = $t }
                    }
                    elseif ($script:offlinePlaytime -or -not $m.Groups[2].Success) {
                        $play[$cur] = [int]$play[$cur] + [int]$m.Groups[3].Value
                    }
                }
            }
        }
    } catch {}
    $script:steamPlaytime = $play
    $script:steamLastPlayed = $last
}
function Get-SteamPlaytime {
    if ($null -eq $script:steamPlaytime) { Read-SteamLocalConfig }
    return $script:steamPlaytime
}
function Get-SteamLastPlayed {
    if ($null -eq $script:steamLastPlayed) { Read-SteamLocalConfig }
    return $script:steamLastPlayed
}

# ----------------------------------------------------------- Settings ---
# settings.json holds the tab configuration: an array of
#   { "Type": "Steam" }                          - the whole Steam library
#   { "Type": "Steam", "Collection": "<name>",
#     "CollectionId": "<id>" }                   - one Steam collection only
#   { "Type": "Shortcuts", "Path": "..." }       - .lnk shortcuts in a folder
#   { "Type": "Files",     "Path": "..." }       - file browser (videos via VLC)
#   { "Type": "Local" }                          - the Local Games library, where present
# in display order; a SETTINGS tab is always appended. Optional per-tab
# fields (both settable in-app): "Name" overrides the auto-derived title,
# "Icon" picks a mascot from the catalog. A top-level "Theme" selects the
# color theme.

# Every JSON store in data\ goes through these. A write lands in a .tmp file
# and is swapped in whole, with the previous version kept as .bak: writing in
# place means a power cut can leave a file of nothing, and a settings.json
# like that used to stop CLInt opening at all.
function Save-DataFile([string]$path, [string]$text) {
    $tmp = "$path.tmp"
    $enc = New-Object System.Text.UTF8Encoding $true   # PS 5.1 needs the BOM to read it back as UTF-8
    $fs = [System.IO.File]::Create($tmp)
    try {
        foreach ($b in $enc.GetPreamble(), $enc.GetBytes($text)) { $fs.Write($b, 0, $b.Length) }
        $fs.Flush($true)   # onto the disk before the swap, not just into the cache
    } finally { $fs.Dispose() }
    if ([System.IO.File]::Exists($path)) {
        try { [System.IO.File]::Replace($tmp, $path, "$path.bak") }
        catch {   # a file system without the swap, or something holding the file
            [System.IO.File]::Copy($tmp, $path, $true)
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        }
    } else {
        # Deleted on purpose (a reset, a cleared history): its backup goes too.
        Remove-Item -LiteralPath "$path.bak" -Force -ErrorAction SilentlyContinue
        [System.IO.File]::Move($tmp, $path)
    }
}
function Remove-DataFile([string]$path) {
    Remove-Item -LiteralPath $path, "$path.bak" -Force -ErrorAction SilentlyContinue
}
# The object in the file, or $null when there is none. A damaged file is set
# aside as .damaged, logged, and answered from the backup where there is one.
$script:dataNotice = $null
function Read-DataFile([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $why = 'not a settings object'
    try {
        $o = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        if ($o -is [System.Management.Automation.PSCustomObject]) { return $o }
    } catch { $why = $_.Exception.Message }
    $o = $null
    try { $o = Get-Content -LiteralPath "$path.bak" -Raw | ConvertFrom-Json } catch {}
    if ($o -isnot [System.Management.Automation.PSCustomObject]) { $o = $null }
    $leaf = Split-Path $path -Leaf
    $did = if ($o) { 'the previous version was restored' } else { 'it was reset' }
    try {
        Move-Item -LiteralPath $path "$path.damaged" -Force
        if ($o) { Copy-Item -LiteralPath "$path.bak" $path -Force }
    } catch {}
    $script:dataNotice = "$leaf was damaged - $did."
    try {
        "$(Get-Date -Format s)  $leaf was damaged ($why) - $did`n" |
            Add-Content (Join-Path $script:dataDir 'error.log')
    } catch {}
    return $o
}

$settingsFile = Join-Path $script:dataDir 'settings.json'
$settings = @{}
$saved = Read-DataFile $settingsFile
if ($saved) { $saved.PSObject.Properties | ForEach-Object { $settings[$_.Name] = $_.Value } }
$firstRunSetup = $false
if (-not $settings.ContainsKey('Tabs')) {
    # (Key-existence check, not truthiness: an empty Tabs array is a valid
    # deliberate config - all tabs removed - and must not resurrect defaults.)
    if ($settings['LocalShortcutDir'] -or $settings['VideoRoot']) {
        # Migration from the fixed-tab era's two folder keys.
        $shortcutDir = if ($settings['LocalShortcutDir']) { $settings['LocalShortcutDir'] }
                       else { Join-Path ([Environment]::GetFolderPath('Desktop')) 'Game Shortcuts' }
        $filesDir    = if ($settings['VideoRoot']) { $settings['VideoRoot'] }
                       else { [Environment]::GetFolderPath('MyVideos') }
        $settings['Tabs'] = @(
            @{ Type = 'Steam' }
            @{ Type = 'Shortcuts'; Path = $shortcutDir }
            @{ Type = 'Files';     Path = $filesDir }
        )
    } else {
        # True first run (fresh install, or after a settings reset): seed a
        # Steam tab if Steam is on this machine, and let the in-app setup
        # offer the folder tabs once the UI is up - its gamepad pickers are
        # the right tool, not installer-console prompts.
        $script:firstRunSetup = $true
        $steamHere = $false
        try { $steamHere = [bool](Get-SteamPath) } catch {}
        $settings['Tabs'] = if ($steamHere) { ,@{ Type = 'Steam' } } else { @() }
    }
}
$settings.Remove('LocalShortcutDir'); $settings.Remove('VideoRoot')
# 'Fullscreen' is the persisted display mode: the SETTINGS toggle and the
# mode a film is left in both save it, and launch honours it. (An older
# build removed the key here because a stored 'false' skipped the font
# setup; the miniature windowed mode owns its font now, and launch goes
# THROUGH fullscreen first either way - see the startup sequence.)
# JSON round-trips tab entries as PSCustomObjects; normalize to hashtables.
$settings['Tabs'] = @($settings['Tabs'] | ForEach-Object {
    if ($_ -is [hashtable]) { $_ }
    else { $t = @{}; $_.PSObject.Properties | ForEach-Object { $t[$_.Name] = $_.Value }; $t }
})

function Save-Settings {
    Save-DataFile $settingsFile ($settings | ConvertTo-Json -Depth 5)
}

# The Steam library is only scanned when a Steam tab is configured (or for
# -List); machines without Steam just don't get Steam tabs. Whether the
# library includes non-Steam shortcuts is a SETTINGS toggle (default on).
$nonSteamEnabled = $settings['NonSteam'] -ne $false
function Get-SteamLibrary {
    $g = @(Get-InstalledGames)
    if ($script:nonSteamEnabled) { $g += @(Get-NonSteamGames) }
    return @($g | Sort-Object Name)
}
$games = @()
$needSteam = $List -or @($settings['Tabs'] | Where-Object { $_.Type -eq 'Steam' }).Count -gt 0
if ($needSteam) {
    try { $games = @(Get-SteamLibrary) } catch {}
}

# Shortcut-folder tabs: .lnk files collected in one folder, launched via
# the shortcut itself; exit is tracked by the target exe.
#
# ...but only when the target IS an exe. A .lnk in that folder can point at
# anything Explorer can open - a folder, a document, a .bat - and those get
# no process of their own to watch: a folder opens in the always-running
# explorer.exe, a PDF inside whatever reader is already up. Watching for a
# process named after the target then never succeeded, so the menu sat on
# LAUNCHING for the whole 90s start timeout, ignoring input, before finally
# giving up (v1.1.3 bug). Those are marked Track = 'Window' here and followed
# by the window they open instead - see Wait-ForOpenedWindow.
function Test-TrackableExe([string]$path) {
    if (-not $path) { return $false }
    try {
        if (Test-Path -LiteralPath $path -PathType Container) { return $false }
        return ([System.IO.Path]::GetExtension($path) -in '.exe', '.com')
    } catch { return $false }
}

function Get-ShortcutGames([string]$dir) {
    $wsh = New-Object -ComObject WScript.Shell
    @(Get-ChildItem -LiteralPath $dir -Filter '*.lnk' -ErrorAction SilentlyContinue |
        Sort-Object BaseName | ForEach-Object {
            $target = $wsh.CreateShortcut($_.FullName).TargetPath
            [pscustomobject]@{
                Name  = $_.BaseName
                AppId = "local:$($_.BaseName)"   # key for the per-game TDP store
                Path  = $_.FullName
                Exe   = $target
                Track = $(if (Test-TrackableExe $target) { 'Exe' } else { 'Window' })
                Dir   = $null
            }
        })
}

# Local tabs: another library's installed games, read (never written) from
# its own data folder. Offered only where that library is on this machine -
# without it nothing about these tabs appears.
$localRoot = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'LocalGames'
function Get-LocalConfig {
    try {
        return ([System.IO.File]::ReadAllText((Join-Path $script:localRoot 'config.json')) | ConvertFrom-Json)
    } catch { return $null }
}
# Where the list is, by the library's own rules: a synced one sits in its
# clone (older clones kept it at the top), an unsynced one beside it.
function Get-LocalListFile($cfg) {
    $cands = if ("$($cfg.list_repo)".Trim()) { @('repo\decomps.json', 'repo\list\decomps.json') } else { @('list\decomps.json') }
    foreach ($c in $cands) {
        $f = Join-Path $script:localRoot $c
        if (Test-Path -LiteralPath $f) { return $f }
    }
    return $null
}
function Test-LocalGames {
    $cfg = Get-LocalConfig
    return [bool]($cfg -and (Get-LocalListFile $cfg))
}
function Get-LocalEntries($cfg) {
    if (-not $cfg) { return @() }
    $file = Get-LocalListFile $cfg
    if (-not $file) { return @() }
    $raw = [System.IO.File]::ReadAllText($file) | ConvertFrom-Json
    if ($raw -is [array]) { return $raw } else { return $raw.decomps }
}
# An entry's own folder inside the library's, '' when there is no telling.
function Get-LocalFolder([string]$base, $e) {
    if (-not $base) { return '' }
    $own = [string]$e.folder
    if (-not $own) { $own = ([string]$e.name -replace '[<>:"/\\|?*]+', '').Trim() }
    if (-not $own) { $own = 'game' }
    return [System.IO.Path]::Combine($base, $own)
}
# Every entry whose exe is really there. The list itself runs to thousands
# of entries, nearly all of them not installed.
function Get-LocalGames {
    $cfg = Get-LocalConfig
    $entries = @(Get-LocalEntries $cfg)
    if ($entries.Count -eq 0) { return @() }
    $played = $null
    try {
        $played = ([System.IO.File]::ReadAllText((Join-Path $script:localRoot 'state.json')) | ConvertFrom-Json).played
    } catch {}
    $base  = "$($cfg.decomp_dir)" -replace '/', '\'
    $found = foreach ($e in $entries) {
        if (-not $e.exe -or -not $e.id) { continue }
        try {
            $exe = [Environment]::ExpandEnvironmentVariables([string]$e.exe) -replace '/', '\'
            $folder = Get-LocalFolder $base $e
            # An exe with a full path of its own installs outside the folder.
            $rooted = [System.IO.Path]::IsPathRooted($exe)
            if (-not $rooted) {
                if (-not $folder) { continue }
                $exe = [System.IO.Path]::Combine($folder, $exe)
            }
            if (-not [System.IO.File]::Exists($exe)) { continue }
            [pscustomobject]@{
                Name   = [string]$e.name
                AppId  = "localgames:$($e.id)"   # key for the per-game stores
                Exe    = $exe
                Args   = @(@($e.args) | Where-Object { $_ } | ForEach-Object { ([string]$_).Replace('{folder}', $folder) })
                Dir    = $null
                # Where the game's processes run from (see Test-GameRunning).
                Root   = $(if ($rooted) { Split-Path $exe -Parent } else { $folder })
                # When that library last started it, the counterpart of
                # Steam's LastPlayed (see Get-RecentStamp).
                Played = $(if ($played) { [string]$played.([string]$e.id) } else { '' })
            }
        } catch {}
    }
    return @($found | Sort-Object Name)
}
# Started with its own folder as the working folder - games look for their
# data beside themselves. ProcessStartInfo rather than Start-Process: that
# one reads [brackets] in a folder name as a wildcard.
function Start-LocalGame($g) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName         = $g.Exe
    $psi.WorkingDirectory = Split-Path $g.Exe -Parent
    $psi.UseShellExecute  = $true
    $psi.Arguments        = (@($g.Args | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' ')
    [System.Diagnostics.Process]::Start($psi) | Out-Null
}
$localGames = @()
if (@($settings['Tabs'] | Where-Object { $_.Type -eq 'Local' }).Count -gt 0) {
    try { $localGames = @(Get-LocalGames) } catch {}
}

# ---------------------------------------------------------------- TDP ---
# Per-game TDP override, applied through the same ryzenadj.exe that GPD's
# Motion Assistant uses (its WinRing0 driver is already loaded, so no
# elevation is needed). RB / F5 cycles: default -> 12W -> 15W -> 18W -> 5W.
# The pre-launch limits are captured and restored when the game closes.
#
# The whole feature only activates when Motion Assistant is actually
# installed on this machine; without it CLInt is a plain launcher and no
# TDP hint or keybind appears anywhere.

$maDir      = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'MotionAssistant'
$ryzenAdj   = Join-Path $maDir 'amd\ryzenadj.exe'
$tdpEnabled = Test-Path $ryzenAdj
$tdpModes   = @(0, 12, 15, 18, 5)          # 0 = leave TDP alone
$tdpFile    = Join-Path $script:dataDir 'tdp-settings.json'
$tdpMap     = @{}
$saved = Read-DataFile $tdpFile
if ($saved) {
    $saved.PSObject.Properties | ForEach-Object { try { $tdpMap[$_.Name] = [int]$_.Value } catch {} }
}

function Save-TdpMap {
    Save-DataFile $tdpFile ([pscustomobject]$tdpMap | ConvertTo-Json)
}

function Get-GameTdp($game) {
    $w = $tdpMap[[string]$game.AppId]
    if ($w) { return [int]$w } else { return 0 }
}

# One step round the cycle, saved. Shared by RB and the Y menu's TDP row so
# the two can never disagree about the order or about what 0 means; returns
# the new wattage so the caller can say what it landed on.
function Step-GameTdp($game) {
    $next = $tdpModes[($tdpModes.IndexOf((Get-GameTdp $game)) + 1) % $tdpModes.Count]
    if ($next -eq 0) { $script:tdpMap.Remove([string]$game.AppId) }
    else             { $script:tdpMap[[string]$game.AppId] = $next }
    Save-TdpMap
    return $next
}

# 0 means CLInt sets nothing, which is the machine's own limit - so it reads
# as the default rather than as a wattage.
function Get-TdpLabel([int]$watts) {
    if ($watts) { return "$($watts)W" } else { return 'default' }
}

function Get-CurrentTdp {
    $ErrorActionPreference = 'Continue'   # under Stop, PS 5.1 throws on any stderr, 2>$null or not
    $info = (& $ryzenAdj --info 2>$null) -join "`n"
    $m = @{}
    foreach ($pair in @(@('Stapm','STAPM LIMIT'), @('Fast','PPT LIMIT FAST'), @('Slow','PPT LIMIT SLOW'))) {
        $v = [regex]::Match($info, "$($pair[1])\s*\|\s*([\d.]+)").Groups[1].Value
        if (-not $v) { return $null }
        $m[$pair[0]] = [double]$v
    }
    return [pscustomobject]$m
}

function Set-Tdp([double]$stapmW, [double]$fastW, [double]$slowW) {
    $ErrorActionPreference = 'Continue'   # see Get-CurrentTdp
    & $ryzenAdj "--stapm-limit=$([int]($stapmW * 1000))" `
                "--fast-limit=$([int]($fastW * 1000))" `
                "--slow-limit=$([int]($slowW * 1000))" 2>$null | Out-Null
}

# Motion Assistant re-applies its *default* profile's TDP the moment it
# detects a new game process (the limits snap back within ~2s of the exe
# appearing), so a set-then-launch value never survives. It applies once
# per detection rather than continuously, so Wait-ForGameExit calls this
# for the first short stretch after the game appears to nudge the limits
# back, then leaves the hardware alone for the rest of the session.
function Assert-Tdp([int]$watts) {
    try {
        $cur = Get-CurrentTdp
        if ($cur -and [Math]::Abs($cur.Stapm - $watts) -gt 0.5) {
            Set-Tdp $watts ($watts + 1) $watts
        }
    } catch {}
}

# Motion Assistant applies its own TDP to processes it has a profile for
# (Profiles\Process\<exename>.ini) and would fight anything the menu sets.
# Flag those games by matching their exe names against the profile list,
# and lock the menu's TDP toggle for them.
$maProfileNames = @(Get-ChildItem (Join-Path $maDir 'Profiles\Process\*.ini') `
    -ErrorAction SilentlyContinue | ForEach-Object { $_.BaseName })

function Add-MaProfileTags($list) {
    foreach ($g in $list) {
        $match = $null
        if ($maProfileNames.Count -gt 0) {
            if ($g.Exe) {
                $base = [System.IO.Path]::GetFileNameWithoutExtension($g.Exe)
                if ($maProfileNames -contains $base) { $match = $base }
            } elseif ($g.Dir -and (Test-Path -LiteralPath $g.Dir)) {
                $match = (Get-ChildItem -LiteralPath $g.Dir -Filter '*.exe' -Recurse -Depth 2 -ErrorAction SilentlyContinue |
                    Where-Object { $maProfileNames -contains $_.BaseName } |
                    Select-Object -First 1).BaseName
            }
        }
        $g | Add-Member -NotePropertyName MaProfile -NotePropertyValue $match -Force
    }
}
Add-MaProfileTags $games
Add-MaProfileTags $localGames

# --------------------------------------------------------------- GYRO ---
# Per-game gyro - Motion Assistant's motion-to-mouse/stick simulation -
# applied when a game starts and put back when it exits, like the TDP
# override above.
#
# There is no standalone lever for this the way ryzenadj is for TDP: the
# gyro pipeline is MA's own, so the switch has to be MA's too. That switch
# is the AutoSimulate key - whenever MA applies a profile it drives its own
# "enable gyroscope" control straight from that key, so True means gyro is
# on for as long as that profile is the applied one.
#
# So CLInt flips that ONE key in the profile MA is going to apply for this
# game anyway. Deliberately NOT a per-game MA profile: applying a profile
# applies the whole of it - fan curves, TDP, GPU clock, DisableOC - so a
# profile invented just to carry a gyro flag would quietly replace every
# other setting the active one holds. And MA only learns about new profiles
# at its own startup, so a new file would need MA restarted, which drops fan
# control long enough for the fans to spin up loud. Editing the file MA
# already re-reads when it detects a game (the same read that stomps
# launch-time TDP - see Assert-Tdp) costs neither.
#
# Reverting takes two writes, not one. MA notices the foreground process has
# changed (it checks every few seconds), applies the profile for whatever is
# now in front, and that profile's AutoSimulate decides the gyro's fate -
# so putting the game's own key back does NOT switch anything off: the file
# MA reads on the way back is a DIFFERENT one. When the menu returns to the
# front MA applies Process\<menu process>.ini (powershell.ini - CLInt is a
# PowerShell script in a console) if one exists, else the current general
# profile. Whatever THAT says wins, so CLInt makes it say off.
#
# What the gyro then DRIVES is a second key in the same file, simulateType:
# 'Mouse' moves the pointer, 'Xbox' feeds a virtual Xbox pad whose stick the
# gyro moves (which stick is MA's own XboxType setting, normally the right).
# MA has two more values, DS4 and DS4Stick, deliberately not offered - the
# two here are the ones a game cares about, and every extra row is a row to
# read. Both keys are written together on launch and put back together on
# exit, so a mode is only ever in force for the game that asked for it.
$GYRO_MOUSE = 'Mouse'
$GYRO_STICK = 'Xbox'      # MA's own enum name, written verbatim into the ini
# And WHEN it runs is a third setting - MA's "left trigger / right trigger /
# left or right trigger / always on" radio group, which holds the gyro still
# until a trigger is pressed. That is much the nicer way to play with gyro
# aim, so it belongs next to the mode rather than back in MA's own window.
#
# MA keeps it as TWO keys, one slot per trigger: customButton5 holds either
# 'CustomLT' or 'CustomNone', customButton6 either 'CustomRT' or 'CustomNone'
# (verified from MotionAssistant.exe - the radio handlers write exactly those
# two keys, and its read side compares them against exactly those two strings
# before ticking the matching radio). Both slots set = either trigger will do.
# The gate stops the sensor itself rather than the mouse, so it holds for the
# stick mode as much as the mouse one.
$GYRO_TRIG_NONE  = 'None'
$GYRO_TRIG_LEFT  = 'Left'
$GYRO_TRIG_RIGHT = 'Right'
$GYRO_TRIG_BOTH  = 'Both'
$gyroTrigModes   = @($GYRO_TRIG_NONE, $GYRO_TRIG_LEFT, $GYRO_TRIG_RIGHT, $GYRO_TRIG_BOTH)
$MA_LT_KEY  = 'customButton5'
$MA_RT_KEY  = 'customButton6'
$MA_LT_VAL  = 'CustomLT'
$MA_RT_VAL  = 'CustomRT'
$MA_BTN_OFF = 'CustomNone'
$maGlobalIni     = Join-Path $maDir 'Profiles\Global.ini'
$gyroEnabled     = Test-Path $maGlobalIni      # no MA, no feature, no rows
# The two places MA itself looks for HidHide's command-line tool (its old
# and new installer layouts). Only ever tested for existence - the presence
# of the CLI is what tells MA, and so CLInt, that the driver is installed.
$hidHideCliPaths = @(
    (Join-Path $env:ProgramFiles 'Nefarius Software Solutions\HidHide\x64\HidHideCLI.exe'),
    (Join-Path $env:ProgramFiles 'Nefarius Software Solutions e.U\HidHideCLI\HidHideCLI.exe'))
$gyroFile        = Join-Path $script:dataDir 'gyro-settings.json'
$gyroRestoreFile = Join-Path $script:dataDir 'gyro-restore.txt'

# Presence is still the on/off setting, like $tdpMap's non-zero entries, but
# the value now carries the mode and the trigger with it, as { Mode; Trigger }.
# Both older shapes still load: a bare true (before there were modes) and a
# bare mode string (before there were triggers) come in as Mouse and as always
# on - which is what they have both been doing all along - so nothing about an
# existing choice changes under the user. A value that is neither is dropped
# rather than trusted.
function Read-GyroMap {
    $map = @{}
    $saved = Read-DataFile $script:gyroFile
    if (-not $saved) { return $map }
    try {
        $saved.PSObject.Properties |
            ForEach-Object {
                $v = $_.Value
                $mode = $null
                $trig = $script:GYRO_TRIG_NONE
                if ($v -is [bool]) { if ($v) { $mode = $script:GYRO_MOUSE } }
                elseif ($v -is [string]) {
                    if ($v -in @($script:GYRO_MOUSE, $script:GYRO_STICK)) { $mode = $v }
                } else {
                    if ("$($v.Mode)"    -in @($script:GYRO_MOUSE, $script:GYRO_STICK)) { $mode = "$($v.Mode)" }
                    if ("$($v.Trigger)" -in $script:gyroTrigModes)                     { $trig = "$($v.Trigger)" }
                }
                if ($mode) { $map[$_.Name] = @{ Mode = $mode; Trigger = $trig } }
            }
    } catch {}
    return $map
}
$gyroMap = Read-GyroMap

# $script: qualified throughout this block, not just on the writes: an
# unqualified read resolves dynamically and a caller's own $gyroMap would
# shadow it (see the $h/$W note further down - the same trap).
# -Depth because the values are objects now: the default of 2 would write the
# per-game entry out as a type name instead of its two keys.
function Save-GyroMap {
    Save-DataFile $script:gyroFile ([pscustomobject]$script:gyroMap | ConvertTo-Json -Depth 4)
}

# The mode this game is set to, or $null for off - so the callers that only
# want to know whether gyro is on can still just test it for truth.
function Get-GameGyro($game) {
    if (-not $game) { return $null }
    $k = [string]$game.AppId
    if ($script:gyroMap.ContainsKey($k)) { return $script:gyroMap[$k].Mode }
    return $null
}

# Always on for a game that has no entry: the trigger is a detail of a gyro
# that is switched on, so the off state answers the same as never-set.
function Get-GameGyroTrigger($game) {
    if ($game) {
        $k = [string]$game.AppId
        if ($script:gyroMap.ContainsKey($k)) { return $script:gyroMap[$k].Trigger }
    }
    return $script:GYRO_TRIG_NONE
}

# 'Mouse' / 'Xbox' are MA's words; these are the ones the user sees. Which
# stick the Xbox mode moves is MA's own XboxType in the profile it will apply
# for this game - read here, never written, so the label follows a choice made
# in MA rather than guessing at it. Absent or unreadable means right: that is
# MA's default and what every profile ships with.
function Get-GyroModeLabel([string]$mode, $game) {
    if ($mode -ne $script:GYRO_STICK) { return 'mouse' }
    $side = 'right'
    if ($game) {
        $p = Get-MaGyroProfile $game
        if ($p -and (Test-Path $p) -and (Read-MaIni $p 'XboxType') -eq 'LEFT') { $side = 'left' }
    }
    return "$side analog stick"
}

# 'None' is the resting state rather than an absence of one, so it gets a
# phrase of its own: the row reads as a statement about when the gyro runs
# either way round.
function Get-GyroTriggerLabel([string]$trig) {
    switch ($trig) {
        $script:GYRO_TRIG_LEFT  { return 'left trigger' }
        $script:GYRO_TRIG_RIGHT { return 'right trigger' }
        $script:GYRO_TRIG_BOTH  { return 'either trigger' }
        default                 { return 'always on' }
    }
}

# The gyro button in stick mode has one extra requirement of MA's, found the
# hard way: stick mode connects a second, virtual Xbox pad, and with two
# pads visible MA's own trigger reader watches the wrong one - the trigger
# never reads as pressed and the gyro sits stopped entirely, which looks
# like the feature being dead rather than a driver being missing. MA fixes
# this itself, by hiding the real pad from everything but itself while the
# gyro runs - but only when its HidHide driver is installed AND its own
# Auto Cloak setting is ticked. Mouse mode never makes a second pad and
# always-on never reads the trigger, so only the stick+button pairing needs
# any of this. Returns the one-line warning to show (short enough for
# Show-Notice's list-width truncation), or $null when the pairing will
# work - and anything unknowable counts as working, because a wrong warning
# about a healthy setup is worse than none (the Test-GyroArmed rule).
# HidHide ships as an MSI in MA's own drivers folder; Auto Cloak is a
# checkbox on MA's gyro tab whose factory default is on, so only an
# explicit False in the user's Global.ini means MA will not cloak.
function Get-GyroStickWarning {
    try {
        if (-not @($script:hidHideCliPaths | Where-Object { Test-Path $_ }).Count) {
            return 'The gyro button in stick mode needs HidHide - the README says how.'
        }
        if ((Read-MaIni $script:maGlobalIni 'AutoCloak') -eq 'False') {
            return 'Tick Auto Cloak in Motion Assistant or the gyro button stays off.'
        }
    } catch {}
    return $null
}

# MA's profiles are INIs whose keys sit in a single *unnamed* section (the
# file literally starts "[]"), read and written through the same Windows API
# MA itself uses - ANSI entry points, empty section name - so CLInt cannot
# disagree with it about encoding or file layout, and every key it is not
# touching is left byte-for-byte alone.
try {
    Add-Type -Namespace CLIntIni -Name Api -MemberDefinition @'
[DllImport("kernel32.dll", CharSet = CharSet.Ansi, SetLastError = true)]
public static extern int GetPrivateProfileString(string section, string key, string def,
                                                System.Text.StringBuilder ret, int size, string path);
[DllImport("kernel32.dll", CharSet = CharSet.Ansi, SetLastError = true)]
public static extern bool WritePrivateProfileString(string section, string key, string val, string path);
'@
} catch {}

function Read-MaIni([string]$path, [string]$key) {
    try {
        $sb = New-Object System.Text.StringBuilder 512
        [void][CLIntIni.Api]::GetPrivateProfileString('', $key, '', $sb, 512, $path)
        return $sb.ToString()
    } catch { return '' }
}

function Write-MaIni([string]$path, [string]$key, [string]$value) {
    try { return [CLIntIni.Api]::WritePrivateProfileString('', $key, $value, $path) }
    catch { return $false }
}

# A null value is the API's own "delete this key", which is how a key CLInt
# added to a profile goes away again: writing an empty string would leave a
# stray "key=" line behind instead of the absence that was there before.
# [NullString]::Value, not $null - PowerShell hands a plain $null to a .NET
# string parameter as "", which is exactly the stray line being avoided.
function Remove-MaIni([string]$path, [string]$key) {
    try { return [CLIntIni.Api]::WritePrivateProfileString('', $key, [NullString]::Value, $path) }
    catch { return $false }
}

# Put one borrowed key back exactly as it was found - including not being
# there at all, which is a state a profile written by hand can easily be in
# and which only a delete restores.
function Restore-MaKey([string]$path, [string]$key, [string]$prev) {
    if ($prev) { Write-MaIni $path $key $prev | Out-Null }
    else       { Remove-MaIni $path $key | Out-Null }
}

# Nothing there and nothing to say: an absent trigger slot already means the
# gyro is not waiting on that trigger, so writing CustomNone into it would
# only be CLInt adding a line to a file it is borrowing.
function Write-MaTriggerKey([string]$path, [string]$key, [string]$value, [string]$prev) {
    if (-not $prev -and $value -eq $script:MA_BTN_OFF) { return }
    Write-MaIni $path $key $value | Out-Null
}

# Whichever general profile is current - Global.ini's lastFile names it.
# This is the fallback for anything without a profile of its own, and it is
# also the file MA reads at its own startup (see Assert-GyroArmer).
function Get-MaGeneralProfile {
    $last = Read-MaIni $script:maGlobalIni 'lastFile'
    if (-not $last) { $last = 'default' }
    return (Join-Path $script:maDir "Profiles\General\$last.ini")
}

# The profile MA will actually apply for this game: its own process profile
# when it has one (MA prefers those over the general profile), otherwise
# whichever general profile is current.
function Get-MaGyroProfile($game) {
    if ($game.MaProfile) {
        return (Join-Path $script:maDir "Profiles\Process\$($game.MaProfile).ini")
    }
    return (Get-MaGeneralProfile)
}

# The profile MA applies once the menu is back in front, chosen the same way
# as a game's: our own process profile when there is one (MA keys those on
# Process.ProcessName of the foreground window's owner, so 'powershell'),
# otherwise the current general profile.
function Get-MaMenuProfile {
    $own = ''
    try { $own = (Get-Process -Id $PID).ProcessName } catch {}
    if ($own) {
        $p = Join-Path $script:maDir "Profiles\Process\$own.ini"
        if (Test-Path $p) { return $p }
    }
    return (Get-MaGeneralProfile)
}

# This is the actual off switch: the profile above is the one MA re-reads on
# the way back to the menu, so a True in it keeps the gyro running no matter
# what CLInt puts back in the game's profile. Written only when it is really
# True - a machine that never uses this feature never gets its MA config
# touched, and the usual case costs a single read. Gyro on in the menu is
# not a preference CLInt can honour: it would drive the mouse pointer around
# a launcher, and it would make per-game gyro meaningless.
# $except guards the one case where the two profiles are the same file: a
# game with no MA profile of its own, on a machine where the menu process has
# none either, resolves both to the current general profile - and turning the
# gyro off there a moment after turning it on would undo the launch.
function Assert-MenuGyroOff([string]$except) {
    $p = Get-MaMenuProfile
    if (-not $p -or -not (Test-Path $p)) { return }
    if ($except -and $p -eq $except) { return }
    if ((Read-MaIni $p 'AutoSimulate') -eq 'True') {
        Write-MaIni $p 'AutoSimulate' 'False' | Out-Null
    }
}

# Turn gyro on for this launch, handing back what to put in the key
# afterwards. The pending change is written to data\ first: if CLInt dies
# while the game is running nothing else would ever put MA's key back, and
# every later game would inherit a gyro setting nobody asked for.
function Set-GameGyroOn($game, [string]$mode, [string]$trigger) {
    Repair-GyroState   # one still outstanding goes back first, as with the TDP lend
    $path = Get-MaGyroProfile $game
    if (-not $path -or -not (Test-Path $path)) { return $null }
    if (-not $mode)    { $mode    = $script:GYRO_MOUSE }
    if (-not $trigger) { $trigger = $script:GYRO_TRIG_NONE }
    $prev = Read-MaIni $path 'AutoSimulate'
    # Already on - the user's own setting. Nothing to change, and nothing to
    # undo afterwards either: switching it off on exit would be CLInt taking
    # away something it never turned on. The mode and the trigger are left
    # alone with it: this profile is running the user's gyro right now, and
    # steering it somewhere else would be the same overreach by another key.
    if ($prev -eq 'True') { return $null }
    $prevType = Read-MaIni $path 'simulateType'
    $prevLT   = Read-MaIni $path $script:MA_LT_KEY
    $prevRT   = Read-MaIni $path $script:MA_RT_KEY
    # Every previous value goes to disk before any key moves, so a crash
    # mid-game leaves a complete record to put back - see Repair-GyroState.
    try { "$path`t$prev`t$prevType`t$prevLT`t$prevRT" | Set-Content $script:gyroRestoreFile -Encoding utf8 } catch {}
    # Mode and trigger first: MA reads the whole profile in one pass when it
    # spots the game, and AutoSimulate is what that pass acts on, so it is the
    # value that must be last in place.
    Write-MaIni $path 'simulateType' $mode | Out-Null
    $wantLT = $(if ($trigger -in @($script:GYRO_TRIG_LEFT,  $script:GYRO_TRIG_BOTH)) { $script:MA_LT_VAL } else { $script:MA_BTN_OFF })
    $wantRT = $(if ($trigger -in @($script:GYRO_TRIG_RIGHT, $script:GYRO_TRIG_BOTH)) { $script:MA_RT_VAL } else { $script:MA_BTN_OFF })
    Write-MaTriggerKey $path $script:MA_LT_KEY $wantLT $prevLT
    Write-MaTriggerKey $path $script:MA_RT_KEY $wantRT $prevRT
    if (-not (Write-MaIni $path 'AutoSimulate' 'True')) {
        Restore-MaKey $path 'simulateType'     $prevType
        Restore-MaKey $path $script:MA_LT_KEY  $prevLT
        Restore-MaKey $path $script:MA_RT_KEY  $prevRT
        try { Remove-Item $script:gyroRestoreFile -Force -ErrorAction SilentlyContinue } catch {}
        return $null
    }
    # Arm the off switch in the same breath as the on switch, so the two can
    # never drift apart: whatever happens to this launch, coming back to the
    # menu lands on a profile that says off.
    Assert-MenuGyroOff $path
    return [pscustomobject]@{ Path = $path; Prev = $prev; PrevType = $prevType
                              PrevLT = $prevLT; PrevRT = $prevRT }
}

# Writing a trigger into the profile MA is about to apply is NOT enough on
# its own, and that is MA's design rather than a mistake here: applying a
# profile loads the trigger into MA's settings, but the thing that decides
# whether MA polls the pad at all - hasGamepadCustomButtons - is recomputed in
# exactly two places, its own startup (Form1_Load, which reads the general
# profile and then hands it to hotkeys.updateSettings) and its own UI. A
# trigger that arrives any other way is therefore configured but never
# watched: it never reads as pressed, and since a trigger IS set the gyro is
# held off completely - the gyro appears dead rather than trigger-gated.
#
# So the trigger has to be in the file MA reads at startup, BEFORE it starts.
# CLInt keeps that file - the current general profile - carrying exactly the
# trigger slots its own per-game settings need: one game on the left trigger
# arms the left slot, and once armed, the per-game values (which a profile
# apply DOES load) decide what actually gates. Nothing needs a trigger, so
# nothing is written, and a machine that never uses the feature never has its
# MA config touched. The values found there first are kept in data\ and put
# back when the last game stops asking for a trigger, so a trigger the user
# set for themselves is borrowed rather than taken.
$gyroArmerFile = Join-Path $script:dataDir 'gyro-armer.txt'
# The MA session (by process start time) known to have read an armed profile
# at its own startup - see Test-GyroArmed for why that is worth remembering.
$gyroArmedStamp = Join-Path $script:dataDir 'gyro-armed.txt'
# The scheduled task that restarts Motion Assistant on CLInt's behalf. MA
# runs elevated, so an unelevated CLInt cannot stop it directly; a task
# registered once (with a UAC prompt) at highest run level can, and firing
# an existing task needs no elevation at all - the same mechanism MA's own
# autostart task uses. app\MaRestartTask.ps1 is the registration step.
$maRestartTask = 'CLIntMARestart'

function Get-GyroArmerWants {
    $lt = $false
    $rt = $false
    foreach ($e in $script:gyroMap.Values) {
        switch ($e.Trigger) {
            $script:GYRO_TRIG_LEFT  { $lt = $true }
            $script:GYRO_TRIG_RIGHT { $rt = $true }
            $script:GYRO_TRIG_BOTH  { $lt = $true; $rt = $true }
        }
    }
    return @{ LT = $lt; RT = $rt }
}

function Read-GyroArmerRecord {
    if (-not (Test-Path $script:gyroArmerFile)) { return $null }
    try {
        # path <TAB> customButton5 <TAB> customButton6, as they were found.
        # First line, not a trimmed file: an empty trailing field means the
        # key was absent and putting it back means deleting it.
        $bits = (((Get-Content $script:gyroArmerFile -Raw) -split "`r?`n")[0] -split "`t")
        if ($bits.Count -ge 3 -and $bits[0]) {
            return [pscustomobject]@{ Path = $bits[0]; LT = $bits[1].Trim(); RT = $bits[2].Trim() }
        }
    } catch {}
    return $null
}

function Clear-GyroArmer($rec) {
    if ($rec -and (Test-Path $rec.Path)) {
        Restore-MaKey $rec.Path $script:MA_LT_KEY $rec.LT
        Restore-MaKey $rec.Path $script:MA_RT_KEY $rec.RT
    }
    try { Remove-Item $script:gyroArmerFile -Force -ErrorAction SilentlyContinue } catch {}
}

function Assert-GyroArmer {
    if (-not $script:gyroEnabled) { return }
    $path = Get-MaGeneralProfile
    $rec  = Read-GyroArmerRecord
    # The user switched general profile since: give the old one its values
    # back before borrowing slots in the new one.
    if ($rec -and $rec.Path -ne $path) { Clear-GyroArmer $rec; $rec = $null }
    $want = Get-GyroArmerWants
    if (-not ($want.LT -or $want.RT)) {
        if ($rec) { Clear-GyroArmer $rec }
        return
    }
    if (-not (Test-Path $path)) { return }
    $curLT = Read-MaIni $path $script:MA_LT_KEY
    $curRT = Read-MaIni $path $script:MA_RT_KEY
    if (-not $rec) {
        # A trigger of the user's own already arms MA here, and it is not
        # CLInt's to move: leave the profile alone entirely rather than
        # borrow a slot that is doing the job already.
        if ($curLT -eq $script:MA_LT_VAL -or $curRT -eq $script:MA_RT_VAL) { return }
        # Whatever is there before the first slot is borrowed is the user's.
        # Written once and then left alone: the record's own timestamp is what
        # says whether MA has started since (see Test-GyroArmed), so rewriting
        # it each time would make an armed profile look permanently unread.
        try { "$path`t$curLT`t$curRT" | Set-Content $script:gyroArmerFile -Encoding utf8 } catch {}
    }
    # Additive: a slot is set when something wants it and put back to what was
    # found when nothing does. A slot CLInt never borrowed is never written,
    # so an unrelated setting in this profile cannot be clobbered by arming.
    if ($want.LT) { if ($curLT -ne $script:MA_LT_VAL) { Write-MaIni $path $script:MA_LT_KEY $script:MA_LT_VAL | Out-Null } }
    elseif ($rec -and $curLT -eq $script:MA_LT_VAL) { Restore-MaKey $path $script:MA_LT_KEY $rec.LT }
    if ($want.RT) { if ($curRT -ne $script:MA_RT_VAL) { Write-MaIni $path $script:MA_RT_KEY $script:MA_RT_VAL | Out-Null } }
    elseif ($rec -and $curRT -eq $script:MA_RT_VAL) { Restore-MaKey $path $script:MA_RT_KEY $rec.RT }
}

# MA reads that profile once, when it starts, so a trigger armed after that
# is not being watched yet however right the file looks. Anything unknowable
# counts as armed: a wrong warning about a working setup is worse than none.
#
# The polling this arms is a session-wide latch in MA, not a live view of the
# profile: once its startup read has seen any trigger slot, MA polls the pad
# until it exits, whatever the profile says afterwards. So a session seen to
# be armed is stamped (by MA's process start time) and stays armed for its
# lifetime - a trigger cycled off and back on mid-session recreates the armer
# record with a fresh timestamp, and without the stamp that would read as a
# session needing another restart it does not need.
function Test-GyroArmed {
    try {
        if (-not (Test-Path $script:gyroArmerFile)) { return $true }
        $ma = @(Get-Process MotionAssistant -ErrorAction SilentlyContinue)[0]
        if (-not $ma) { return $true }
        $start = $ma.StartTime
        if ((Get-Item $script:gyroArmerFile).LastWriteTime -lt $start) {
            try { Set-Content $script:gyroArmedStamp "$($start.Ticks)" -Encoding utf8 } catch {}
            return $true
        }
        $seen = ''
        try { $seen = [string](Get-Content $script:gyroArmedStamp -ErrorAction SilentlyContinue | Select-Object -First 1) } catch {}
        return ($seen -eq "$($start.Ticks)")
    } catch { return $true }
}

function Test-MaRestartTask {
    try { return [bool](Get-ScheduledTask -TaskName $script:maRestartTask -ErrorAction SilentlyContinue) }
    catch { return $false }
}

# The one-time elevated step behind automatic MA restarts: register the
# CLIntMARestart task via a UAC prompt (see app\MaRestartTask.ps1). Asked
# in CLInt's own words first, so the Windows prompt does not arrive out of
# nowhere; declining either is remembered by the caller, not here.
function Register-MaRestartTask {
    $c = Pick-Option 'LET CLInt RESTART MOTION ASSISTANT?' @(
        'Yes - Windows will ask for permission once',
        'Not now')
    Draw-All
    if ($c -ne 0) { return $false }
    Show-Notice 'Waiting for the Windows permission prompt...'
    try {
        Start-Process powershell -Verb RunAs -WindowStyle Hidden -Wait -ArgumentList `
            "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $PSScriptRoot 'MaRestartTask.ps1')`""
    } catch {}   # declining the UAC prompt throws; the re-test below is the answer
    return (Test-MaRestartTask)
}

# A trigger reached MA's startup profile after MA had already started, so
# this session is not watching it (Test-GyroArmed said so - callers check).
# Rather than telling the user to restart Motion Assistant, do it: fire the
# helper task and wait for the swap. With -OfferSetup (the Y-menu path, where
# the user has just picked a trigger) a missing helper task is offered for
# one-time registration; without it (startup) a missing task means silence -
# an unprompted UAC dialog is not a way to say hello.
function Invoke-MaRearm([switch]$OfferSetup) {
    $ma = @(Get-Process MotionAssistant -ErrorAction SilentlyContinue)[0]
    if (-not $ma) { return }   # its next start reads the armed profile anyway
    $oldStart = $ma.StartTime
    if (-not (Test-MaRestartTask)) {
        if (-not $OfferSetup -or $script:maRearmDeclined) { return }
        if (-not (Register-MaRestartTask)) {
            $script:maRearmDeclined = $true   # once per session, not per visit
            Show-Notice 'Motion Assistant must restart (or reboot) before the gyro button works.'
            return
        }
    }
    Show-Notice 'Restarting Motion Assistant so the gyro button reaches it...'
    $ok = $false
    try {
        Start-ScheduledTask -TaskName $script:maRestartTask -ErrorAction Stop
        for ($n = 0; $n -lt 80; $n++) {   # 20s cap; a healthy swap takes a few
            Start-Sleep -Milliseconds 250
            $now = @(Get-Process MotionAssistant -ErrorAction SilentlyContinue)[0]
            if ($now -and $now.StartTime -gt $oldStart) { $ok = $true; break }
        }
    } catch {}
    if ($ok) { Show-Notice 'Motion Assistant restarted - the gyro button is set.' }
    else     { Show-Notice 'Motion Assistant must restart (or reboot) before the gyro button works.' }
}

function Restore-GameGyro($state) {
    if (-not $state) { return }
    $v = $state.Prev
    if (-not $v) { $v = 'False' }   # key was absent: off is the resting value
    Write-MaIni $state.Path 'AutoSimulate' $v | Out-Null
    # The other three go back to exactly what was found, absence included:
    # MA falls back to Mouse and to no trigger for a missing key, so a line
    # CLInt added to a borrowed file is removed rather than left lying there
    # for whenever the user next switches this profile's gyro on themselves.
    Restore-MaKey $state.Path 'simulateType'    $state.PrevType
    Restore-MaKey $state.Path $script:MA_LT_KEY $state.PrevLT
    Restore-MaKey $state.Path $script:MA_RT_KEY $state.PrevRT
    Assert-MenuGyroOff
    try { Remove-Item $script:gyroRestoreFile -Force -ErrorAction SilentlyContinue } catch {}
}

# A previous session was killed with gyro still turned on for a game: put
# MA's key back before anything reads it, so a crash cannot leak a gyro
# setting into every game that follows. The menu's own profile gets the same
# treatment - after a crash the gyro may still be running, and that profile
# is the only thing that will ever stop it.
function Repair-GyroState {
    if (-not (Test-Path $script:gyroRestoreFile)) { return }
    Assert-MenuGyroOff
    try {
        # path <TAB> AutoSimulate <TAB> simulateType <TAB> customButton5
        # <TAB> customButton6. A record written before there were modes has
        # only the first two fields, one from before there were triggers has
        # three, and restoring just the keys it names is exactly right for
        # either - it never moved the ones it does not mention.
        # Read line-wise rather than trimming the whole file: a trailing
        # field that was empty (the key was absent, and putting it back means
        # deleting it) is a tab this must not tidy away.
        $line = ((Get-Content $script:gyroRestoreFile -Raw) -split "`r?`n")[0]
        $bits = $line -split "`t"
        if ($bits.Count -ge 1 -and $bits[0] -and (Test-Path $bits[0])) {
            $v = ''
            if ($bits.Count -ge 2) { $v = $bits[1].Trim() }
            if (-not $v) { $v = 'False' }
            Write-MaIni $bits[0] 'AutoSimulate' $v | Out-Null
            if ($bits.Count -ge 3) { Restore-MaKey $bits[0] 'simulateType' $bits[2].Trim() }
            if ($bits.Count -ge 5) {
                Restore-MaKey $bits[0] $script:MA_LT_KEY $bits[3].Trim()
                Restore-MaKey $bits[0] $script:MA_RT_KEY $bits[4].Trim()
            }
        }
    } catch {}
    try { Remove-Item $script:gyroRestoreFile -Force -ErrorAction SilentlyContinue } catch {}
}
# Repair first, then arm: a crash record puts the borrowed keys back, and the
# armer is what the general profile is supposed to rest at once it has.
# (Not for -List: it can run beside a live menu with a game up, whose
# borrowed keys are not leftovers.)
if ($gyroEnabled -and -not $List) { Repair-GyroState; Assert-GyroArmer }

# ---------------------------------------------------------- TDP LEND ---
# Setting the wattage with ryzenadj is not enough on its own while MA runs:
# its one-second monitor (Form1.OneSecondHandler, V1.2.0.9) re-applies ITS
# OWN current TDP whenever package power climbs past that value + 2 W - a
# power-overshoot guard. So a game CLInt sets to 15 W under a profile that
# says 12 W is pulled back to 12 W every few seconds once it is drawing
# real power; a game set BELOW MA's value is left alone, which is why this
# only shows when the profile's wattage is the lower one. MA's own value
# comes from the profile it applies when the game takes the foreground
# (the general profile - games with a profile of their own skip CLInt's
# TDP entirely), so for the length of the game that profile carries the
# game's wattage, the gyro's borrow-a-key pattern again: AC and DC both
# (MA picks by power state) and AutoSetTDP, without which MA would not
# take a wattage from the file at all. The keys go back on exit, and a
# record in data\ covers a CLInt that dies mid-game.
$tdpLendFile = Join-Path $script:dataDir 'tdp-restore.txt'
$TDP_LEND_KEYS = @('ACTDP', 'DCTDP', 'AutoSetTDP')

function Set-GameTdpLend([int]$watts) {
    if (-not $script:gyroEnabled -or -not $watts) { return $null }
    # A lend still outstanding goes back first: what is recorded below must be
    # the user's own wattage, never the last game's.
    Repair-TdpLend
    $path = Get-MaGeneralProfile
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $prev = @($script:TDP_LEND_KEYS | ForEach-Object { Read-MaIni $path $_ })
    # The record goes to disk before any key moves (see Repair-TdpLend).
    try { (@($path) + $prev) -join "`t" | Set-Content $script:tdpLendFile -Encoding utf8 } catch { return $null }
    Write-MaIni $path 'ACTDP' "$watts" | Out-Null
    Write-MaIni $path 'DCTDP' "$watts" | Out-Null
    Write-MaIni $path 'AutoSetTDP' 'True' | Out-Null
    return [pscustomobject]@{ Path = $path; Prev = $prev }
}

# Exactly what was found goes back, absence included (Restore-MaKey).
function Restore-GameTdpLend($state) {
    if (-not $state) { return }
    for ($i = 0; $i -lt $script:TDP_LEND_KEYS.Count; $i++) {
        Restore-MaKey $state.Path $script:TDP_LEND_KEYS[$i] $state.Prev[$i]
    }
    try { Remove-Item $script:tdpLendFile -Force -ErrorAction SilentlyContinue } catch {}
}

# A previous session died with a game's wattage still lent out: put it back
# before anything else reads the profile. First line, not a trimmed file -
# an empty trailing field means the key was absent and must be deleted.
function Repair-TdpLend {
    if (-not (Test-Path $script:tdpLendFile)) { return }
    try {
        $bits = ((Get-Content $script:tdpLendFile -Raw) -split "`r?`n")[0] -split "`t"
        if ($bits.Count -ge 4 -and $bits[0] -and (Test-Path -LiteralPath $bits[0])) {
            Restore-GameTdpLend ([pscustomobject]@{ Path = $bits[0]; Prev = @($bits[1].Trim(), $bits[2].Trim(), $bits[3].Trim()) })
        }
    } catch {}
    try { Remove-Item $script:tdpLendFile -Force -ErrorAction SilentlyContinue } catch {}
}
if ($gyroEnabled -and $tdpEnabled -and -not $List) { Repair-TdpLend }

# ------------------------------------------------------ VIDEO PROFILE ---
# A Motion Assistant profile of the user's choosing - fans, TDP, GPU clock,
# the lot - for as long as the built-in player is up (SETTINGS -> Video
# settings). MA picks a process profile by the foreground window owner's
# ProcessName, and the player is a PowerShell window, so it gets MA's
# 'powershell' profile like the menu does; a per-app profile made for VLC
# only ever applies to vlc.exe. MA reads the profile FILE each time it
# applies it, but only knows which process profiles exist from its own
# startup, so the one lever that works without restarting MA is the
# contents of the file it already knows: for the length of the film,
# Process\powershell.ini holds a byte copy of the chosen profile, and the
# user's own file is put back the moment the film closes. The player puts
# it back itself at FormClosing, before the menu is shown again, so the
# menu taking the foreground is what makes MA re-apply the real one; CLInt
# repeats that after the wait (a killed player) and at startup (a killed
# everything). A tweak made in MA's own UI while a film plays lands in the
# borrowed copy and goes with it - accepted.
$maVideoRecord = Join-Path $script:dataDir 'ma-video-restore.txt'
$maVideoBackup = Join-Path $script:dataDir 'ma-video-backup.ini'

# The process profile MA will apply to the player, or $null when there is
# none (no MA, or no profile for that process name - a new file would need
# an MA restart to be noticed, so the feature simply is not offered).
function Get-MaVideoTarget {
    if (-not $script:playerHost) { return $null }
    $name = [System.IO.Path]::GetFileNameWithoutExtension($script:playerHost)
    $p = Join-Path $script:maDir "Profiles\Process\$name.ini"
    if (Test-Path -LiteralPath $p) { return $p }
    return $null
}

# 'Process\<name>' and 'General\<name>' for every MA profile the player
# could borrow - everything but the file being borrowed into.
function Get-MaVideoChoices {
    $t = Get-MaVideoTarget
    $out = @()
    foreach ($kind in 'Process', 'General') {
        $dir = Join-Path $script:maDir "Profiles\$kind"
        foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter '*.ini' -File -ErrorAction SilentlyContinue | Sort-Object Name)) {
            if ($t -and $f.FullName -eq $t) { continue }
            $out += "$kind\$($f.BaseName)"
        }
    }
    return $out
}

function Get-MaVideoLabel([string]$choice) {
    if (-not $choice) { return 'off' }
    $name = ($choice -split '\\', 2)[-1]
    if (-not (Test-Path -LiteralPath (Join-Path $script:maDir "Profiles\$choice.ini"))) { return "$name (missing)" }
    return $name
}

# Put the user's own profile back. Safe to call any time: no record, no-op.
# The record is only spent once the copy has landed, so a file MA happened
# to have open is retried at the next call rather than forgotten.
function Exit-VideoMaProfile {
    if (-not (Test-Path -LiteralPath $script:maVideoRecord)) { return }
    try {
        $bits = ((Get-Content -LiteralPath $script:maVideoRecord -Raw) -split "`r?`n")[0] -split "`t"
        if ($bits.Count -ge 2 -and $bits[0] -and (Test-Path -LiteralPath $bits[1])) {
            $done = $false
            for ($i = 0; $i -lt 5 -and -not $done; $i++) {
                try { Copy-Item -LiteralPath $bits[1] -Destination $bits[0] -Force; $done = $true }
                catch { Start-Sleep -Milliseconds 100 }
            }
            if (-not $done) { return }
            Remove-Item -LiteralPath $bits[1] -Force -ErrorAction SilentlyContinue
        }
        Remove-Item -LiteralPath $script:maVideoRecord -Force -ErrorAction SilentlyContinue
    } catch {}
}

# Lend the chosen profile to the player. Returns $true when the swap is in
# place (and so a restore is owed). Backup first, then the record, then the
# swap: at every step a crash leaves something Exit-VideoMaProfile can undo.
function Enter-VideoMaProfile {
    if (-not $script:videoMaProfile) { return $false }
    $t = Get-MaVideoTarget
    if (-not $t) { return $false }
    $src = Join-Path $script:maDir "Profiles\$($script:videoMaProfile).ini"
    if (-not (Test-Path -LiteralPath $src)) { return $false }
    Exit-VideoMaProfile   # an unspent swap goes back first: the backup must be the user's own file
    if (Test-Path -LiteralPath $script:maVideoRecord) { return $false }
    try {
        Copy-Item -LiteralPath $t -Destination $script:maVideoBackup -Force
        Set-Content -LiteralPath $script:maVideoRecord -Value "$t`t$($script:maVideoBackup)" -Encoding utf8
        Copy-Item -LiteralPath $src -Destination $t -Force
        return $true
    } catch {
        Exit-VideoMaProfile
        return $false
    }
}
if (-not $List) { Exit-VideoMaProfile }

if ($List) {
    if ($games.Count -eq 0) { Write-Host "No installed Steam games found."; exit 1 }
    $games |
        Select-Object Name, AppId, @{n='TDP'; e={ $w = Get-GameTdp $_; if ($w) { "$($w)W" } }}, MaProfile |
        Format-Table -AutoSize
    exit 0
}

# ---------------------------------------------------------------- UI ---

# The menu runs under conhost (classic console host), NOT Windows Terminal:
# WT's WinUI tab bar reads the physical gamepad itself (XAML directional
# navigation) and steals focus, and that can't be disabled. Conhost has no
# WinUI at all, so it's immune. This turns the plain conhost window into a
# borderless fullscreen surface with a readable font. Safely no-ops under WT
# (its ConPTY console window is hidden) and on any API failure.
try {
    Add-Type -Namespace CLI -Name Native -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern IntPtr GetStdHandle(int h);
// Environment.TickCount goes negative after 24.9 days without a restart, and
// every "is it time yet" against it then stalls for weeks. This one doesn't.
[DllImport("kernel32.dll")] public static extern long GetTickCount64();
[StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
public struct CONSOLE_FONT_INFOEX {
    public uint cbSize; public uint nFont; public short SizeX; public short SizeY;
    public uint FontFamily; public uint FontWeight;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string FaceName;
}
[DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
public static extern bool SetCurrentConsoleFontEx(IntPtr hOut, bool max, ref CONSOLE_FONT_INFOEX info);
[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool SetConsoleDisplayMode(IntPtr hOut, uint flags, out int coords);
[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool GetConsoleDisplayMode(out uint flags);
[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
[DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int idx);
[DllImport("user32.dll")] public static extern bool ShowScrollBar(IntPtr h, int bar, bool show);
[DllImport("user32.dll")] public static extern bool RedrawWindow(IntPtr h, IntPtr rect, IntPtr rgn, uint flags);
'@
} catch {}

# Conhost adds scrollbars during transient buffer/window mismatches (e.g.
# the default 120-wide buffer meeting a narrower fullscreen window at
# startup) and does NOT reliably remove them once the sizes agree again -
# the bar just lingers, dead, sometimes with the window style bits already
# cleared (so gating on GetWindowLong misses it). Hide unconditionally:
# ShowScrollBar(off) is cheap and a no-op when no bar exists.
#
# Removing a bar is not enough, though: nothing repaints the strip of
# pixels it covered, and on the fullscreen surface nothing else ever
# invalidates that strip - the IMAGE of the bar lingers as a ghost that
# no scrollbar API can touch, because there is no scrollbar any more
# (seen live: style bits clear, buffer pinned, bar still on screen; a
# forced window repaint was what finally erased it). So repaint after
# actually removing a bar, and -Repaint forces one at the transitions
# where a ghost can be born with the style bits already cleared.
function Hide-Scrollbars([switch]$Repaint) {
    try {
        $h = [CLI.Native]::GetConsoleWindow()
        $had = [CLI.Native]::GetWindowLong($h, -16) -band 0x00300000    # WS_HSCROLL | WS_VSCROLL
        [CLI.Native]::ShowScrollBar($h, 3, $false) | Out-Null   # SB_BOTH
        if ($Repaint -or $had -ne 0) {
            # RDW_INVALIDATE | RDW_ERASE | RDW_FRAME - conhost repaints the
            # whole surface from its own buffer, ghost strips included.
            [CLI.Native]::RedrawWindow($h, [IntPtr]::Zero, [IntPtr]::Zero, 0x405) | Out-Null
        }
    } catch {}
}

# Deliberately simple: set a readable font, ask conhost for its native
# fullscreen (the same mode Alt+Enter toggles), make buffer == window.
# On devices where the API is refused the window just stays as it is -
# Alt+Enter by hand still works there, and the elaborate programmatic
# fallbacks we tried caused more trouble than the gap they closed.
# Apply the user's chosen text size (see $textSizes / the SETTINGS entry).
# -Scale shrinks the glyphs for windowed mode (see $windowedFontScale):
# the nominal sizes are fullscreen sizes.
function Set-ConsoleFontSize([double]$Scale = 1.0) {
    try {
        $out = [CLI.Native]::GetStdHandle(-11)
        $font = New-Object CLI.Native+CONSOLE_FONT_INFOEX
        $font.cbSize = [System.Runtime.InteropServices.Marshal]::SizeOf($font)
        $font.SizeY = [Math]::Max(8, [int][Math]::Round([int]$textSizes[$script:textSizeName] * $Scale))
        $font.FontFamily = 54; $font.FontWeight = 400
        $font.FaceName = 'Consolas'
        [CLI.Native]::SetCurrentConsoleFontEx($out, $false, [ref]$font) | Out-Null
    } catch {}
}

function Set-ConsoleFullscreen {
    try {
        $out = [CLI.Native]::GetStdHandle(-11)
        Set-ConsoleFontSize

        $coords = 0
        [CLI.Native]::SetConsoleDisplayMode($out, 1, [ref]$coords) | Out-Null
        # The transition settles asynchronously, and a fixed sleep sometimes
        # measured the window mid-transition - the grid below was then fitted
        # against a size the window shrank away from, leaving a horizontal
        # scrollbar over the freshly drawn menu (seen live 2026-08-03: the
        # first frame went up against the pre-settle width, with the default
        # font's metrics). Wait until the measurements stop moving instead:
        # 4 stable 50ms samples, 2s cap - a settled window costs the same
        # 200ms the old sleep did.
        $lastMax = ''
        $stable  = 0
        for ($i = 0; $i -lt 40 -and $stable -lt 4; $i++) {
            Start-Sleep -Milliseconds 50
            $max = '{0}x{1}' -f [Console]::LargestWindowWidth, [Console]::LargestWindowHeight
            if ($max -eq $lastMax) { $stable++ } else { $stable = 0; $lastMax = $max }
        }

        # re-grow the grid (a windowed spell shrinks it), then
        # buffer == window so there are no scrollbars. Order matters BOTH
        # ways: the buffer may never be smaller than the window, and the
        # grid here can be SHRINKING - conhost's own Alt+Enter (which never
        # reaches the script) fills the screen at whatever font is current,
        # so a miniature-font console arrives already in fullscreen mode
        # with a grid far larger than the full-size font fits (measured
        # 128x33 vs 96x25). Buffer-first threw into the catch below and
        # left that oversized grid behind: 33 rows of 28px list on a
        # 25-row screen, the bottom third drawn off the glass (reported
        # 2026-08-23). Bring the window down to the target first - always
        # legal, it only ever shrinks under the buffer - then the buffer,
        # then the window up to meet it.
        try {
            $maxW = [Console]::LargestWindowWidth
            $maxH = [Console]::LargestWindowHeight
            $fitW = [Math]::Min($maxW, [Console]::WindowWidth)
            $fitH = [Math]::Min($maxH, [Console]::WindowHeight)
            $Host.UI.RawUI.WindowSize = New-Object System.Management.Automation.Host.Size($fitW, $fitH)
            $Host.UI.RawUI.BufferSize = New-Object System.Management.Automation.Host.Size($maxW, $maxH)
            $Host.UI.RawUI.WindowSize = New-Object System.Management.Automation.Host.Size($maxW, $maxH)
        } catch {}
        $ws = $Host.UI.RawUI.WindowSize
        $Host.UI.RawUI.BufferSize = New-Object System.Management.Automation.Host.Size($ws.Width, $ws.Height)
        Hide-Scrollbars -Repaint
        $script:isFullscreen = $true
        Set-TaskbarFullscreen $true
    } catch {}
}

# Leave fullscreen: back to a plain window. Shrinking the GRID is what
# actually shrinks a conhost window - its size is dictated by the grid.
#
# The window is a MINIATURE of the fullscreen menu, not a crop of it: same
# grid fullscreen had, glyphs scaled down by $windowedFontScale. The old
# windowed mode kept the fullscreen font and cut the grid to 80x25, and
# with the glyph size unchanged inside a much smaller frame the toggle
# read as the text GROWING (reported on a 1440p/125% box, v1.4.0) - when
# a window shrinks, everything in it is expected to shrink too.
function Set-ConsoleWindowed {
    try {
        $out = [CLI.Native]::GetStdHandle(-11)
        $coords = 0
        [CLI.Native]::SetConsoleDisplayMode($out, 2, [ref]$coords) | Out-Null
        Set-TaskbarFullscreen $false
        # A maximized frame survives the mode switch (WS_MAXIMIZE stays
        # set), so the miniature grid below would land inside a
        # screen-filling window - a small menu adrift in dead space (seen
        # live 2026-08-23, after a maximize + fullscreen round trip).
        # Windowed mode means a frame that fits its grid: un-maximize
        # before sizing. Safe here where Show-MenuWindow's SW_RESTORE
        # rule isn't - the display mode is already windowed, so there is
        # no fullscreen state for the restore to drop.
        try {
            if ($script:conHwnd -ne [IntPtr]::Zero -and [CLIntFocus.Win]::IsZoomed($script:conHwnd)) {
                [CLIntFocus.Win]::ShowWindow($script:conHwnd, 9) | Out-Null   # SW_RESTORE
            }
        } catch {}
        Set-ConsoleFontSize -Scale $windowedFontScale
        try {
            # Largest* is measured at the shrunken font, so scaling it back
            # down by the same factor lands on the grid fullscreen fits at
            # the full-size font: screen / (cell * scale) * scale.
            $cols = [Math]::Min([Console]::LargestWindowWidth,  [Math]::Max(80, [int]([Console]::LargestWindowWidth  * $windowedFontScale)))
            $rows = [Math]::Min([Console]::LargestWindowHeight, [Math]::Max(25, [int]([Console]::LargestWindowHeight * $windowedFontScale)))
            # The buffer must never be smaller than the window, and coming
            # out of fullscreen the window can need GROWING (conhost
            # restores its small pre-fullscreen size): widen the buffer
            # first, place the window, then trim the buffer back to it.
            $bw = [Math]::Max($cols, [Console]::BufferWidth)
            $bh = [Math]::Max($rows, [Console]::BufferHeight)
            $Host.UI.RawUI.BufferSize = New-Object System.Management.Automation.Host.Size($bw, $bh)
            $Host.UI.RawUI.WindowSize = New-Object System.Management.Automation.Host.Size($cols, $rows)
            $Host.UI.RawUI.BufferSize = New-Object System.Management.Automation.Host.Size($cols, $rows)
        } catch {}
        Hide-Scrollbars -Repaint
        # conhost sometimes mis-renders the FIRST font apply of this mode
        # transition (measured 2026-08-18: a fresh launch's miniature came
        # up with ~8px-wide cells while claiming Consolas 21 - about 2/3
        # the intended window - and the identical SetCurrentConsoleFontEx a
        # beat later rendered correctly). The grid is right either way, so
        # the heal is purely pixels: give the transition a beat, apply the
        # same font once more, and if that visibly resized the window the
        # first apply had indeed half-landed - repaint over the change.
        try {
            $r0 = New-Object CLIntFocus.Win+RECT
            [CLIntFocus.Win]::GetWindowRect($script:conHwnd, [ref]$r0) | Out-Null
            Start-Sleep -Milliseconds 150
            Set-ConsoleFontSize -Scale $windowedFontScale
            $r1 = New-Object CLIntFocus.Win+RECT
            [CLIntFocus.Win]::GetWindowRect($script:conHwnd, [ref]$r1) | Out-Null
            if ([Math]::Abs(($r1.Right - $r1.Left) - ($r0.Right - $r0.Left)) -gt 8) {
                Hide-Scrollbars -Repaint
            }
        } catch {}
        $script:isFullscreen = $false
    } catch {}
}

# Focus tracking: XInput delivers controller state regardless of which
# window has keyboard focus, so the menu must check it holds the
# foreground before acting - otherwise a still-focused app behind us
# (e.g. Windows Terminal, whose WinUI tab bar reacts to the gamepad and
# pops tooltips over everything) processes the same presses in parallel.
$script:conHwnd = [IntPtr]::Zero
try {
    Add-Type -Namespace CLIntFocus -Name Win -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
[DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
[DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr h);
[DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
[DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
[DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
[DllImport("user32.dll")] public static extern IntPtr MonitorFromWindow(IntPtr h, uint flags);

// --- taskbar identity (see Set-MenuIdentity) ---
[DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr LoadImage(IntPtr inst, string name, uint type, int cx, int cy, uint flags);
[DllImport("shell32.dll")] static extern int SHGetPropertyStoreForWindow(IntPtr hwnd, ref Guid iid, out IPropStore store);
[StructLayout(LayoutKind.Sequential, Pack = 4)] public struct PKEY { public Guid fmtid; public uint pid; }
[StructLayout(LayoutKind.Explicit, Size = 24)] public struct PVAR { [FieldOffset(0)] public ushort vt; [FieldOffset(8)] public IntPtr p; }
[ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IPropStore {
    [PreserveSig] int GetCount(out uint c);
    [PreserveSig] int GetAt(uint i, out PKEY k);
    [PreserveSig] int GetValue(ref PKEY k, out PVAR v);
    [PreserveSig] int SetValue(ref PKEY k, ref PVAR v);
    [PreserveSig] int Commit();
}
[ComImport, Guid("602D4995-B13A-429b-A66E-1935E44F4317"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface ITaskbarList {   // ITaskbarList2
    [PreserveSig] int HrInit();
    [PreserveSig] int AddTab(IntPtr hwnd);
    [PreserveSig] int DeleteTab(IntPtr hwnd);
    [PreserveSig] int ActivateTab(IntPtr hwnd);
    [PreserveSig] int SetActiveAlt(IntPtr hwnd);
    [PreserveSig] int MarkFullscreenWindow(IntPtr hwnd, [MarshalAs(UnmanagedType.Bool)] bool full);
}
static void PutProp(IPropStore ps, uint pid, string val) {
    PKEY k = new PKEY(); k.fmtid = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3"); k.pid = pid;
    PVAR v = new PVAR();                       // vt 0 = VT_EMPTY, which clears the property
    if (val != null) { v.vt = 31; v.p = Marshal.StringToCoTaskMemUni(val); }   // VT_LPWSTR
    ps.SetValue(ref k, ref v);
    if (val != null) Marshal.FreeCoTaskMem(v.p);
}
// System.AppUserModel.* on ONE window: RelaunchCommand (2), RelaunchIconResource
// (3), RelaunchDisplayNameResource (4), then ID (5) last. A null id clears all four.
public static bool SetAppIdentity(IntPtr hwnd, string id, string command, string icon, string name) {
    Guid iid = new Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99");
    IPropStore ps;
    if (SHGetPropertyStoreForWindow(hwnd, ref iid, out ps) != 0 || ps == null) return false;
    try {
        PutProp(ps, 2, id == null ? null : command);
        PutProp(ps, 3, id == null ? null : icon);
        PutProp(ps, 4, id == null || command == null ? null : name);
        PutProp(ps, 5, id);
        ps.Commit();
    } finally { Marshal.ReleaseComObject(ps); }
    return true;
}
static IntPtr prevBig, prevSmall; static bool iconSet;
public static void SetWindowIcon(IntPtr hwnd, string ico) {
    IntPtr big   = LoadImage(IntPtr.Zero, ico, 1, 32, 32, 0x10);   // IMAGE_ICON, LR_LOADFROMFILE
    IntPtr small = LoadImage(IntPtr.Zero, ico, 1, 16, 16, 0x10);
    if (big == IntPtr.Zero || small == IntPtr.Zero) return;
    IntPtr b = SendMessage(hwnd, 0x80, (IntPtr)1, big);            // WM_SETICON, ICON_BIG
    IntPtr s = SendMessage(hwnd, 0x80, (IntPtr)0, small);          // ICON_SMALL
    if (!iconSet) { prevBig = b; prevSmall = s; iconSet = true; }
}
public static void RestoreWindowIcon(IntPtr hwnd) {
    if (!iconSet) return;
    SendMessage(hwnd, 0x80, (IntPtr)1, prevBig);
    SendMessage(hwnd, 0x80, (IntPtr)0, prevSmall);
    iconSet = false;
}
public static void TaskbarTab(IntPtr hwnd, bool show) {
    ITaskbarList t = (ITaskbarList)Activator.CreateInstance(Type.GetTypeFromCLSID(new Guid("56FDF344-FD6D-11d0-958A-006097C9A090")));
    try { t.HrInit(); if (show) t.AddTab(hwnd); else t.DeleteTab(hwnd); }
    finally { Marshal.ReleaseComObject(t); }
}
public static void TaskbarFullscreen(IntPtr hwnd, bool full) {
    ITaskbarList t = (ITaskbarList)Activator.CreateInstance(Type.GetTypeFromCLSID(new Guid("56FDF344-FD6D-11d0-958A-006097C9A090")));
    try { t.HrInit(); t.MarkFullscreenWindow(hwnd, full); }
    finally { Marshal.ReleaseComObject(t); }
}
'@
    $script:conHwnd = [CLIntFocus.Win]::GetConsoleWindow()
    # Hosts other than conhost (Windows Terminal above all) hand back a
    # hidden pseudo-console window here, which is no use for ordering or
    # focus. The process's own main window is the one on screen - it is
    # what clint.hwnd records for the hotkey already.
    if ($script:conHwnd -eq [IntPtr]::Zero) {
        try { $script:conHwnd = (Get-Process -Id $PID).MainWindowHandle } catch {}
    }
} catch {}

# The window is conhost's and the process is powershell.exe, so left alone
# the taskbar shows the PowerShell icon and stacks the menu with every
# other PowerShell window that happens to be open. Two things fix that,
# both set on this one window: its own icon, and an app identity of its
# own - the name the taskbar groups by. The built-in player's window
# carries the same identity (see Player.ps1), so menu and film are one
# button, not two programs. The relaunch command is the desktop shortcut's
# own invocation, which is what makes "Pin to taskbar" on that button pin
# CLInt rather than a bare PowerShell.
#
# Gated on the icon file sitting next to this script: a flat copy (the
# test harness) has none and keeps its hands off.
$APP_IDENTITY = 'CLInt.Launcher'
$script:identitySet = $false
function Set-MenuIdentity {
    if ($script:conHwnd -eq [IntPtr]::Zero) { return }
    $ico = Join-Path $PSScriptRoot 'CLInt.ico'
    if (-not (Test-Path $ico)) { return }
    try {
        $launch  = Join-Path $script:rootDir 'Launch.ps1'
        $command = $null
        if (Test-Path $launch) {
            $command = "`"$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe`" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$launch`""
        }
        [CLIntFocus.Win]::SetAppIdentity($script:conHwnd, $APP_IDENTITY, $command, "$ico,0", 'CLInt') | Out-Null
        [CLIntFocus.Win]::SetWindowIcon($script:conHwnd, $ico)
        $script:identitySet = $true
    } catch {}
}
# A dev shell that ran CLInt by hand gets its own icon and identity back;
# the app's own window is closing anyway.
function Clear-MenuIdentity {
    if (-not $script:identitySet) { return }
    try {
        [CLIntFocus.Win]::RestoreWindowIcon($script:conHwnd)
        [CLIntFocus.Win]::SetAppIdentity($script:conHwnd, $null, $null, $null, $null) | Out-Null
    } catch {}
}
Set-MenuIdentity

# The taskbar steps behind a fullscreen window by spotting it for itself -
# but only for a window it has tracked all along. The player takes the
# menu's button away while a film is up and gives it back after (see
# Show-MenuWindow), and the re-added button comes back without that: the
# taskbar sat on top of the fullscreen menu after every fullscreen film
# (reported 2026-10-02, v1.5.0). So say it outright, and keep saying the
# truth - every display-mode change comes through Set-ConsoleFullscreen or
# Set-ConsoleWindowed, conhost's own Alt+Enter included (Sync-DisplayMode),
# and a mark left on a windowed menu would hide the taskbar behind it.
function Set-TaskbarFullscreen([bool]$full) {
    if ($script:conHwnd -eq [IntPtr]::Zero) { return }
    try { [CLIntFocus.Win]::TaskbarFullscreen($script:conHwnd, $full) } catch {}
}

# Is the console genuinely off-screen? Losing the foreground is NOT
# enough: Steam's small "preparing to launch" dialog takes the foreground
# while the fullscreen console is still visible behind it (painting then
# flashed WELCOME BACK over the LAUNCHING screen mid-launch, v0.2.14 bug).
# Off-screen = minimised, or the foreground window's rect fully covers
# ours. Comparing two rects from the same DPI-virtualised space is a pure
# read - no pixel placement math; 8px slack absorbs borderless quirks.
function Test-MenuCovered {
    if ($script:conHwnd -eq [IntPtr]::Zero) { return $false }
    try {
        if ([CLIntFocus.Win]::IsIconic($script:conHwnd)) { return $true }
        # Hidden outright (a windowed film does that - see Player.ps1) is
        # as off-screen as it gets, wherever the film's window has been
        # dragged to since.
        if (-not [CLIntFocus.Win]::IsWindowVisible($script:conHwnd)) { return $true }
        $fg = [CLIntFocus.Win]::GetForegroundWindow()
        if ($fg -eq $script:conHwnd -or $fg -eq [IntPtr]::Zero) { return $false }
        $rf = New-Object CLIntFocus.Win+RECT
        $rc = New-Object CLIntFocus.Win+RECT
        if (-not [CLIntFocus.Win]::GetWindowRect($fg, [ref]$rf))              { return $false }
        if (-not [CLIntFocus.Win]::GetWindowRect($script:conHwnd, [ref]$rc)) { return $false }
        return ($rf.Left -le $rc.Left + 8 -and $rf.Top    -le $rc.Top    + 8 -and
                $rf.Right + 8 -ge $rc.Right -and $rf.Bottom + 8 -ge $rc.Bottom)
    } catch { return $false }
}

# A just-launched game can be denied activation by Windows' focus-steal
# protection and sit invisible BEHIND the fullscreen menu (seen when Steam
# is cold-started silently in the tray). We hold the foreground, so step
# aside: minimise ourselves and Windows activates the game window on top.
#
# Returns whether it actually stepped aside, and the callers stop asking
# once it has. Stepping aside is a one-shot courtesy, not a policy: after
# the first minimise, a console holding the foreground again means the
# USER put it there (the menu key, the taskbar), and re-minimising it made
# the menu look impossible to bring back for as long as the game dawdled
# over claiming a window - restore, half a second, gone again. The latch
# in Wait-ForGameExit can't cover this on its own: after we minimise, the
# foreground is allowed to sit on nothing at all (a game still loading has
# no window to give it to), and a null foreground sets no latch.
function Hide-MenuForGame {
    if ($script:conHwnd -eq [IntPtr]::Zero) { return $false }
    try {
        if ([CLIntFocus.Win]::GetForegroundWindow() -eq $script:conHwnd) {
            [CLIntFocus.Win]::ShowWindow($script:conHwnd, 6) | Out-Null   # SW_MINIMIZE
            return $true
        }
    } catch {}
    return $false
}

# Bring the menu back after a game/video: un-minimise only if we stepped
# aside (SW_RESTORE on a non-iconic window would drop the fullscreen
# display mode), then take the foreground back.
function Show-MenuWindow {
    if ($script:conHwnd -ne [IntPtr]::Zero) {
        try {
            # The built-in player HIDES this window outright while it plays
            # windowed - the windowed film "is" CLInt, see Player.ps1 - and
            # re-shows it on its own way out. But a killed player cleans up
            # nothing, so coming back always starts from a show; a no-op
            # whenever the window was never hidden.
            if (-not [CLIntFocus.Win]::IsWindowVisible($script:conHwnd)) {
                [CLIntFocus.Win]::ShowWindow($script:conHwnd, 5) | Out-Null   # SW_SHOW
            }
            if ([CLIntFocus.Win]::IsIconic($script:conHwnd)) {
                [CLIntFocus.Win]::ShowWindow($script:conHwnd, 9) | Out-Null   # SW_RESTORE
            }
            # Same story for the taskbar button: the player takes this
            # window's button away while a film is up, so the film's own
            # is the only CLInt down there, and gives it back as it
            # leaves. A killed player gives nothing back.
            if ($script:tabRestore) {
                $script:tabRestore = $false
                try { [CLIntFocus.Win]::TaskbarTab($script:conHwnd, $true) } catch {}
                # ...and a re-added button no longer knows the window is
                # fullscreen - see Set-TaskbarFullscreen. Read off the
                # glass: the mode may have changed while the film was up.
                # The player marks the button itself as it hands it back
                # (its Set-MenuTab) - by here the film has been gone a
                # third of a second, and the taskbar spent it on top of
                # the menu (v1.5.1). This is the net for a killed player.
                $dm = [uint32]0
                if ([CLI.Native]::GetConsoleDisplayMode([ref]$dm)) { Set-TaskbarFullscreen ([bool]($dm -band 1)) }
            }
            [CLIntFocus.Win]::SetForegroundWindow($script:conHwnd) | Out-Null
        } catch {}
    }
    # AppActivate by OWN PID, never by title - other consoles can share it.
    try { (New-Object -ComObject WScript.Shell).AppActivate($PID) | Out-Null } catch {}
    # A restore can land the window at the minimize PARKING coordinates
    # (-21333,-21333 on this box), "restored" yet off every monitor - see
    # Repair-MenuWindow for how conhost gets there. Re-entering fullscreen
    # mode both repositions the window and repairs the placement it saved.
    try {
        if (-not [CLIntFocus.Win]::IsIconic($script:conHwnd) -and
            [CLIntFocus.Win]::MonitorFromWindow($script:conHwnd, 0) -eq [IntPtr]::Zero) {   # MONITOR_DEFAULTTONULL
            Set-ConsoleFullscreen
        }
    } catch {}
    # Coming back from a game or video is a display transition too - a
    # resolution change while the console was covered can strand a ghost
    # scrollbar strip. Come back to a freshly painted surface.
    Hide-Scrollbars -Repaint
}

# Minimizing the console while conhost's fullscreen display mode is on
# poisons its restore state (measured live, v1.2.11): the first taskbar
# click is EATEN - conhost drops out of fullscreen mode but stays
# minimized (the icon just flickers) - and the next restore, from any
# path, parks the window at the minimize coordinates and then saves
# those as its normal placement, so it is alive, "restored", and
# invisible forever. The hotkey never hit this because SW_RESTORE while
# the mode is still fullscreen makes conhost reassert the fullscreen
# rect; only the taskbar's SC_RESTORE corrupts. Called from the idle
# tick in Read-InputKey, so both poison stages self-heal within ~300ms:
# a minimized-in-fullscreen menu whose mode flips off while still
# minimized can only mean a taskbar click was eaten - finish the
# restore it asked for. A minimized window reports the monitor of its
# restore position, so the off-screen check can't misfire on a normal
# minimize.
$script:fsWhileIconic = $false
function Repair-MenuWindow {
    if ($script:conHwnd -eq [IntPtr]::Zero) { return }
    try {
        if ([CLIntFocus.Win]::IsIconic($script:conHwnd)) {
            $mode = [uint32]0
            [CLI.Native]::GetConsoleDisplayMode([ref]$mode) | Out-Null
            if ($mode -band 1) { $script:fsWhileIconic = $true }
            elseif ($script:fsWhileIconic) {
                $script:fsWhileIconic = $false
                Show-MenuWindow        # restore + focus; its off-screen check
                Set-ConsoleFullscreen  # may have run, but this pins the mode
            }
        } else {
            $script:fsWhileIconic = $false
            if ([CLIntFocus.Win]::MonitorFromWindow($script:conHwnd, 0) -eq [IntPtr]::Zero) {
                Set-ConsoleFullscreen
                Show-MenuWindow
            }
        }
    } catch {}
}

# The display mode as the WINDOW has it, which is not always what the
# script last set - conhost owns Alt+Enter (see Sync-DisplayMode below).
# Callers about to ACT on the mode refresh the flag first, so they act on
# the glass rather than on a value something else changed behind them.
# Just the flag: no font, no grid, no redraw - that is Sync-DisplayMode's
# job, and these callers are mid-launch or mid-return with a screen of
# their own up.
function Update-DisplayModeFlag {
    try {
        $dm = [uint32]0
        if ([CLI.Native]::GetConsoleDisplayMode([ref]$dm)) {
            $script:isFullscreen = [bool]($dm -band 1)
        }
    } catch {}
}

# Alt+Enter is conhost's OWN fullscreen toggle: it flips the display mode
# without a keypress ever reaching the script, so the font and grid work
# the Set-Console* functions do never runs - a menu Alt+Entered into
# fullscreen kept the miniature's small glyphs (reported 2026-08-18).
# Called from the idle tick: when the real mode disagrees with the flag,
# finish the job exactly as if the SETTINGS toggle had been pressed -
# same font, same grid, same saved choice. Skipped while minimized or
# hidden (a minimized fullscreen console drops its mode transiently - see
# Repair-MenuWindow - and must not be "fixed" into a windowed one) and
# inside modals (their overlay must not get a main-screen repaint).
function Sync-DisplayMode {
    try {
        if ($script:inModal -or $script:conHwnd -eq [IntPtr]::Zero) { return }
        if ([CLIntFocus.Win]::IsIconic($script:conHwnd)) { return }
        if (-not [CLIntFocus.Win]::IsWindowVisible($script:conHwnd)) { return }
        $m = [uint32]0
        if (-not [CLI.Native]::GetConsoleDisplayMode([ref]$m)) { return }
        if ([bool]($m -band 1) -eq $script:isFullscreen) { return }
        if ($m -band 1) { Set-ConsoleFullscreen } else { Set-ConsoleWindowed }
        $settings['Fullscreen'] = $script:isFullscreen
        Save-Settings
        Get-Layout
        Draw-All
    } catch {}
}

# The scrollbar defences live in Read-InputKey's 300ms idle tick, which never
# runs while the script is blocked waiting on another window or process - and
# that is exactly when the user is LOOKING at the other window, with the menu
# exposed behind or beside it. A bar born there (a fullscreen transition that
# settled late, a game changing the display mode) used to sit on screen for
# the whole wait, because nothing was left running to remove it (seen live
# 2026-08-03: menu launched a shortcut seconds after startup and the startup
# bar stayed up for the entire Wait-ForOpenedWindow). One cheap guard for the
# wait loops: pin buffer == window, then Hide-Scrollbars - which repaints
# only when it really removed a bar, so a quiet tick costs two API reads.
function Protect-CoveredMenu {
    try {
        $cw = [Console]::WindowWidth
        $ch = [Console]::WindowHeight
        if ([Console]::BufferWidth -ne $cw -or [Console]::BufferHeight -ne $ch) {
            $Host.UI.RawUI.BufferSize = New-Object System.Management.Automation.Host.Size($cw, $ch)
        }
    } catch {}
    Hide-Scrollbars
}

# Pin the menu above everything else, or let it back down again.
#
# Handing the Steam client a command means running steam.exe, and that
# raises its window - the URL protocol is the only way to talk to a running
# Steam without doing so, and it has nothing for uninstalling. Steam still
# comes up, but behind a topmost menu, so the user never sees it: no flash
# of the store, no wondering what just happened. NOACTIVATE, so this alone
# never moves the focus around.
function Set-MenuTopmost([bool]$on) {
    if ($script:conHwnd -eq [IntPtr]::Zero) { return }
    try {
        $after = if ($on) { [IntPtr](-1) } else { [IntPtr](-2) }   # HWND_TOPMOST / HWND_NOTOPMOST
        # SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE
        [CLIntFocus.Win]::SetWindowPos($script:conHwnd, $after, 0, 0, 0, 0, 0x0013) | Out-Null
    } catch {}
}

# Steam's on-screen window belongs to steamwebhelper, not steam.exe, and
# only one of the several helper processes owns it - which is why looking
# for it on the 'steam' process finds nothing. Recorded before we hand the
# client a command so that a Steam the user already had open is left alone;
# only a window that appears because of us gets put away again.
function Get-SteamWindows {
    $set = @{}
    try {
        foreach ($p in (Get-Process -Name 'steamwebhelper', 'steam' -ErrorAction SilentlyContinue)) {
            try {
                $p.Refresh()
                $w = $p.MainWindowHandle
                if ($w -ne [IntPtr]::Zero -and [CLIntFocus.Win]::IsWindowVisible($w)) { $set[[int64]$w] = $true }
            } catch {}
        }
    } catch {}
    return $set
}
# Put back exactly what was not there before. Hiding is what Steam itself
# does when closed to the tray, so a client that was in the tray goes back
# to the tray rather than being left minimised on the taskbar. Every window
# put away is remembered, because one of them may turn out to be a question
# for the user rather than a window Steam merely felt like showing.
$script:steamHidden = @{}
function Hide-NewSteamWindows($before) {
    try {
        foreach ($w in (Get-SteamWindows).Keys) {
            if (-not $before[$w]) {
                try {
                    [CLIntFocus.Win]::ShowWindow([IntPtr]$w, 0) | Out-Null   # SW_HIDE
                    $script:steamHidden[$w] = $true
                } catch {}
            }
        }
    } catch {}
}
# Hand back everything we hid. Used the moment it turns out this client
# wants an answer after all: its dialog must not be sitting hidden because
# we tidied it away a second earlier.
function Restore-HiddenSteamWindows {
    foreach ($w in @($script:steamHidden.Keys)) {
        try { [CLIntFocus.Win]::ShowWindow([IntPtr]$w, 5) | Out-Null } catch {}   # SW_SHOW
    }
    $script:steamHidden = @{}
}

# Get out of the way of a window that is about to open behind us. Steam's
# uninstall prompt is the case that needs it: a maximised menu would hide
# the very dialog the user has to answer.
function Hide-MenuWindow {
    if ($script:conHwnd -ne [IntPtr]::Zero) {
        try { [CLIntFocus.Win]::ShowWindow($script:conHwnd, 6) | Out-Null } catch {}   # SW_MINIMIZE
    }
}

# The WELCOME BACK landing screen. Painted by Wait-ForGameExit WHILE the
# game still runs (the console sits hidden behind it showing the stale
# LAUNCHING screen, and the instant the game window closes Windows exposes
# whatever is painted): pre-painting means no exit-detection latency can
# flash the launch screen at the user. Also called after the wait returns
# for the rare run where the game never took the screen at all.
function Draw-LandingScreen($g, [DateTime]$t0) {
    $mins = [int][Math]::Floor(([DateTime]::Now - $t0).TotalMinutes)
    $dur  = if (-not $script:sessionTimeOn) { '' }
            elseif ($mins -ge 60) { "played for $([Math]::Floor($mins / 60))h $($mins % 60)m" }
            elseif ($mins -ge 1)  { "played for $mins min" }
            else                  { '' }
    Clear-Host
    Write-Host ""
    Write-Host "      _" -ForegroundColor $theme.Accent
    Write-Host "     /^\      WELCOME BACK" -ForegroundColor $theme.Accent
    Write-Host "    |___|" -ForegroundColor $theme.Accent
    Write-Host "    |   |     $($g.Name)" -ForegroundColor $theme.Logo
    Write-Host "    |___|     $dur" -ForegroundColor $theme.Accent
    Write-Host "   /|   |\    GG o7" -ForegroundColor $theme.Info
    Write-Host "__/_|___|_\__" -ForegroundColor $theme.Info
    Write-Host ""
}

# VLC's flavour of the same idea, for the same reason. A video the user
# bailed out of never got a wrap, so say so - the caller decides which,
# and the pre-paint can only assume the whole thing was watched.
function Draw-WrapScreen([string]$name, [bool]$done = $true) {
    $head = if ($done) { "THAT'S A WRAP" } else { 'TO BE CONTINUED...' }
    Clear-Host
    Write-Host ""
    Write-Host "     _____" -ForegroundColor $theme.Accent
    Write-Host "    | |[] |    $head" -ForegroundColor $theme.Accent
    Write-Host "    |_|___|    $name" -ForegroundColor $theme.Logo
    Write-Host ""
}

# --- Mouse input (optional, SETTINGS toggle) ----------------------------
# conhost reports mouse activity as INPUT_RECORDs in CELL coordinates -
# the same units everything is drawn in, so no pixel math and no DPI
# involvement. Quick-Edit mode must be off while mouse input is on (it
# swallows every event for text selection); it is put back when the
# toggle is turned off.
$script:mouseOk = $false
try {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace CLIntMouse {
    [StructLayout(LayoutKind.Explicit)]
    public struct Rec {
        [FieldOffset(0)]  public ushort EventType;   // 1 = key, 2 = mouse
        [FieldOffset(4)]  public short  X;           // cell coords
        [FieldOffset(6)]  public short  Y;
        [FieldOffset(8)]  public uint   Btn;         // bit 0 = left; wheel delta in the high word
        [FieldOffset(12)] public uint   Ctrl;
        [FieldOffset(16)] public uint   Flags;       // 0 press/release, 1 move, 2 double-click, 4 wheel
    }
    public static class Win {
        [DllImport("kernel32.dll")] public static extern IntPtr GetStdHandle(int h);
        [DllImport("kernel32.dll")] public static extern bool GetConsoleMode(IntPtr h, out uint mode);
        [DllImport("kernel32.dll")] public static extern bool SetConsoleMode(IntPtr h, uint mode);
        [DllImport("kernel32.dll")] public static extern bool GetNumberOfConsoleInputEvents(IntPtr h, out uint n);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern bool PeekConsoleInput(IntPtr h, out Rec r, uint len, out uint read);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern bool ReadConsoleInput(IntPtr h, out Rec r, uint len, out uint read);
    }
}
'@
    $script:mouseOk = $true
} catch {}
$script:mouseLeftWas = $false   # last seen left-button state, for press-edge detection
$script:mouseRightWas = $false  # same for the right button, which opens the item menu
$script:wheelY = -1             # pointer row at the last wheel notch
$script:wheelSteps = 1          # notches collapsed into that one event
# Pointer cell last seen, and whether hover is currently muted. conhost
# reports a MOUSE_MOVED record for pointer movement far finer than one
# cell, so a pointer merely resting on the list keeps re-announcing the
# row it is already on - which yanked the cursor back every time the pad
# or the arrow keys moved it. Any non-mouse input mutes hover; it comes
# back the moment the pointer genuinely changes cell.
$script:mouseCellX = -1; $script:mouseCellY = -1
$script:hoverMuted = $false
$script:tabHit = @()            # tab-bar extents recorded by Draw-All: (x0, x1, index)
# Modal mouse map: a modal publishes where its list rows sit (top row,
# scroll offset, visible row count, entry count) and handles the
# 'MouseHover'/'MouseClick' pseudo-keys Read-MouseEvent returns, with the
# hit index in modalHover. modalTop -1 = no mouse map (keyboard-only modal).
$script:modalTop = -1; $script:modalOff = 0; $script:modalRows = 0
$script:modalCount = 0; $script:modalHover = -1

function Set-MouseMode([bool]$on) {
    if (-not $script:mouseOk) { return }
    try {
        # $hin, NOT $h: locals are visible to every function called beneath
        # them (dynamic scoping) and names are case-insensitive, so a $h
        # here would shadow the script's $H (window height) for callees -
        # that exact collision broke Get-Layout once. Same rule as $w/$W.
        $hin = [CLIntMouse.Win]::GetStdHandle(-10)
        $mode = [uint32]0
        if (-not [CLIntMouse.Win]::GetConsoleMode($hin, [ref]$mode)) { return }
        $mode = if ($on) { ($mode -bor 0x0090) -band 0xFFFFFFBF }   # +mouse +extended-flags, -quick-edit
                else     { ($mode -bor 0x00C0) -band 0xFFFFFFEF }   # -mouse, quick-edit back on
        [CLIntMouse.Win]::SetConsoleMode($hin, [uint32]$mode) | Out-Null
    } catch { $script:mouseOk = $false }
}

# The mascot catalog. Every tab shows one of these; a tab's icon can be
# chosen in SETTINGS (stored as "Icon": "<name>" in settings.json) or is
# auto-assigned: the classic face for the first tab of its type, then the
# first unused face from the pool. 'robot' is reserved for SETTINGS.
$mascots = [ordered]@{
    rocket = @(
    '    /\'
    '   /##\'
    '  / o o \'
    '  | \_/ |'
    ' /|#####|\'
    '   ^^ ^^'
    )
    handheld = @(
    '.---------.'
    '| .-----. |'
    '|+| o o |b|'
    '| | \_/ |a|'
    '| ''-----'' |'
    '''---------'''
    )
    vhs = @(
    '.----------.'
    '| (o)  (o) |'
    '|   \__/   |'
    '| [======] |'
    '''----------'''
    )
    alien = @(
    '    \|/'
    '   .---.'
    '  / o o \'
    '  | \_/ |'
    '   \___/'
    )
    ufo = @(
    '     ___'
    '   /o o o\'
    '   \  -  /'
    '  /=======\'
    '   ~ ~ ~ ~'
    )
    cat = @(
    '   /\___/\'
    '  ( o   o )'
    '  (  \_/  )'
    '   -------'
    )
    ghost = @(
    '   .---.'
    '  / o o \'
    '  | \_/ |'
    '  |/\/\/|'
    )
    slime = @(
    '     ____'
    '   /      \'
    '  |  o  o  |'
    '  |  \__/  |'
    '   \______/'
    )
    planet = @(
    '      ___'
    '    / o o \'
    ' --(  \_/  )--'
    '     \___/'
    )
    robot = @(
    '    ___'
    '  .[___].'
    '  | o o |'
    '  | \_/ |'
    '  ''-----'''
    )
}
$typeMascot   = @{ Steam = 'rocket'; Shortcuts = 'handheld'; Files = 'vhs'; Local = 'ghost'; Settings = 'robot' }
$extraMascots = @('alien', 'ufo', 'cat', 'ghost', 'slime', 'planet')

# Color themes: every drawing call reads $theme, so switching is instant.
# Selected in SETTINGS, stored as "Theme" in settings.json. Bg is the
# console's own background - nothing else in the app passes one, so it is
# what Clear-Host fills with and what every unpainted cell shows.
#
# A theme may also carry a Palette: <console colour name> -> 0xRRGGBB, which
# repaints those entries of THIS console's 16-colour table while the theme is
# active (see Set-ConsolePalette). The 16 names are all the console can draw,
# and the two that these themes want as a full-screen background are wrong at
# that size whatever scheme the window came with: DarkBlue is #000080 on the
# legacy palette and #0037DA on Campbell (today's conhost default) - navy or
# electric, both too much across a whole screen - and White is #F2F2F2/#FFFFFF,
# a torch in a dark room. Softening happens in the palette rather than by
# picking another name, because there IS no softer name. Bonus: pinning the
# RGB means these two themes look the same on every machine instead of
# inheriting whatever scheme that console was configured with.
$themes = [ordered]@{
    classic    = @{ Bg = 'Black';    Accent = 'Cyan';     Logo = 'Magenta';     Info = 'DarkCyan';    Hint = 'DarkGray'; Text = 'Gray';  Bright = 'White';    Notice = 'Yellow';  Scroll = 'DarkMagenta'; SelFg = 'Black' }
    vapor      = @{ Bg = 'Black';    Accent = 'Magenta';  Logo = 'Cyan';        Info = 'DarkMagenta'; Hint = 'DarkGray'; Text = 'Gray';  Bright = 'White';    Notice = 'Yellow';  Scroll = 'DarkCyan';    SelFg = 'Black' }
    matrix     = @{ Bg = 'Black';    Accent = 'Green';    Logo = 'DarkGreen';   Info = 'DarkGreen';   Hint = 'DarkGray'; Text = 'Gray';  Bright = 'Green';    Notice = 'Yellow';  Scroll = 'DarkGreen';   SelFg = 'Black' }
    amber      = @{ Bg = 'Black';    Accent = 'Yellow';   Logo = 'DarkYellow';  Info = 'DarkYellow';  Hint = 'DarkGray'; Text = 'Gray';  Bright = 'Yellow';   Notice = 'Red';     Scroll = 'DarkYellow';  SelFg = 'Black' }
    arctic     = @{ Bg = 'Black';    Accent = 'White';    Logo = 'Cyan';        Info = 'DarkCyan';    Hint = 'DarkGray'; Text = 'Gray';  Bright = 'White';    Notice = 'Yellow';  Scroll = 'DarkCyan';    SelFg = 'Black' }
    powershell = @{ Bg = 'DarkBlue'; Accent = 'Yellow';   Logo = 'White';       Info = 'Cyan';        Hint = 'DarkGray'; Text = 'Gray';  Bright = 'White';    Notice = 'Yellow';  Scroll = 'DarkCyan';    SelFg = 'DarkBlue'
                    # A muted slate navy in place of the electric stock blue -
                    # still unmistakably the PowerShell blue, minus the glare.
                    # DarkBlue is also this theme's SelFg, so the text on the
                    # yellow selection bar softens with it. Cyan/DarkCyan come
                    # down to match (stock cyan on navy vibrates), the yellow
                    # goes to a warm gold, and DarkGray lifts to a cool grey -
                    # stock #767676 on navy is too dim to read the hint row.
                    Palette = @{ DarkBlue = 0x1E3350; Cyan = 0x7FC8D8; DarkCyan = 0x4E8C99; Yellow = 0xF2C55C; DarkGray = 0x8C97A8 } }
    paper      = @{ Bg = 'White';    Accent = 'DarkBlue'; Logo = 'DarkMagenta'; Info = 'DarkCyan';    Hint = 'DarkGray'; Text = 'Black'; Bright = 'DarkBlue'; Notice = 'DarkRed'; Scroll = 'DarkMagenta'; SelFg = 'White'
                    # Warm off-white instead of stock white, and ink rather
                    # than pure black on top of it - paper, not a lightbulb.
                    # White is also SelFg here, so the text on the blue
                    # selection bar picks up the same off-white. The rest are
                    # pulled down to printed-ink weight: stock DarkCyan and
                    # DarkMagenta are bright screen colours that wash out on a
                    # light page, and stock DarkRed is a fire alarm.
                    Palette = @{ White = 0xF2EDE3; Black = 0x1F1D1A; DarkBlue = 0x2B4C7E; DarkGray = 0x6B6660
                                 DarkCyan = 0x2F7C8C; DarkMagenta = 0x7A3E86; DarkRed = 0xA83A32 } }
}
$themeName = if ($settings['Theme'] -and $themes.Contains([string]$settings['Theme'])) { [string]$settings['Theme'] } else { 'classic' }
$theme = $themes[$themeName]
# The console's colours as we found them, so quitting hands the window
# back unchanged - a theme with a background repaints the whole buffer.
# Black is enum 0, so these are compared against $null, never truthiness.
$origFg = $null; $origBg = $null
try { $origFg = $Host.UI.RawUI.ForegroundColor; $origBg = $Host.UI.RawUI.BackgroundColor } catch {}

# --- Console palette (v1.1.5) -------------------------------------------
# The RGB behind each of the 16 colour names, for THIS console window only,
# via CONSOLE_SCREEN_BUFFER_INFO_EX. A ConsoleColor's enum value IS its index
# in that table (both are the attribute bits: DarkBlue = FOREGROUND_BLUE = 1,
# DarkRed = FOREGROUND_RED = 4, ...), so no mapping table is needed.
#
# Two traps in this API, both handled below: COLORREF is 0x00BBGGRR, so the
# bytes are the reverse of the 0xRRGGBB literals the themes are written in;
# and SetConsoleScreenBufferInfoEx reads srWindow as an INCLUSIVE rect while
# Get hands one back EXCLUSIVE - passing it straight through shrinks the
# window by a row and a column every single call.
try {
    Add-Type -Namespace CLIntPal -Name Win -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)] public struct COORD { public short X; public short Y; }
[StructLayout(LayoutKind.Sequential)] public struct SMALL_RECT { public short Left; public short Top; public short Right; public short Bottom; }
[StructLayout(LayoutKind.Sequential)] public struct BUFINFOEX {
    public uint cbSize; public COORD dwSize; public COORD dwCursorPosition; public ushort wAttributes;
    public SMALL_RECT srWindow; public COORD dwMaximumWindowSize; public ushort wPopupAttributes;
    public bool bFullscreenSupported;
    [MarshalAs(UnmanagedType.ByValArray, SizeConst = 16)] public uint[] ColorTable; }
[DllImport("kernel32.dll")] public static extern IntPtr GetStdHandle(int n);
[DllImport("kernel32.dll", SetLastError = true)] public static extern bool GetConsoleScreenBufferInfoEx(IntPtr h, ref BUFINFOEX i);
[DllImport("kernel32.dll", SetLastError = true)] public static extern bool SetConsoleScreenBufferInfoEx(IntPtr h, ref BUFINFOEX i);
'@
} catch {}

function Get-ConsolePalette {
    try {
        $info = New-Object CLIntPal.Win+BUFINFOEX
        $info.cbSize = [System.Runtime.InteropServices.Marshal]::SizeOf($info)
        $h = [CLIntPal.Win]::GetStdHandle(-11)
        if (-not [CLIntPal.Win]::GetConsoleScreenBufferInfoEx($h, [ref]$info)) { return $null }
        return $info.ColorTable.Clone()
    } catch { return $null }
}

# $table = the full 16-entry COLORREF array to install (as handed out by
# Get-ConsolePalette), or $null to do nothing.
function Set-ConsolePaletteTable($table) {
    if (-not $table) { return }
    try {
        $info = New-Object CLIntPal.Win+BUFINFOEX
        $info.cbSize = [System.Runtime.InteropServices.Marshal]::SizeOf($info)
        $h = [CLIntPal.Win]::GetStdHandle(-11)
        if (-not [CLIntPal.Win]::GetConsoleScreenBufferInfoEx($h, [ref]$info)) { return }
        $info.ColorTable = $table
        $r = $info.srWindow
        # NB [int16], NOT [short] - PowerShell has no [short] accelerator, and
        # the resulting "Unable to find type" lands in the catch below, so the
        # whole palette silently does nothing (cost an hour once).
        $r.Right = [int16]($r.Right + 1); $r.Bottom = [int16]($r.Bottom + 1)   # see the note above
        $info.srWindow = $r
        [CLIntPal.Win]::SetConsoleScreenBufferInfoEx($h, [ref]$info) | Out-Null
    } catch {}
}

# The palette as the window was handed to us, so quitting puts it back (a dev
# shell keeps its own look, same reasoning as $origFg/$origBg above).
$origPalette = Get-ConsolePalette

# Install the stock palette plus this theme's overrides. Always starts from
# $origPalette, so switching from paper to classic drops paper's off-white
# rather than leaving it behind for the next theme to inherit.
function Set-ConsolePalette($overrides) {
    if (-not $script:origPalette) { return }
    $table = $script:origPalette.Clone()
    if ($overrides) {
        foreach ($name in $overrides.Keys) {
            try {
                $i = [int][System.ConsoleColor]$name
                $rgb = [int]$overrides[$name]
                # 0xRRGGBB -> COLORREF 0x00BBGGRR
                $table[$i] = [uint32]((($rgb -band 0xFF) -shl 16) -bor ($rgb -band 0xFF00) -bor (($rgb -shr 16) -band 0xFF))
            } catch {}
        }
    }
    Set-ConsolePaletteTable $table
}

# Apply the current theme's console colours. Only takes effect on cells
# painted after it, so every caller follows it with a full redraw.
function Set-ThemeColors {
    # Palette first: it repaints cells already on screen with the new RGBs,
    # so doing it after the fg/bg set would flash the stock colour.
    Set-ConsolePalette $script:theme.Palette
    try {
        $Host.UI.RawUI.BackgroundColor = $script:theme.Bg
        $Host.UI.RawUI.ForegroundColor = $script:theme.Text
    } catch {}
}

# --- Handing the theme to the built-in player ---------------------------
# The player draws CLInt's look on a WinForms window, so it needs RGB where
# everything here uses colour NAMES. Resolve each one exactly the way the
# screen resolves it - this theme's palette override if it has one, else
# whatever this console's table actually holds - and the overlay comes out
# the colour the menu was a second earlier, on this machine, including the
# two themes that repaint their own background.
#
# Only reached if the console API is unavailable and the theme has no
# opinion: Campbell, conhost's default scheme since 2017.
$stockRgb = @{
    Black = 0x0C0C0C; DarkBlue = 0x0037DA; DarkGreen = 0x13A10E; DarkCyan = 0x3A96DD
    DarkRed = 0xC50F1F; DarkMagenta = 0x881798; DarkYellow = 0xC19C00; Gray = 0xCCCCCC
    DarkGray = 0x767676; Blue = 0x3B78FF; Green = 0x16C60C; Cyan = 0x61D6D6
    Red = 0xE74856; Magenta = 0xB4009E; Yellow = 0xF9F1A5; White = 0xF2F2F2
}
function Get-ColorRgb([string]$name) {
    if ($script:theme.Palette -and $script:theme.Palette.ContainsKey($name)) {
        return [int]$script:theme.Palette[$name]
    }
    if ($script:origPalette) {
        try {
            # COLORREF 0x00BBGGRR -> 0xRRGGBB, the reverse of Set-ConsolePalette
            $c = [int]$script:origPalette[[int][System.ConsoleColor]$name]
            return [int]((($c -band 0xFF) -shl 16) -bor ($c -band 0xFF00) -bor (($c -shr 16) -band 0xFF))
        } catch {}
    }
    if ($script:stockRgb.ContainsKey($name)) { return [int]$script:stockRgb[$name] }
    return 0xCCCCCC
}

# Role=RRGGBB pairs for Player.ps1's -Theme. No spaces, so it travels as a
# single argument without quoting.
function Get-ThemeRgbArg {
    $roles = @('Bg', 'Accent', 'Logo', 'Info', 'Hint', 'Text', 'Bright', 'Notice')
    return (($roles | ForEach-Object { '{0}={1:X6}' -f $_, (Get-ColorRgb $script:theme[$_]) }) -join ',')
}

# Text size (SETTINGS): font heights in scaled pixels, so the visual size
# follows the user's display scale like every other app. Medium is the
# 28px the app has always used.
$textSizes = [ordered]@{ small = 20; medium = 28; large = 34 }
# Windowed mode (the SETTINGS toggle) keeps fullscreen's grid and scales
# the font down by this instead, so the window is a smaller picture of
# the same menu - see Set-ConsoleWindowed. The window ends up covering
# about this fraction of the screen in each direction.
$windowedFontScale = 0.75
$textSizeName = if ($settings['TextSize'] -and $textSizes.Contains([string]$settings['TextSize'])) { [string]$settings['TextSize'] } else { 'medium' }

# --- Button hints (SETTINGS) --------------------------------------------
# Which buttons the on-screen hint rows name. CLInt is built to be driven
# from the couch, so the gamepad set is the default - but every one of these
# rows is also the only place the keyboard equivalents are written down, and
# at a desk the controller names are noise. One setting covers every hint in
# the app, the built-in player's row included, which is why the choice
# travels to Player.ps1 on its command line.
#
# Only the button NAMES move between the two sets; the verb after them
# ("launch", "cancel") is the same either way. That keeps each hint one
# string with tokens in it rather than two strings that drift apart the
# first time someone edits one and forgets the other.
#
# The names are the real bindings, checked against the input handlers:
# Enter launches, Esc goes back, the arrows move AND switch tabs, and F5 is
# what the gamepad's RB arrives as.
$hintWords = @{
    gamepad  = @{ Move = 'D-pad: move';  Tab = '</>: switch tab'; A = 'A';     B = 'B'
                  RB   = 'RB';           EnterA = 'Enter/A';      EscB = 'Esc/B'; Y = 'Y' }
    keyboard = @{ Move = 'Arrows: move'; Tab = 'Left/Right: tab'; A = 'Enter'; B = 'Esc'
                  RB   = 'F5';           EnterA = 'Enter';        EscB = 'Esc';   Y = 'M' }
}
$controlHints = if ([string]$settings['ButtonHints'] -eq 'keyboard') { 'keyboard' } else { 'gamepad' }

function Hint([string]$s) {
    $w = $script:hintWords[$script:controlHints]
    foreach ($k in $w.Keys) { $s = $s.Replace('{' + $k + '}', $w[$k]) }
    return $s
}

# Behaviour toggles (all in SETTINGS). Clock/battery/recently-played
# default on; the launch-time update check is opt-in.
$showClock       = $settings['ShowClock']       -ne $false
$showBattery     = $settings['ShowBattery']     -ne $false
$recentEnabled   = $settings['Recent']          -ne $false
$groupNonSteam   = $settings['GroupNonSteam']   -eq $true
$playtimeEnabled = $settings['Playtime']        -ne $false
$offlinePlaytime = $settings['OfflinePlaytime'] -ne $false
$sessionTimeOn   = $settings['SessionTime']     -ne $false
$autoCheck       = $settings['AutoUpdateCheck'] -eq $true
$mouseEnabled    = $settings['Mouse']           -ne $false
$hoverTabs       = $settings['HoverTabs']       -eq $true

# --- Launch at startup (SETTINGS toggle, off unless turned on) ----------
# An HKCU Run entry, not a Startup-folder shortcut, for the same reason
# the hotkey's logon entry is one (see Install.ps1): GetFolderPath can
# hand back '' for the Startup folder. The entry itself is the setting -
# nothing in settings.json - so the row always shows what Windows will
# actually do at sign-in, and a settings reset leaves it alone just like
# the hotkey's entry.
$autoStartRunKey  = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$autoStartRunName = 'CLInt'
function Register-AutoStart {
    # Same invocation as the desktop shortcut: Launch.ps1 under a hidden
    # powershell, which starts conhost fullscreen and foregrounds it.
    $cmd = "`"$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe`" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$(Join-Path $script:rootDir 'Launch.ps1')`""
    if (-not (Test-Path $script:autoStartRunKey)) { New-Item $script:autoStartRunKey -Force | Out-Null }
    Set-ItemProperty $script:autoStartRunKey -Name $script:autoStartRunName -Value $cmd
}
function Unregister-AutoStart {
    Remove-ItemProperty $script:autoStartRunKey -Name $script:autoStartRunName -Force -ErrorAction SilentlyContinue
}
$autoStart = $null -ne (Get-ItemProperty $autoStartRunKey -Name $autoStartRunName -ErrorAction SilentlyContinue)
# A moved CLInt folder would leave the entry aimed at the old path, so
# re-assert the current one while the toggle is on. Gated on Launch.ps1
# actually being there: the flat test-harness copy has none, and must
# never rewrite the real machine's entry to point at itself.
if ($autoStart -and (Test-Path (Join-Path $script:rootDir 'Launch.ps1'))) {
    try { Register-AutoStart } catch {}
}
$inModal = $false        # modals suppress the idle clock/battery repaint
$batteryPct = -1
$batteryNext = 0
$tdpNowW = -1            # live TDP watts (Motion Assistant machines only)
$statusLast = ''
$statusDrawnLen = 0      # width of the last corner draw, for clean blanking
$statusReserved = 0      # corner columns the tab bar left free at last full draw
$updateNoticeShown = $false

# Recently played: recent.json maps a game key (AppId / local:<name>) to
# the time it was last played, which is all the ordering needs. Playtime
# is Steam's to report - see Get-SteamPlaytime. Only touched while the
# feature is enabled.
#
# "Recently" is a window, not "ever". Without one the section grew with
# every new game launched until it had swallowed most of the library and
# the A-Z list below it meant nothing - so RecentDays says how far back
# it looks, 0 keeping the old no-limit behaviour for anyone who wants it.
# Entries that fall outside the window are LEFT on disk rather than
# pruned: widening the window brings them back, and a game played again
# next year keeps its old place until Record-Play overwrites it.
$recentDaysOpts = @(1, 3, 7, 14, 30, 0)
$recentDays = 7
# ([int]$null is 0, which is itself a valid option here, so the key has to
# be checked for before it is read - otherwise a fresh install, or any
# install from before this setting existed, would come up with no limit.)
if ($null -ne $settings['RecentDays']) {
    try {
        if ($recentDaysOpts -contains [int]$settings['RecentDays']) {
            $recentDays = [int]$settings['RecentDays']
        }
    } catch {}
}
function Get-RecentDaysLabel([int]$d) {
    if ($d -le 0) { return 'no limit' }
    if ($d -eq 1) { return '1 day' }
    return "$d days"
}
$recentFile = Join-Path $script:dataDir 'recent.json'
$recentMap = @{}
$saved = Read-DataFile $recentFile
if ($saved) { $saved.PSObject.Properties | ForEach-Object { $recentMap[$_.Name] = $_.Value } }
function Save-RecentMap {
    try { Save-DataFile $script:recentFile ([pscustomobject]$script:recentMap | ConvertTo-Json) } catch {}
}
function Record-Play($game) {
    $script:recentMap[[string]$game.AppId] = [pscustomobject]@{
        Last = [DateTime]::Now.ToString('s')
    }
    Save-RecentMap
}
# When this game was last played, by either account of it: our own record
# of launching it, and - for a Steam game - the LastPlayed stamp Steam
# writes for itself, which is the only way a session started from Steam's
# own UI or a desktop shortcut is ever seen. The later of the two wins:
# Steam only flushes localconfig.vdf periodically, so straight after a
# game our own stamp is the fresher one, and days later Steam's may be.
# $null means never played (as far as anything here can tell).
#
# Non-Steam shortcuts have no equivalent anywhere - Steam keeps a block for
# them but writes no LastPlayed into it - so those stay CLInt-only. The
# lookup is skipped for them rather than left to miss, so nothing depends
# on that staying true.
#
# Two tombstones can veto a stamp, and they exist because Steam's record is
# not ours to delete: "remove from recently played" and "clear history"
# would both be powerless against it otherwise - the game would sit back
# down in the section the moment the list was rebuilt. A tombstone hides
# every stamp up to the moment it was written, so a later play always
# brings the game back, however it was started.
$RECENT_CLEARED_KEY = '::cleared'   # not a Steam appid, local:<name> or localgames:<id>
function Get-RecentStamp($game) {
    $best = $null
    $e = $script:recentMap[[string]$game.AppId]
    if ($e) { try { $best = [DateTime]$e.Last } catch {} }
    if ($game.Steam) {
        $t = (Get-SteamLastPlayed)[[string]$game.AppId]
        if ($t) {
            try {
                $s = [DateTimeOffset]::FromUnixTimeSeconds([int64]$t).LocalDateTime
                if (-not $best -or $s -gt $best) { $best = $s }
            } catch {}
        }
    }
    if ($game.Played) {   # a Local tab's row: its own library's record of the same
        try {
            $s = [DateTimeOffset]::Parse($game.Played, [Globalization.CultureInfo]::InvariantCulture).LocalDateTime
            if (-not $best -or $s -gt $best) { $best = $s }
        } catch {}
    }
    if ($null -eq $best) { return $null }
    foreach ($h in @($e.Hidden, $script:recentMap[$script:RECENT_CLEARED_KEY].Hidden)) {
        if ($h) { try { if ($best -le [DateTime]$h) { return $null } } catch {} }
    }
    return $best
}
# The one place that decides whether a game is "recently played", so the
# section, its ordering and the Y-menu's "remove from recently played" row
# can never disagree about what is in it.
function Test-RecentGame($game) {
    $last = Get-RecentStamp $game
    if ($null -eq $last) { return $false }
    if ($script:recentDays -le 0) { return $true }
    return (([DateTime]::Now - $last).TotalDays -lt $script:recentDays)
}
# Not a deletion: a stamp of our own can be dropped, but Steam's can't, so
# what goes in is a tombstone dated now - everything up to this moment is
# hidden, and the next play (from anywhere) outdates it. Record-Play writes
# a fresh object over the top, which is what clears it again.
function Remove-RecentEntry($game) {
    $script:recentMap[[string]$game.AppId] = [pscustomobject]@{
        Hidden = [DateTime]::Now.ToString('s')
    }
    Save-RecentMap
}
# ...and the same trick for the whole list at once, so clear-history keeps
# meaning what it says. One reserved entry rather than a tombstone per
# game: it covers games not currently listed (an uninstalled one, a drive
# not plugged in) and cannot go stale.
function Clear-RecentMap {
    $script:recentMap = @{ $script:RECENT_CLEARED_KEY = [pscustomobject]@{
        Hidden = [DateTime]::Now.ToString('s') } }
    Save-RecentMap
}
# Video history (Files tabs): play counts tracked here per machine, and
# partially-watched positions read straight from VLC's own resume state,
# so the [>>] tag shows the real continue-from timestamp. CurrentlyWatching
# lifts those part-watched videos into a section of their own; it reads the
# same VLC state, so it stands on its own with video history switched off.
$videoHistEnabled = $settings['VideoHistory']     -ne $false
$watchingEnabled  = $settings['CurrentlyWatching'] -ne $false
# UP NEXT: the episode after the one a folder last saw finished. It is
# built from the play counts, so it follows VideoHistory's toggle as
# well as its own - no history, no way to know what was finished.
$upNextEnabled    = $settings['UpNext']            -ne $false
# The built-in player's bottom row of button hints. On by default - the
# player takes a controller and nothing else says what the buttons do -
# but once they are known they are just a row of text over the film, so
# turning them off shortens the overlay by exactly that row.
$playerHints      = $settings['PlayerHints']       -ne $false
# Whether the built-in player starts a file with subtitles showing. Off
# unless asked for - a file carrying a subtitle track is not a reason to
# put it on screen - and note the default is the opposite way round to the
# toggles above, so this one tests for $true rather than -ne $false.
$subtitlesOn      = $settings['Subtitles']         -eq $true
# Where a watch starts counting as complete, as a percentage of the file.
# Nobody sits through the credits: TV credits start around 96-98% of an
# episode, films and anime EDs nearer 92-95%, so 95 catches "stopped when
# the credits rolled" without swallowing a real early bail. 100 keeps the
# strict only-the-very-end rule. Honoured by the built-in player, which
# knows the file's length; the other paths have no duration to compare.
$watchedPctOpts = @(90, 95, 98, 100)
$watchedPct = 95
try {
    if ($watchedPctOpts -contains [int]$settings['WatchedPercent']) {
        $watchedPct = [int]$settings['WatchedPercent']
    }
} catch {}
# The Motion Assistant profile the built-in player borrows while a film is
# up ('Process\<name>' / 'General\<name>'), or '' for none - see
# Enter-VideoMaProfile. Off unless chosen.
$videoMaProfile = ''
if ($settings['VideoMaProfile']) { $videoMaProfile = [string]$settings['VideoMaProfile'] }
$watchFile = Join-Path $script:dataDir 'watch-history.json'
$watchMap = @{}
$saved = Read-DataFile $watchFile
if ($saved) { $saved.PSObject.Properties | ForEach-Object { $watchMap[$_.Name] = $_.Value } }
function Save-WatchMap {
    try { Save-DataFile $script:watchFile ([pscustomobject]$script:watchMap | ConvertTo-Json) } catch {}
}
function Record-VideoPlay([string]$path) {
    $k = $path.ToLower()
    $prev = 0
    if ($script:watchMap[$k]) { try { $prev = [int]$script:watchMap[$k].Plays } catch {} }
    $script:watchMap[$k] = [pscustomobject]@{ Plays = $prev + 1; Last = [DateTime]::Now.ToString('s') }
    Save-WatchMap
}
# Set a count outright, for the item menu. Zero drops the entry rather than
# storing a 0: an absent key and "watched no times" are the same thing, and
# keeping the row would leave the file growing with nothing in it. The
# original Last is preserved - correcting a count is not watching it again.
function Set-VideoPlays([string]$path, [int]$n) {
    $k = $path.ToLower()
    if ($n -le 0) {
        $script:watchMap.Remove($k)
    } else {
        $last = ''
        if ($script:watchMap[$k]) { try { $last = [string]$script:watchMap[$k].Last } catch {} }
        if (-not $last) { $last = [DateTime]::Now.ToString('s') }
        $script:watchMap[$k] = [pscustomobject]@{ Plays = $n; Last = $last }
    }
    Save-WatchMap
}
# "I've already seen that one" for a single UP NEXT suggestion. Watching a
# series out of order runs the section out of road: the folder's most
# recently finished episode can be an early one, so the episode offered
# after it is one already watched - and nothing about that will ever change
# on its own, so the same row sits there for good with no way past it.
#
# A tombstone rather than a deletion, and dated NOW rather than forever: it
# quiets the suggestion only while the folder's account of itself is
# unchanged. Finish anything else in there and the folder's latest-finished
# stamp moves past the tombstone, the section works its next episode out
# afresh, and this file is offered again if it genuinely is the one - so a
# rewatch of the show starts clean without anything being un-dismissed by
# hand. Keyed by the suggested file, which belongs to exactly one folder,
# so one show's dismissal can never quiet another's.
$upNextSkipFile = Join-Path $script:dataDir 'upnext-skip.json'
$upNextSkip = @{}
$saved = Read-DataFile $upNextSkipFile
if ($saved) { $saved.PSObject.Properties | ForEach-Object { $upNextSkip[$_.Name] = $_.Value } }
function Save-UpNextSkip {
    try { Save-DataFile $script:upNextSkipFile ([pscustomobject]$script:upNextSkip | ConvertTo-Json) } catch {}
}
function Remove-UpNextEntry([string]$path) {
    $script:upNextSkip[$path.ToLower()] = [pscustomobject]@{
        Hidden = [DateTime]::Now.ToString('s')
    }
    Save-UpNextSkip
}
# $when is the folder's latest-finished stamp - the thing that decided this
# suggestion in the first place. An unreadable tombstone counts as absent:
# a suggestion shown once too often is a far smaller fault than one that
# can never come back.
function Test-UpNextSkipped([string]$path, $when) {
    $e = $script:upNextSkip[$path.ToLower()]
    if (-not $e) { return $false }
    try { return ($when -le [DateTime]$e.Hidden) } catch { return $false }
}
# VLC stores resume positions in [RecentsMRL] of vlc-qt-interface.ini:
# parallel 'list=' (file:/// URIs) and 'times=' (milliseconds; 0 = none).
# Returned in VLC's own order, which is most-recently-opened first, with
# the paths exactly as VLC wrote them - CURRENTLY WATCHING needs both.
function Get-VlcResumeEntries {
    $out = @()
    try {
        $ini = Join-Path $env:APPDATA 'vlc\vlc-qt-interface.ini'
        if (-not (Test-Path $ini)) { return $out }
        $inSect = $false; $list = $null; $times = $null
        foreach ($ln in (Get-Content $ini)) {
            if ($ln -match '^\[') { $inSect = ($ln.Trim() -eq '[RecentsMRL]'); continue }
            if (-not $inSect) { continue }
            if ($ln -like 'list=*')  { $list  = $ln.Substring(5) }
            elseif ($ln -like 'times=*') { $times = $ln.Substring(6) }
        }
        if ($list -and $times) {
            $files = @($list -split ',\s*')
            $ts    = @($times -split ',\s*')
            for ($i = 0; $i -lt [Math]::Min($files.Count, $ts.Count); $i++) {
                $u = $files[$i].Trim()
                if ($u -notlike 'file:///*') { continue }
                $p = ([Uri]::UnescapeDataString($u.Substring(8))) -replace '/', '\'
                $ms = [long]0
                if ([long]::TryParse($ts[$i].Trim(), [ref]$ms) -and $ms -gt 0) {
                    $out += [pscustomobject]@{ Path = $p; Seconds = [int]($ms / 1000) }
                }
            }
        }
    } catch {}
    return @($out)
}
# Lookup flavour of the same data, keyed by lower-cased path.
function Get-VlcResumeSeconds {
    $map = @{}
    foreach ($e in (Get-VlcResumeEntries)) { $map[$e.Path.ToLower()] = $e.Seconds }
    return $map
}

# The built-in player has no vlc-qt-interface.ini to write into, so it
# reports where it stopped and CLInt keeps that here - the same shape of
# data VLC keeps, under our own roof. A Seconds of 0 is not an absence: it
# is a tombstone saying "watched to the end", and it exists to shadow the
# stale row VLC may still be holding for a file the built-in player has
# since finished. Without it, a video would climb back into CURRENTLY
# WATCHING on the strength of a position nothing has used for weeks.
$resumeFile = Join-Path $script:dataDir 'resume.json'
$resumeMap = @{}
$saved = Read-DataFile $resumeFile
if ($saved) { $saved.PSObject.Properties | ForEach-Object { $resumeMap[$_.Name] = $_.Value } }
function Save-ResumeMap {
    try { Save-DataFile $script:resumeFile ([pscustomobject]$script:resumeMap | ConvertTo-Json) } catch {}
}
function Set-Resume([string]$path, [int]$seconds, [string]$last) {
    if (-not $last) { $last = [DateTime]::Now.ToString('s') }
    $script:resumeMap[$path.ToLower()] = [pscustomobject]@{
        Path = $path; Seconds = [Math]::Max(0, $seconds); Last = $last
    }
    Save-ResumeMap
}

# Both stores, as one list, most-recently-touched first. Ours goes first and
# wins outright on any path it mentions: it is the only one of the two that
# is written the moment playback stops.
function Get-ResumeEntries {
    $out = @(); $seen = @{}
    $ours = @($script:resumeMap.Keys | Sort-Object {
        try { [DateTime]$script:resumeMap[$_].Last } catch { [DateTime]::MinValue }
    } -Descending)
    foreach ($k in $ours) {
        $seen[$k] = $true
        $sec = 0
        try { $sec = [int]$script:resumeMap[$k].Seconds } catch {}
        if ($sec -le 0) { continue }   # tombstone: claimed, but nothing to resume
        $p = [string]$script:resumeMap[$k].Path
        if ($p) { $out += [pscustomobject]@{ Path = $p; Seconds = $sec } }
    }
    foreach ($e in (Get-VlcResumeEntries)) {
        if ($seen[$e.Path.ToLower()]) { continue }
        $out += $e
    }
    return @($out)
}

# Recently played games sit in their own titled section at the top (most
# recent first), with a gap before the A-Z list so the split is obvious.
# The title/spacer rows carry Unselectable = $true: the cursor slides past
# them and they can't be launched. No-op while the feature is off.
#
# Membership is the RecentDays window (see Test-RecentGame), so a game
# drops back into A-Z of its own accord once it has been left alone for
# long enough. The lists are re-split here, which happens on a game
# return, a settings change and a tab rebuild - not on a timer - so a
# window boundary crossed while the menu sits idle shows at the next
# launch rather than the exact minute. Nothing worth a redraw loop for.
function Sort-Games($list) {
    $list = @($list | Where-Object { -not $_.Unselectable })   # strip old section rows before re-sorting
    # (No empty-recentMap shortcut: with nothing of our own recorded, Steam's
    # own LastPlayed stamps can still fill the section.)
    $recent = @(); $rest = @()
    foreach ($g in $list) {
        if ($script:recentEnabled -and (Test-RecentGame $g)) { $recent += $g } else { $rest += $g }
    }
    # The list handed in on a re-sort is the previous result, so a game that
    # has just left the recent section arrives at the top of it - put the
    # remainder back in name order rather than trusting the order it came in.
    $rest = @($rest | Sort-Object Name)
    # Non-Steam apps in their own section at the bottom (Game settings,
    # off unless asked for). Only a Steam library's shortcuts carry
    # Steam = $false - a Shortcuts tab's rows have no such property, so
    # those tabs never grow the section. A recently played one still sits
    # in RECENTLY PLAYED: that section is about when, this one about what.
    $other = @()
    if ($script:groupNonSteam) {
        $other = @($rest | Where-Object { $false -eq $_.Steam })
        $rest  = @($rest | Where-Object { $false -ne $_.Steam })
    }
    if ($recent.Count -eq 0 -and $other.Count -eq 0) { return @($rest) }
    $out = @()
    if ($recent.Count -gt 0) {
        $recent = @($recent | Sort-Object {
            $s = Get-RecentStamp $_
            if ($null -eq $s) { [DateTime]::MinValue } else { $s }
        } -Descending)
        $out += [pscustomobject]@{ Name = 'RECENTLY PLAYED'; Unselectable = $true }
        $out += $recent
        if ($rest.Count -gt 0) {
            $out += [pscustomobject]@{ Name = '';    Unselectable = $true }   # blank spacer row
            $out += [pscustomobject]@{ Name = 'A-Z'; Unselectable = $true }
        }
    }
    $out += $rest
    if ($other.Count -gt 0) {
        if ($out.Count -gt 0) { $out += [pscustomobject]@{ Name = ''; Unselectable = $true } }   # blank spacer row
        $out += [pscustomobject]@{ Name = 'NON-STEAM GAMES'; Unselectable = $true }
        $out += $other
    }
    return @($out)
}

$isFullscreen = $false   # what the window IS right now (owned by the Set-Console* functions)

# Cap on configurable tabs (SETTINGS not counted): the tab bar starts at
# column 15 and each named tab takes roughly 15-16 columns, so ~8 content
# tabs plus SETTINGS is what a fullscreen console row actually fits.
$MAX_TABS = 8

# VLC is optional-but-recommended: with it, videos play fullscreen and
# the menu waits for playback to end (and resume markers work); without
# it, videos open in the default player. Look beyond the standard install
# path: the registry App Paths entry, then common locations.
function Find-Vlc {
    $cands = @()
    try {
        $rp = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\vlc.exe' -ErrorAction SilentlyContinue).'(default)'
        if ($rp) { $cands += $rp }
    } catch {}
    foreach ($base in @($env:ProgramFiles, ${env:ProgramFiles(x86)}, "$env:LOCALAPPDATA\Programs")) {
        if ($base) { $cands += (Join-Path $base 'VideoLAN\VLC\vlc.exe') }
    }
    foreach ($c in $cands) {
        try { if ($c -and (Test-Path $c)) { return $c } } catch {}
    }
    return $null
}
$vlcExe     = Find-Vlc
$vlcDir     = if ($vlcExe) { Split-Path $vlcExe -Parent } else { $null }
$videoExtRe = '^\.(mp4|mkv|avi|webm|mov|m4v|wmv|mpg|mpeg|ts|flv)$'

# The built-in player (SETTINGS) plays through the libvlc inside that same
# VLC install, in a process of its own. Which PowerShell launches it is not
# a preference: a 32-bit libvlc cannot be loaded into 64-bit PowerShell, or
# the other way round, and VLC ships in both flavours. So read the machine
# type out of the DLL's PE header and hand the job to the host that matches.
# No VLC, or a header we can't read, means no built-in player - the setting
# says so rather than offering a mode that would fail at the first press.
function Get-PlayerHost([string]$dir) {
    if (-not $dir) { return $null }
    $dll = Join-Path $dir 'libvlc.dll'
    if (-not (Test-Path $dll)) { return $null }
    $machine = 0
    try {
        $fs = [IO.File]::OpenRead($dll)
        try {
            $br = New-Object IO.BinaryReader($fs)
            $fs.Position = 0x3C
            $fs.Position = $br.ReadInt32() + 4   # e_lfanew -> PE signature, then COFF header
            $machine = $br.ReadUInt16()
        } finally { $fs.Close() }
    } catch { return $null }
    # System32 is whatever bitness the CALLING process is, so a 32-bit CLInt
    # asking for the 64-bit host has to go via Sysnative to dodge the
    # file-system redirector.
    $native = if ([Environment]::Is64BitProcess -or -not [Environment]::Is64BitOperatingSystem) { 'System32' } else { 'Sysnative' }
    $path = switch ($machine) {
        0x8664  { Join-Path $env:SystemRoot "$native\WindowsPowerShell\v1.0\powershell.exe" }   # x64
        0x014C  { Join-Path $env:SystemRoot 'SysWOW64\WindowsPowerShell\v1.0\powershell.exe' }  # x86
        default { $null }                                                                       # arm64 etc: not ours to guess
    }
    if ($path -and (Test-Path $path)) { return $path }
    return $null
}
$playerHost = Get-PlayerHost $vlcDir
# Default on: CLInt's own player is the intended experience wherever the
# engine exists. Only an explicit "default app" choice in SETTINGS - saved
# as 'default' - opts out; no engine means no built-in player regardless.
$builtinPlayer = $playerHost -and ($settings['VideoPlayer'] -ne 'default')

# Videos VLC still holds a resume position for get a CURRENTLY WATCHING
# section at the top of the tab's ROOT listing - the games tabs' RECENTLY
# PLAYED idea, applied to what is half-watched rather than what was opened
# last. Subfolders are included: a part-watched episode buried three levels
# down is the one thing you want one keypress away, and it is listed by file
# name alone. The folders above it are how it was FOUND, not what it is -
# an episode already carries its show and number in its own name, and the
# row then reads exactly as it does in the browser below. Only at the root,
# though - inside a subfolder the listing is the plain browser again, or the
# same video would follow you around. VLC drops a file from this list the
# moment it plays to the end, so the section empties itself with no
# bookkeeping of ours.
#
# UP NEXT is the companion section for what was watched to the END: a
# folder stands in for a show, and the video after the folder's most
# recently finished one (same A-Z order as the browser) is the episode
# you'd reach for next. Play counts only record on completion, so the
# watch history IS the list of finished episodes. A folder holding a
# part-watched video contributes nothing - the thing to offer there is
# the CURRENTLY WATCHING row, not the episode after it - which is also
# why one show can sit in CURRENTLY WATCHING while another's next
# episode waits in UP NEXT. Finishing the last file of a folder simply
# retires the folder from the section.
# Do two file names read as episodes of the same show? Two shapes count.
# Names that differ only by number ("Alien 1"/"Alien 2", "Show 01"/"Show
# 02"): strip the digit runs and they collapse to one stem, while a folder
# of movies yields a different stem per file. And names that carry their
# episode titles ("... - S07E09 - Moving Day"/"... - S07E10 - Party Line"):
# the stems differ, but the names read identically up to the episode number
# and only part ways there - so a pair whose first difference is
# digit-against-digit also counts. That shared prefix must still hold a
# letter once a straddled digit run is trimmed off its end, or "2001 A
# Space Odyssey" and "2012" would pass on the strength of their dates
# alone. Movies keep failing both tests ("Alien 3" parts from "Aliens" at
# ' ' vs 's', not at a number), which is what keeps a movies folder out
# of UP NEXT. (An UNnumbered first film never queues its sequel anyway:
# culture sort puts "Die Hard 2.mkv" before "Die Hard.mkv", so the sequel
# is not "after" the finished film - pre-existing A-Z rule, not this.)
# Whitespace is collapsed and trimmed so the leftover separator around a
# stripped number ("Die Hard" vs "Die Hard 2 ") can't split a stem.
function Test-EpisodeSibling([string]$finished, [string]$candidate) {
    $a = ([System.IO.Path]::GetFileNameWithoutExtension($finished)  -replace '\s+', ' ').Trim().ToLower()
    $b = ([System.IO.Path]::GetFileNameWithoutExtension($candidate) -replace '\s+', ' ').Trim().ToLower()
    if ((($a -replace '\d+', '') -replace '\s+', ' ').Trim() -eq (($b -replace '\d+', '') -replace '\s+', ' ').Trim()) { return $true }
    $n = [Math]::Min($a.Length, $b.Length)
    $i = 0
    while ($i -lt $n -and $a[$i] -eq $b[$i]) { $i++ }
    if ($i -ge $n) { return $false }   # one name is a prefix of the other: nowhere left to part at a number
    if (-not ([char]::IsDigit($a[$i]) -and [char]::IsDigit($b[$i]))) { return $false }
    return (($a.Substring(0, $i) -replace '\d+$', '') -match '\p{L}')
}

# Folder listings that cannot throw. -Directory and -File are DYNAMIC
# parameters the FileSystem provider adds, and PowerShell only asks a
# provider when the path's drive exists - so a Files tab on an unplugged
# drive (D:\Videos with the drive out) made Get-ChildItem fail to bind
# '-Directory': a terminating error that -ErrorAction cannot soften, fired
# from Build-Tabs before the main loop's catch-all exists, and CLInt died at
# startup with nothing in error.log. A missing folder on a drive that IS
# there never threw, which is why this took an unplugged drive to find. So:
# ask whether the folder is there first, catch whatever a drive mid-
# disconnect still manages to throw, and list an absent folder as empty.
function Test-FolderPresent([string]$path) {
    if (-not $path) { return $false }
    try { return [bool](Test-Path -LiteralPath $path -PathType Container -ErrorAction SilentlyContinue) } catch { return $false }
}
function Get-DirEntries([string]$path, [switch]$Dirs) {
    if (-not (Test-FolderPresent $path)) { return @() }
    try {
        if ($Dirs) { return @(Get-ChildItem -LiteralPath $path -Directory -ErrorAction SilentlyContinue | Sort-Object Name) }
        return @(Get-ChildItem -LiteralPath $path -File -ErrorAction SilentlyContinue | Sort-Object Name)
    } catch { return @() }
}

function Add-VideoSections($t, $list, $entries) {
    if (-not $t.Root -or $t.Dir -ne $t.Root) { return @($list) }
    $prefix = $t.Root.TrimEnd('\') + '\'
    $watching = @(); $taken = @{}
    if ($script:watchingEnabled) {
        foreach ($e in $entries) {
            if (-not $e.Path.StartsWith($prefix, 'OrdinalIgnoreCase')) { continue }   # another tab's folder
            if ([System.IO.Path]::GetExtension($e.Path) -notmatch $script:videoExtRe) { continue }
            # VLC remembers a path long after the file moved, was deleted, or
            # went away with the drive it lived on - never list a dead row.
            if (-not (Test-Path -LiteralPath $e.Path -PathType Leaf)) { continue }
            $k = $e.Path.ToLower()
            $plays = 0
            if ($script:videoHistEnabled -and $script:watchMap[$k]) {
                try { $plays = [int]$script:watchMap[$k].Plays } catch {}
            }
            $watching += [pscustomobject]@{
                Name = [System.IO.Path]::GetFileName($e.Path); Path = $e.Path; Type = 'File'
                Plays = $plays; Resume = $e.Seconds; Watching = $true
            }
            $taken[$k] = $true
        }
    }
    $upNext = @()
    if ($script:upNextEnabled -and $script:videoHistEnabled -and $script:watchMap.Count -gt 0) {
        # Folders with a live half-watched video are continue-watching
        # territory, whatever the CurrentlyWatching toggle says - collect
        # them first so their next episode is never suggested over the
        # resume. A resume entry whose file is gone doesn't count: there
        # is nothing left to continue.
        $partial = @{}
        foreach ($e in $entries) {
            if (-not $e.Path.StartsWith($prefix, 'OrdinalIgnoreCase')) { continue }
            if ([System.IO.Path]::GetExtension($e.Path) -notmatch $script:videoExtRe) { continue }
            if (-not (Test-Path -LiteralPath $e.Path -PathType Leaf)) { continue }
            $partial[([System.IO.Path]::GetDirectoryName($e.Path)).ToLower()] = $true
        }
        # Each folder's most recently finished video, by the watch map's
        # Last stamp. Keys are already lower-cased full paths.
        $latest = @{}
        foreach ($k in @($script:watchMap.Keys)) {
            if (-not $k.StartsWith($prefix, 'OrdinalIgnoreCase')) { continue }
            if ([System.IO.Path]::GetExtension($k) -notmatch $script:videoExtRe) { continue }
            $d = [System.IO.Path]::GetDirectoryName($k)
            if ($partial[$d]) { continue }
            $when = [DateTime]::MinValue
            try { $when = [DateTime]$script:watchMap[$k].Last } catch {}
            if (-not $latest[$d] -or $when -gt $latest[$d].When) {
                $latest[$d] = [pscustomobject]@{ Name = [System.IO.Path]::GetFileName($k); When = $when }
            }
        }
        # Newest shows first, capped so a long backlog of finished shows
        # can't push the browser off the screen. The finished file itself
        # only needs to have EXISTED - deleting watched episodes is normal
        # housekeeping, and its name still orders the folder's survivors.
        foreach ($d in @($latest.Keys | Sort-Object { $latest[$_].When } -Descending)) {
            if ($upNext.Count -ge 5) { break }
            $next = $null
            foreach ($f in (Get-DirEntries $d)) {   # watch keys may live on a drive that is out
                if ($f.Name.StartsWith('.')) { continue }
                if ($f.Extension -notmatch $script:videoExtRe) { continue }
                if ($f.Name -le $latest[$d].Name) { continue }
                # Only another episode of the same show qualifies - in a
                # movies folder no candidate reads as one, so the folder
                # never queues. A miss is invisible; a wrong suggestion
                # is noticed.
                if (-not (Test-EpisodeSibling $latest[$d].Name $f.Name)) { continue }
                $next = $f; break
            }
            if (-not $next -or $taken[$next.FullName.ToLower()]) { continue }
            # Dismissed by hand, and nothing has been finished in this folder
            # since - the suggestion is the same one, so it stays gone. The
            # folder simply retires rather than falling through to the episode
            # after it: "remove from up next" is asked on a show that has been
            # seen, and offering its next episode instead would read as the
            # dismissal having done nothing.
            if (Test-UpNextSkipped $next.FullName $latest[$d].When) { continue }
            # $d came out of a lower-cased watch key, and Get-ChildItem hands
            # that casing straight back in FullName. Only the parent folder's
            # name is ever shown (the collision rows below), so put its real
            # casing back and let the deeper segments stay as they are.
            try {
                $gp = $next.Directory.Parent
                if ($gp) {
                    $hit = @($gp.GetDirectories($next.Directory.Name))
                    if ($hit.Count -eq 1) {
                        $next = [System.IO.FileInfo](Join-Path $hit[0].FullName $next.Name)
                    }
                }
            } catch {}
            $k = $next.FullName.ToLower()
            $plays = 0
            if ($script:watchMap[$k]) { try { $plays = [int]$script:watchMap[$k].Plays } catch {} }
            # UpNext marks the row as the suggestion itself, which is the only
            # place the item menu may offer to dismiss it - the same file
            # reached through the browser below is just a file.
            $upNext += [pscustomobject]@{
                Name = $next.Name; Path = $next.FullName; Type = 'File'
                Plays = $plays; Resume = $null; UpNext = $true
            }
            $taken[$k] = $true
        }
    }
    if ($watching.Count -eq 0 -and $upNext.Count -eq 0) { return @($list) }
    # Names alone can collide - "Show\Season 1\01.mkv" and "Season 2\01.mkv"
    # both come through as "01.mkv", and two identical rows are worse than
    # one long one. Only the colliding rows get their folder back, so the
    # ordinary case stays a bare file name. Checked across both sections:
    # The Wire's resume row and its up-next row collide just as readily.
    $lifted = @($watching) + @($upNext)
    $seen = @{}
    foreach ($w in $lifted) {
        $n = $w.Name.ToLower()
        $seen[$n] = 1 + [int]$seen[$n]
    }
    foreach ($w in $lifted) {
        if ($seen[$w.Name.ToLower()] -gt 1) {
            # NOT Split-Path: -LiteralPath and -Parent are different parameter
            # sets in PS 5.1 and throw together, and plain -Path would read a
            # folder named "Season [1]" as a wildcard.
            $parent = [System.IO.Path]::GetFileName([System.IO.Path]::GetDirectoryName($w.Path))
            if ($parent) { $w.Name = $parent + '\' + $w.Name }
        }
    }
    # Lifted, not copied: a root-level video listed above must not show up
    # again in the A-Z rows below it.
    $rest = @($list | Where-Object { $_.Type -ne 'File' -or -not $taken[$_.Path.ToLower()] })
    $out = @()
    if ($watching.Count -gt 0) {
        $out += [pscustomobject]@{ Name = 'CURRENTLY WATCHING'; Unselectable = $true }
        $out += $watching
    }
    if ($upNext.Count -gt 0) {
        if ($out.Count -gt 0) { $out += [pscustomobject]@{ Name = ''; Unselectable = $true } }   # blank spacer row
        $out += [pscustomobject]@{ Name = 'UP NEXT'; Unselectable = $true }
        $out += $upNext
    }
    if ($rest.Count -gt 0) {
        $out += [pscustomobject]@{ Name = '';       Unselectable = $true }   # blank spacer row
        $out += [pscustomobject]@{ Name = 'BROWSE'; Unselectable = $true }
        $out += $rest
    }
    return @($out)
}

# File-browser tabs: '..' first (in subfolders), then folders that contain
# at least one file somewhere below, then the files themselves. Videos
# play via VLC; anything else opens with its default app.
function Get-FileItems($t) {
    $dir = $t.Dir
    $list = @()
    if ($dir -ne $t.Root) {
        $list += [pscustomobject]@{ Name = '..'; Path = (Split-Path $dir -Parent); Type = 'Up' }
    }
    # Dot-prefixed names (.git, ._macos-droppings, ...) are hidden by
    # convention even when Windows doesn't flag them hidden - skip them.
    # -LiteralPath throughout: release folders are full of [1080p][x265]
    # brackets, which -Path reads as wildcard patterns - and the recursive
    # probe THROWS on them right through -ErrorAction SilentlyContinue,
    # which used to kill the whole menu at startup. Get-DirEntries for the
    # folder itself: it may sit on a drive that isn't plugged in (see there).
    $list += @(Get-DirEntries $dir -Dirs |
        Where-Object { -not $_.Name.StartsWith('.') } |
        Where-Object { @(Get-ChildItem -LiteralPath $_.FullName -File -Recurse -ErrorAction SilentlyContinue |
            Select-Object -First 1).Count -gt 0 } |
        ForEach-Object { [pscustomobject]@{ Name = $_.Name + '\'; Path = $_.FullName; Type = 'Dir' } })
    $resumeEntries = if ($script:videoHistEnabled -or $script:watchingEnabled) { @(Get-ResumeEntries) } else { @() }
    $vlcResume = @{}
    foreach ($e in $resumeEntries) { $vlcResume[$e.Path.ToLower()] = $e.Seconds }
    $list += @(Get-DirEntries $dir |
        Where-Object { -not $_.Name.StartsWith('.') } |
        ForEach-Object {
            $k = $_.FullName.ToLower()
            $plays = 0
            if ($script:videoHistEnabled -and $script:watchMap[$k]) {
                try { $plays = [int]$script:watchMap[$k].Plays } catch {}
            }
            # .lnk/.url are implementation details - show the shortcut's name
            $disp = if ($_.Extension -in '.lnk', '.url') { $_.BaseName } else { $_.Name }
            [pscustomobject]@{
                Name = $disp; Path = $_.FullName; Type = 'File'
                Plays = $plays; Resume = $vlcResume[$k]
            }
        })
    return @(Add-VideoSections $t $list $resumeEntries)
}

# ---------------------------------------------------------------- Tabs ---
# Runtime tab objects built from $settings.Tabs (+ SETTINGS appended).
# Each carries its own items, cursor, and - for Files tabs - browse state.
function New-TabState($cfg) {
    $t = @{ Type = $cfg.Type; Path = $cfg.Path; Sel = 0; Off = 0 }
    $t.Name = if ($cfg.Name) { $cfg.Name } else {
        switch ($cfg.Type) {
            'Steam'     { if ($cfg.Collection) { ([string]$cfg.Collection).ToUpper() } else { 'STEAM GAMES' } }
            'Shortcuts' { if ($cfg.Path) { (Split-Path $cfg.Path -Leaf).ToUpper() } else { 'SHORTCUTS' } }
            'Files'     { if ($cfg.Path) { (Split-Path $cfg.Path -Leaf).ToUpper() } else { 'FILES' } }
            'Local'     { 'LOCAL GAMES' }
            'Settings'  { 'SETTINGS' }
        }
    }
    switch ($cfg.Type) {
        'Steam'     {
            if ($cfg.CollectionId) {
                $col = @(Get-SteamCollections) | Where-Object { $_.Id -eq [string]$cfg.CollectionId } | Select-Object -First 1
                if ($col) {
                    $inCol = @{}
                    foreach ($a in $col.Added) { $inCol[$a] = $true }
                    $t.Items = @(Sort-Games @($games | Where-Object { $inCol[[string]$_.AppId] }))
                } else {
                    $t.Items = @()   # collection no longer exists in Steam
                }
            } else {
                $t.Items = @(Sort-Games $games)
            }
        }
        'Shortcuts' {
            $t.Items = @(Get-ShortcutGames $cfg.Path)
            Add-MaProfileTags $t.Items
            $t.Items = @(Sort-Games $t.Items)
        }
        'Files'     {
            $t.Root  = $cfg.Path
            $t.Dir   = $cfg.Path
            $t.Stack = New-Object System.Collections.Stack   # (dir, sel, off) per level
            $t.Items = @(Get-FileItems $t)
        }
        'Local'     { $t.Items = @(Sort-Games $localGames) }
        'Settings'  { $t.Items = @() }   # built fresh by Get-TabItems
    }
    return $t
}

function Build-Tabs {
    $script:tabs = @()
    $used = @{}
    # Hand-picked icons claim their mascot first, so auto-assignment
    # steers the remaining tabs around them.
    foreach ($cfg in $settings['Tabs']) {
        if ($cfg.Icon -and $mascots.Contains([string]$cfg.Icon)) { $used[[string]$cfg.Icon] = $true }
    }
    foreach ($cfg in $settings['Tabs']) {
        $t = New-TabState $cfg
        if ($cfg.Icon -and $mascots.Contains([string]$cfg.Icon)) {
            $t.Icon = [string]$cfg.Icon
        } else {
            $classic = $typeMascot[$t.Type]
            $t.Icon = if (-not $used[$classic]) { $classic }
                      else { @($extraMascots | Where-Object { -not $used[$_] })[0] }
            if (-not $t.Icon) { $t.Icon = $classic }   # every face taken: reuse the classic
            $used[$t.Icon] = $true
        }
        $t.Logo = $mascots[$t.Icon]
        $script:tabs += $t
    }
    $st = New-TabState @{ Type = 'Settings' }
    $st.Icon = 'robot'
    $st.Logo = $mascots['robot']
    $script:tabs += $st
}
Build-Tabs

$tab      = 0
$selected = 0
$offset   = 0    # first item index shown in the viewport

# Game and video options each live on their own sub-page, reached from
# SETTINGS. They are built here rather than inline so the sub-page can
# rebuild its rows after every change and show the new value in place.
function Get-GameSettingsItems {
    $list = @()
    $list += [pscustomobject]@{ Key = 'NonSteam'
                                Name = ('Non-Steam apps in Steam tabs'.PadRight(30) + $(if ($script:nonSteamEnabled) { 'on' } else { 'off' })) }
    # Where those apps sit. Only there while they are listed at all, so it
    # is never a setting for something switched off.
    if ($script:nonSteamEnabled) {
        $list += [pscustomobject]@{ Key = 'GroupNonSteam'
                                    Name = ('Non-Steam games at bottom'.PadRight(30) + $(if ($script:groupNonSteam) { 'on' } else { 'off' })) }
    }
    $list += [pscustomobject]@{ Key = 'Recent'
                                Name = ('Recently played first'.PadRight(30) + $(if ($script:recentEnabled) { 'on' } else { 'off' })) }
    # How far back that section reaches. Only there while the section is,
    # so it is never a setting for something switched off.
    if ($script:recentEnabled) {
        $list += [pscustomobject]@{ Key = 'RecentDays'
                                    Name = ('Counts as recent for'.PadRight(30) + (Get-RecentDaysLabel $script:recentDays)) }
    }
    $list += [pscustomobject]@{ Key = 'Playtime'
                                Name = ('Steam playtime tag'.PadRight(30) + $(if ($script:playtimeEnabled) { 'on' } else { 'off' })) }
    $list += [pscustomobject]@{ Key = 'OfflinePlaytime'
                                Name = ('Include offline playtime'.PadRight(30) + $(if ($script:offlinePlaytime) { 'on' } else { 'off' })) }
    $list += [pscustomobject]@{ Key = 'SessionTime'
                                Name = ('Time played on return'.PadRight(30) + $(if ($script:sessionTimeOn) { 'on' } else { 'off' })) }
    return $list
}

function Get-VideoSettingsItems {
    $list = @()
    $list += [pscustomobject]@{ Key = 'VideoPlayer'
                                Name = ('Video player'.PadRight(30) +
                                        $(if ($script:builtinPlayer)  { "CLInt's own player" }
                                          elseif ($script:playerHost) { 'default app' }
                                          else                        { 'default app  (needs VLC for the built-in one)' })) }
    # Only meaningful while the built-in player is the one being used, so
    # it appears under that row rather than sitting there doing nothing.
    if ($script:builtinPlayer) {
        $list += [pscustomobject]@{ Key = 'PlayerHints'
                                    Name = ('Player button hints'.PadRight(30) +
                                            $(if ($script:playerHints) { 'on' } else { 'off' })) }
        $list += [pscustomobject]@{ Key = 'Subtitles'
                                    Name = ('Subtitles on by default'.PadRight(30) +
                                            $(if ($script:subtitlesOn) { 'on' } else { 'off' })) }
        # Only the built-in player knows a file's length, so only it can
        # honour this - shown under its row for the same reason as above.
        $list += [pscustomobject]@{ Key = 'WatchedAt'
                                    Name = ('Counts as watched at'.PadRight(30) + "$($script:watchedPct)%") }
        # Only where Motion Assistant has a profile for the player's own
        # process - the file the chosen one is lent into.
        if (Get-MaVideoTarget) {
            $list += [pscustomobject]@{ Key = 'VideoMaProfile'
                                        Name = ('Motion Assistant profile'.PadRight(30) + (Get-MaVideoLabel $script:videoMaProfile)) }
        }
    }
    $list += [pscustomobject]@{ Key = 'VideoHist'
                                Name = ('Video history'.PadRight(30) + $(if ($script:videoHistEnabled) { 'on' } else { 'off' })) }
    $list += [pscustomobject]@{ Key = 'Watching'
                                Name = ('Currently watching first'.PadRight(30) + $(if ($script:watchingEnabled) { 'on' } else { 'off' })) }
    # UP NEXT is built from the play counts, so while video history is
    # off it would be a toggle that does nothing - hidden rather than dead.
    if ($script:videoHistEnabled) {
        $list += [pscustomobject]@{ Key = 'UpNext'
                                    Name = ('Up next'.PadRight(30) + $(if ($script:upNextEnabled) { 'on' } else { 'off' })) }
    }
    if (-not $script:vlcExe) {
        $list += [pscustomobject]@{ Key = 'VlcInfo'
                                    Name = 'VLC not detected - videos will open in the default player' }
    }
    return $list
}

function Get-SettingsItems {
    $list = @()
    for ($i = 0; $i -lt $settings['Tabs'].Count; $i++) {
        $cfg = $settings['Tabs'][$i]
        $desc = switch ($cfg.Type) {
            'Steam'     { if ($cfg.Collection) { "Steam collection: $($cfg.Collection)" } else { 'Steam library' } }
            'Shortcuts' { "shortcuts in $($cfg.Path)" }
            'Files'     { "files in $($cfg.Path)" }
            'Local'     { 'Local Games library' }
        }
        $list += [pscustomobject]@{ Key = 'Tab'; Index = $i
                                    Name = ("Tab $($i + 1): $($tabs[$i].Name)".PadRight(30) + $desc) }
    }
    $list += [pscustomobject]@{ Key = 'AddTab'; Name = '[ + add a tab ]' }
    # What the tabs hold gets a page each, so the list below stays about
    # CLInt itself rather than mixing games and videos into one column.
    $list += [pscustomobject]@{ Key = 'GameSettings'
                                Name = ('Game settings'.PadRight(30) + 'Steam library, recently played') }
    $list += [pscustomobject]@{ Key = 'VideoSettings'
                                Name = ('Video settings'.PadRight(30) + 'player, history, currently watching, up next') }
    $list += [pscustomobject]@{ Key = 'Fullscreen'; Name = 'Toggle fullscreen' }
    $list += [pscustomobject]@{ Key = 'ShowClock'
                                Name = ('Show clock'.PadRight(30) + $(if ($script:showClock) { 'on' } else { 'off' })) }
    $list += [pscustomobject]@{ Key = 'ShowBattery'
                                Name = ('Show battery'.PadRight(30) + $(if ($script:showBattery) { 'on' } else { 'off' })) }
    $list += [pscustomobject]@{ Key = 'AutoCheck'
                                Name = ('Check updates at launch'.PadRight(30) + $(if ($script:autoCheck) { 'on' } else { 'off' })) }
    $list += [pscustomobject]@{ Key = 'AutoStart'
                                Name = ('Launch at startup'.PadRight(30) + $(if ($script:autoStart) { 'on' } else { 'off' })) }
    $list += [pscustomobject]@{ Key = 'Mouse'
                                Name = ('Mouse support'.PadRight(30) + $(if ($script:mouseEnabled) { 'on' } else { 'off' })) }
    # Only worth showing while the mouse is on - otherwise it is a toggle
    # that does nothing.
    if ($script:mouseEnabled) {
        $list += [pscustomobject]@{ Key = 'HoverTabs'
                                    Name = ('Change tabs on hover'.PadRight(30) + $(if ($script:hoverTabs) { 'on' } else { 'off' })) }
    }
    $list += [pscustomobject]@{ Key = 'MenuKey'
                                Name = ('Menu key'.PadRight(30) +
                                        $(if ($script:hotkeyReady) { Get-MenuKeySummary $script:rootDir }
                                          else { 'unavailable - re-run Install.bat' })) }
    $list += [pscustomobject]@{ Key = 'ButtonHints'
                                Name = ('Button hints'.PadRight(30) + $script:controlHints) }
    $list += [pscustomobject]@{ Key = 'TextSize'
                                Name = ('Text size'.PadRight(30) + $script:textSizeName) }
    $list += [pscustomobject]@{ Key = 'Theme'
                                Name = ('Color theme'.PadRight(30) + $script:themeName) }
    $updName = 'Check for updates'.PadRight(30) + "current: v$appVersion"
    $marker = Join-Path $script:dataDir 'update-available.txt'
    if (Test-Path $marker) {
        $nv = ''
        try { $nv = ([string](Get-Content $marker -TotalCount 1)).Trim() } catch {}
        if ($nv) { $updName += "  ->  v$nv available" }
    }
    $list += [pscustomobject]@{ Key = 'Update'; Name = $updName }
    $list += [pscustomobject]@{ Key = 'ClearHist'; Name = '[ clear history ]' }
    $list += [pscustomobject]@{ Key = 'ResetAll'; Name = '[ reset all settings ]' }
    $list += [pscustomobject]@{ Key = 'Quit'; Name = '[ quit CLInt ]' }
    return $list
}

function Get-TabItems([int]$t) {
    if ($tabs[$t].Type -eq 'Settings') { return @(Get-SettingsItems) }
    # A Files tab whose folder was unreachable when the tabs were built (an
    # external drive not plugged in yet) listed as empty. Re-list an empty
    # root every time the tab is asked for, so plugging the drive in and
    # switching back to the tab is enough - no restart. Cheap while the
    # folder is still missing: Get-DirEntries answers from one Test-Path.
    if ($tabs[$t].Type -eq 'Files' -and @($tabs[$t].Items).Count -eq 0 -and $tabs[$t].Dir -eq $tabs[$t].Root) {
        $tabs[$t].Items = @(Get-FileItems $tabs[$t])
    }
    return $tabs[$t].Items
}

function Switch-Tab([int]$delta) {
    $tabs[$script:tab].Sel = $script:selected
    $tabs[$script:tab].Off = $script:offset
    $script:tab = ($script:tab + $delta + $tabs.Count) % $tabs.Count
    $script:items    = @(Get-TabItems $script:tab)
    $script:selected = [Math]::Min($tabs[$script:tab].Sel, [Math]::Max(0, $script:items.Count - 1))
    Snap-Selection
    $script:offset   = $tabs[$script:tab].Off
    Draw-All
}

# Rebuild everything after a tab-config change and land on the SETTINGS tab.
function Apply-TabConfig {
    Save-Settings
    Build-Tabs
    $script:tab      = $tabs.Count - 1
    $script:items    = @(Get-TabItems $script:tab)
    $script:selected = 0
    $script:offset   = 0
    Draw-All
}

function Enter-FileDir($t, [string]$path) {
    $t.Stack.Push(@($t.Dir, $script:selected, $script:offset))
    $t.Dir   = $path
    $t.Items = @(Get-FileItems $t)
    $script:items    = $t.Items
    $script:selected = 0
    $script:offset   = 0
    Draw-All
}

# Go up one folder; returns $false when already at the tab's root.
function Exit-FileDir($t) {
    if ($t.Dir -eq $t.Root) { return $false }
    if ($t.Stack.Count -gt 0) {
        $prev = $t.Stack.Pop()
        $t.Dir = $prev[0]; $sel = $prev[1]; $off = $prev[2]
    } else {
        $t.Dir = Split-Path $t.Dir -Parent; $sel = 0; $off = 0
    }
    $t.Items = @(Get-FileItems $t)
    $script:items    = $t.Items
    $script:selected = [Math]::Min($sel, [Math]::Max(0, $script:items.Count - 1))
    Snap-Selection   # the root's CURRENTLY WATCHING section may have grown or shrunk while we were away
    $script:offset   = $off
    Draw-All
    return $true
}

# Section rows (the RECENTLY PLAYED / A-Z titles and their spacer) are
# drawn in the list but can never hold the cursor.
function Get-FirstSelectable {
    for ($i = 0; $i -lt $script:items.Count; $i++) {
        if (-not $script:items[$i].Unselectable) { return $i }
    }
    return 0
}
# After a list rebuild a restored cursor position can land on a section
# row - nudge it down to the nearest real item (up from the very end).
function Snap-Selection {
    if ($script:items.Count -eq 0) { return }
    $i = [Math]::Min([Math]::Max(0, $script:selected), $script:items.Count - 1)
    while ($i -lt $script:items.Count - 1 -and $script:items[$i].Unselectable) { $i++ }
    while ($i -gt 0 -and $script:items[$i].Unselectable) { $i-- }
    $script:selected = $i
}
# The first row of the section-heading run (title + spacer) sitting directly
# above item $i - or $i itself when there is none. The cursor can never rest
# on a heading, so a viewport that only ever chases the cursor would park one
# row below the RECENTLY PLAYED title and never show it again (v1.4.20).
function Get-SectionTop([int]$i) {
    while ($i -gt 0 -and $script:items[$i - 1].Unselectable) { $i-- }
    return $i
}

# Pull the viewport back around the selection. Every other caller adjusts
# $offset itself as it moves the cursor; this is for the case where the
# viewport changed size instead - a resize leaves $offset pointing where a
# taller window used to reach, and the cursor off the bottom of the screen.
function Snap-Viewport {
    if ($script:items.Count -eq 0) { $script:offset = 0; return }
    $maxOff = [Math]::Max(0, $script:items.Count - $script:visible)
    if ($script:offset -gt $maxOff) { $script:offset = $maxOff }
    if ($script:selected -lt $script:offset) { $script:offset = $script:selected }
    if ($script:selected -ge $script:offset + $script:visible) {
        $script:offset = $script:selected - $script:visible + 1
    }
    if ($script:offset -lt 0) { $script:offset = 0 }
}

$items = @(Get-TabItems 0)
Snap-Selection

function Write-At([int]$x, [int]$y, [string]$text, $fg, $bg) {
    # SetCursorPosition is bounded by the BUFFER, and the buffer can change
    # under us between the layout that produced these coordinates and this
    # write - a game switching resolution, the fullscreen transition
    # settling, a window drag. A stale coordinate then throws, which killed
    # the whole frame; on the mouse path (hover -> Draw-ScrollHints, at
    # W - 2) it threw on every mouse movement and filled error.log. Skipping
    # the write costs one smeared cell until the next redraw, which the
    # resize check in Read-InputKey now schedules anyway.
    try {
        [Console]::SetCursorPosition($x, $y)
        if ($bg) { Write-Host $text -ForegroundColor $fg -BackgroundColor $bg -NoNewline }
        else     { Write-Host $text -ForegroundColor $fg -NoNewline }
    } catch {}
}

function Pad([string]$s, [int]$width) {
    if ($width -lt 1) { return '' }
    if ($s.Length -gt $width) {
        if ($width -le 3) { return $s.Substring(0, $width) }
        return $s.Substring(0, $width - 3) + '...'
    }
    return $s.PadRight($width)
}

function Get-Layout {
    $script:W = [Console]::WindowWidth
    $script:H = [Console]::WindowHeight
    # No scrollbars, ever: conhost shows them whenever the buffer outgrows
    # the window (any resize does it - a game switching resolution, a drag
    # of the windowed frame), so re-pin buffer == window on every layout.
    try {
        if ([Console]::BufferWidth -ne $W -or [Console]::BufferHeight -ne $H) {
            $Host.UI.RawUI.BufferSize = New-Object System.Management.Automation.Host.Size($W, $H)
        }
    } catch {}
    # That pin is allowed to fail (a resize still in flight, a buffer conhost
    # won't shrink right now), and it silently used to leave W/H describing a
    # window LARGER than the buffer every draw is clipped to. Take whichever
    # is smaller: an under-drawn row is a cosmetic miss until the next
    # redraw; a coordinate past the buffer is an exception mid-frame.
    try {
        $script:W = [Math]::Min($script:W, [Console]::BufferWidth)
        $script:H = [Math]::Min($script:H, [Console]::BufferHeight)
    } catch {}
    $script:listTop  = 7                       # header block height (6-row logos + gap)
    # $script: qualified on the READS too: an unqualified $H here resolves
    # dynamically and can be shadowed by a caller's local (a $h handle
    # variable did exactly that) - the geometry must come from script scope.
    $script:visible  = [Math]::Max(1, $script:H - $script:listTop - 1)
}

function Draw-GameLine([int]$i) {
    $y = $listTop + ($i - $offset)
    if ($i -lt $offset -or $i -ge $offset + $visible) { return }
    $lineW = $W - 3   # not $w: case-insensitively shadows $W (see Pick-Folder)
    if ($items[$i].Unselectable) {
        # section title (or blank spacer) - muted, slightly outdented
        Write-At 1 $y (Pad ("   " + $items[$i].Name) $lineW) $theme.Hint
        return
    }
    $tags = ''
    $type = $tabs[$tab].Type
    if ($type -in 'Steam', 'Shortcuts', 'Local') {
        $tdp = Get-GameTdp $items[$i]
        if ($items[$i].MaProfile) { $tags += "  [MA profile]" }
        elseif ($tdp)             { $tags += "  [$($tdp)W]" }
        # After the wattage: the two read as one power-and-input strip, and
        # a game can carry both.
        if ($script:gyroEnabled) {
            $gm = Get-GameGyro $items[$i]
            if ($gm) { $tags += '  [GYRO]' }
        }
        # Steam's own lifetime playtime, and only for real Steam games -
        # a non-Steam shortcut has none on record, so it gets no tag rather
        # than a number that would mean something different on every row.
        if ($script:playtimeEnabled -and $items[$i].Steam) {
            $mins = [int](Get-SteamPlaytime)[[string]$items[$i].AppId]
            if ($mins -ge 60) { $tags += "  [$([Math]::Floor($mins / 60))h]" }
        }
    } elseif ($type -eq 'Files' -and $items[$i].Type -eq 'File') {
        # A CURRENTLY WATCHING row is the resume position, so it carries the
        # timestamp whether or not the video-history tags are switched on.
        if ($items[$i].Resume -and ($script:videoHistEnabled -or $items[$i].Watching)) {
            $ts = [TimeSpan]::FromSeconds([double]$items[$i].Resume)
            $pos = if ($ts.Hours -gt 0) { $ts.ToString('h\:mm\:ss') } else { $ts.ToString('m\:ss') }
            $tags += "  [>> $pos]"
        }
        if ($script:videoHistEnabled -and $items[$i].Plays -ge 1) { $tags += "  [x$($items[$i].Plays)]" }
    }
    # A long name gives way to its tags, never the other way round: the tags
    # are cut from the row's end, so a name that filled the row used to take
    # the wattage with it. An edge row also stops short of the 'more' marker
    # Draw-ScrollHints stamps over its last cells.
    $room = $lineW - 7
    if (($i -eq $offset -and $offset -gt 0) -or
        ($i -eq $offset + $visible - 1 -and $offset + $visible -lt $items.Count)) { $room -= 5 }
    $label = [string]$items[$i].Name
    $nameW = [Math]::Max(8, $room - $tags.Length)
    if ($label.Length -gt $nameW) { $label = Pad $label $nameW }
    $label += $tags
    if ($i -eq $selected) {
        Write-At 1 $y (Pad ("  >> " + $label + "  ") $lineW) $theme.SelFg $theme.Accent
    } else {
        $fg = if ($type -eq 'Files' -and $items[$i].Type -ne 'File') { $theme.Bright } else { $theme.Text }
        Write-At 1 $y (Pad ("     " + $label + "  ") $lineW) $fg
    }
}

# The readings behind the corner text. Taken once before the first draw, so
# the tab bar is fitted against the readout's real width from the start
# (otherwise the tabs shift when it fills in), then every minute when idle.
function Update-StatusReadings {
    $script:batteryNext = [CLI.Native]::GetTickCount64() + 60000
    $b = $null
    try { $b = (Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue |
                Select-Object -First 1).EstimatedChargeRemaining } catch {}
    $script:batteryPct = if ($null -ne $b) { [int]$b } else { -1 }
    if ($tdpEnabled) {
        $script:tdpNowW = -1
        try { $now = Get-CurrentTdp; if ($now) { $script:tdpNowW = [int][Math]::Round($now.Stapm) } } catch {}
    }
}

# Clock / battery, right-aligned on the header's spare row. Battery is
# hidden automatically when the machine reports none.
function Get-StatusText {
    $parts = @()
    if ($tdpEnabled -and $script:tdpNowW -gt 0) { $parts += "$($script:tdpNowW)W" }
    if ($script:showBattery -and $script:batteryPct -ge 0) { $parts += "$($script:batteryPct)%" }
    if ($script:showClock) { $parts += [DateTime]::Now.ToString('HH:mm') }   # clock rightmost, in the corner
    return ($parts -join ' ')
}
function Draw-Status {
    try {
        if ($W -le 44) { return }
        # top-right corner, on the tab-bar row; drawn at exactly the text's
        # width so the tabs can use everything to its left
        $txt = Get-StatusText
        $script:statusLast = $txt
        if ($script:statusDrawnLen -gt $txt.Length) {
            # a previously longer readout left characters behind: blank them
            Write-At ($W - $script:statusDrawnLen - 1) 0 (' ' * ($script:statusDrawnLen - $txt.Length)) $theme.Info
        }
        if ($txt) { Write-At ($W - $txt.Length - 1) 0 $txt $theme.Info }   # one column of breathing room
        $script:statusDrawnLen = $txt.Length
    } catch {}
}

$noticeShown = $false
# Set by modals; shown after the next full redraw. Seeded with whatever
# the startup hotkey cycle had to report - that ran long before this
# variable existed, and its one failure mode is precisely the kind that
# shows nothing anywhere else.
$pendingNotice = if ($script:dataNotice) { $script:dataNotice } else { $script:hotkeyUpdateNotice }
# For after a Draw-All, wherever something may have been left to say.
function Show-PendingNotice {
    if (-not $script:pendingNotice) { return }
    Show-Notice $script:pendingNotice
    $script:pendingNotice = $null
}
function Show-Notice([string]$text) {
    Write-At 15 4 (Pad $text ($W - 16)) $theme.Notice
    $script:noticeShown = $true
}
function Clear-Notice {
    if ($script:noticeShown) {
        Write-At 15 4 (' ' * ($W - 16)) $theme.Text
        $script:noticeShown = $false
    }
}

function Draw-All {
    Clear-Host
    Get-Layout
    $script:inModal = $false   # every modal exits through a full redraw
    $script:noticeShown = $false
    $cur = $tabs[$tab]
    $logo = if ($cur.Logo) { $cur.Logo } else { $mascots[$typeMascot[$cur.Type]] }
    for ($i = 0; $i -lt $logo.Count; $i++) {
        Write-At 2 $i $logo[$i] $theme.Logo
    }
    # Tab bar: fit ALL tabs on the row. Tighten padding first, then trim
    # the names themselves so every tab stays visible and nothing can ever
    # write past the row's end (which would wrap or scroll).
    $x = 15
    # keep clear of the TDP/clock/battery in the top-right corner -
    # reserving exactly what the current readout needs, no more
    $st = Get-StatusText
    $statusReserve = if ($st) { $st.Length + 2 } else { 0 }
    $script:statusReserved = $statusReserve
    $avail = [Math]::Max(10, $W - $x - 1 - $statusReserve)
    $names = @($tabs | ForEach-Object { [string]$_.Name })
    $nameLen = ($names | ForEach-Object { $_.Length } | Measure-Object -Sum).Sum
    $padLen = 2; $gap = 2
    if ($nameLen + $names.Count * 2 * $padLen + ($names.Count - 1) * $gap -gt $avail) { $padLen = 1; $gap = 1 }
    if ($nameLen + $names.Count * 2 * $padLen + ($names.Count - 1) * $gap -gt $avail) {
        $budget = $avail - $names.Count * 2 * $padLen - ($names.Count - 1) * $gap
        $maxLen = [Math]::Max(2, [int][Math]::Floor($budget / $names.Count))
        $names = @($names | ForEach-Object {
            if ($_.Length -gt $maxLen) { $_.Substring(0, [Math]::Max(1, $maxLen - 1)) + '~' } else { $_ }
        })
    }
    $padStr = ' ' * $padLen
    $script:tabHit = @()   # extents for mouse hit-testing, cell coords
    for ($t = 0; $t -lt $tabs.Count; $t++) {
        $txt = $padStr + $names[$t] + $padStr
        if ($x + $txt.Length -ge $W) { break }   # belt and braces
        if ($t -eq $tab) { Write-At $x 0 $txt $theme.SelFg $theme.Accent }
        else             { Write-At $x 0 $txt $theme.Hint }
        # parens matter: PS's comma binds tighter than +/- ("$a, $a + 1"
        # builds an array THEN adds), which broke startup here once
        $script:tabHit += ,@($x, ($x + $txt.Length - 1), $t)
        $x += $txt.Length + $gap
    }
    $nReal = @($items | Where-Object { -not $_.Unselectable }).Count   # section rows aren't games
    $count = switch ($cur.Type) {
        'Steam'     { "$nReal Steam games installed" }
        'Shortcuts' { "$nReal shortcuts" }
        'Local'     { "$nReal games installed" }
        'Files'     { Pad "$($cur.Dir)  ($nReal items)" ($W - 16) }
        'Settings'  { 'settings are saved automatically' }
    }
    Write-At 15 1 $count $theme.Info
    $help = if ($cur.Type -eq 'Settings') { Hint '[ {Move}    {Tab}    {A}: change    {B}: quit ]' }
            elseif ($tdpEnabled -and $cur.Type -in 'Steam', 'Shortcuts', 'Local') { Hint '[ {Move}    {A}: launch    {RB}: TDP    {Y}: options    {B}: quit ]' }
            else { Hint '[ {Move}    {Tab}    {A}: launch    {Y}: options    {B}: quit ]' }
    # Clipped to the line: unpadded it WRAPS on a narrow window, and the
    # wrapped tail lands on the first list row.
    Write-At 15 3 (Pad $help ($W - 16)) $theme.Hint
    Draw-Status
    Draw-List
    # AFTER Draw-List: its blanking loop starts at the list top when the list
    # is empty, and used to wipe this line the moment it was written - the
    # empty-tab messages below had been invisible for some time.
    if ($items.Count -eq 0) {
        $msg = if ($cur.Type -eq 'Shortcuts') { 'No .lnk shortcuts in this folder - press A to choose another folder or remove this tab.' }
               # A Files tab on a drive that isn't plugged in: say so, and say
               # what brings it back (Get-TabItems re-lists it on the way in).
               elseif ($cur.Type -eq 'Files' -and -not (Test-FolderPresent ([string]$cur.Root))) {
                   "Can't reach $($cur.Root) - is the drive connected? Come back to this tab once it is." }
               else { 'Nothing found here.' }
        Write-At 6 $listTop (Pad $msg ($W - 8)) $theme.Hint
    }
    Hide-Scrollbars   # full redraws follow the moments bars sneak in (launch, game return, tab config)
    if ($script:autoCheck -and -not $script:updateNoticeShown -and
        (Test-Path (Join-Path $script:dataDir 'update-available.txt'))) {
        $script:updateNoticeShown = $true
        Show-Notice 'Update available  -  SETTINGS -> Check for updates'
    }
}

# Repaint only the list viewport, without Clear-Host, so scrolling doesn't
# flash the whole screen. Lines are padded to full width and overwrite in
# place; only the indicators' last column falls outside that and needs
# explicit blanking.
function Draw-List {
    for ($i = $offset; $i -lt [Math]::Min($offset + $visible, $items.Count); $i++) {
        Draw-GameLine $i
    }
    for ($y = $listTop + [Math]::Max(0, $items.Count - $offset); $y -lt $listTop + $visible; $y++) {
        Write-At 1 $y (' ' * ($W - 3)) $theme.Text
    }
    Draw-ScrollHints
}

# The viewport's edge rows double as the '/\ more' / '\/ more' indicator
# rows, and a game line paints right up to the indicator's second-last
# column - so ANY repaint of an edge row (the selection bar landing there,
# a TDP tag update) must re-stamp the indicators afterwards, or all that
# survives of 'more' is its final 'e'.
function Draw-ScrollHints {
    Write-At ($W - 2) $listTop ' ' $theme.Text
    Write-At ($W - 2) ($listTop + $visible - 1) ' ' $theme.Text
    if ($offset -gt 0)                       { Write-At ($W - 8) $listTop '/\ more' $theme.Scroll }
    if ($offset + $visible -lt $items.Count) { Write-At ($W - 8) ($listTop + $visible - 1) '\/ more' $theme.Scroll }
}

# --- Native gamepad input (XInput) -------------------------------------
# The menu reads the controller directly through XInput, so no AutoHotkey
# key translation is needed while CLInt is focused. Buttons map onto the
# same ConsoleKey values the keyboard switch statements already handle,
# and a disconnected controller is simply "no buttons pressed"
# (XInputGetState returns non-zero) - nothing to crash.
$script:padOk = $true
try {
    Add-Type -Namespace CLIntPad -Name XInput -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)]
private struct XINPUT_GAMEPAD { public ushort wButtons; public byte bLeftTrigger; public byte bRightTrigger; public short sThumbLX; public short sThumbLY; public short sThumbRX; public short sThumbRY; }
[StructLayout(LayoutKind.Sequential)]
private struct XINPUT_STATE { public uint dwPacketNumber; public XINPUT_GAMEPAD Gamepad; }
[DllImport("xinput1_4.dll")]
private static extern uint XInputGetState(uint dwUserIndex, ref XINPUT_STATE pState);
// The left stick folds into the d-pad bits so menus react to either.
// Dominant axis only - a tilted up/down scroll must not drift into a
// tab switch - and engage/release hysteresis so a wobble right at the
// threshold cannot machine-gun fresh presses.
private const int ENGAGE = 16384, RELEASE = 10000;
private static int stickDir = 0;
public static int StickDpad(int lx, int ly) {
    int dir = 0;
    if (Math.Abs(ly) >= Math.Abs(lx)) {
        if (ly >= ENGAGE) dir = 0x0001; else if (ly <= -ENGAGE) dir = 0x0002;
    } else {
        if (lx <= -ENGAGE) dir = 0x0004; else if (lx >= ENGAGE) dir = 0x0008;
    }
    if (dir == 0) {
        int d = stickDir;
        if ((d == 0x0001 && ly >= RELEASE) || (d == 0x0002 && ly <= -RELEASE) ||
            (d == 0x0004 && lx <= -RELEASE) || (d == 0x0008 && lx >= RELEASE)) dir = d;
    }
    stickDir = dir;
    return dir;
}
public static int GetButtons() {
    int b = 0, lx = 0, ly = 0;
    var s = new XINPUT_STATE();
    for (uint i = 0; i < 4; i++) {
        try {
            if (XInputGetState(i, ref s) == 0) {
                b |= s.Gamepad.wButtons;
                if (Math.Abs((int)s.Gamepad.sThumbLX) > Math.Abs(lx)) lx = s.Gamepad.sThumbLX;
                if (Math.Abs((int)s.Gamepad.sThumbLY) > Math.Abs(ly)) ly = s.Gamepad.sThumbLY;
            }
        }
        catch (DllNotFoundException) { return -1; }
    }
    return b | StickDpad(lx, ly);
}
'@
} catch { $script:padOk = $false }

# Button masks -> menu keys; d-pad directions auto-repeat while held.
# GetButtons already folds the left stick into the d-pad bits, so the
# stick inherits these mappings (and the repeat rules) for free.
$PAD_BUTTONS = @(
    @{ Mask = 0x0001; Key = [ConsoleKey]::UpArrow;    Repeat = $true  }   # d-pad/stick up
    @{ Mask = 0x0002; Key = [ConsoleKey]::DownArrow;  Repeat = $true  }   # d-pad/stick down
    # Left/right only switch tabs, so they must NOT auto-repeat: an empty
    # tab redraws instantly, and a brief hold would repeat and skip past it.
    @{ Mask = 0x0004; Key = [ConsoleKey]::LeftArrow;  Repeat = $false }   # d-pad/stick left
    @{ Mask = 0x0008; Key = [ConsoleKey]::RightArrow; Repeat = $false }   # d-pad/stick right
    @{ Mask = 0x1000; Key = [ConsoleKey]::Enter;      Repeat = $false }   # A = launch/open
    @{ Mask = 0x2000; Key = [ConsoleKey]::Escape;     Repeat = $false }   # B = back/quit
    # Y used to be a second "next tab", which the d-pad and stick already
    # do either way - it is the item menu now, matching the M key.
    @{ Mask = 0x8000; Key = [ConsoleKey]::M;          Repeat = $false }   # Y = item menu
    @{ Mask = 0x0200; Key = [ConsoleKey]::F5;         Repeat = $false }   # RB = cycle TDP
    @{ Mask = 0x0100; Key = [ConsoleKey]::PageDown;   Repeat = $true  }   # LB = jump a page
)
$script:padPrev = 0
$script:padHeld = $null
$PAD_DELAY  = 350    # ms a direction must be held before it starts repeating
$PAD_REPEAT = 50     # ms between repeats while held

function Get-PadKey {
    if (-not $script:padOk) { return $null }
    $b = [CLIntPad.XInput]::GetButtons()
    if ($b -lt 0) { $script:padOk = $false; return $null }   # no XInput DLL on this system
    if ($script:conHwnd -ne [IntPtr]::Zero -and
        [CLIntFocus.Win]::GetForegroundWindow() -ne $script:conHwnd) {
        # Another window has focus: those presses belong to it. Track the
        # state anyway so nothing fires spuriously when focus returns.
        $script:padPrev = $b
        $script:padHeld = $null
        return $null
    }
    $fresh = $b -band (-bnot $script:padPrev)
    $script:padPrev = $b
    foreach ($m in $PAD_BUTTONS) {
        if ($fresh -band $m.Mask) {
            $script:padHeld = if ($m.Repeat) {
                @{ Mask = $m.Mask; Key = $m.Key; Until = [CLI.Native]::GetTickCount64() + $PAD_DELAY }
            } else { $null }
            return $m.Key
        }
    }
    if ($script:padHeld) {
        if (-not ($b -band $script:padHeld.Mask)) { $script:padHeld = $null }
        elseif ([CLI.Native]::GetTickCount64() -ge $script:padHeld.Until) {
            $script:padHeld.Until = [CLI.Native]::GetTickCount64() + $PAD_REPEAT
            return $script:padHeld.Key
        }
    }
    return $null
}

# Blocking wait for the next input, whichever device it comes from.
# Returns a [ConsoleKey], so callers switch on it exactly like .Key.
$script:bufferCheckNext = 0
# Cell row -> selectable item index, moving the selection bar there.
# Returns the index, or -1 when the row holds no selectable item. Edge
# rows double as the scroll-hint rows, so any repaint re-stamps them.
function Select-RowAt([int]$y) {
    $i = $script:offset + ($y - $script:listTop)
    if ($y -lt $script:listTop -or $y -ge $script:listTop + $script:visible -or
        $i -ge $script:items.Count -or $script:items[$i].Unselectable) { return -1 }
    if ($i -ne $script:selected) {
        $old = $script:selected
        $script:selected = $i
        Draw-GameLine $old
        Draw-GameLine $i
        Draw-ScrollHints
    }
    return $i
}

# The tab bar is row 0; $tabHit holds each tab's cell extent as recorded
# by the last Draw-All. Shared by the click path and the optional hover
# path so both land on exactly the same tab for a given column.
function Switch-TabAt([int]$x) {
    foreach ($hit in $script:tabHit) {
        if ($x -ge $hit[0] -and $x -le $hit[1]) {
            if ($hit[2] -ne $script:tab) { Switch-Tab ($hit[2] - $script:tab) }
            return
        }
    }
}

# Drain queued mouse events. They share the input buffer with key events -
# and [Console]::KeyAvailable silently throws away whatever non-key events
# sit in front of it - so this must run FIRST in the input loop. Hover
# moves the selection, a left click activates (returned as 'Enter'), a
# click on the tab bar switches tabs, the wheel maps onto the arrows.
# Inside modals events are consumed and dropped: the main-screen geometry
# used here does not apply there.
function Read-MouseEvent {
    if (-not ($script:mouseOk -and $script:mouseEnabled)) { return $null }
    try {
        # $hin, NOT $h: a $h local here shadows the script's $H (window
        # height) for every function called below - Switch-Tab -> Draw-All
        # -> Get-Layout once computed visible = handle - 8 and every draw
        # after that wrote far outside the buffer (blank/broken screen).
        $hin = [CLIntMouse.Win]::GetStdHandle(-10)
        while ($true) {
            $n = [uint32]0
            if (-not [CLIntMouse.Win]::GetNumberOfConsoleInputEvents($hin, [ref]$n) -or $n -eq 0) { return $null }
            $r = New-Object CLIntMouse.Rec
            $got = [uint32]0
            if (-not [CLIntMouse.Win]::PeekConsoleInput($hin, [ref]$r, 1, [ref]$got) -or $got -eq 0) { return $null }
            if ($r.EventType -ne 2) { return $null }   # a key is in front: ReadKey's turn
            [CLIntMouse.Win]::ReadConsoleInput($hin, [ref]$r, 1, [ref]$got) | Out-Null
            if ($r.Flags -band 4) {   # wheel (delta sign lives in the high word)
                $down = [bool]($r.Btn -band 0x80000000)
                # collapse a queued burst of same-direction notches - a fast
                # flick queues faster than a big-library redraw drains - but
                # COUNT them, so a flick still travels as far as it was spun
                $notches = 1
                while ($true) {
                    $n2 = [uint32]0
                    if (-not [CLIntMouse.Win]::GetNumberOfConsoleInputEvents($hin, [ref]$n2) -or $n2 -eq 0) { break }
                    $p = New-Object CLIntMouse.Rec
                    $g2 = [uint32]0
                    if (-not [CLIntMouse.Win]::PeekConsoleInput($hin, [ref]$p, 1, [ref]$g2) -or $g2 -eq 0) { break }
                    if ($p.EventType -ne 2 -or -not ($p.Flags -band 4) -or
                        ([bool]($p.Btn -band 0x80000000)) -ne $down) { break }
                    [CLIntMouse.Win]::ReadConsoleInput($hin, [ref]$p, 1, [ref]$g2) | Out-Null
                    $notches++
                }
                $script:wheelSteps = $notches
                # Modals move their own cursor and have no viewport to scroll
                # independently of it, so there the wheel stays a plain arrow.
                if ($script:inModal) {
                    if ($down) { return 'DownArrow' } else { return 'UpArrow' }
                }
                # On the main list it scrolls the VIEW instead. Moving the
                # selection was self-defeating: the pointer hasn't moved, so
                # the next mouse-move event hover-selected the row under it
                # again and put the cursor straight back - the wheel looked
                # dead. The row the pointer ends up over is recorded here
                # because a wheel record carries the pointer position too.
                $script:wheelY = $r.Y
                $script:hoverMuted = $false   # the mouse is being used again
                if ($down) { return 'ScrollDown' } else { return 'ScrollUp' }
            }
            $leftNow = [bool]($r.Btn -band 1)
            $isMove  = [bool]($r.Flags -band 1)
            # a press is a fresh left-down on a plain button event (flags 0,
            # or 2 for the double-click repeat - already down, so no edge)
            $press   = -not $isMove -and $leftNow -and -not $script:mouseLeftWas
            $script:mouseLeftWas = $leftNow
            # Right button, same press-edge rule: it opens the item menu.
            $rightNow   = [bool]($r.Btn -band 2)
            $rightPress = -not $isMove -and $rightNow -and -not $script:mouseRightWas
            $script:mouseRightWas = $rightNow
            if ($press -or $rightPress) { $script:hoverMuted = $false }   # a click is the mouse taking over
            if ($isMove) {
                # Same cell as last time = the pointer hasn't really gone
                # anywhere: sub-cell wobble, or conhost re-reporting a
                # stationary pointer. Nothing to hover.
                if ($r.X -eq $script:mouseCellX -and $r.Y -eq $script:mouseCellY) { continue }
                $script:mouseCellX = $r.X; $script:mouseCellY = $r.Y
                # First real cell change after pad/keyboard navigation only
                # un-mutes: it takes a deliberate move (any second cell) to
                # hand the selection back, so one stray cell of drift can't
                # steal the cursor from under the controller.
                if ($script:hoverMuted) {
                    $script:hoverMuted = $false
                    # A modal's cursor has moved by pad since the last hover,
                    # so the remembered hover index is stale: clear it, or a
                    # move back onto that same row would look like no change
                    # and fire nothing.
                    $script:modalHover = -1
                    continue
                }
            }
            if ($script:inModal) {
                # inside a modal the published mouse map decides what a row
                # means; the modal's own input loop acts on the pseudo-keys
                $mi = $script:modalOff + ($r.Y - $script:modalTop)
                if ($script:modalTop -lt 0 -or $r.Y -lt $script:modalTop -or
                    $r.Y -ge $script:modalTop + $script:modalRows -or
                    $mi -ge $script:modalCount) { continue }
                if ($isMove) {
                    if ($mi -ne $script:modalHover) { $script:modalHover = $mi; return 'MouseHover' }
                } elseif ($press) { $script:modalHover = $mi; return 'MouseClick' }
                continue
            }
            if ($isMove) {   # movement: hover-select the row under the cursor
                if ($r.Y -eq 0) {
                    # Tab bar. Switching on hover is opt-in (HoverTabs, off by
                    # default): the pointer crosses the bar on its way to the
                    # window edge, and with it on that flips through every tab
                    # it passes over - which is the point when you asked for
                    # it and an accident when you did not.
                    if ($script:hoverTabs) { Switch-TabAt $r.X }
                    continue
                }
                Select-RowAt $r.Y | Out-Null
                continue
            }
            # Right-click acts on the row it lands on, so it selects that row
            # first - the menu that opens is always about the row you pointed
            # at, not wherever the cursor happened to be.
            if ($rightPress) {
                if ($r.Y -ne 0 -and (Select-RowAt $r.Y) -ge 0) { return 'MenuKey' }
                continue
            }
            if (-not $press) { continue }
            if ($r.Y -eq 0) {   # tab bar
                Switch-TabAt $r.X
                continue
            }
            if ((Select-RowAt $r.Y) -ge 0) { return 'Enter' }
        }
    } catch {
        try {
            "$(Get-Date -Format s)  mouse: $($_.Exception.Message)`n$($_.ScriptStackTrace)`n" |
                Add-Content (Join-Path $script:dataDir 'error.log')
        } catch {}
        return $null
    }
}

# Keyboard auto-repeat queues arrows faster than a big-library scroll
# redraw drains them; the backlog then replays absurdly fast and outlives
# the key release. After reading an arrow, consume any auto-repeat
# keydowns of the SAME arrow still queued (peeked, so nothing else is
# eaten). A key-up stops the drain, so deliberate rapid taps all count.
function Drain-RepeatArrows([string]$arrow) {
    if (-not $script:mouseOk) { return }   # same P/Invoke class as the mouse
    $vk = if ($arrow -eq 'UpArrow') { 0x26 } else { 0x28 }
    try {
        $hin = [CLIntMouse.Win]::GetStdHandle(-10)
        while ($true) {
            $n = [uint32]0
            if (-not [CLIntMouse.Win]::GetNumberOfConsoleInputEvents($hin, [ref]$n) -or $n -eq 0) { return }
            $r = New-Object CLIntMouse.Rec
            $got = [uint32]0
            if (-not [CLIntMouse.Win]::PeekConsoleInput($hin, [ref]$r, 1, [ref]$got) -or $got -eq 0) { return }
            # KEY_EVENT overlaps the mouse fields: X = bKeyDown (low half),
            # Btn high word = wVirtualKeyCode
            if ($r.EventType -ne 1 -or $r.X -eq 0 -or
                ((($r.Btn -shr 16) -band 0xFFFF) -ne $vk)) { return }
            [CLIntMouse.Win]::ReadConsoleInput($hin, [ref]$r, 1, [ref]$got) | Out-Null
        }
    } catch {}
}

function Read-InputKey {
    while ($true) {
        $mk = Read-MouseEvent
        if ($mk) { return $mk }
        # Keyboard and pad both mute hover: while the user is driving the
        # selection themselves, a pointer parked over the list must not keep
        # pulling the cursor back to whatever row it happens to sit on.
        if ([Console]::KeyAvailable) {
            $ki = [Console]::ReadKey($true)
            $k = $ki.Key
            # Remote-keyboard apps (Remote Helper's Keyboard mode among them)
            # inject characters as KEYEVENTF_UNICODE, which arrives as
            # VK_PACKET (231) with the real character riding alongside.
            # Translate it back so the switches downstream, which only ever
            # see the ConsoleKey, keep working.
            if ([int]$k -eq 231) {
                $c = $ki.KeyChar
                $k = switch ($c) {
                    ' '        { [ConsoleKey]::Spacebar }
                    "`r"       { [ConsoleKey]::Enter }
                    "`n"       { [ConsoleKey]::Enter }
                    ([char]27) { [ConsoleKey]::Escape }
                    "`t"       { [ConsoleKey]::Tab }
                    ([char]8)  { [ConsoleKey]::Backspace }
                    default    {
                        if     ($c -ge 'a' -and $c -le 'z') { [ConsoleKey]([int][ConsoleKey]::A + ([int]$c - [int][char]'a')) }
                        elseif ($c -ge 'A' -and $c -le 'Z') { [ConsoleKey]([int][ConsoleKey]::A + ([int]$c - [int][char]'A')) }
                        elseif ($c -ge '0' -and $c -le '9') { [ConsoleKey]([int][ConsoleKey]::D0 + ([int]$c - [int][char]'0')) }
                        else { $ki.Key }
                    }
                }
            }
            if ("$k" -in 'UpArrow', 'DownArrow') { Drain-RepeatArrows "$k" }
            $script:hoverMuted = $true
            return $k
        }
        $k = Get-PadKey
        if ($null -ne $k) { $script:hoverMuted = $true; return $k }
        # The window can resize while we sit here waiting (the fullscreen
        # transition settles a beat after launch, a game changes resolution
        # and hands the desktop back smaller, frames get dragged), and a
        # buffer wider than the window means a scrollbar until the next
        # keypress triggered a redraw. Re-pin the buffer promptly instead.
        if ([CLI.Native]::GetTickCount64() -ge $script:bufferCheckNext) {
            $script:bufferCheckNext = [CLI.Native]::GetTickCount64() + 300
            # First, undo any minimize/restore damage (an eaten taskbar
            # click, a window restored off-screen): a heal changes the
            # console size, and the resize check just below then redraws
            # in this same tick.
            Repair-MenuWindow
            Sync-DisplayMode   # a manual Alt+Enter finishes with the proper font and grid
            $resized = $false
            try {
                $cw = [Console]::WindowWidth
                $ch = [Console]::WindowHeight
                # Re-pinning the buffer to a window that SHRANK used to leave
                # $W/$H describing the old, bigger one - and every draw between
                # here and the next full redraw then wrote past the buffer's
                # last column. Hover was the one that noticed, several times a
                # second, because it repaints the scroll hints at W - 2.
                $resized = ($cw -ne $script:W -or $ch -ne $script:H)
                if ([Console]::BufferWidth -ne $cw -or [Console]::BufferHeight -ne $ch) {
                    $Host.UI.RawUI.BufferSize = New-Object System.Management.Automation.Host.Size($cw, $ch)
                }
            } catch {}
            Hide-Scrollbars   # conhost leaves stale bars behind after transient mismatches
            if ($resized) {
                Get-Layout        # geometry first: a modal repaints itself from it next frame
                if (-not $script:inModal) {
                    Snap-Viewport # a shorter viewport can leave the cursor off-screen
                    Draw-All
                }
            }
            # clock/battery refresh (suppressed while a modal owns the screen)
            if (-not $script:inModal) {
                if ([CLI.Native]::GetTickCount64() -ge $script:batteryNext) { Update-StatusReadings }
                $stNow = Get-StatusText
                if ($stNow -ne $script:statusLast) {
                    # grown past the reserved corner (TDP first appearing,
                    # battery hitting 100%)? re-fit the tabs with a full
                    # redraw; otherwise update the corner in place.
                    if ($stNow.Length + 2 -gt $script:statusReserved) { Draw-All }
                    else { Draw-Status }
                }
                # Anything startup had to say waits for here: the first
                # tick's own redraws (above) would have wiped it.
                Show-PendingNotice
            }
        }
        Start-Sleep -Milliseconds 16
    }
}

function Get-PickerEntries($dir) {
    $list = @()
    if ($null -eq $dir) {   # drive list
        # A drive can be present but dying (card readers, USB drives mid-
        # disconnect) - probing it may throw, and with EAP=Stop that used
        # to take the whole app down. Skip anything that won't answer.
        foreach ($d in (Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue | Sort-Object Name)) {
            $alive = $false
            try { $alive = Test-Path $d.Root -ErrorAction SilentlyContinue } catch {}
            if ($alive) {
                $list += [pscustomobject]@{ Name = $d.Root; Path = $d.Root; Type = 'Dir' }
            }
        }
    } else {
        $list += [pscustomobject]@{ Name = '[ use this folder ]'; Path = $dir; Type = 'Pick' }
        $list += [pscustomobject]@{ Name = '..'; Path = $null; Type = 'Up' }
        # Get-ChildItem already skips attribute-hidden folders; also skip
        # dot-prefixed ones (.git, .vscode, ...), hidden by convention.
        # -LiteralPath: bracketed folder names are wildcards to -Path. And
        # Get-DirEntries, because a drive can go away mid-browse.
        $list += @(Get-DirEntries $dir -Dirs |
            Where-Object { -not $_.Name.StartsWith('.') } |
            ForEach-Object { [pscustomobject]@{ Name = $_.Name + '\'; Path = $_.FullName; Type = 'Dir' } })
    }
    return $list
}

# Modal folder browser: A opens a folder or picks the current one via the
# top entry, B goes up a level (above a drive root: the drive list, then
# cancel). Returns the chosen path, or $null if cancelled.
function Pick-Folder([string]$label, [string]$start) {
    $script:inModal = $true
    $dir = $start
    if (-not $dir -or -not (Test-Path -LiteralPath $dir -ErrorAction SilentlyContinue)) { $dir = $env:USERPROFILE }
    $sel = 0; $off = 0
    $entries = @()
    $needList = $true
    # Set whenever this listing was reached by going UP a level: the cursor
    # lands back on '..' instead of on '[ use this folder ]', so holding A
    # (or Enter) climbs out of a deep tree one level per press. Landing on
    # the pick row meant the second press chose the folder you had just
    # left, which is never what a double-tap out of nested folders means.
    $landOnUp = $false
    Clear-Host
    Get-Layout
    while ($true) {
        if ($needList) {
            $entries = @(Get-PickerEntries $dir)
            if ($landOnUp) {
                $i = 0
                while ($i -lt $entries.Count -and $entries[$i].Type -ne 'Up') { $i++ }
                # The drive list has no '..' row - fall back to the top there.
                $sel = $(if ($i -lt $entries.Count) { $i } else { 0 })
                $landOnUp = $false
            }
            if ($sel -ge $entries.Count) { $sel = [Math]::Max(0, $entries.Count - 1) }
            $needList = $false
        }
        Write-At 2 0 (Pad "CHOOSE FOLDER  --  $label" ($W - 4)) $theme.Accent
        Write-At 2 1 (Pad ("Now: " + $(if ($dir) { $dir } else { 'select a drive' })) ($W - 4)) $theme.Info
        Write-At 2 3 (Hint '[ {Move}    {A}: open / choose    {B}: up / cancel ]') $theme.Hint
        $top = 5
        $rows = [Math]::Max(1, $H - $top - 1)
        if ($sel -lt $off) { $off = $sel }
        if ($sel -ge $off + $rows) { $off = $sel - $rows + 1 }
        # NB: the row width must NOT be named $w - PowerShell variables are
        # case-insensitive, so a local "$w = $W - 3" reads its own previous
        # value from the second iteration on, shrinking the width by 3 per
        # drawn row until string ops throw. That crashed the picker once.
        $rowW = $W - 3
        for ($r = 0; $r -lt $rows; $r++) {
            $i = $off + $r
            if ($i -lt $entries.Count) {
                if ($i -eq $sel) { Write-At 1 ($top + $r) (Pad ('  >> ' + $entries[$i].Name + '  ') $rowW) $theme.SelFg $theme.Accent }
                else             { Write-At 1 ($top + $r) (Pad ('     ' + $entries[$i].Name + '  ') $rowW) $theme.Text }
            } else {
                Write-At 1 ($top + $r) (' ' * $rowW) $theme.Text
            }
        }
        # republish the mouse map every frame: the list scrolls ($off) and
        # changes length as folders are entered
        $script:modalTop = $top; $script:modalOff = $off
        $script:modalRows = $rows; $script:modalCount = $entries.Count
        $key = Read-InputKey
        switch ($key) {
            'UpArrow'    { if ($entries.Count) { $sel = ($sel - 1 + $entries.Count) % $entries.Count } }
            'DownArrow'  { if ($entries.Count) { $sel = ($sel + 1) % $entries.Count } }
            'MouseHover' { $sel = $script:modalHover }
            { "$_" -in 'Enter', 'MouseClick' } {
                if ("$_" -eq 'MouseClick') { $sel = $script:modalHover }
                if ($entries.Count -gt 0) {
                    $e = $entries[$sel]
                    if ($e.Type -eq 'Pick') { return $e.Path }
                    elseif ($e.Type -eq 'Dir') { $dir = $e.Path; $sel = 0; $off = 0; $needList = $true }
                    else {   # '..'
                        $parent = Split-Path $dir -Parent
                        $dir = if ([string]::IsNullOrEmpty($parent)) { $null } else { $parent }
                        $sel = 0; $off = 0; $needList = $true; $landOnUp = $true
                    }
                }
            }
            'Escape'    {
                if ($null -eq $dir) { return $null }   # B in the drive list cancels
                $parent = Split-Path $dir -Parent
                $dir = if ([string]::IsNullOrEmpty($parent)) { $null } else { $parent }
                $sel = 0; $off = 0; $needList = $true; $landOnUp = $true
            }
            'Q'         { return $null }
        }
    }
}

# Small modal list of choices; returns the chosen index, or -1 on cancel.
# $notes are plain lines under the choices, for a question that needs them.
function Pick-Option([string]$title, [string[]]$options, [int]$initial = 0, [string[]]$notes = @()) {
    $script:inModal = $true
    # Clamped, not trusted: a caller re-opening after a row it removed can
    # hand in an index past the end of the shorter list.
    $sel = [Math]::Max(0, [Math]::Min($initial, $options.Count - 1))
    $script:modalTop = 4; $script:modalOff = 0
    $script:modalRows = $options.Count; $script:modalCount = $options.Count
    $script:modalHover = 0
    Clear-Host
    Get-Layout
    while ($true) {
        Write-At 2 0 (Pad $title ($W - 4)) $theme.Accent
        Write-At 2 2 (Hint '[ {Move}    {A}: choose    {B}: cancel ]') $theme.Hint
        for ($i = 0; $i -lt $notes.Count -and (5 + $options.Count + $i) -lt ($H - 1); $i++) {
            Write-At 6 (5 + $options.Count + $i) (Pad $notes[$i] ($W - 8)) $theme.Hint
        }
        for ($i = 0; $i -lt $options.Count; $i++) {
            if ($i -eq $sel) { Write-At 1 (4 + $i) (Pad ('  >> ' + $options[$i] + '  ') ($W - 3)) $theme.SelFg $theme.Accent }
            else             { Write-At 1 (4 + $i) (Pad ('     ' + $options[$i] + '  ') ($W - 3)) $theme.Text }
        }
        switch (Read-InputKey) {
            'UpArrow'    { $sel = ($sel - 1 + $options.Count) % $options.Count }
            'DownArrow'  { $sel = ($sel + 1) % $options.Count }
            'MouseHover' { $sel = $script:modalHover }
            { "$_" -in 'Enter', 'MouseClick' } {
                if ("$_" -eq 'MouseClick') { $sel = $script:modalHover }
                return $sel
            }
            'Escape'    { return -1 }
            'Q'         { return -1 }
        }
    }
}

# B / Escape / Q used to close CLInt on the spot, which is easy to do by
# accident on a pad - B is also the back button everywhere else. Ask first.
# Yes sits on top and the cursor starts there, so quitting stays a two-press
# muscle-memory move: B, A. An accidental B is still caught, because it takes
# the second press to go through - and B again cancels the prompt outright.
# SETTINGS -> [ quit CLInt ] stays a direct exit: getting there is already
# deliberate.
function Confirm-Quit {
    return ((Pick-Option 'QUIT CLInt?' @('Yes - quit CLInt', 'No - keep CLInt open')) -eq 0)
}

# Icon picker: mascot list on the left, live art preview on the right.
# Returns a mascot name, '::auto' for automatic assignment, $null on cancel.
function Pick-Mascot([string]$title, [string]$current) {
    $script:inModal = $true
    $names = @($mascots.Keys | Where-Object { $_ -ne 'robot' })   # robot belongs to SETTINGS
    $entries = @('(automatic)') + $names
    $sel = [Math]::Max(0, [array]::IndexOf($entries, $current))
    $script:modalTop = 4; $script:modalOff = 0
    $script:modalRows = $entries.Count; $script:modalCount = $entries.Count
    $script:modalHover = $sel
    Clear-Host
    Get-Layout
    while ($true) {
        Write-At 2 0 (Pad $title ($W - 4)) $theme.Accent
        Write-At 2 2 (Hint '[ {Move}    {A}: choose    {B}: cancel ]') $theme.Hint
        for ($i = 0; $i -lt $entries.Count; $i++) {
            $label = $entries[$i] + $(if ($entries[$i] -eq $current) { '  (current)' } else { '' })
            if ($i -eq $sel) { Write-At 1 (4 + $i) (Pad ('  >> ' + $label + '  ') 30) $theme.SelFg $theme.Accent }
            else             { Write-At 1 (4 + $i) (Pad ('     ' + $label + '  ') 30) $theme.Text }
        }
        $art = if ($sel -gt 0) { $mascots[$entries[$sel]] } else { $null }
        for ($r = 0; $r -lt 7; $r++) {
            $line = if ($art -and $r -lt $art.Count) { $art[$r] } else { '' }
            Write-At 36 (4 + $r) (Pad $line 24) $theme.Logo
        }
        switch (Read-InputKey) {
            'UpArrow'    { $sel = ($sel - 1 + $entries.Count) % $entries.Count }
            'DownArrow'  { $sel = ($sel + 1) % $entries.Count }
            'MouseHover' { $sel = $script:modalHover }
            { "$_" -in 'Enter', 'MouseClick' } {
                if ("$_" -eq 'MouseClick') { $sel = $script:modalHover }
                if ($sel -eq 0) { return '::auto' } else { return $entries[$sel] }
            }
            'Escape'    { return $null }
            'Q'         { return $null }
        }
    }
}

# Modal text prompt: type on the keyboard, Enter/A saves, Esc/B cancels.
# Returns the text, or $null if cancelled. An empty result means "no
# override" - callers treat it as "back to the automatic value".
function Read-TextInput([string]$title, [string]$current) {
    $script:inModal = $true
    $script:modalTop = -1   # keyboard-only modal: no mouse map
    Clear-Host
    Get-Layout
    Write-At 2 0 (Pad $title ($W - 4)) $theme.Accent
    Write-At 2 2 (Hint '[ type on the keyboard    {EnterA}: save    {EscB}: cancel    empty: automatic name ]') $theme.Hint
    $text = $current
    while ($true) {
        Write-At 2 4 (Pad ('> ' + $text + '_') ($W - 4)) $theme.Bright
        if ([Console]::KeyAvailable) {
            $k = [Console]::ReadKey($true)
            switch ($k.Key) {
                'Enter'     { return $text }
                'Escape'    { return $null }
                'Backspace' { if ($text.Length) { $text = $text.Substring(0, $text.Length - 1) } }
                default     { if ($k.KeyChar -and -not [char]::IsControl($k.KeyChar)) { $text += $k.KeyChar } }
            }
        } else {
            $p = Get-PadKey
            if ($p -eq [ConsoleKey]::Enter)  { return $text }
            if ($p -eq [ConsoleKey]::Escape) { return $null }
            Start-Sleep -Milliseconds 16
        }
    }
}

# Scrolling variant of Pick-Option, for lists longer than the screen
# (Pick-Option draws every row it is handed, so the key list would run off
# the bottom). Returns the chosen index, or -1 on cancel.
function Pick-ScrollList([string]$title, [string]$hint, [string[]]$rows, [int]$start = 0) {
    $script:inModal = $true
    if ($rows.Count -eq 0) { return -1 }
    $sel = [Math]::Max(0, [Math]::Min($start, $rows.Count - 1))
    $off = 0
    Clear-Host
    Get-Layout
    while ($true) {
        Write-At 2 0 (Pad $title ($W - 4)) $theme.Accent
        Write-At 2 2 (Pad $hint ($W - 4)) $theme.Hint
        $top = 4
        $vis = [Math]::Max(1, $H - $top - 1)
        if ($sel -lt $off) { $off = $sel }
        if ($sel -ge $off + $vis) { $off = $sel - $vis + 1 }
        $rowW = $W - 3   # NOT $w - see the note in the folder picker
        for ($r = 0; $r -lt $vis; $r++) {
            $i = $off + $r
            if ($i -lt $rows.Count) {
                if ($i -eq $sel) { Write-At 1 ($top + $r) (Pad ('  >> ' + $rows[$i] + '  ') $rowW) $theme.SelFg $theme.Accent }
                else             { Write-At 1 ($top + $r) (Pad ('     ' + $rows[$i] + '  ') $rowW) $theme.Text }
            } else {
                Write-At 1 ($top + $r) (' ' * $rowW) $theme.Text
            }
        }
        $script:modalTop = $top; $script:modalOff = $off
        $script:modalRows = $vis; $script:modalCount = $rows.Count
        switch (Read-InputKey) {
            'UpArrow'    { $sel = ($sel - 1 + $rows.Count) % $rows.Count }
            'DownArrow'  { $sel = ($sel + 1) % $rows.Count }
            'MouseHover' { $sel = $script:modalHover }
            { "$_" -in 'Enter', 'MouseClick' } {
                if ("$_" -eq 'MouseClick') { $sel = $script:modalHover }
                return $sel
            }
            'Escape' { return -1 }
            'Q'      { return -1 }
        }
    }
}

# Full-screen "hold on" line. Setting the key waits on the hotkey script's
# reply (a second or two at worst), and a frozen menu with no explanation
# reads as a crash.
function Show-Working([string]$title, [string]$line) {
    $script:inModal = $true
    $script:modalTop = -1   # no rows: nothing for the mouse to hit-test
    Clear-Host
    Get-Layout
    Write-At 2 0 (Pad $title ($W - 4)) $theme.Accent
    Write-At 2 3 (Pad $line ($W - 4)) $theme.Text
}

# Capture one keypress, raw. Modifier keys don't arrive on their own, so
# Ctrl+Alt+M comes through as a single event with its modifiers attached.
function Read-MenuKeyPress {
    $script:inModal = $true
    $script:modalTop = -1
    Clear-Host
    Get-Layout
    Write-At 2 0 (Pad 'MENU KEY  --  PRESS THE KEY YOU WANT' ($W - 4)) $theme.Accent
    Write-At 2 2 (Pad 'The current menu key is switched off, so it cannot open CLInt over this screen.' ($W - 4)) $theme.Info
    Write-At 2 4 (Pad 'Hold Fn if the key needs it, and press it exactly as you normally would.' ($W - 4)) $theme.Text
    Write-At 2 5 (Pad "If nothing registers, or the wrong key is detected, go back and choose from" ($W - 4)) $theme.Text
    Write-At 2 6 (Pad "the list instead - that binds by name and ignores how your keyboard sends it." ($W - 4)) $theme.Text
    Write-At 2 8 (Pad (Hint '[ {EscB}: cancel ]') ($W - 4)) $theme.Hint
    while ($true) {
        if ([Console]::KeyAvailable) {
            $k = [Console]::ReadKey($true)
            if ($k.Key -eq [ConsoleKey]::Escape -and $k.Modifiers -eq 0) { return $null }
            $name = Convert-KeyPressToAhk $k
            if ($name) { return $name }
        }
        if ((Get-PadKey) -eq [ConsoleKey]::Escape) { return $null }
        Start-Sleep -Milliseconds 16
    }
}

# SETTINGS -> Menu key. Everything about the global hotkey lives here now:
# re-running the installer to change it meant typing at a console that the
# old key could (and did) bury under a fresh copy of CLInt.
function Configure-MenuKey {
    if (-not $script:hotkeyReady) {
        $script:pendingNotice = 'Menu key setup needs app\Hotkey.ps1 - re-run Install.bat.'
        return
    }
    if (-not (Find-AhkExe)) {
        # A global hotkey has to live in something that is always running;
        # AutoHotkey v2 is that something.
        $c = Pick-Option 'MENU KEY  --  this needs AutoHotkey v2 (free, and CLInt is its only user here)' @(
            'Install AutoHotkey v2 now (winget)', 'Not now')
        if ($c -ne 0) { return }
        Clear-Host
        Write-Host ""
        Write-Host "   INSTALLING AUTOHOTKEY V2..." -ForegroundColor $theme.Accent
        Write-Host ""
        try { winget install --id AutoHotkey.AutoHotkey --accept-source-agreements --accept-package-agreements } catch {}
        if (-not (Find-AhkExe)) {
            Write-Host ""
            Write-Host "   Still not found - install it from autohotkey.com, then come back here." -ForegroundColor Yellow
            Write-Host ""
            Write-Host "   press any button to go back" -ForegroundColor $theme.Hint
            $script:inModal = $true   # the menu geometry is gone from this screen
            Read-InputKey | Out-Null
            return
        }
    }
    while ($true) {
        $curKey = Get-MenuKeyName $script:rootDir
        $st     = Get-MenuKeyStatus $script:rootDir
        if (-not $curKey -and $st) { $curKey = $st.Key }
        $title = "MENU KEY  --  currently: $(Get-MenuKeyLabel $curKey)"
        if ($st -and $st.State -in 'fail', 'unknown') { $title += '   (not working - pick another)' }
        $opts = @('Choose from a list',
                  'Press the key I want to use',
                  'Turn the menu key off',
                  'Done')
        $c = Pick-Option $title $opts
        if ($c -lt 0 -or $c -eq 3) { return }

        if ($c -eq 2) {
            Show-Working 'MENU KEY' 'Turning the menu key off...'
            $script:pendingNotice = (Set-MenuKey $script:rootDir 'off').Message
            return
        }

        # Kill the current binding BEFORE asking for a new one. Re-binding
        # the key you already use means pressing it while it still works,
        # which used to launch CLInt on top of the thing doing the rebind.
        Show-Working 'MENU KEY' 'Releasing the current key...'
        $sus = Suspend-MenuKey $script:rootDir
        if (-not $sus.Ok) {
            # The old key might still be live, so nobody gets asked to PRESS
            # one - that press would open CLInt over the screen asking for
            # it, which is the whole bug. Choosing by name is unaffected, so
            # offer that rather than dead-ending here.
            if ((Pick-Option "MENU KEY  --  $($sus.Message)" @('Choose from a list anyway', 'Cancel')) -ne 0) {
                Set-MenuKey $script:rootDir $curKey | Out-Null   # leave the old binding as we found it
                return
            }
            $c = 0
        }

        $chosen = $null
        if ($c -eq 0) {
            $choices = @(Get-MenuKeyChoices)
            $rows    = @($choices | ForEach-Object { $_.Label.PadRight(20) + $_.Hint })
            $start   = [Math]::Max(0, [array]::IndexOf(@($choices | ForEach-Object { $_.Key }), $curKey))
            $pick = Pick-ScrollList 'MENU KEY  --  CHOOSE A KEY' `
                        (Hint '[ {Move}    {A}: choose    {B}: cancel ]') $rows $start
            if ($pick -ge 0) { $chosen = $choices[$pick].Key }
        } else {
            while (-not $chosen) {
                $name = Read-MenuKeyPress
                if (-not $name) { break }
                $lbl = Get-MenuKeyLabel $name
                $warn = if (Test-MenuKeyIsTypingKey $name) {
                    '   WARNING: a typing key opens the menu every time you press it, everywhere'
                } else { '' }
                $c2 = Pick-Option "DETECTED: $lbl$warn" @("Use $lbl", 'That is the wrong key - press again', 'Cancel')
                if ($c2 -eq 0) { $chosen = $name } elseif ($c2 -ne 1) { break }
            }
        }

        # Cancelled anywhere above: put back exactly what was there before,
        # because the release step already switched it off.
        if (-not $chosen) {
            Show-Working 'MENU KEY' 'Restoring the previous key...'
            Set-MenuKey $script:rootDir $curKey | Out-Null
            return
        }

        Show-Working 'MENU KEY' "Setting $(Get-MenuKeyLabel $chosen)..."
        $res = Set-MenuKey $script:rootDir $chosen
        $script:pendingNotice = $res.Message
        if ($res.Ok) { return }
        if ((Pick-Option "MENU KEY  --  $($res.Message)" @('Try another key', 'Leave it')) -ne 0) { return }
    }
}

# The options that live on a sub-page. Kept apart from the SETTINGS switch
# because the sub-page, not the main list, is what dispatches them now.
function Invoke-SettingsAction([string]$key) {
    switch ($key) {
        'NonSteam' {
            $script:nonSteamEnabled = -not $script:nonSteamEnabled
            $settings['NonSteam'] = $script:nonSteamEnabled
            Save-Settings
            try { $script:games = @(Get-SteamLibrary) } catch { $script:games = @() }
            Add-MaProfileTags $games
            Build-Tabs   # rebuild Steam tabs with/without non-Steam apps
        }
        'GroupNonSteam' {
            $script:groupNonSteam = -not $script:groupNonSteam
            $settings['GroupNonSteam'] = $script:groupNonSteam
            Save-Settings
            Build-Tabs   # re-split the Steam tabs with/without the section
        }
        'Recent' {
            $script:recentEnabled = -not $script:recentEnabled
            $settings['Recent'] = $script:recentEnabled
            Save-Settings
            Build-Tabs   # apply or undo the recent-first sorting
        }
        'RecentDays' {
            # A steps through the windows that make sense, the way a toggle
            # steps through two - the same treatment as "Counts as watched at".
            $i = [array]::IndexOf($script:recentDaysOpts, $script:recentDays)
            $script:recentDays = $script:recentDaysOpts[($i + 1) % $script:recentDaysOpts.Count]
            $settings['RecentDays'] = $script:recentDays
            Save-Settings
            Build-Tabs   # re-split every game list against the new window
            $script:pendingNotice = if ($script:recentDays -le 0) {
                'Every game you have played from CLInt now shows under RECENTLY PLAYED.'
            } else {
                "Games played within $(Get-RecentDaysLabel $script:recentDays) now show under RECENTLY PLAYED."
            }
        }
        'Playtime' {
            $script:playtimeEnabled = -not $script:playtimeEnabled
            $settings['Playtime'] = $script:playtimeEnabled
            Save-Settings
            # The tag is stamped by Draw-GameLine every frame, so there is
            # no tab to rebuild - the next paint already has it right.
        }
        'OfflinePlaytime' {
            $script:offlinePlaytime = -not $script:offlinePlaytime
            $settings['OfflinePlaytime'] = $script:offlinePlaytime
            Save-Settings
            # The cached per-app totals were built under the old rule, so
            # drop them; the next paint re-reads localconfig.vdf fresh.
            Clear-SteamLocalConfigCache
        }
        'SessionTime' {
            $script:sessionTimeOn = -not $script:sessionTimeOn
            $settings['SessionTime'] = $script:sessionTimeOn
            Save-Settings
            # Read by Draw-LandingScreen at the next WELCOME BACK.
        }
        'VideoPlayer' {
            if (-not $script:playerHost) {
                # Nothing to switch to: say what's missing rather than
                # toggle a setting that couldn't be honoured.
                $script:pendingNotice = 'The built-in player uses VLC as its engine. Install VLC (videolan.org) and it appears here.'
            } else {
                $script:builtinPlayer = -not $script:builtinPlayer
                $settings['VideoPlayer'] = if ($script:builtinPlayer) { 'builtin' } else { 'default' }
                Save-Settings
            }
        }
        'PlayerHints' {
            $script:playerHints = -not $script:playerHints
            $settings['PlayerHints'] = $script:playerHints
            Save-Settings
            # Nothing on screen here changes - the next player launch reads it.
        }
        'Subtitles' {
            $script:subtitlesOn = -not $script:subtitlesOn
            $settings['Subtitles'] = $script:subtitlesOn
            Save-Settings
        }
        'WatchedAt' {
            # A steps through the few values that make sense, the way a
            # toggle steps through two - no picker for four numbers.
            $i = [array]::IndexOf($script:watchedPctOpts, $script:watchedPct)
            $script:watchedPct = $script:watchedPctOpts[($i + 1) % $script:watchedPctOpts.Count]
            $settings['WatchedPercent'] = $script:watchedPct
            Save-Settings
            $script:pendingNotice = if ($script:watchedPct -eq 100) {
                'Only a video played right to the end counts as watched.'
            } else {
                "Stopping after $($script:watchedPct)% of a video now counts as a full watch."
            }
        }
        'VideoMaProfile' {
            # Off, then every MA profile in turn - read fresh each press, so
            # one made in MA a minute ago is already in the cycle.
            $opts = @('') + @(Get-MaVideoChoices)
            $i = [array]::IndexOf($opts, $script:videoMaProfile)
            $script:videoMaProfile = $opts[($i + 1) % $opts.Count]
            $settings['VideoMaProfile'] = $script:videoMaProfile
            Save-Settings
            $script:pendingNotice = if ($script:videoMaProfile) {
                "Videos now use the '$(Get-MaVideoLabel $script:videoMaProfile)' profile from Motion Assistant."
            } else {
                'Videos use whatever Motion Assistant profile is current.'
            }
        }
        'VideoHist' {
            $script:videoHistEnabled = -not $script:videoHistEnabled
            $settings['VideoHistory'] = $script:videoHistEnabled
            Save-Settings
            Build-Tabs   # rebuild file tabs with/without tags
        }
        'Watching' {
            $script:watchingEnabled = -not $script:watchingEnabled
            $settings['CurrentlyWatching'] = $script:watchingEnabled
            Save-Settings
            Build-Tabs   # apply or undo the CURRENTLY WATCHING section
        }
        'UpNext' {
            $script:upNextEnabled = -not $script:upNextEnabled
            $settings['UpNext'] = $script:upNextEnabled
            Save-Settings
            Build-Tabs   # apply or undo the UP NEXT section
        }
        'VlcInfo' {
            $script:pendingNotice = 'With VLC (videolan.org): fullscreen playback, the menu returns when a video ends, and resume markers work.'
        }
    }
}

# A settings sub-page: looks like Pick-Option, but it stays open after a
# choice and rebuilds its rows each pass, so a toggle shows its new value
# where you are rather than sending you back to SETTINGS to check.
function Show-SettingsGroup([string]$title, [scriptblock]$build) {
    $script:inModal = $true
    $sel = 0
    $script:modalTop = 4; $script:modalOff = 0
    $script:modalHover = 0
    $notice = ''
    $drawn = 0     # rows painted last pass - see the blanking loop below
    Clear-Host
    Get-Layout
    while ($true) {
        $rows = @(& $build)
        if ($rows.Count -eq 0) { return }
        $script:modalRows = $rows.Count; $script:modalCount = $rows.Count
        if ($sel -ge $rows.Count) { $sel = $rows.Count - 1 }
        Write-At 2 0 (Pad $title ($W - 4)) $theme.Accent
        Write-At 2 2 (Hint '[ {Move}    {A}: change    {B}: back ]') $theme.Hint
        for ($i = 0; $i -lt $rows.Count; $i++) {
            if ($i -eq $sel) { Write-At 1 (4 + $i) (Pad ('  >> ' + $rows[$i].Name + '  ') ($W - 3)) $theme.SelFg $theme.Accent }
            else             { Write-At 1 (4 + $i) (Pad ('     ' + $rows[$i].Name + '  ') ($W - 3)) $theme.Text }
        }
        # These pages can lose a row to the change just made - turning
        # "Recently played first" off takes the window row under it away,
        # switching the built-in player off takes three - and the rows are
        # painted in place, not cleared first. So blank what the shorter
        # list vacated: the old bottom row, and the notice line, which has
        # moved up with it. Left alone they sit there as duplicates.
        for ($i = $rows.Count; $i -le $drawn + 1; $i++) {
            Write-At 1 (4 + $i) (' ' * ($W - 3)) $theme.Text
        }
        $drawn = $rows.Count
        # Padded every pass, so the line blanks itself once the notice has
        # been answered by the next keypress.
        Write-At 2 (5 + $rows.Count) (Pad $notice ($W - 4)) $theme.Notice
        $notice = ''
        switch (Read-InputKey) {
            'UpArrow'    { $sel = ($sel - 1 + $rows.Count) % $rows.Count }
            'DownArrow'  { $sel = ($sel + 1) % $rows.Count }
            'MouseHover' { $sel = $script:modalHover }
            { "$_" -in 'Enter', 'MouseClick' } {
                if ("$_" -eq 'MouseClick') { $sel = $script:modalHover }
                Invoke-SettingsAction $rows[$sel].Key
                # Shown here rather than left for the SETTINGS redraw: the
                # answer belongs with the row that raised it.
                if ($script:pendingNotice) { $notice = $script:pendingNotice; $script:pendingNotice = $null }
            }
            'Escape'    { return }
            'Q'         { return }
        }
    }
}

# ------------------------------------------------------- Item menu ---
# Y on the pad, M (or the keyboard's own Menu key) and right-click all open
# this: what can be done to the row under the cursor. The options are built
# from the row itself, so nothing dead is ever offered - a video with no
# resume position has no "reset position" line at all.
function Show-ItemMenu {
    if ($script:items.Count -eq 0) { return }
    $it = $script:items[$script:selected]
    if (-not $it -or $it.Unselectable) { return }
    # Rows with nothing to offer - '..', a settings row - do nothing at
    # all. A menu that exists only to say "no options here" is worse than
    # the button appearing to be idle on that row.
    $type = $tabs[$script:tab].Type
    if ($type -in 'Steam', 'Shortcuts', 'Local')                 { Show-GameMenu $it }
    elseif ($type -eq 'Files' -and $it.Type -eq 'File') { Show-VideoMenu $it }
    elseif ($type -eq 'Files' -and $it.Type -eq 'Dir')  { Show-FolderMenu $it }
}

# Watch an install record disappear, which is how an uninstall is known to
# have gone through. $StopOnFocus is for the hidden wait: the menu coming
# back to the front means the user has finished with Steam one way or the
# other, and usually means they cancelled.
function Wait-ForUninstall($manifest, [int]$ms, [bool]$stopOnFocus = $false, [bool]$keepFront = $false,
                          $hideSteamAfter = $null) {
    if (-not $manifest) { return $false }   # never found it: nothing to watch
    $until = [CLI.Native]::GetTickCount64() + $ms
    $grabs = 0
    while ([CLI.Native]::GetTickCount64() -lt $until) {
        Start-Sleep -Milliseconds 200
        # Whatever Steam has just put on screen goes away again the moment
        # it appears, so it is never left sitting in front of the menu.
        if ($null -ne $hideSteamAfter) { Hide-NewSteamWindows $hideSteamAfter }
        if (-not (Test-Path $manifest)) { return $true }
        # No console handle means we can neither tell where the focus is nor
        # ask for it back - not the same thing as being in the background.
        $haveHwnd = ($script:conHwnd -ne [IntPtr]::Zero)
        $isFront  = ($haveHwnd -and [CLIntFocus.Win]::GetForegroundWindow() -eq $script:conHwnd)
        if ($stopOnFocus -and $isFront) { return $false }
        # Handing Steam a command brings its window up whether or not it has
        # anything to show. Take the front back - the user asked CLInt to do
        # this and should still be looking at CLInt when it finishes. Capped,
        # so a deliberate alt-tab away isn't fought over for the whole wait.
        if ($keepFront -and $haveHwnd -and -not $isFront -and $grabs -lt 5) {
            Show-MenuWindow
            $grabs++
        }
    }
    return $false
}

# Y on a game row. The rows are built from what is true of this game, so
# nothing dead is ever offered - and when nothing is true of it, Y stays
# inert on that row exactly as it did before there was anything but the
# uninstall here.
function Show-GameMenu($g) {
    $sel = 0
    $saidTrigger = $false   # a gyro trigger was picked during this visit
    $touchedGyro = $false   # any gyro row was picked during this visit
    while ($true) {
        $opts = @(); $acts = @()
        # First when it is there: on a row sitting up in the RECENTLY PLAYED
        # section, this is the reason the menu was opened. Gated on the window
        # as well as the entry, so the row appears for precisely the games the
        # section is showing - offering it on an older entry would look like it
        # had done nothing.
        if ($script:recentEnabled -and (Test-RecentGame $g)) {
            $opts += 'Remove from recently played'; $acts += 'unrecent'
        }
        # The same cycle RB runs, spelled out: RB is the quick way and stays
        # the quick way, but it gives no clue that it exists or what the next
        # step is, so the wattage is a row here too. Same order, same store -
        # both go through Step-GameTdp. Left out when Motion Assistant has its
        # own profile for the game, since then the cycle sets nothing (RB says
        # so in a notice; a row that has to explain why it does nothing is
        # worse than no row).
        if ($script:tdpEnabled -and -not $g.MaProfile) {
            $opts += "TDP: $(Get-TdpLabel (Get-GameTdp $g))"; $acts += 'tdp'
        }
        # Specialist enough to live only here - no keybind of its own - and
        # only where Motion Assistant is around to act on it. Skipped for
        # shortcuts that merely open something: nothing is played, so there is
        # no session to turn the gyro on for.
        # All three rows state what is set and flip it in place: picking one
        # loops back into the menu with the row reworded rather than dropping
        # to the list, so on/off, the type and when it runs can be set in one
        # visit. The other two rows only exist while gyro is on - on their own
        # they would set nothing running - and they step through their handful
        # of values rather than opening a list of their own.
        if ($script:gyroEnabled -and $g.Track -ne 'Window') {
            $gmode = Get-GameGyro $g
            if ($gmode) {
                $opts += 'Gyro: on'; $acts += 'gyrooff'
                $opts += "Gyro type: $(Get-GyroModeLabel $gmode $g)"
                $acts += $(if ($gmode -eq $script:GYRO_STICK) { 'gyromouse' } else { 'gyrostick' })
                $opts += "Gyro button: $(Get-GyroTriggerLabel (Get-GameGyroTrigger $g))"
                $acts += 'gyrowhen'
            } else {
                $opts += 'Gyro: off'; $acts += 'gyroon'
            }
        }
        # Steam uninstalls its own games, a Local tab's are ours to remove. A
        # non-Steam shortcut is just a path Steam was told about, so there is
        # nothing to remove and nothing to say about it.
        if ($g.Steam -or "$($g.AppId)" -like 'localgames:*') { $opts += 'Uninstall this game'; $acts += 'uninstall' }
        if ($opts.Count -eq 0) { return }
        $name = "$([string]$g.Name)".ToUpper()
        $c = Pick-Option $name ($opts + @('Return')) $sel
        if ($c -lt 0 -or $c -ge $acts.Count) {   # B, or Return
            Draw-All
            # Settled on the way out, where there is a screen to do it on: a
            # trigger Motion Assistant has not read yet is not merely
            # inactive, it stops the gyro outright - so rather than sending
            # the user off to restart Motion Assistant, restart it for them
            # (Invoke-MaRearm; the one-time task registration is offered here
            # because a trigger was just picked, so the prompt has a reason).
            # Armed is re-tested now rather than kept from the pick: a
            # trigger cycled back off needs nothing, however it looked
            # mid-visit.
            if ($saidTrigger -and -not (Test-GyroArmed)) {
                Invoke-MaRearm -OfferSetup
            }
            # After the rearm on purpose: a restarted MA still cannot pick
            # one trigger out of two identical pads, so when both warnings
            # apply this is the one left standing. Judged against the final
            # state rather than the picks - a pairing cycled back out of
            # needs nothing said about it.
            if ($touchedGyro -and (Get-GameGyro $g) -eq $script:GYRO_STICK -and
                (Get-GameGyroTrigger $g) -ne $script:GYRO_TRIG_NONE) {
                $warn = Get-GyroStickWarning
                if ($warn) { Show-Notice $warn }
            }
            return
        }
        switch ($acts[$c]) {
            'unrecent'  { Remove-RecentGame $g; return }
            'tdp'       { Step-GameTdp $g | Out-Null }
            'gyroon'    { Set-GameGyroPref $g $script:GYRO_MOUSE }   # mouse is where MA starts
            'gyromouse' { Set-GameGyroPref $g $script:GYRO_MOUSE }
            'gyrostick' { Set-GameGyroPref $g $script:GYRO_STICK }
            'gyrowhen'  { $saidTrigger = ((Step-GameGyroTrigger $g) -ne $script:GYRO_TRIG_NONE) }
            'gyrooff'   { Set-GameGyroPref $g $null }
            'uninstall' {
                if ($g.Steam) { Invoke-GameUninstall $g $name } else { Invoke-LocalUninstall $g $name }
                return
            }
        }
        if ($acts[$c] -like 'gyro*') { $touchedGyro = $true }
        # A TDP or gyro row was picked: come back around with the cursor held
        # on it, so A on the spot keeps cycling.
        $sel = $c
    }
}

# The preference only - MA's own file is not touched until the game is
# actually launched, so nothing about the machine changes from in here.
# No redraw or notice either: the caller re-opens the menu, whose rows say
# the new state, and the list's [GYRO] tag catches up on the Draw-All when
# the menu closes.
function Set-GameGyroPref($g, [string]$mode) {
    $k = [string]$g.AppId
    if ($mode) {
        # Switching type keeps the trigger: they are two answers about the
        # same gyro, and having one reset the other would be a surprise.
        $script:gyroMap[$k] = @{ Mode = $mode; Trigger = (Get-GameGyroTrigger $g) }
    } else { $script:gyroMap.Remove($k) }
    Save-GyroMap
    Assert-GyroArmer   # turning gyro off may have been the last trigger
}

# Round the four values and back to always-on, the same shape as the TDP
# cycle: four is few enough to step through, and a list modal on top of a
# list modal for one setting would be heavier than the setting is.
function Step-GameGyroTrigger($g) {
    $k = [string]$g.AppId
    if (-not $script:gyroMap.ContainsKey($k)) { return $script:GYRO_TRIG_NONE }
    $cur  = $script:gyroMap[$k].Trigger
    $next = $script:gyroTrigModes[([array]::IndexOf($script:gyroTrigModes, $cur) + 1) % $script:gyroTrigModes.Count]
    $script:gyroMap[$k].Trigger = $next
    Save-GyroMap
    # MA has to have this in its startup profile to watch the trigger at all.
    Assert-GyroArmer
    return $next
}

# Out of the section and back into the A-Z list below it - with the cursor
# following the game there, so where it went is visible instead of the
# whole list appearing to reshuffle under a stationary highlight. Nothing
# else is forgotten: playing it again records it afresh and it returns.
function Remove-RecentGame($g) {
    Remove-RecentEntry $g
    foreach ($gt in $script:tabs) {
        if ($gt.Type -in 'Steam', 'Shortcuts', 'Local') { $gt.Items = @(Sort-Games $gt.Items) }
    }
    $script:items = @(Get-TabItems $script:tab)
    $i = [array]::IndexOf($script:items, $g)
    if ($i -ge 0) { $script:selected = $i }
    $script:selected = [Math]::Min($script:selected, [Math]::Max(0, $script:items.Count - 1))
    Snap-Selection
    Snap-Viewport
    Draw-All
    Show-Notice "$($g.Name) removed from recently played."
}

function Invoke-GameUninstall($g, [string]$name) {
    # Our own confirmation, driven by the d-pad like everything else here.
    # It is not a formality: app_uninstall below removes the game outright
    # without asking, so this prompt is the only thing in front of it.
    $sure = Pick-Option "UNINSTALL $name  --  ARE YOU SURE?" @('Yes - uninstall it', 'Cancel')
    if ($sure -ne 0) { Draw-All; return }
    Draw-All
    Show-Notice "Uninstalling $($g.Name)..."
    $manifest = Get-AppManifestPath ([string]$g.AppId)

    # steam://uninstall always raises Steam's own confirmation, which wants a
    # mouse. The client's console command does the same job with no dialog at
    # all, and the client takes console commands as +arguments - so that is
    # the one we ask for, having just done the asking ourselves.
    # -silent asks the client not to put its window up; the topmost pin is
    # what actually guarantees it, since a forwarded command raises Steam
    # regardless. Both, so the common case never even flickers.
    $gone = $false
    $steamBefore = Get-SteamWindows   # anything already open is not ours to touch
    $script:steamHidden = @{}
    Set-MenuTopmost $true
    try {
        $fired = $false
        try {
            $exe = Join-Path (Get-SteamPath) 'steam.exe'
            if (Test-Path $exe) {
                Start-Process $exe -ArgumentList '-silent', '+app_uninstall', ([string]$g.AppId)
                $fired = $true
            }
        } catch {}
        if (-not $fired) { Start-Process "steam://uninstall/$($g.AppId)" }
        # A silent removal lands in a moment, so wait a little with the menu
        # still up and in front. Focus is taken back as well as the z-order:
        # Steam can hold the keyboard from behind, which would leave the menu
        # looking right but ignoring the pad.
        $gone = Wait-ForUninstall $manifest 12000 -keepFront $true -hideSteamAfter $steamBefore
    } finally {
        Set-MenuTopmost $false        # never leave the console pinned over the desktop
        Hide-NewSteamWindows $steamBefore   # and never leave Steam's window behind either
    }
    # Still here: this client wouldn't take the command and has put its own
    # dialog up instead. That one needs answering, so stop covering it and
    # get out of the way. The URL is NOT fired as well - that would be a
    # second prompt stacked on the first.
    if (-not $gone -and $manifest) {
        Restore-HiddenSteamWindows   # whatever it wants answering, put it back on screen
        Hide-MenuWindow
        $gone = Wait-ForUninstall $manifest 180000 -stopOnFocus $true
    }
    Show-MenuWindow   # however it went, the user ends up back here
    try { $script:games = @(Get-SteamLibrary) } catch { $script:games = @() }
    Add-MaProfileTags $games
    Clear-SteamLocalConfigCache   # an uninstall leaves the playtime behind; re-read anyway
    Build-Tabs
    $script:items = @(Get-TabItems $script:tab)
    $script:selected = [Math]::Min($script:selected, [Math]::Max(0, $script:items.Count - 1))
    Snap-Selection
    Snap-Viewport
    Draw-All
    if ($gone) { Show-Notice "$($g.Name) uninstalled." }
    else       { Show-Notice "$($g.Name) is still installed - the uninstall wasn't finished." }
}

# Deleting from a Files tab goes through the shell's own file operation, so a
# file on a drive with a Recycle Bin lands there and can be brought back.
# Silent, no confirmation and no error dialogs: CLInt asks its own question
# first, and a Windows dialog over a fullscreen pad-driven menu is a trap.
# Two struct layouts because SHFILEOPSTRUCT is packed on 32-bit Windows only.
try {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace CLIntRecycle {
public static class Bin {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct Op64 { public IntPtr hwnd; public uint wFunc; public string pFrom; public string pTo;
                  public ushort fFlags; public int fAnyOperationsAborted; public IntPtr hNameMappings;
                  public string lpszProgressTitle; }
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode, Pack = 1)]
    struct Op32 { public IntPtr hwnd; public uint wFunc; public string pFrom; public string pTo;
                  public ushort fFlags; public int fAnyOperationsAborted; public IntPtr hNameMappings;
                  public string lpszProgressTitle; }
    [DllImport("shell32.dll", CharSet = CharSet.Unicode, EntryPoint = "SHFileOperationW")]
    static extern int Run64(ref Op64 op);
    [DllImport("shell32.dll", CharSet = CharSet.Unicode, EntryPoint = "SHFileOperationW")]
    static extern int Run32(ref Op32 op);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    static extern bool GetVolumeNameForVolumeMountPointW(string root, System.Text.StringBuilder name, int len);
    // "C:\" -> "\\?\Volume{guid}\", "" when there is no telling.
    public static string Volume(string root) {
        var sb = new System.Text.StringBuilder(64);
        return GetVolumeNameForVolumeMountPointW(root, sb, 64) ? sb.ToString() : "";
    }
    // What a folder (or file) takes up, links not followed.
    public static long Size(string path) {
        long total = 0;
        try {
            if (System.IO.File.Exists(path)) return new System.IO.FileInfo(path).Length;
            foreach (System.IO.FileSystemInfo f in new System.IO.DirectoryInfo(path).EnumerateFileSystemInfos()) {
                try {
                    if ((f.Attributes & System.IO.FileAttributes.Directory) == 0) total += ((System.IO.FileInfo)f).Length;
                    else if ((f.Attributes & System.IO.FileAttributes.ReparsePoint) == 0) total += Size(f.FullName);
                } catch { }
            }
        } catch { }
        return total;
    }
    // FO_DELETE; FOF_SILENT | FOF_NOCONFIRMATION | FOF_NOERRORUI, + FOF_ALLOWUNDO to recycle.
    public static int Delete(string path, bool recycle) {
        ushort flags = 0x0004 | 0x0010 | 0x0400;
        if (recycle) flags |= 0x0040;
        string from = path + "\0\0";
        if (IntPtr.Size == 8) {
            Op64 op = new Op64(); op.wFunc = 3; op.pFrom = from; op.fFlags = flags;
            int r = Run64(ref op);
            return (r == 0 && op.fAnyOperationsAborted != 0) ? -1 : r;
        } else {
            Op32 op = new Op32(); op.wFunc = 3; op.pFrom = from; op.fFlags = flags;
            int r = Run32(ref op);
            return (r == 0 && op.fAnyOperationsAborted != 0) ? -1 : r;
        }
    }
}
}
'@
} catch {}

# Why deleting this would be for good, '' when it would reach the Recycle Bin
# - so the confirmation can say which it is. Windows keeps a bin on fixed
# drives only (not a USB stick, a card or a network share), it can be turned
# off, and anything bigger than the bin's size limit skips it without a word.
function Get-RecycleProblem([string]$path, [long]$size = 0) {
    $none = 'this drive has no Recycle Bin'
    try {
        $root = [System.IO.Path]::GetPathRoot($path)
        if (-not $root -or $root.StartsWith('\\')) { return $none }
        $drive = New-Object System.IO.DriveInfo $root
        if ($drive.DriveType -ne [System.IO.DriveType]::Fixed) { return $none }
        $exp = 'HKCU:\Software\Microsoft\Windows\CurrentVersion'
        $off = 'the Recycle Bin is turned off'
        if ((Get-ItemProperty "$exp\Policies\Explorer" -ErrorAction SilentlyContinue).NoRecycleFiles -eq 1) { return $off }
        $bin = $null
        if ([CLIntRecycle.Bin]::Volume($root) -match '\{[0-9A-Fa-f-]+\}') {
            $bin = Get-ItemProperty "$exp\Explorer\BitBucket\Volume\$($Matches[0])" -ErrorAction SilentlyContinue
        }
        if ($bin.NukeOnDelete -eq 1) { return $off }
        # Windows' own default until it writes one: 10% of the first 40 GB
        # and 5% of the rest.
        $max = if ($null -ne $bin.MaxCapacity) { [long]$bin.MaxCapacity * 1MB }
               else { [long]([Math]::Min($drive.TotalSize, 40GB) * 0.1 + [Math]::Max(0, $drive.TotalSize - 40GB) * 0.05) }
        if ($size -gt $max) { return 'too big for the Recycle Bin' }
        return ''
    } catch { return $none }
}
function Test-RecycleDrive([string]$path) { return -not (Get-RecycleProblem $path) }

# Y-menu "Delete" on a Files-tab file or folder. Always asks first, with No
# on top and the cursor on it: unlike quitting, nothing undoes this from
# inside CLInt, so the muscle-memory press must be the harmless one.
# Returns $true when something was deleted (the caller's menu then closes -
# the row it was opened on is gone); $false on No, leaving the caller to
# redraw since Pick-Option cleared the screen.
function Remove-FileItem($it) {
    $path = ([string]$it.Path).TrimEnd('\')
    $isDir = $it.Type -eq 'Dir'
    $leaf = [System.IO.Path]::GetFileName($path)
    $forGood = Get-RecycleProblem $path ([CLIntRecycle.Bin]::Size($path))
    $recycle = -not $forGood
    if ($isDir) {
        $n = @(Get-ChildItem -LiteralPath $path -File -Recurse -Force -ErrorAction SilentlyContinue).Count
        $files = if ($n -eq 1) { '1 FILE' } else { "$n FILES" }
        $title = "DELETE THE FOLDER $leaf AND THE $files IN IT?"
    } else {
        # ${} because PS 5.1 reads "$leaf?" as a variable named "leaf?".
        $title = "DELETE ${leaf}?"
    }
    $yes = if ($recycle) { 'Yes - move it to the Recycle Bin' }
           else          { "Yes - delete it for good ($forGood)" }
    if ((Pick-Option $title @('No - keep it', $yes)) -ne 1) { return $false }

    $ok = $false
    try { $ok = ([CLIntRecycle.Bin]::Delete($path, $recycle) -eq 0) } catch {}
    # The shell's answer is only half the story - believe the disk.
    if ($ok -and (Test-Path -LiteralPath $path)) { $ok = $false }
    $t = $script:tabs[$script:tab]
    $t.Items = @(Get-FileItems $t)
    $script:items = $t.Items
    $script:selected = [Math]::Min($script:selected, [Math]::Max(0, $script:items.Count - 1))
    Snap-Selection
    Snap-Viewport
    Draw-All
    if (-not $ok)      { Show-Notice "Couldn't delete $leaf - is it open in another program?" }
    elseif ($recycle)  { Show-Notice "$leaf moved to the Recycle Bin." }
    else               { Show-Notice "$leaf deleted." }
    return $true
}

# ------------------------------------------------ Local tab uninstall ---
# What goes outright is the game's own folder and the shortcuts into it - or,
# for one with an installer, whatever its own uninstaller takes. What it may
# keep elsewhere (saves, settings, game data, build files, registry keys) is
# mostly found by name, so it is only ever offered, item by item, afterwards.
# The library's own files are read and never written: it looks at the disk.

function Test-Within([string]$path, [string]$dir) {
    if (-not $path -or -not $dir) { return $false }
    try {
        $p = [System.IO.Path]::GetFullPath($path).TrimEnd('\') + '\'
        $d = [System.IO.Path]::GetFullPath($dir).TrimEnd('\') + '\'
        return $p.StartsWith($d, [StringComparison]::OrdinalIgnoreCase)
    } catch { return $false }
}

function Get-PlainName([string]$text) {
    return (($text.ToLowerInvariant() -replace '&', 'and') -replace '[^a-z0-9]', '')
}

function Format-Bytes([long]$n) {
    if ($n -ge 1GB) { return ('{0:0.0} GB' -f ($n / 1GB)) }
    if ($n -ge 1MB) { return ('{0:0.0} MB' -f ($n / 1MB)) }
    return ('{0:0} KB' -f [Math]::Ceiling($n / 1KB))
}

# The folders Windows has no SpecialFolder name for here.
function Get-ShellFolder([string]$value, [string]$fallback) {
    $p = $null
    try {
        $p = [Microsoft.Win32.Registry]::GetValue(
            'HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders', $value, $null)
    } catch {}
    if (-not $p) { $p = Join-Path $env:USERPROFILE $fallback }
    return [Environment]::ExpandEnvironmentVariables([string]$p)
}

# Where games put saves and settings.
function Get-SaveRoots {
    $roots = @(
        [Environment]::GetFolderPath('MyDocuments'),
        (Get-ShellFolder '{4C5C32FF-BB9D-43B0-B5B4-2D72E54EAAA4}' 'Saved Games'),
        [Environment]::GetFolderPath('ApplicationData'),
        [Environment]::GetFolderPath('LocalApplicationData'),
        (Join-Path $env:USERPROFILE 'AppData\LocalLow'))
    return @($roots | Where-Object { $_ -and [System.IO.Directory]::Exists($_) } | Select-Object -Unique)
}

# Why a folder must not be deleted whole, '' when it may. It has to be one
# game's alone: not a drive, a system or profile folder, one that holds many
# games, or one something else in $keep lives in.
function Get-FolderProblem([string]$dir, [string[]]$keep) {
    $info = New-Object System.IO.DirectoryInfo $dir
    if (-not $info.Exists) { return 'is not there any more' }
    if (-not $info.Parent) { return 'is a whole drive' }
    if ($info.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { return 'is a link to somewhere else' }
    if ($info.Name -in 'Games', 'Program Files', 'Program Files (x86)', 'Programs', 'Portable', 'Emulators', 'Game Data',
                       'common', 'steamapps', 'bin', 'Win64', 'x64', 'game', 'launcher', 'release', 'build') {
        return 'may hold more than this game'
    }
    $guard = @($env:USERPROFILE, $env:SystemRoot, $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramW6432,
               $env:ProgramData, $script:localRoot, $script:rootDir,
               [Environment]::GetFolderPath('Desktop'), (Join-Path $env:USERPROFILE 'Downloads'))
    $guard += @(Get-SaveRoots)
    foreach ($p in ($guard + $keep)) {
        if ($p -and (Test-Within $p $dir)) { return "also holds $p" }
    }
    return ''
}

# Windows' installed-programs records that point into a folder.
function Get-ProgramsEntries([string]$dir) {
    foreach ($r in @(@('CurrentUser', ''), @('LocalMachine', ''), @('LocalMachine', 'WOW6432Node\'))) {
        try {
            $hive = [Microsoft.Win32.RegistryKey]::OpenBaseKey($r[0], 'Registry64')
            $path = "Software\$($r[1])Microsoft\Windows\CurrentVersion\Uninstall"
            $root = $hive.OpenSubKey($path)
            if (-not $root) { continue }
            foreach ($n in $root.GetSubKeyNames()) {
                $k = $root.OpenSubKey($n)
                if (-not $k) { continue }
                $loc = ([string]$k.GetValue('InstallLocation')).Trim().Trim('"')
                $hit = ($loc -and (Test-Within $loc $dir) -and (Test-Within $dir $loc))
                foreach ($v in 'UninstallString', 'QuietUninstallString', 'DisplayIcon') {
                    if (-not $hit -and ([string]$k.GetValue($v)) -match '^\s*"?([A-Za-z]:\\[^"]+?\.(exe|ico|dll))') {
                        $hit = (Test-Within $Matches[1] $dir)
                    }
                }
                if ($hit) {
                    [pscustomobject]@{
                        Name  = [string]$k.GetValue('DisplayName')
                        Key   = $n
                        Path  = "HKCU\$path\$n"          # only meaningful when User
                        User  = ($r[0] -eq 'CurrentUser')
                        Quiet = [string]$k.GetValue('QuietUninstallString')
                        Full  = [string]$k.GetValue('UninstallString')
                    }
                }
            }
        } catch {}
    }
}

# Shortcuts into a folder, wherever shortcuts to games get put.
function Get-ShortcutsInto([string[]]$dirs, $cfg) {
    $places = @(, @(([string]$cfg.games_dir -replace '/', '\'), $false))
    foreach ($t in $settings['Tabs']) { if ($t.Type -eq 'Shortcuts') { $places += , @([string]$t.Path, $false) } }
    $places += , @([Environment]::GetFolderPath('Desktop'), $false)
    $places += , @([Environment]::GetFolderPath('CommonDesktopDirectory'), $false)
    $places += , @([Environment]::GetFolderPath('Programs'), $true)
    $places += , @([Environment]::GetFolderPath('CommonPrograms'), $true)
    $wsh = New-Object -ComObject WScript.Shell
    $seen = @{}
    foreach ($pl in $places) {
        if (-not $pl[0] -or -not [System.IO.Directory]::Exists($pl[0])) { continue }
        $deep = [bool]$pl[1]
        $links = @(Get-ChildItem -LiteralPath $pl[0] -Filter '*.lnk' -Recurse:$deep -ErrorAction SilentlyContinue)
        foreach ($f in $links) {
            if ($seen[$f.FullName]) { continue }
            $seen[$f.FullName] = $true
            $target = ''
            try { $target = [string]$wsh.CreateShortcut($f.FullName).TargetPath } catch {}
            if ($target -and @($dirs | Where-Object { Test-Within $target $_ }).Count) { $f.FullName }
        }
    }
}

# The original game's files an entry was given, in the library's Game Data
# folder: the ones its own index names, and - for what was put there by hand -
# anything titled as the entry's game is, or after a serial its need names.
function Get-LocalData($e, [string]$base, $index) {
    $store = Join-Path $base 'Game Data'
    $out = @{}
    $titles = @{}
    $marks = ''
    $plats = @([string]$e.platform)
    if ($e.game) { $titles[(Get-PlainName ([string]$e.game))] = $true }
    foreach ($need in @($e.data)) {
        if (-not $need -or -not $need.label) { continue }
        $plat = if ($need.platform) { [string]$need.platform } else { [string]$e.platform }
        $plats += $plat
        $label = [string]$need.label
        $marks += " $label"
        $titles[(Get-PlainName (($label -split ' \(')[0]))] = $true
        $rec = if ($index) { $index.PSObject.Properties["$plat|$label"] } else { $null }
        if ($rec -and $rec.Value.path) {
            $p = [System.IO.Path]::GetFullPath((Join-Path $store ([string]$rec.Value.path)))
            # an index can say anything: only ever something inside the store
            if ((Test-Within $p $store) -and -not (Test-Within $store $p) -and (Test-Path -LiteralPath $p)) { $out[$p] = $true }
        }
    }
    $titles.Remove('')
    $dirs = @($store)
    foreach ($pl in @($plats | Select-Object -Unique)) { if ($pl) { $dirs += (Join-Path $store $pl) } }
    foreach ($dir in $dirs) {
        foreach ($f in (@(Get-DirEntries $dir) + @(Get-DirEntries $dir -Dirs))) {
            if ($f.Name -in $plats) { continue }   # a whole console's folder
            $title = Get-PlainName ((($f.Name -replace '\.[A-Za-z0-9]{2,4}$', '') -split ' \(')[0])
            $named = $title.Length -ge 4 -and $titles.ContainsKey($title)
            $serial = $f.Name -match '^[A-Z]{4}\d{5}$' -and $marks -match "\b$($f.Name)\b"
            if ($named -or $serial) { $out[$f.FullName] = $true }
        }
    }
    return @($out.Keys | Sort-Object)
}

# What a game may have called its folders and keys.
function Get-LocalNames($e) {
    $name = [string]$e.name
    $leaf = if ($e.exe) { [System.IO.Path]::GetFileNameWithoutExtension(([string]$e.exe -replace '/', '\')) } else { '' }
    foreach ($n in @($name, ($name -replace '\s*\([^)]*\)\s*$', ''), [string]$e.folder,
                     (([string]$e.repo) -split '/')[-1], ($leaf -replace '-Win64(-Shipping)?$', ''))) {
        $n = Get-PlainName $n
        # too short or too common to be this game's and nothing else's
        if ($n.Length -ge 4 -and $n -notin 'steam', 'games', 'mygames', 'savedgames', 'microsoft', 'windows', 'nvidia',
            'intel', 'temp', 'cache', 'programs', 'packages', 'unity', 'unreal', 'unrealengine', 'epic', 'epicgames',
            'launcher', 'game', 'data', 'save', 'saves', 'config', 'settings', 'common', 'documents', 'local', 'roaming',
            'default', 'win64', 'win32', 'release', 'build', 'start', 'play', 'setup', 'installer', 'update', 'updater',
            'main', 'client', 'clint', 'localgames', 'crashreporter') { $n }
    }
}

# Everything there is to know before asking. $null when the entry has gone
# from the list.
function Get-LocalPlan($g) {
    $cfg = Get-LocalConfig
    $entries = @(Get-LocalEntries $cfg)
    $id = ([string]$g.AppId).Substring('localgames:'.Length)
    $base = "$($cfg.decomp_dir)" -replace '/', '\'
    $others = @()      # entries that are on the disk too...
    $keep = @()        # ...and where
    $e = @($entries | Where-Object { [string]$_.id -eq $id })[0]
    if (-not $e -or -not $base) { return $null }
    $folder = Get-LocalFolder $base $e
    foreach ($x in $entries) {
        if ([string]$x.id -eq $id) { continue }
        try {
            $f = Get-LocalFolder $base $x
            $here = $f -and [System.IO.Directory]::Exists($f)
            # The list can have a game twice, both meaning this one folder:
            # that is this install again, unless it runs something else there.
            if ($here -and $f -eq $folder) {
                $own = if ($x.exe) { [System.IO.Path]::Combine($f, ([string]$x.exe -replace '/', '\')) } else { $g.Exe }
                if ($own -eq $g.Exe -or -not [System.IO.File]::Exists($own)) { continue }
            }
            if ($here) { $keep += $f }
            $exe = if ($x.exe) { [Environment]::ExpandEnvironmentVariables([string]$x.exe) -replace '/', '\' } else { '' }
            if ($exe -and [System.IO.Path]::IsPathRooted($exe) -and [System.IO.File]::Exists($exe)) { $keep += $exe; $here = $true }
            if ($here) { $others += $x }
        } catch {}
    }
    if ($cfg.games_dir) { $keep += ([string]$cfg.games_dir -replace '/', '\') }
    # the exe of every other game CLInt lists
    $exes = @()
    foreach ($t in $script:tabs) {
        if ($t.Type -notin 'Steam', 'Shortcuts', 'Local') { continue }
        foreach ($it in @($t.Items)) { if ($it.Exe -and $it.Exe -ne $g.Exe) { $exes += [string]$it.Exe } }
    }

    $plan = @{ Folders = @(); Problem = ''; Uninstaller = $null; Shortcuts = @(); Names = @(); Keep = @(); Data = @()
               Entry = $e; Seen = @(); Exe = [string]$g.Exe }
    if ([System.IO.Directory]::Exists($folder)) {
        $plan.Seen += $folder
        $inside = (Test-Within $folder $base) -and -not (Test-Within $base $folder)
        $bad = if ($inside) { Get-FolderProblem $folder $keep } else { 'is not inside the library folder' }
        if ($bad) { $plan.Problem = "$folder $bad" } else { $plan.Folders += $folder }
    }
    if (-not (Test-Within $g.Exe $folder)) {
        # Installed somewhere of its own by an installer: that installer's
        # uninstaller is what should take it away again.
        $dir = Split-Path $g.Exe -Parent
        $plan.Seen += $dir
        $bad = Get-FolderProblem $dir ($keep + $exes)
        if ($bad) { $plan.Problem = "$dir $bad" }
        else {
            $plan.Uninstaller = @(Get-ProgramsEntries $dir | Where-Object { $_.Quiet -or $_.Full })[0]
            if (-not $plan.Uninstaller) { $plan.Folders += $dir }
        }
    }
    $plan.Shortcuts = @(Get-ShortcutsInto $plan.Seen $cfg)

    $taken = @{}
    foreach ($x in $others) { foreach ($n in @(Get-LocalNames $x)) { $taken[$n] = $true } }
    $plan.Names = @(Get-LocalNames $e | Where-Object { -not $taken[$_] } | Select-Object -Unique)
    $plan.Keep = @($keep) + @($exes) + @($base, $script:localRoot, $script:rootDir)
    try { $plan.Keep += [string](Get-SteamPath) } catch {}

    $index = $null
    try { $index = ([System.IO.File]::ReadAllText((Join-Path $script:localRoot 'state.json')) | ConvertFrom-Json).data } catch {}
    $mine = @(Get-LocalData $e $base $index)
    if ($mine.Count) {
        # a dump another installed game uses as well stays
        $shared = @{}
        foreach ($x in $others) { foreach ($p in @(Get-LocalData $x $base $index)) { $shared[$p] = $true } }
        $plan.Data = @($mine | Where-Object { -not $shared[$_] })
    }
    return $plan
}

# What is left elsewhere once the game has gone.
function Get-LocalLeftovers($plan) {
    $found = @()
    $seen = @{}
    $names = @{}
    foreach ($n in $plan.Names) { $names[$n] = $true }
    if ($names.Count) {
        foreach ($root in @(Get-SaveRoots)) {
            $hits = @()
            foreach ($d in @(Get-DirEntries $root -Dirs)) {
                if ($d.Name.StartsWith('.') -or ($d.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { continue }
                if ($names[(Get-PlainName $d.Name)]) { $hits += $d.FullName; continue }
                foreach ($s in @(Get-DirEntries $d.FullName -Dirs)) {
                    if ($names[(Get-PlainName $s.Name)] -and
                        -not ($s.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { $hits += $s.FullName }
                }
            }
            foreach ($p in $hits) {
                if ($seen[$p]) { continue }
                $seen[$p] = $true
                # never a folder that is, holds or is in something else's
                if (@($plan.Keep | Where-Object { $_ -and ((Test-Within $p $_) -or (Test-Within $_ $p)) }).Count) { continue }
                if (@(Get-SaveRoots | Where-Object { Test-Within $_ $p }).Count) { continue }
                $what = if ((Split-Path $p -Parent) -like '*\Programs') { 'Program files' } else { 'Saves/settings' }
                $found += [pscustomobject]@{ Kind = 'Path'; What = $what; Path = $p; On = $true }
            }
        }
    }
    $src = Join-Path $script:localRoot "src\$($plan.Entry.id)"
    if ("$($plan.Entry.id)" -match '^[\w-][\w.-]*$' -and [System.IO.Directory]::Exists($src)) {
        $found += [pscustomobject]@{ Kind = 'Path'; What = 'Build files'; Path = $src; On = $true }
    }
    # The player's own copies of the original game, which may be hard to come
    # by again: listed, but not ticked.
    foreach ($p in $plan.Data) {
        if (Test-Path -LiteralPath $p) {
            $found += [pscustomobject]@{ Kind = 'Path'; What = 'Game data'; Path = $p; On = $false }
        }
    }
    # Registry: this user's only. Anything machine-wide belongs to an installer.
    if ($names.Count) {
        try {
            $soft = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Software')
            foreach ($n in $soft.GetSubKeyNames()) {
                if ($n -in 'Classes', 'Policies', 'Microsoft', 'Wow6432Node') { continue }
                if ($names[(Get-PlainName $n)]) {
                    $found += [pscustomobject]@{ Kind = 'Key'; What = 'Registry'; Path = "HKCU\Software\$n"; On = $true }
                    continue
                }
                $k = $null
                try { $k = $soft.OpenSubKey($n) } catch {}
                if (-not $k) { continue }
                foreach ($s in $k.GetSubKeyNames()) {
                    if ($names[(Get-PlainName $s)]) {
                        $found += [pscustomobject]@{ Kind = 'Key'; What = 'Registry'; Path = "HKCU\Software\$n\$s"; On = $true }
                    }
                }
            }
        } catch {}
    }
    foreach ($d in $plan.Seen) {
        foreach ($r in @(Get-ProgramsEntries $d | Where-Object { $_.User })) {
            $found += [pscustomobject]@{ Kind = 'Key'; What = 'Programs list'; Path = $r.Path; On = $true }
        }
    }
    foreach ($f in $found) {
        $size = if ($f.Kind -eq 'Path') { [CLIntRecycle.Bin]::Size($f.Path) } else { [long]0 }
        $f | Add-Member -NotePropertyName Size -NotePropertyValue $size
    }
    return $found
}

# A whole folder, for good. Moved aside first: that fails while anything in
# it is open, so a game still in use is left whole rather than half deleted.
# rd removes a link inside it without following it, and the \\?\ form takes
# paths of any length. Handed over in a variable so no character in the path
# means anything to cmd.
function Remove-Tree([string]$dir) {
    $aside = "$($dir.TrimEnd('\')).uninstalling-$PID"
    try { [System.IO.Directory]::Move($dir, $aside) } catch { return $false }
    $env:CLINT_RD = "\\?\$aside"
    try {
        $p = Start-Process (Join-Path $env:SystemRoot 'System32\cmd.exe') '/d /v:on /c rd /s /q "!CLINT_RD!"' -WindowStyle Hidden -PassThru
        while (-not $p.HasExited) { Start-Sleep -Milliseconds 100; Protect-CoveredMenu }
    } catch {} finally { Remove-Item Env:CLINT_RD -ErrorAction SilentlyContinue }
    if (-not [System.IO.Directory]::Exists($aside)) { return $true }
    try { [System.IO.Directory]::Move($aside, $dir) } catch {}   # so it can be tried again
    return $false
}

# A program's own uninstaller, quietly where it can be. Many hand over to a
# copy of themselves and return at once, so it is the exe going that counts.
function Invoke-Uninstaller($u, [string]$exe) {
    $file = ''; $rest = ''
    if ("$($u.Full)" -match 'msiexec' -and $u.Key -match '^\{[0-9A-Fa-f-]+\}$') {
        $file = Join-Path $env:SystemRoot 'System32\msiexec.exe'
        $rest = "/x $($u.Key) /passive /norestart"
    } else {
        $cmd = if ($u.Quiet) { $u.Quiet } else { $u.Full }
        if ($cmd -match '^\s*"([^"]+)"\s*(.*)$' -or $cmd -match '^\s*(.+?\.exe)\s*(.*)$') { $file = $Matches[1]; $rest = $Matches[2] }
    }
    if (-not $file) { return $false }
    $go = @{ FilePath = $file; PassThru = $true }
    if ($rest) { $go.ArgumentList = $rest }
    if (-not $u.User) { $go.Verb = 'RunAs' }   # machine-wide: Windows asks
    try { $p = Start-Process @go } catch { return $false }   # (or is told no)
    $until = [DateTime]::UtcNow.AddMinutes(5)
    $ended = $null
    while ([DateTime]::UtcNow -lt $until) {
        Start-Sleep -Milliseconds 200
        Protect-CoveredMenu
        if (-not (Test-Path -LiteralPath $exe)) { Start-Sleep -Seconds 1; return $true }
        $done = $true
        try { $done = $p.HasExited } catch {}
        if ($done -and -not $ended) { $ended = [DateTime]::UtcNow }
        if ($ended -and ([DateTime]::UtcNow - $ended).TotalSeconds -gt 30) { break }
        if (Test-LaunchCancelled) { break }
    }
    return (-not (Test-Path -LiteralPath $exe))
}

# One leftover: folders and files to the Recycle Bin, a key saved to a .reg
# file before it goes.
function Remove-Leftover($f) {
    if ($f.Kind -eq 'Path') {
        try { [CLIntRecycle.Bin]::Delete($f.Path, (Test-RecycleDrive $f.Path)) | Out-Null } catch {}
        return (-not (Test-Path -LiteralPath $f.Path))
    }
    try {
        $dir = Join-Path $script:dataDir 'uninstalled'
        New-Item -ItemType Directory -Force $dir | Out-Null
        $leaf = ($f.Path -split '\\')[-1] -replace '[<>:"/\\|?*]+', '_'
        $save = Join-Path $dir ("{0:yyyy-MM-dd HHmmss} $leaf.reg" -f [DateTime]::Now)
        $reg = Join-Path $env:SystemRoot 'System32\reg.exe'
        $p = Start-Process $reg "export `"$($f.Path)`" `"$save`" /y" -WindowStyle Hidden -PassThru -Wait
        if ($p.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $save)) { return $false }
        $p = Start-Process $reg "delete `"$($f.Path)`" /f" -WindowStyle Hidden -PassThru -Wait
        return ($p.ExitCode -eq 0)
    } catch { return $false }
}

# The tick list. Returns the chosen items; B, or the first row, keeps it all.
function Pick-Leftovers([string]$name, $found) {
    $sel = 0
    $found = @($found | Select-Object -First ([Math]::Max(1, $script:H - 12)))
    while ($true) {
        $on = @($found | Where-Object { $_.On })
        $opts = @('Keep it all')
        foreach ($f in $found) {
            $short = $f.Path
            if ($f.Kind -eq 'Path' -and (Test-Within $f.Path $env:USERPROFILE)) { $short = $f.Path.Substring($env:USERPROFILE.TrimEnd('\').Length + 1) }
            if ($f.What -eq 'Game data') { $short = $f.Path.Substring($f.Path.IndexOf('\Game Data\') + 1) }
            $opts += ('[{0}] {1,8}  {2,-14}  {3}' -f $(if ($f.On) { 'x' } else { ' ' }),
                      $(if ($f.Kind -eq 'Path') { Format-Bytes $f.Size } else { '' }), $f.What, $short)
        }
        if ($on.Count) { $opts += "Delete what is ticked  ($($on.Count) of $($found.Count))" }
        $c = Pick-Option "$name IS UNINSTALLED  --  DELETE WHAT IT LEFT ELSEWHERE?" $opts $sel @(
            'Found mostly by name, so check them. A on a row ticks it or unticks it.',
            'Files go to the Recycle Bin, unless they are too big for it or the drive has none.',
            'Registry keys are saved to a .reg file in CLInt''s data folder first.')
        if ($c -le 0) { return @() }
        if ($c -gt $found.Count) { return $on }
        $found[$c - 1].On = -not $found[$c - 1].On
        $sel = $c
    }
}

function Invoke-LocalUninstall($g, [string]$name) {
    Draw-All
    Show-Notice "Looking at what $($g.Name) has on this PC..."
    $plan = $null
    try { $plan = Get-LocalPlan $g } catch {}
    if ($plan -and $plan.Problem) { Draw-All; Show-Notice "Not safe to delete: $($plan.Problem)"; return }
    if (-not $plan -or (-not $plan.Folders.Count -and -not $plan.Uninstaller)) {
        Draw-All
        Show-Notice "Couldn't work out what to delete for $($g.Name)."
        return
    }
    $script:rootProc = $null
    if (Test-GameRunning $g ([System.IO.Path]::GetFileNameWithoutExtension($g.Exe))) {
        Draw-All
        Show-Notice "$($g.Name) is running - close it first."
        return
    }
    $size = [long]0
    $notes = @('This removes:')
    if ($plan.Uninstaller) { $notes += "  $($plan.Uninstaller.Name)  (with its own uninstaller)" }
    foreach ($d in $plan.Folders) {
        $size += [CLIntRecycle.Bin]::Size($d)
        $notes += "  $d"
    }
    foreach ($s in $plan.Shortcuts) { $notes += "  $s" }
    $notes += ''
    if ($plan.Folders.Count) { $notes += 'Folders go for good, with any saves kept inside them - not to the Recycle Bin.' }
    $notes += 'Anything it keeps elsewhere is listed afterwards, to keep or delete.'
    $yes = if ($size) { "Yes - uninstall it  ($(Format-Bytes $size))" } else { 'Yes - uninstall it' }
    if ((Pick-Option "UNINSTALL $name  --  ARE YOU SURE?" @('No - keep it', $yes) 0 $notes) -ne 1) { Draw-All; return }

    Draw-All
    Show-Notice "Uninstalling $($g.Name)..."
    $ok = $true
    if ($plan.Uninstaller) {
        $ok = Invoke-Uninstaller $plan.Uninstaller $plan.Exe
        Show-MenuWindow
    }
    foreach ($d in $plan.Folders) { if ($ok) { $ok = Remove-Tree $d } }
    $stuck = 0
    $found = @()
    if ($ok) {
        foreach ($s in $plan.Shortcuts) {
            # (an uninstaller may have taken its own already)
            try { if ([System.IO.File]::Exists($s)) { [System.IO.File]::Delete($s) } } catch { $stuck++ }
        }
        Show-Notice "Looking for anything $($g.Name) left elsewhere..."
        try { $found = @(Get-LocalLeftovers $plan) } catch {}
    }
    try { $script:localGames = @(Get-LocalGames) } catch { $script:localGames = @() }
    Add-MaProfileTags $localGames
    Build-Tabs
    $script:items = @(Get-TabItems $script:tab)
    $script:selected = [Math]::Min($script:selected, [Math]::Max(0, $script:items.Count - 1))
    Snap-Selection
    Snap-Viewport
    if (-not $ok) {
        Draw-All
        Show-Notice "$($g.Name) couldn't be removed - is it, or its folder, open somewhere?"
        return
    }
    $said = "$($g.Name) uninstalled."
    if ($found.Count) {
        $chosen = @(Pick-Leftovers $name $found)
        Draw-All
        if ($chosen.Count) { Show-Notice "Deleting what $($g.Name) left elsewhere..." }
        $left = 0
        foreach ($f in $chosen) { if (-not (Remove-Leftover $f)) { $left++ } }
        if ($left)             { $said = "$($g.Name) uninstalled, but $left of its leftovers couldn't be deleted." }
        elseif ($chosen.Count) { $said = "$($g.Name) uninstalled, and $($chosen.Count) of its leftovers deleted." }
    }
    if ($stuck) { $said = "$($g.Name) uninstalled, but $stuck shortcut(s) to it couldn't be removed." }
    Draw-All
    Show-Notice $said
}

# Y on a folder row: the one thing to do to a folder from here.
function Show-FolderMenu($it) {
    while ($true) {
        $c = Pick-Option ([string]$it.Name) @('Delete folder', 'Return')
        if ($c -ne 0) { break }
        if (Remove-FileItem $it) { return }
    }
    Draw-All
}

# Out of UP NEXT, with the cursor following where the video went so the list
# doesn't appear to reshuffle under a stationary highlight. Only a video at
# the tab's root is listed below the section, though - most episodes live in
# a folder - so the folder it is in is the next best landing, and that is
# where you would go looking for it anyway. Nothing is forgotten: finishing
# anything else in that folder brings the section back to life.
function Remove-UpNextVideo($v) {
    $path = [string]$v.Path
    Remove-UpNextEntry $path
    $t = $script:tabs[$script:tab]
    $t.Items = @(Get-FileItems $t)
    $script:items = $t.Items
    $p = $path.ToLower()
    for ($i = 0; $i -lt $script:items.Count; $i++) {
        $it = $script:items[$i]
        $q = ([string]$it.Path).ToLower()
        if (-not $q) { continue }
        $hit = $false
        if     ($it.Type -eq 'File') { $hit = ($q -eq $p) }
        elseif ($it.Type -eq 'Dir')  { $hit = $p.StartsWith($q.TrimEnd('\') + '\') }
        if ($hit) { $script:selected = $i; break }
    }
    $script:selected = [Math]::Min($script:selected, [Math]::Max(0, $script:items.Count - 1))
    Snap-Selection
    Snap-Viewport
    Draw-All
    Show-Notice "$([System.IO.Path]::GetFileName($path)) removed from up next."
}

# Stays open after each change so a count can be nudged more than once, and
# rebuilds its own rows every pass to show the new figure in place.
function Show-VideoMenu($v) {
    $path = [string]$v.Path
    $k = $path.ToLower()
    $changed = $false
    $notice = $null
    while ($true) {
        $plays = 0
        if ($script:watchMap[$k]) { try { $plays = [int]$script:watchMap[$k].Plays } catch {} }
        $resume = 0
        foreach ($e in (Get-ResumeEntries)) {
            if ($e.Path.ToLower() -eq $k) { $resume = [int]$e.Seconds; break }
        }
        $opts = @(); $acts = @()
        # Only on the row that IS the suggestion, and first, for the same
        # reason "Mark as completed" is first on a [>>] row: on a row under
        # the UP NEXT heading it is why the menu was opened. An UP NEXT row
        # never carries a resume position (a folder holding one is left to
        # CURRENTLY WATCHING), so the two are never both first.
        if ($v.UpNext) {
            $opts += 'Remove from up next'; $acts += 'unnext'
        }
        # The one-press answer for a half-watched video: "I did watch this."
        # A play recorded as of now plus the partial position cleared - the
        # same pair of writes a watch that ends in the player makes, so the
        # sections react identically: out of CURRENTLY WATCHING, the next
        # episode into UP NEXT. First in the list because on a row wearing
        # a [>>] tag it is the reason the menu was opened.
        if ($resume -gt 0) {
            $opts += 'Mark as completed'; $acts += 'complete'
        }
        $opts += 'Play count + 1'; $acts += 'inc'
        if ($plays -gt 0) {
            $opts += 'Play count - 1';        $acts += 'dec'
            $opts += 'Reset play count to 0'; $acts += 'zero'
        }
        if ($resume -gt 0) {
            $ts = [TimeSpan]::FromSeconds($resume)
            $pos = if ($ts.Hours -gt 0) { $ts.ToString('h\:mm\:ss') } else { $ts.ToString('m\:ss') }
            $opts += "Reset play position  (stopped at $pos)"; $acts += 'pos'
        }
        # Last before Return: the furthest row from where the cursor starts.
        $opts += 'Delete'; $acts += 'delete'
        $opts += 'Return'; $acts += 'done'
        $c = Pick-Option "$([string]$v.Name)  --  played $plays" $opts
        if ($c -lt 0 -or $acts[$c] -eq 'done') { break }
        # Gone means nothing left to show a menu for; No comes back here.
        if ($acts[$c] -eq 'delete') {
            if (Remove-FileItem $v) { return }
            continue
        }
        # Straight out rather than round the loop: the row this menu was
        # opened on has just left the section, so there is nothing left to
        # come back to. Remove-UpNextVideo does its own redraw.
        if ($acts[$c] -eq 'unnext') { Remove-UpNextVideo $v; return }
        switch ($acts[$c]) {
            # Record-VideoPlay, not Set-VideoPlays: Last must say NOW, so
            # UP NEXT orders this folder as freshly watched.
            'complete' { Record-VideoPlay $path; Set-Resume $path 0 }
            'inc'  { Set-VideoPlays $path ($plays + 1) }
            'dec'  { Set-VideoPlays $path ($plays - 1) }
            'zero' { Set-VideoPlays $path 0 }
            # 0 seconds is the "watched to the end" tombstone, which is
            # exactly what clearing a position means: it also shadows the
            # stale row VLC may still be holding for this file.
            'pos'  { Set-Resume $path 0 }
        }
        $changed = $true
        # Done with this video, so done with its menu - nothing left to nudge.
        if ($acts[$c] -eq 'complete') { $notice = "$([System.IO.Path]::GetFileName($path)) marked as completed."; break }
    }
    if ($changed) {
        # Tags and the CURRENTLY WATCHING section both move: a cleared
        # position drops the video out of that section, shifting every row.
        $t = $tabs[$script:tab]
        $t.Items = @(Get-FileItems $t)
        $script:items = $t.Items
        $script:selected = [Math]::Min($script:selected, [Math]::Max(0, $script:items.Count - 1))
        Snap-Selection
        Snap-Viewport
    }
    Draw-All
    if ($notice) { Show-Notice $notice }
}

# SETTINGS actions on a configured tab: rename, reorder, retarget, remove.
function Edit-TabConfig([int]$i) {
    $cfg = $settings['Tabs'][$i]
    $opts = @()
    if ($cfg.Type -eq 'Steam')     { $opts += 'Change collection' }
    elseif ($cfg.Type -ne 'Local') { $opts += 'Change folder' }
    $opts += @('Rename tab', 'Change icon', 'Move left', 'Move right', 'Remove tab', 'Cancel')
    $choice = Pick-Option "TAB $($i + 1): $($tabs[$i].Name)" $opts
    if ($choice -lt 0) { return }
    switch ($opts[$choice]) {
        'Change folder' {
            $p = Pick-Folder "new folder for this tab" $cfg.Path
            if ($p) { $cfg.Path = $p; $cfg.Remove('Name') }   # re-derive the title
        }
        'Change collection' {
            $cols = @(Get-SteamCollections)
            $names = @('Whole library') + @($cols | ForEach-Object { "$($_.Name)  ($(@($_.Added).Count) games)" })
            $c = Pick-Option "TAB $($i + 1)  --  WHICH STEAM GAMES?" ($names + @('Cancel'))
            if ($c -eq 0) {
                $cfg.Remove('Collection'); $cfg.Remove('CollectionId'); $cfg.Remove('Name')
            } elseif ($c -gt 0 -and $c -le $cols.Count) {
                $col = $cols[$c - 1]
                $cfg.Collection = $col.Name; $cfg.CollectionId = $col.Id
                $cfg.Remove('Name')   # re-derive the title from the collection
            }
        }
        'Rename tab' {
            # Prefill with the current title (auto-derived or custom), so
            # renaming means editing what's already there, not retyping it.
            $n = Read-TextInput "RENAME TAB: $($tabs[$i].Name)" ([string]$tabs[$i].Name)
            if ($null -ne $n) {
                $n = $n.Trim()
                if ($n) { $cfg.Name = $n } else { $cfg.Remove('Name') }   # empty = automatic
            }
        }
        'Change icon' {
            $m = Pick-Mascot "ICON FOR: $($tabs[$i].Name)" $tabs[$i].Icon
            if ($m -eq '::auto') { $cfg.Remove('Icon') }
            elseif ($m)          { $cfg.Icon = $m }
        }
        'Move left' {
            if ($i -gt 0) {
                $tmp = $settings['Tabs'][$i - 1]
                $settings['Tabs'][$i - 1] = $cfg
                $settings['Tabs'][$i] = $tmp
            }
        }
        'Move right' {
            if ($i -lt $settings['Tabs'].Count - 1) {
                $tmp = $settings['Tabs'][$i + 1]
                $settings['Tabs'][$i + 1] = $cfg
                $settings['Tabs'][$i] = $tmp
            }
        }
        'Remove tab' {
            $settings['Tabs'] = @($settings['Tabs'] | Where-Object { $_ -ne $cfg })
        }
        'Cancel' { return }
    }
    Apply-TabConfig
}

function Add-TabConfig {
    if ($settings['Tabs'].Count -ge $MAX_TABS) {
        $script:pendingNotice = "Tab limit reached ($MAX_TABS) - remove a tab first"
        return
    }
    $opts = @(
        'Steam games      - Steam library, incl. non-Steam shortcuts',
        'Shortcuts folder - .lnk shortcuts launched as games/apps',
        'Files folder     - browse and play videos, open any file')
    $hasLocal = Test-LocalGames   # only offered where there is one
    if ($hasLocal) { $opts += 'Local games      - the Local Games library' }
    $choice = Pick-Option 'ADD A TAB' ($opts + @('Cancel'))
    switch ($choice) {
        0 {
            if ($games.Count -eq 0) {
                try { $script:games = @(Get-SteamLibrary) } catch {}
                Add-MaProfileTags $games
            }
            $newTab = @{ Type = 'Steam' }
            $proceed = $true
            $cols = @(Get-SteamCollections)
            if ($cols.Count -gt 0) {
                $names = @('Whole library') + @($cols | ForEach-Object { "$($_.Name)  ($(@($_.Added).Count) games)" })
                $c = Pick-Option 'STEAM TAB  --  WHICH GAMES?' ($names + @('Cancel'))
                if ($c -lt 0 -or $c -ge $names.Count) { $proceed = $false }
                elseif ($c -gt 0) {
                    $col = $cols[$c - 1]
                    $newTab.Collection = $col.Name
                    $newTab.CollectionId = $col.Id
                }
            }
            if ($proceed) {
                $settings['Tabs'] += $newTab
                Apply-TabConfig
            }
        }
        1 {
            $p = Pick-Folder 'folder with .lnk shortcuts' ([Environment]::GetFolderPath('Desktop'))
            if ($p) { $settings['Tabs'] += @{ Type = 'Shortcuts'; Path = $p }; Apply-TabConfig }
        }
        2 {
            $p = Pick-Folder 'folder to browse' ([Environment]::GetFolderPath('MyVideos'))
            if ($p) { $settings['Tabs'] += @{ Type = 'Files'; Path = $p }; Apply-TabConfig }
        }
        3 {
            if ($hasLocal) {   # otherwise this is Cancel
                try { $script:localGames = @(Get-LocalGames) } catch { $script:localGames = @() }
                Add-MaProfileTags $localGames
                $settings['Tabs'] += @{ Type = 'Local' }
                Apply-TabConfig
            }
        }
    }
}

# First launch with no tab config (fresh install, or right after a full
# settings reset): offer the two folder tabs using the same pickers
# SETTINGS uses. A Steam tab is already seeded when Steam is installed;
# everything here is skippable and available later via SETTINGS > add a tab.
function Invoke-FirstRunSetup {
    $desk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Game Shortcuts'
    $c = Pick-Option 'WELCOME TO CLINT  --  ADD A SHORTCUTS TAB?  (launches .lnk shortcuts you drop in a folder)' @(
        "Yes - use $desk",
        'Yes - pick a folder',
        'No  (tabs can be added any time in SETTINGS)')
    if ($c -eq 0) {
        if (-not (Test-Path $desk)) { New-Item -ItemType Directory -Force $desk | Out-Null }
        $settings['Tabs'] += @{ Type = 'Shortcuts'; Path = $desk }
    } elseif ($c -eq 1) {
        $p = Pick-Folder 'folder with .lnk shortcuts' ([Environment]::GetFolderPath('Desktop'))
        if ($p) { $settings['Tabs'] += @{ Type = 'Shortcuts'; Path = $p } }
    }
    $vids = [Environment]::GetFolderPath('MyVideos')
    $c = Pick-Option 'WELCOME TO CLINT  --  ADD A VIDEOS / FILES TAB?  (browse a folder, play videos)' @(
        "Yes - use $vids",
        'Yes - pick a folder',
        'No  (tabs can be added any time in SETTINGS)')
    if ($c -eq 0) {
        $settings['Tabs'] += @{ Type = 'Files'; Path = $vids }
    } elseif ($c -eq 1) {
        $p = Pick-Folder 'folder to browse' $vids
        if ($p) { $settings['Tabs'] += @{ Type = 'Files'; Path = $p } }
    }
    # Persist even all-skips: settings.json gains the Tabs key, so this
    # setup runs exactly once.
    Save-Settings
    Build-Tabs
    $script:tab      = 0
    $script:items    = @(Get-TabItems 0)
    $script:selected = 0
    $script:offset   = 0
    Snap-Selection
}

# The wait for a shortcut that opened something rather than launching a game
# (Track = 'Window'): there is no process to poll, so follow the WINDOW it put
# on screen. Whatever takes the foreground off us within a few seconds is it -
# an Explorer window for a folder, the reader for a document.
#
# CLInt is left where it is rather than minimised: it is fullscreen, so closing
# that window exposes the menu again directly, with no flash of desktop in
# between. Two things end the wait - the window closing, or CLInt being the
# foreground again (the menu hotkey, alt-tab). That second one matters: the
# folder may well stay open, and the user still has to be able to get back into
# the menu. Nothing appearing at all just returns, so a shortcut that opens
# silently doesn't strand the menu either.
function Wait-ForOpenedWindow([int]$appearTimeoutS = 10) {
    $hwnd = [IntPtr]::Zero
    $deadline = [DateTime]::Now.AddSeconds($appearTimeoutS)
    while ([DateTime]::Now -lt $deadline) {
        try {
            $fg = [CLIntFocus.Win]::GetForegroundWindow()
            if ($fg -ne $script:conHwnd -and $fg -ne [IntPtr]::Zero) { $hwnd = $fg; break }
        } catch { break }
        Protect-CoveredMenu   # the idle tick isn't running while we sit here
        Start-Sleep -Milliseconds 250
    }
    if ($hwnd -eq [IntPtr]::Zero) { return }
    while ($true) {
        try {
            if (-not [CLIntFocus.Win]::IsWindow($hwnd)) { break }
            if ([CLIntFocus.Win]::GetForegroundWindow() -eq $script:conHwnd) { break }
        } catch { break }
        # This wait can hold for as long as the opened window stays up - the
        # menu sits exposed behind it the whole time, so keep the scrollbar
        # and minimize-poison defences alive here too.
        Protect-CoveredMenu
        Repair-MenuWindow
        Start-Sleep -Milliseconds 300
    }
}

# The start-detection waits in Wait-ForGameExit used to be deaf: a Steam-side
# failure (logged in on another PC, a declined update prompt, anti-cheat
# trouble) never flips the Running flag, so the user sat trapped on a dead
# LAUNCHING screen for the whole start timeout, then got a WELCOME BACK for a
# game that never ran. Steam offers no launch-failed signal to watch for, so
# the wait is cancellable instead: B / Escape / Q (pad B arrives as Escape via
# Get-PadKey, which keeps its foreground gate - a press aimed at Steam's own
# error dialog is not stolen). Other keys are consumed and dropped; they were
# headed for the post-launch drain anyway.
function Test-LaunchCancelled {
    $cancel = $false
    while ([Console]::KeyAvailable) {
        $k = [Console]::ReadKey($true)
        if ($k.Key -in 'Escape', 'B', 'Q') { $cancel = $true }
    }
    if ((Get-PadKey) -eq [ConsoleKey]::Escape) { $cancel = $true }
    return $cancel
}

# How the launch attempt resolved, for the caller: 'Started' (the game ran -
# land normally), 'Cancelled' (the user backed out) or 'TimedOut' (nothing
# ever started). Script-scoped rather than returned - Wait-ForGameExit's
# callers ignore its pipeline, and keeping it that way means no stray output
# from the loop bodies can ever masquerade as a result.
$script:launchResult = 'Started'

# Whether an exe-tracked game is still going. Its own exe's name answers for
# most; a game that names its folder (Root) also counts anything else
# running from in there, because what was launched may only be a launcher
# that starts the real game and leaves. Looking inside every process is slow
# (a quarter of a second), so it only happens once the name has gone, and
# what it finds is kept and simply asked whether it has exited.
$script:rootProc = $null
function Test-GameRunning($game, [string]$proc) {
    if (Get-Process -Name $proc -ErrorAction SilentlyContinue) { return $true }
    if (-not $game.Root) { return $false }
    try { if ($script:rootProc -and -not $script:rootProc.HasExited) { return $true } } catch {}
    $under = ([string]$game.Root).TrimEnd('\') + '\'
    # (a crash reporter can outlive the game it was watching)
    $script:rootProc = Get-Process | Where-Object {
        $_.Path -and $_.ProcessName -notmatch 'crash' -and
        $_.Path.StartsWith($under, [StringComparison]::OrdinalIgnoreCase)
    } | Select-Object -First 1
    return [bool]$script:rootProc
}

function Wait-ForGameExit($game, [int]$holdTdpW = 0, [int]$startTimeoutS = 90, [scriptblock]$landing = $null) {
    $script:launchResult = 'Started'
    if ($game.Exe) {
        # Non-Steam shortcut: Steam doesn't track these in the registry,
        # so watch the exe's process instead.
        $proc = [System.IO.Path]::GetFileNameWithoutExtension($game.Exe)
        $script:rootProc = $null
        $deadline = [DateTime]::Now.AddSeconds($startTimeoutS)
        $hintAt   = [DateTime]::Now.AddSeconds(10)
        $started  = $false
        while ([DateTime]::Now -lt $deadline) {
            if (Test-GameRunning $game $proc) { $started = $true; break }
            if (Test-LaunchCancelled) { $script:launchResult = 'Cancelled'; return }
            if ($hintAt -and [DateTime]::Now -ge $hintAt) {
                # a healthy launch never lingers this long, so only now is
                # the escape hatch worth mentioning
                Write-Host ""
                Write-Host "   Taking a while? B goes back to the menu." -ForegroundColor $theme.Hint
                $hintAt = $null
            }
            Protect-CoveredMenu   # the idle tick isn't running while we sit here
            Start-Sleep -Milliseconds 500
        }
        if (-not $started) { $script:launchResult = 'TimedOut'; return }
        $holdUntil = [DateTime]::Now.AddSeconds(45)
        $graceEnd  = [DateTime]::Now.AddSeconds(8)   # let the game claim focus itself first
        $nextTdp   = [DateTime]::Now                 # drift-check cadence stays 2s
        $waitT0    = [DateTime]::Now
        $lastLandMin  = -1
        $gameHadFocus = $false
        $steppedAside = $false
        while (Test-GameRunning $game $proc) {
            $now = [DateTime]::Now
            if ($now -lt $holdUntil) {
                if ($holdTdpW -and $now -ge $nextTdp) { Assert-Tdp $holdTdpW; $nextTdp = $now.AddSeconds(2) }
                if ($now -ge $graceEnd) {
                    # Once the game has verifiably held the foreground, never
                    # step aside again: on a quick quit the foreground lands
                    # back on CLInt while this loop still thinks the game is
                    # running, and minimising then flashes the desktop.
                    if (-not $gameHadFocus) {
                        try { $gameHadFocus = [CLIntFocus.Win]::GetForegroundWindow() -notin @($script:conHwnd, [IntPtr]::Zero) } catch {}
                    }
                    # Once per launch (see Hide-MenuForGame): a console back
                    # in front after that is the user's doing, not ours to
                    # undo.
                    if (-not $gameHadFocus -and -not $steppedAside) { $steppedAside = Hide-MenuForGame }
                }
            }
            # While the game covers the screen the console is invisible: paint
            # the landing screen onto it NOW (re-painting as the minutes tick
            # so the duration stays current), so the moment the game window
            # closes what Windows exposes is already the landing screen, not
            # the stale launch screen - exit-detection latency stops mattering.
            # Test-MenuCovered, not just foreground-lost: mid-launch a small
            # dialog can hold the foreground with the console still showing.
            if ($landing -and (Test-MenuCovered)) {
                $lm = [int]($now - $waitT0).TotalMinutes
                if ($lm -ne $lastLandMin) {
                    try {
                        & $landing
                        $lastLandMin = $lm
                        $script:landingPainted = $true
                    } catch {}
                }
            }
            Protect-CoveredMenu   # a game changing the display can spawn a bar mid-wait
            Start-Sleep -Milliseconds 500   # short: this poll is also the return-to-menu latency
        }
        return
    }
    # Steam flips this registry value to 1 while the game is running.
    $key = "HKCU:\Software\Valve\Steam\Apps\$($game.AppId)"
    $deadline = [DateTime]::Now.AddSeconds($startTimeoutS)
    $hintAt   = [DateTime]::Now.AddSeconds(10)
    $started  = $false
    while ([DateTime]::Now -lt $deadline) {
        if ((Get-ItemProperty $key -ErrorAction SilentlyContinue).Running -eq 1) { $started = $true; break }
        if (Test-LaunchCancelled) { $script:launchResult = 'Cancelled'; return }
        if ($hintAt -and [DateTime]::Now -ge $hintAt) {
            # a healthy launch never lingers this long, so only now is
            # the escape hatch worth mentioning
            Write-Host ""
            Write-Host "   Taking a while? B goes back to the menu." -ForegroundColor $theme.Hint
            $hintAt = $null
        }
        Protect-CoveredMenu   # the idle tick isn't running while we sit here
        Start-Sleep -Milliseconds 500
    }
    if (-not $started) { $script:launchResult = 'TimedOut'; return }
    $holdUntil = [DateTime]::Now.AddSeconds(45)
    $graceEnd  = [DateTime]::Now.AddSeconds(8)   # let the game claim focus itself first
    $nextTdp   = [DateTime]::Now                 # drift-check cadence stays 2s
    $waitT0    = [DateTime]::Now
    $lastLandMin  = -1
    $gameHadFocus = $false
    $steppedAside = $false
    $gameHwnd  = [IntPtr]::Zero
    while ((Get-ItemProperty $key -ErrorAction SilentlyContinue).Running -eq 1) {
        $now = [DateTime]::Now
        if ($now -lt $holdUntil) {
            if ($holdTdpW -and $now -ge $nextTdp) { Assert-Tdp $holdTdpW; $nextTdp = $now.AddSeconds(2) }
            if ($now -ge $graceEnd) {
                # same quick-quit guard as the exe path above (Steam's Running
                # flag can lag the window closing by several seconds); keep
                # re-sampling the handle inside the hold window so a splash
                # screen handing off to the real game window is tracked
                try {
                    $fg = [CLIntFocus.Win]::GetForegroundWindow()
                    if ($fg -notin @($script:conHwnd, [IntPtr]::Zero)) {
                        $gameHadFocus = $true
                        $gameHwnd     = $fg
                    }
                } catch {}
                # Once per launch (see Hide-MenuForGame): a console back in
                # front after that is the user's doing, not ours to undo.
                if (-not $gameHadFocus -and -not $steppedAside) { $steppedAside = Hide-MenuForGame }
            }
        }
        # Pre-paint the landing screen onto the covered console while the game
        # holds the screen (same reasoning as the exe path above): whatever is
        # painted here is what the closing game window exposes.
        if ($landing -and (Test-MenuCovered)) {
            $lm = [int]($now - $waitT0).TotalMinutes
            if ($lm -ne $lastLandMin) {
                try {
                    & $landing
                    $lastLandMin = $lm
                    $script:landingPainted = $true
                } catch {}
            }
        }
        # Steam's Running flag lags the window closing, which parked the
        # user on the stale launch screen for seconds. The window we saw
        # holding the foreground IS the game: once it's been destroyed and
        # the foreground is back on CLInt, the game is over - don't wait
        # for the flag. (Summoning CLInt over a live game via the hotkey
        # can't trip this: the game's window still exists then.)
        if ($gameHwnd -ne [IntPtr]::Zero) {
            try {
                if (-not [CLIntFocus.Win]::IsWindow($gameHwnd) -and
                    [CLIntFocus.Win]::GetForegroundWindow() -eq $script:conHwnd) { break }
            } catch {}
        }
        Protect-CoveredMenu   # a game changing the display can spawn a bar mid-wait
        Start-Sleep -Milliseconds 500   # short: this poll is also the return-to-menu latency
    }
}

# Wheel scrolling: move the VIEWPORT, the way dragging a scrollbar does,
# leaving the cursor to follow the pointer. Every other navigation moves the
# cursor and lets the viewport chase it; this is the one that works the
# other way round, because a wheel scrolls a page - it doesn't pick things.
function Scroll-List([int]$rows) {
    if ($script:items.Count -eq 0) { return }
    $maxOff = [Math]::Max(0, $script:items.Count - $script:visible)
    $new = [Math]::Min([Math]::Max(0, $script:offset + $rows), $maxOff)
    if ($new -eq $script:offset) { return }   # already at the end: nothing to repaint
    Clear-Notice
    $script:offset = $new
    # The pointer sat still while the list moved underneath it, so the
    # highlight goes to whatever is under it now - the same rule hover
    # already follows, which is what stops the two fighting.
    $i = $script:wheelY - $script:listTop + $script:offset
    if ($script:wheelY -ge $script:listTop -and $script:wheelY -lt $script:listTop + $script:visible -and
        $i -lt $script:items.Count -and -not $script:items[$i].Unselectable) {
        $script:selected = $i
    } else {
        # Pointer off the list, or on a section title: keep the cursor where
        # it was, but never let it scroll off the screen - A has to launch
        # something the user can still see.
        if ($script:selected -lt $script:offset) { $script:selected = $script:offset }
        elseif ($script:selected -ge $script:offset + $script:visible) {
            $script:selected = $script:offset + $script:visible - 1
        }
        Snap-Selection
    }
    Draw-List
}

function Move-Selection([int]$delta) {
    if ($items.Count -eq 0) { return }
    Clear-Notice
    $old = $script:selected
    $new = ($script:selected + $delta + $items.Count) % $items.Count
    # Section rows can't hold the cursor: keep sliding the way we were
    # going (wrapping, just like the move itself) until a real item.
    $step = if ($delta -lt 0) { -1 } else { 1 }
    $guard = $items.Count
    while ($items[$new].Unselectable -and $guard-- -gt 0) {
        $new = ($new + $step + $items.Count) % $items.Count
    }
    $script:selected = $new
    $want = $script:offset
    if ($script:selected -lt $want) { $want = $script:selected }
    elseif ($script:selected -ge $want + $script:visible) { $want = $script:selected - $script:visible + 1 }
    # A cursor landing just under a section heading brings the heading with
    # it (as far as the viewport allows) - otherwise the title above the
    # first game is unreachable: the cursor can't sit on it, so the offset
    # would stop one row short of it forever.
    $top = Get-SectionTop $script:selected
    if ($top -lt $want) { $want = [Math]::Max($top, $script:selected - $script:visible + 1) }
    if ($want -ne $script:offset) {
        $script:offset = $want
        Draw-List
    } else {
        Draw-GameLine $old        # repaint only the two lines that changed
        Draw-GameLine $script:selected
        Draw-ScrollHints          # in case either line was an indicator row
    }
}

try {
    [Console]::CursorVisible = $false
    # Claim the foreground FIRST: launched from a hotkey or shortcut while
    # another app is focused, a new conhost can be denied focus by Windows.
    # Fullscreen comes after - its Alt+Enter rungs work best on a window
    # that genuinely holds focus.
    if ($script:conHwnd -ne [IntPtr]::Zero) {
        try { [CLIntFocus.Win]::SetForegroundWindow($script:conHwnd) | Out-Null } catch {}
    }
    try { (New-Object -ComObject WScript.Shell).AppActivate($PID) | Out-Null } catch {}
    Set-ConsoleFullscreen   # always first: it establishes the font and the grid the miniature scales from
    # ...then the saved choice: someone who left CLInt windowed gets a
    # windowed CLInt back, next session included. Only an explicit false
    # counts - absent (fresh install, pre-persistence settings) is fullscreen.
    if ($settings['Fullscreen'] -eq $false) { Set-ConsoleWindowed }
    Set-ThemeColors         # before the first Draw-All: its Clear-Host lays down the background
    Set-MouseMode $mouseEnabled
    # Opt-in quiet update check: a hidden helper compares versions and
    # leaves update-available.txt for the UI to notice. Never blocks.
    if ($script:autoCheck) {
        try {
            Start-Process powershell.exe -WindowStyle Hidden -ArgumentList `
                "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $PSScriptRoot 'Update.ps1')`" -CheckOnly"
        } catch {}
    }
    Update-StatusReadings   # before the first draw, so the tabs land where they stay
    Draw-All
    # Drop any keypress still buffered from launching the shortcut (e.g. the
    # Enter that opened it), otherwise it instantly launches the first game.
    Start-Sleep -Milliseconds 400
    while ([Console]::KeyAvailable) { [Console]::ReadKey($true) | Out-Null }
    if ($script:firstRunSetup) {
        $script:firstRunSetup = $false
        Invoke-FirstRunSetup
        Draw-All
    }
    # A gyro trigger got into MA's startup profile after MA had started (set
    # during a previous CLInt run, typically) - if the helper task is already
    # registered, quietly restart MA now, while nothing is being played, so
    # the first launch of the session is not the place it gets found out.
    # Without the task this stays silent; the Y-menu is where setup is
    # offered, because there the user has just asked for a trigger.
    if ($script:gyroEnabled -and -not (Test-GyroArmed)) { Invoke-MaRearm }
    while ($true) {
        $key = Read-InputKey
        $cur = $tabs[$tab]
        # Safety net: with EAP=Stop, any unexpected error (a dying drive, a
        # file with no association, ...) would otherwise unwind straight out
        # of the loop and close the app. Log it, tell the user, carry on.
        try {
        switch ($key) {
            'UpArrow'   { Move-Selection -1 }
            'DownArrow' { Move-Selection 1 }
            # Three rows a notch, Windows' own wheel default, and never more
            # than a screenful however hard it was flicked.
            'ScrollUp'   { Scroll-List (-[Math]::Min($visible, 3 * $script:wheelSteps)) }
            'ScrollDown' { Scroll-List ([Math]::Min($visible, 3 * $script:wheelSteps)) }
            'PageDown'  {   # LB: a page at a time, clamped to the end -
                            # free-running modulo math on a list barely
                            # longer than a page LOOKS like reverse cycling
                if ($items.Count -gt 0) {
                    if ($selected -ge $items.Count - 1) { Move-Selection ((Get-FirstSelectable) - $selected) }   # at the end: wrap to top
                    else { Move-Selection ([Math]::Min($visible, $items.Count - 1 - $selected)) }
                }
            }
            'PageUp'    {
                if ($items.Count -gt 0) {
                    $first = Get-FirstSelectable
                    if ($selected -le $first) { Move-Selection ($items.Count - 1 - $selected) }   # at the top: wrap to end
                    else { Move-Selection (-([Math]::Min($visible, $selected - $first))) }
                }
            }
            'Home'      { Move-Selection ((Get-FirstSelectable) - $selected) }
            'End'       { Move-Selection ($items.Count - 1 - $selected) }
            'LeftArrow'  { Switch-Tab -1 }
            'RightArrow' { Switch-Tab 1 }
            'Enter'     {
                if ($items.Count -eq 0) {
                    # An empty Shortcuts tab is almost always a wrong or
                    # not-yet-created folder: offer to repoint or remove it.
                    if ($cur.Type -eq 'Shortcuts' -and $tab -lt $settings['Tabs'].Count) {
                        $cfg = $settings['Tabs'][$tab]
                        $c = Pick-Option "THIS TAB HAS NO SHORTCUTS  --  $($cfg.Path)" @(
                            'Choose a different folder', 'Remove this tab', 'Cancel')
                        switch ($c) {
                            0 {
                                $p = Pick-Folder 'folder with .lnk shortcuts' $cfg.Path
                                if ($p) {
                                    $cfg.Path = $p; $cfg.Remove('Name')
                                    Save-Settings; Build-Tabs
                                    $script:items = @(Get-TabItems $tab)
                                    $script:selected = 0; $script:offset = 0
                                    Snap-Selection
                                }
                            }
                            1 {
                                $settings['Tabs'] = @($settings['Tabs'] | Where-Object { $_ -ne $cfg })
                                Save-Settings; Build-Tabs
                                $script:tab = [Math]::Min($tab, $tabs.Count - 1)
                                $script:items = @(Get-TabItems $tab)
                                $script:selected = 0; $script:offset = 0
                                Snap-Selection
                            }
                        }
                        Draw-All
                    }
                    break
                }
                if ($cur.Type -eq 'Settings') {
                    $s = $items[$selected]
                    switch ($s.Key) {
                        'Tab'    { Edit-TabConfig $s.Index }
                        'AddTab' { Add-TabConfig }
                        'GameSettings'  { Show-SettingsGroup 'GAME SETTINGS'  { Get-GameSettingsItems } }
                        'VideoSettings' { Show-SettingsGroup 'VIDEO SETTINGS' { Get-VideoSettingsItems } }
                        'Quit'   { Clear-Host; exit 0 }
                        'ResetAll' {
                            $c = Pick-Option 'RESET ALL SETTINGS - ARE YOU SURE?' @(
                                'Yes - reset tabs, theme and options to defaults (restarts CLInt)', 'Cancel')
                            if ($c -eq 0) {
                                # tabs, theme, text size, toggles - all of
                                # settings.json. History files stay (that is
                                # what clear history is for).
                                Remove-DataFile $settingsFile
                                if ($script:instanceMutex) {
                                    try { $script:instanceMutex.ReleaseMutex() } catch {}
                                    $script:instanceMutex.Dispose()
                                }
                                Start-Process "$env:SystemRoot\System32\conhost.exe" -ArgumentList `
                                    "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$PSScriptRoot\CLInt.ps1`""
                                exit 0
                            }
                        }
                        'ClearHist' {
                            $c = Pick-Option 'CLEAR HISTORY' @(
                                'Recently played (games)', 'Video play counts', 'Both', 'Cancel')
                            if ($c -ge 0 -and $c -le 2) {
                                $what = @('RECENTLY PLAYED', 'VIDEO PLAY COUNTS', 'BOTH HISTORIES')[$c]
                                $sure = Pick-Option "CLEAR $what - ARE YOU SURE?" @('Yes - clear it', 'Cancel')
                                if ($sure -eq 0) {
                                    if ($c -eq 0 -or $c -eq 2) {
                                        # Writes a tombstone rather than deleting
                                        # the file: Steam's own LastPlayed stamps
                                        # would otherwise refill the section on
                                        # the spot. See Clear-RecentMap.
                                        Clear-RecentMap
                                        Remove-Item "$($script:recentFile).bak" -Force -ErrorAction SilentlyContinue
                                    }
                                    if ($c -eq 1 -or $c -eq 2) {
                                        $script:watchMap = @{}
                                        Remove-DataFile $script:watchFile
                                        # Resume positions are video history too:
                                        # leaving them behind would empty the play
                                        # counts and keep CURRENTLY WATCHING full.
                                        $script:resumeMap = @{}
                                        Remove-DataFile $script:resumeFile
                                        # Nothing is finished any more, so no
                                        # UP NEXT suggestion is outstanding and
                                        # every dismissal of one is dead weight.
                                        $script:upNextSkip = @{}
                                        Remove-DataFile $script:upNextSkipFile
                                    }
                                    Build-Tabs
                                    $script:pendingNotice = 'History cleared'
                                }
                            }
                        }
                        'Fullscreen' {
                            # Persisted: display mode is the user's one choice
                            # and it survives a restart - leave CLInt windowed,
                            # get a windowed CLInt back tomorrow.
                            if ($script:isFullscreen) { Set-ConsoleWindowed } else { Set-ConsoleFullscreen }
                            # Save what actually HAPPENED (the Set-Console*
                            # functions own the flag), not what was asked for.
                            $settings['Fullscreen'] = $script:isFullscreen
                            Save-Settings
                        }
                        'ShowClock' {
                            $script:showClock = -not $script:showClock
                            $settings['ShowClock'] = $script:showClock
                            Save-Settings
                        }
                        'ShowBattery' {
                            $script:showBattery = -not $script:showBattery
                            $settings['ShowBattery'] = $script:showBattery
                            Save-Settings
                        }
                        'AutoCheck' {
                            $script:autoCheck = -not $script:autoCheck
                            $settings['AutoUpdateCheck'] = $script:autoCheck
                            Save-Settings
                        }
                        'AutoStart' {
                            # The registry entry is the state: flip it there
                            # first, and only show the row changed if Windows
                            # took the write.
                            try {
                                if ($script:autoStart) { Unregister-AutoStart } else { Register-AutoStart }
                                $script:autoStart = -not $script:autoStart
                            } catch {
                                $script:pendingNotice = 'Windows would not save the startup entry'
                            }
                        }
                        'Mouse' {
                            $script:mouseEnabled = -not $script:mouseEnabled
                            $settings['Mouse'] = $script:mouseEnabled
                            Save-Settings
                            Set-MouseMode $script:mouseEnabled
                        }
                        'HoverTabs' {
                            $script:hoverTabs = -not $script:hoverTabs
                            $settings['HoverTabs'] = $script:hoverTabs
                            Save-Settings
                        }
                        'ButtonHints' {
                            # Two values, so A flips it - no picker needed. The
                            # Draw-All this branch ends with repaints the hint
                            # row in the new words.
                            $script:controlHints = if ($script:controlHints -eq 'gamepad') { 'keyboard' } else { 'gamepad' }
                            $settings['ButtonHints'] = $script:controlHints
                            Save-Settings
                        }
                        'TextSize' {
                            $names = @($textSizes.Keys)
                            $c = Pick-Option 'TEXT SIZE' ($names + @('Cancel'))
                            if ($c -ge 0 -and $c -lt $names.Count) {
                                $script:textSizeName = $names[$c]
                                $settings['TextSize'] = $script:textSizeName
                                Save-Settings
                                # Re-apply the current mode rather than just the
                                # font: each mode owns its font scale AND has to
                                # re-fit the grid to the new cell size.
                                if ($script:isFullscreen) { Set-ConsoleFullscreen } else { Set-ConsoleWindowed }
                                Hide-Scrollbars
                            }
                        }
                        'MenuKey' { Configure-MenuKey }
                        'Theme'  {
                            $names = @($themes.Keys)
                            $c = Pick-Option 'COLOR THEME' ($names + @('Cancel'))
                            if ($c -ge 0 -and $c -lt $names.Count) {
                                $script:themeName = $names[$c]
                                $script:theme     = $themes[$script:themeName]
                                $settings['Theme'] = $script:themeName
                                Save-Settings
                                # the Draw-All this branch ends with clears the
                                # screen, which is what lays the new background
                                Set-ThemeColors
                            }
                        }
                        'Update' {
                            Clear-Host
                            Write-Host ""
                            Write-Host "   CHECKING FOR UPDATES..." -ForegroundColor $theme.Accent
                            Write-Host ""
                            powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'Update.ps1')
                            if ($LASTEXITCODE -eq 0) {
                                Write-Host ""
                                Write-Host "   Updated - restarting the menu..." -ForegroundColor Green
                                Start-Sleep -Seconds 2
                                if ($script:instanceMutex) {
                                    try { $script:instanceMutex.ReleaseMutex() } catch {}
                                    $script:instanceMutex.Dispose()
                                }
                                Start-Process "$env:SystemRoot\System32\conhost.exe" -ArgumentList `
                                    "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$PSScriptRoot\CLInt.ps1`""
                                exit 0
                            }
                            Write-Host ""
                            Write-Host "   press any button to go back" -ForegroundColor $theme.Hint
                            # the menu geometry is gone from this screen, so
                            # stray clicks/hovers must not hit-test against it
                            # (Draw-All below resets the flag)
                            $script:inModal = $true
                            Read-InputKey | Out-Null
                        }
                    }
                    $script:items    = @(Get-TabItems $tab)
                    $script:selected = [Math]::Min($selected, [Math]::Max(0, $items.Count - 1))
                    Draw-All
                    Show-PendingNotice
                    break
                }
                if ($cur.Type -eq 'Files') {
                    $v = $items[$selected]
                    if ($v.Unselectable) { break }   # section row: nothing to open
                    if ($v.Type -eq 'Dir') { Enter-FileDir $cur $v.Path; break }
                    if ($v.Type -eq 'Up')  { Exit-FileDir $cur | Out-Null; break }
                    $isVideo = [System.IO.Path]::GetExtension($v.Path) -match $videoExtRe
                    Clear-Host
                    Write-Host ""
                    Write-Host "     _____" -ForegroundColor $theme.Accent
                    Write-Host "    | |>  |    NOW PLAYING" -ForegroundColor $theme.Accent
                    Write-Host "    |_|___|    $($v.Name)" -ForegroundColor $theme.Logo
                    Write-Host ""
                    $landedAt = $null
                    if ($isVideo -and $script:builtinPlayer -and $script:playerHost) {
                        # Our own player, in its own process (see Player.ps1 for
                        # why it cannot be this one). We hold a real handle to
                        # it, so unlike the VLC path there is no process-name
                        # guessing and no start-up timeout to get wrong.
                        $stateFile = Join-Path $script:dataDir 'player-state.json'
                        Remove-Item $stateFile -Force -ErrorAction SilentlyContinue
                        # The player announces its window in player.hwnd for
                        # the menu key (see CLIntKey.ahk) and removes it on
                        # exit - but a hard crash removes nothing, so it is
                        # swept on both sides of every run.
                        $playerHwnd = Join-Path $script:dataDir 'player.hwnd'
                        Remove-Item $playerHwnd -Force -ErrorAction SilentlyContinue
                        $pargs = @(
                            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden'
                            '-File',      "`"$(Join-Path $PSScriptRoot 'Player.ps1')`""
                            '-Video',     "`"$($v.Path)`""
                            '-VlcDir',    "`"$script:vlcDir`""
                            '-StateFile', "`"$stateFile`""
                            # The look travels with the file: the same
                            # colours this console is showing, at the same
                            # text size, so the overlay is not visibly a
                            # different program from the menu behind it.
                            '-Theme',     (Get-ThemeRgbArg)
                            '-TextPx',    [string]$textSizes[$script:textSizeName]
                            '-Controls',  $script:controlHints
                            '-WatchedPct', [string]$script:watchedPct
                        )
                        if (-not $script:playerHints) { $pargs += '-NoHints' }
                        if ($script:subtitlesOn)      { $pargs += '-Subtitles' }
                        # A windowed menu opens a windowed film: display mode
                        # is the user's one choice, carried across programs.
                        # It travels back too - see the Windowed field read
                        # out of the state file after the run.
                        # Trust the glass, not the flag: if anything windowed
                        # the console behind the script's back, the film must
                        # still open matching what the eye sees. This is only
                        # a starting hint - the mode can change again while
                        # the player loads, and Player.ps1 re-reads the menu
                        # window itself before it shows anything.
                        Update-DisplayModeFlag
                        if (-not $script:isFullscreen) { $pargs += '-Windowed' }
                        # Start-Process does not quote list items for you, so
                        # every path above carries its own quotes - without them
                        # "Program Files (x86)" arrives as three arguments.
                        if ($v.Resume -and ($script:videoHistEnabled -or $v.Watching)) {
                            $pargs += @('-Start', [string][int]$v.Resume)
                        }
                        # The chosen MA profile, lent to the player's process
                        # name for the film (see Enter-VideoMaProfile). The
                        # player hands it back itself before the menu shows
                        # again. The limits as they stand are kept too: the
                        # menu's own profile may not set a TDP at all, and
                        # then nothing else would undo the film's.
                        $maLent = $false
                        $tdpBeforeFilm = $null
                        try {
                            $maLent = Enter-VideoMaProfile
                            if ($maLent) {
                                $pargs += @('-MaRestore', "`"$($script:maVideoRecord)`"")
                                if ($tdpEnabled) { $tdpBeforeFilm = Get-CurrentTdp }
                            }
                        } catch {}
                        $proc = $null
                        try {
                            $proc = Start-Process $script:playerHost -ArgumentList $pargs -PassThru -WindowStyle Hidden
                        } catch {}
                        $script:tabRestore = $true   # see Show-MenuWindow
                        if (-not $proc) {
                            Exit-VideoMaProfile
                            Show-MenuWindow
                            $script:pendingNotice = 'The built-in player would not start. SETTINGS -> Video settings can switch back to the default app.'
                        } else {
                            $script:landingPainted = $false
                            $wrapSb = { Draw-WrapScreen $v.Name }.GetNewClosure()
                            $wt0 = [DateTime]::Now
                            $lastLand = -1
                            $pwnd     = [IntPtr]::Zero   # the player's window, once announced
                            $conWasIc = $false           # console iconic on the previous tick
                            while (-not $proc.HasExited) {
                                # Same pre-paint trick the game path uses: while
                                # the player covers the console, paint the wrap
                                # screen onto it NOW, so the instant the player
                                # window goes the screen behind it is already
                                # right instead of showing a stale NOW PLAYING.
                                if (Test-MenuCovered) {
                                    $lm = [int]([DateTime]::Now - $wt0).TotalMinutes
                                    if ($lm -ne $lastLand) {
                                        try { & $wrapSb; $lastLand = $lm; $script:landingPainted = $true } catch {}
                                    }
                                }
                                # The menu key puts the player and this console
                                # away together, and the player keeps itself out
                                # of the taskbar - so the one button left down
                                # there is the console's, and clicking it must
                                # bring the FILM back. Two problems stand in the
                                # way: conhost eats a taskbar restore taken while
                                # its fullscreen mode is on (see Repair-MenuWindow,
                                # whose idle-tick self-heal is not running - this
                                # loop is where the script is), and restoring the
                                # console alone would only expose a deaf wrap
                                # screen. So run the repair here too, and treat
                                # the console coming back from minimized - which
                                # mid-film can only be the user at the taskbar -
                                # as the ask to hand the screen to the player.
                                try {
                                    Protect-CoveredMenu   # scrollbar defences, idle tick not running
                                    Repair-MenuWindow
                                    $conIc = [CLIntFocus.Win]::IsIconic($script:conHwnd)
                                    if ($conWasIc -and -not $conIc) {
                                        if ($pwnd -eq [IntPtr]::Zero -and (Test-Path $playerHwnd)) {
                                            $pwnd = [IntPtr][int64]((Get-Content $playerHwnd -Raw).Trim())
                                        }
                                        if ($pwnd -ne [IntPtr]::Zero -and [CLIntFocus.Win]::IsWindow($pwnd)) {
                                            if ([CLIntFocus.Win]::IsIconic($pwnd)) {
                                                [CLIntFocus.Win]::ShowWindow($pwnd, 9) | Out-Null   # SW_RESTORE
                                            }
                                            [CLIntFocus.Win]::SetForegroundWindow($pwnd) | Out-Null
                                        }
                                    }
                                    $conWasIc = $conIc
                                } catch {}
                                Start-Sleep -Milliseconds 300
                            }
                            Remove-Item $playerHwnd -Force -ErrorAction SilentlyContinue
                            # Normally already done by the player; this is for
                            # one that was killed. Before Show-MenuWindow, so
                            # the menu taking the foreground re-applies the
                            # user's own profile, not the borrowed one.
                            if ($maLent) {
                                Exit-VideoMaProfile
                                if ($tdpBeforeFilm) {
                                    try { Set-Tdp $tdpBeforeFilm.Stapm $tdpBeforeFilm.Fast $tdpBeforeFilm.Slow } catch {}
                                }
                            }
                            Show-MenuWindow
                            # One run can cover several files (LB/RB walks the
                            # folder), so every row it reports is folded back in,
                            # not just the one that was launched.
                            $rows = @()
                            $pstate = $null
                            try {
                                if (Test-Path $stateFile) {
                                    $pstate = Get-Content $stateFile -Raw | ConvertFrom-Json
                                    $rows = @($pstate.Results)
                                }
                            } catch {}
                            # The mode the film was LEFT in becomes the menu's:
                            # someone who windowed the player wants a windowed
                            # CLInt back, and someone who took it fullscreen
                            # wants the menu fullscreen again. Session-only,
                            # like the SETTINGS toggle. A missing state file (a
                            # crashed player) changes nothing. The repaint flag
                            # drops because the mode switch re-grids the console
                            # - whatever wrap screen was pre-painted is gone.
                            try {
                                if ($pstate -and $null -ne $pstate.Windowed) {
                                    $wantFull = -not [bool]$pstate.Windowed
                                    # Glass again: an Alt+Enter taken while the
                                    # script sat in the wait loop above never
                                    # reached the flag (the idle tick, and so
                                    # Sync-DisplayMode, does not run there). Two
                                    # things follow. The film's mode is measured
                                    # against what the console IS, not against a
                                    # flag something else moved; and a console
                                    # that drifted gets the switch applied even
                                    # when the mode already matches, because
                                    # conhost's own toggle flips the mode without
                                    # the font and grid work that goes with it.
                                    $flagWas = $script:isFullscreen
                                    Update-DisplayModeFlag
                                    if ($wantFull -ne $script:isFullscreen -or
                                        $flagWas -ne $script:isFullscreen) {
                                        if ($wantFull) { Set-ConsoleFullscreen } else { Set-ConsoleWindowed }
                                        $script:landingPainted = $false
                                    }
                                    # Toggling inside the film is as much the
                                    # user's choice as the SETTINGS button:
                                    # persist it the same way.
                                    $settings['Fullscreen'] = $script:isFullscreen
                                    Save-Settings
                                    # ...and the PLACE travels back with the
                                    # mode: the menu window lands where the
                                    # film's window ended, so the swap keeps
                                    # to the one spot the user chose (the
                                    # player took the menu's spot on the way
                                    # out). Position only - the console's
                                    # SIZE is owned by its grid and font. A
                                    # bad landing is Repair-MenuWindow's to
                                    # heal, same as any off-screen window.
                                    if (-not $script:isFullscreen -and $pstate.Bounds) {
                                        [CLIntFocus.Win]::SetWindowPos($script:conHwnd, [IntPtr]::Zero,
                                            [int]$pstate.Bounds.X, [int]$pstate.Bounds.Y, 0, 0,
                                            0x0015) | Out-Null   # NOSIZE | NOZORDER | NOACTIVATE
                                    }
                                }
                            } catch {}
                            $finished = $true
                            $lastRow  = $null
                            foreach ($r in $rows) {
                                if (-not $r -or -not $r.Path) { continue }
                                Set-Resume $r.Path ([int]$r.Seconds) ([string]$r.Last)
                                if ($r.Finished -and $script:videoHistEnabled) { Record-VideoPlay $r.Path }
                                if (-not $lastRow) { $lastRow = $r }
                                else {
                                    try { if ([DateTime]$r.Last -gt [DateTime]$lastRow.Last) { $lastRow = $r } } catch {}
                                }
                            }
                            # The wrap screen names whatever they stopped on,
                            # which after an LB/RB walk is not what they picked.
                            $wrapName = $v.Name
                            if ($lastRow) {
                                $finished = [bool]$lastRow.Finished
                                if ($lastRow.Path -ne $v.Path) {
                                    $wrapName = [System.IO.Path]::GetFileName([string]$lastRow.Path)
                                }
                            } elseif ($proc.ExitCode -ne 0) {
                                # Died before it recorded anything: don't claim a
                                # watch, and don't leave the user wondering.
                                $finished = $false
                                $script:pendingNotice = 'The built-in player stopped unexpectedly. SETTINGS -> Video settings can switch back to the default app.'
                            }
                            if (-not $finished -or -not $script:landingPainted -or $wrapName -ne $v.Name) {
                                Draw-WrapScreen $wrapName $finished
                            }
                            $landedAt = [DateTime]::Now
                        }
                    } elseif ($isVideo -and $vlcExe) {
                        # Resume explicitly: VLC's own continue-playback prompt
                        # is a mouse-only toast that vanishes after ~10s, so a
                        # gamepad user misses it and starts over. The [>>] tag
                        # already knows the position - hand it to VLC directly.
                        $vlcArgs = @('--fullscreen', '--play-and-exit')
                        if ($v.Resume -and ($script:videoHistEnabled -or $v.Watching)) { $vlcArgs += "--start-time=$([int]$v.Resume)" }
                        $vlcArgs += "`"$($v.Path)`""
                        Start-Process $vlcExe -ArgumentList $vlcArgs
                        $script:landingPainted = $false
                        $wrapSb = { Draw-WrapScreen $v.Name }.GetNewClosure()
                        Wait-ForGameExit ([pscustomobject]@{ Exe = 'vlc.exe' }) 0 90 $wrapSb
                        # VLC is gone: get back on screen before the resume-tag
                        # refresh below so the desktop never shows through
                        Show-MenuWindow
                        # VLC clears its saved position on completion, so a
                        # leftover position means the user bailed partway.
                        $vlcSecs  = (Get-VlcResumeSeconds)[$v.Path.ToLower()]
                        $finished = -not $vlcSecs
                        # Keep our own store level with VLC's. Skipping this
                        # would let a position written by the built-in player
                        # outlive the watch that VLC has just completed, and
                        # the video would sit in CURRENTLY WATCHING for good.
                        Set-Resume $v.Path $(if ($finished) { 0 } else { [int]$vlcSecs })
                        # Repaint unless the pre-paint behind VLC already said
                        # the right thing: while the video played there was no
                        # saved position to read, so that one always assumed a
                        # full watch. Also covers the rare run where VLC never
                        # took the screen and nothing was pre-painted at all.
                        if (-not $finished -or -not $script:landingPainted) {
                            Draw-WrapScreen $v.Name $finished
                        }
                        $landedAt = [DateTime]::Now
                        # A launch is not a watch: only count a play once the
                        # video reaches the end - resuming later isn't another play.
                        if ($script:videoHistEnabled -and $finished) { Record-VideoPlay $v.Path }
                    } else {
                        # No VLC = no exit signal and no resume state: the old
                        # count-on-launch is the best available.
                        if ($script:videoHistEnabled -and $isVideo) { Record-VideoPlay $v.Path }
                        Start-Process $v.Path   # default app for this file type
                        Start-Sleep -Seconds 5
                        Show-MenuWindow
                    }
                    if ($script:videoHistEnabled -or $script:watchingEnabled) {
                        # refresh tags and the CURRENTLY WATCHING section: VLC
                        # has just written (or cleared) its resume state
                        $keep = $selected
                        $cur.Items = @(Get-FileItems $cur)
                        $script:items = $cur.Items
                        $script:selected = [Math]::Min($keep, [Math]::Max(0, $items.Count - 1))
                        Snap-Selection   # a finished video leaves the section, shifting every row under it
                    }
                    if ($landedAt) {
                        $left = 1500 - ([DateTime]::Now - $landedAt).TotalMilliseconds
                        if ($left -gt 0) { Start-Sleep -Milliseconds $left }
                    }
                    while ([Console]::KeyAvailable) { [Console]::ReadKey($true) | Out-Null }
                    Draw-All
                    Show-PendingNotice   # a player that failed says so here
                    break
                }
                $g = $items[$selected]
                if ($g.Unselectable) { break }   # section row: nothing to launch
                # A shortcut to a folder or a document is opened, not played:
                # it says so, and it comes back to the menu rather than to a
                # WELCOME BACK screen with a time played on it.
                $opening = ($g.Track -eq 'Window')
                Clear-Host
                Write-Host ""
                Write-Host "      _" -ForegroundColor $theme.Accent
                Write-Host "     /^\      $(if ($opening) { 'OPENING' } else { 'LAUNCHING' })" -ForegroundColor $theme.Accent
                Write-Host "    |___|" -ForegroundColor $theme.Accent
                Write-Host "    |   |     $($g.Name)" -ForegroundColor $theme.Logo
                Write-Host "    |___|" -ForegroundColor $theme.Accent
                Write-Host "   /|   |\    $(if ($opening) { 'close it to come back' } else { 'GLHF o7' })" -ForegroundColor $theme.Info
                Write-Host "    ^^^^^" -ForegroundColor $theme.Info
                Write-Host ""
                $prevTdp   = $null
                $tdpLend   = $null
                $gyroState = $null
                $launchErr = $null
                $t0        = [DateTime]::Now
                # Whatever goes wrong in here - a shortcut to nothing, a
                # declined prompt - the reverts below must still run: TDP and
                # Motion Assistant's profile are only borrowed.
                try {
                    $tdpWatts = Get-GameTdp $g
                    if ($g.MaProfile) {
                        # Motion Assistant owns this game's TDP; a stale saved
                        # setting from before the profile existed is ignored.
                        $tdpWatts = 0
                        Write-Host "   TDP: managed by Motion Assistant ($($g.MaProfile).ini)" -ForegroundColor DarkYellow
                    }
                    if ($tdpEnabled -and $tdpWatts) {
                        $prevTdp = Get-CurrentTdp
                        # Before the game exists, like the gyro key: MA reads the
                        # profile when the game takes the foreground.
                        $tdpLend = Set-GameTdpLend $tdpWatts
                        Set-Tdp $tdpWatts ($tdpWatts + 1) $tdpWatts
                        Write-Host "   TDP: $($tdpWatts)W (reverts on exit)" -ForegroundColor $theme.Notice
                    }
                    # Flip MA's gyro key before the game exists: MA reads the
                    # profile when it detects the new process, so the value has
                    # to already be there for that read to pick it up.
                    $gyroMode  = $null
                    if ($script:gyroEnabled -and -not $opening) { $gyroMode = Get-GameGyro $g }
                    if ($gyroMode) {
                        $gyroTrig  = Get-GameGyroTrigger $g
                        $gyroState = Set-GameGyroOn $g $gyroMode $gyroTrig
                        if ($gyroState) {
                            $when = $(if ($gyroTrig -eq $script:GYRO_TRIG_NONE) { '' }
                                      else { ", $(Get-GyroTriggerLabel $gyroTrig)" })
                            Write-Host "   Gyro: $(Get-GyroModeLabel $gyroMode $g)$when (reverts on exit)" -ForegroundColor $theme.Notice
                            # Said here rather than in the menu because this is the
                            # moment it matters: MA picks the trigger up when it
                            # starts, so until it has, the gyro would sit waiting
                            # for a trigger press it is not watching for.
                            if ($gyroTrig -ne $script:GYRO_TRIG_NONE -and -not (Test-GyroArmed)) {
                                Write-Host "   Motion Assistant hasn't restarted since you set that button, so it" -ForegroundColor DarkYellow
                                Write-Host "   isn't watching for it yet - the gyro will stay still until it has." -ForegroundColor DarkYellow
                            }
                            # The stick+button pairing needs MA's HidHide+Auto
                            # Cloak (see Get-GyroStickWarning). The menu said so
                            # when it was picked; said again here because this
                            # broken state persists across sessions and this is
                            # the moment the gyro is about to sit dead.
                            if ($gyroMode -eq $script:GYRO_STICK -and $gyroTrig -ne $script:GYRO_TRIG_NONE) {
                                $stickWarn = Get-GyroStickWarning
                                if ($stickWarn) { Write-Host "   $stickWarn" -ForegroundColor DarkYellow }
                            }
                        }
                    }
                    $steamCold = $cur.Type -eq 'Steam' -and
                                 -not (Get-Process steam -ErrorAction SilentlyContinue)
                    if ($steamCold) {
                        Write-Host ""
                        Write-Host "   Steam is starting in the background. Hang on a second..." -ForegroundColor $theme.Notice
                    }
                    $t0 = [DateTime]::Now
                    $script:landingPainted = $false
                    $script:launchResult   = 'Started'   # opened windows have no start to fail
                    if ($cur.Type -eq 'Shortcuts') { Start-Process $g.Path }   # run the .lnk itself
                    elseif ($cur.Type -eq 'Local') {
                        # An exe that won't start (gone since the list was read, a
                        # declined prompt) still goes through the reverts below.
                        try { Start-LocalGame $g } catch { $script:launchResult = 'TimedOut' }
                    }
                    else { Start-SteamGame $g.LaunchId }
                    if ($script:launchResult -ne 'Started') {
                        # nothing to wait for
                    } elseif ($opening) {
                        # No process to watch: follow the window it opened, and
                        # return the moment it closes or the user comes back to us.
                        Wait-ForOpenedWindow
                    } else {
                        # GetNewClosure pins $g/$t0 to their values here - the block
                        # runs inside Wait-ForGameExit, and dynamic scoping must not
                        # pick up any same-named local there.
                        $landSb = { Draw-LandingScreen $g $t0 }.GetNewClosure()
                        Wait-ForGameExit $g $(if ($prevTdp) { $tdpWatts } else { 0 }) $(if ($steamCold) { 240 } else { 90 }) $landSb
                    }
                } catch {
                    $launchErr = $_
                    $script:launchResult = 'Failed'
                    try {
                        "$(Get-Date -Format s)  launch: $($_.Exception.Message)`n$($_.ScriptStackTrace)`n" |
                            Add-Content (Join-Path $script:dataDir 'error.log')
                    } catch {}
                }
                # The game is gone: get back on screen BEFORE the TDP revert
                # and re-sorting below so the desktop never shows through.
                Show-MenuWindow
                # Normally the landing screen was pre-painted while we sat
                # hidden behind the game, so closing it exposed the screen
                # directly - repainting now would only flicker. Paint here
                # only if the game never took the screen (e.g. died at launch).
                # An opened folder gets no landing screen at all - straight
                # back to the live menu, which is what the user wants there.
                # Neither does a launch that never became a game: WELCOME
                # BACK with "played for 0m" would just rub it in.
                $landedAt = $null
                if (-not $opening -and $script:launchResult -eq 'Started') {
                    if (-not $script:landingPainted) { Draw-LandingScreen $g $t0 }
                    $landedAt = [DateTime]::Now
                }
                # The profile first, so MA's next read (the menu taking the
                # foreground) can't hand the game's wattage back.
                Restore-GameTdpLend $tdpLend
                if ($prevTdp) { try { Set-Tdp $prevTdp.Stapm $prevTdp.Fast $prevTdp.Slow } catch {} }
                # Puts the game's key back so the next game starts from the
                # user's own setting, and makes sure the profile MA reads now
                # the menu is in front says off - that read, a few seconds
                # from now, is what actually stops the gyro.
                Restore-GameGyro $gyroState
                # Steam has just written a fresh playtime and LastPlayed for
                # this game (or is about to), so both caches are stale.
                Clear-SteamLocalConfigCache
                if ($script:recentEnabled -and $script:launchResult -eq 'Started') {
                    Record-Play $g
                    # bubble the just-played game to the top of every game tab
                    foreach ($gt in $tabs) {
                        if ($gt.Type -in 'Steam', 'Shortcuts', 'Local') { $gt.Items = @(Sort-Games $gt.Items) }
                    }
                    $script:items    = $cur.Items
                    $script:selected = [Math]::Max(0, [array]::IndexOf($cur.Items, $g))
                    Snap-Selection
                    $script:offset   = 0
                }
                $script:batteryNext = 0   # TDP was restored: refresh the corner readout promptly
                # let the landing screen land - flashing past it reads as a
                # glitch - then drop keys pressed meanwhile and redraw
                if ($landedAt) {
                    $left = 1500 - ([DateTime]::Now - $landedAt).TotalMilliseconds
                    if ($left -gt 0) { Start-Sleep -Milliseconds $left }
                }
                while ([Console]::KeyAvailable) { [Console]::ReadKey($true) | Out-Null }
                Draw-All
                if ($launchErr) {
                    Show-Notice "$($g.Name) wouldn't start - the reason is in data\error.log"
                }
                # A cancelled launch needs no announcement - the user did it.
                # A silent timeout would look like CLInt shrugged for no reason.
                if ($script:launchResult -eq 'TimedOut') {
                    Show-Notice $(if ($cur.Type -eq 'Local') { 'The game never started - it may have moved, or closed straight away.' }
                                  else { 'The game never started - Steam or its launcher may be showing an error.' })
                }
            }
            'F5'        {   # RB on the gamepad (read natively via XInput)
                if ($tdpEnabled -and $cur.Type -in 'Steam', 'Shortcuts', 'Local' -and $items.Count -gt 0) {
                    $g = $items[$selected]
                    if ($g.Unselectable) { break }   # section row: no TDP to cycle
                    if ($g.MaProfile) {
                        Show-Notice "TDP locked: Motion Assistant has its own profile for this game ($($g.MaProfile).ini)"
                    } else {
                        Clear-Notice
                        Step-GameTdp $g | Out-Null
                        Draw-GameLine $selected
                        Draw-ScrollHints   # in case the selected line is an indicator row
                    }
                }
            }
            # Y on the pad arrives as M; 'MenuKey' is a right-click, and
            # Applications is the keyboard's own context-menu key.
            { "$_" -in 'M', 'Applications', 'MenuKey' } { Show-ItemMenu }
            'Escape'    {   # in a file-tab subfolder: go up a level; otherwise quit
                if ($cur.Type -eq 'Files' -and (Exit-FileDir $cur)) { break }
                if (Confirm-Quit) { Clear-Host; exit 0 }
                Draw-All   # the prompt cleared the screen; put the menu back
            }
            'Q'         {
                if (Confirm-Quit) { Clear-Host; exit 0 }
                Draw-All
            }
        }
        } catch {
            try {
                "$(Get-Date -Format s)  $($_.Exception.Message)`n$($_.ScriptStackTrace)`n" |
                    Add-Content (Join-Path $script:dataDir 'error.log')
            } catch {}
            try {
                Draw-All
                Show-Notice "Oops - that failed ($($_.Exception.Message -replace '\s+', ' ')). Logged to error.log"
            } catch {}
        }
        # redraw if the window was resized
        if ($W -ne [Console]::WindowWidth -or $H -ne [Console]::WindowHeight) { Draw-All }
    }
} finally {
    [Console]::CursorVisible = $true
    Clear-MenuIdentity
    Set-TaskbarFullscreen $false
    # hand the console back the colours it had (a dev shell keeps its own
    # look; the app's own window is closing anyway)
    try {
        Set-ConsolePaletteTable $script:origPalette   # undo any theme palette
        if ($null -ne $script:origBg) { $Host.UI.RawUI.BackgroundColor = $script:origBg }
        if ($null -ne $script:origFg) { $Host.UI.RawUI.ForegroundColor = $script:origFg }
    } catch {}
}
