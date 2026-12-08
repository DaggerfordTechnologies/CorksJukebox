# Copies songs from any folder on this PC into one of Jukebox's playlists.
#
# WoW addons can only play files inside the WoW folder, so the songs are copied into
# Sounds\<playlist folder>\<your folder's name>\... Your own folder is never changed.
# Files WoW can't play (.wma, .m4a, .flac, ...) are converted to .mp3 with ffmpeg, new songs are
# made equally loud (NormalizeSongs.ps1), and Playlist.lua is rebuilt.
#
# A folder added with "Keep in sync" is remembered in Sources.json: syncing later copies only songs
# added to it since. Songs are never deleted from Jukebox, and a song you removed from Jukebox
# yourself is not copied again.
#
#   AddSongs.bat                                   the window
#   AddSongs.bat -Folder "D:\Music\Calm" -Playlist Ambient [-NoSync] [-NoNormalize]
#   AddSongs.bat -SyncAll [-NoNormalize]
#   AddSongs.bat -RemoveAll                        delete every song and the lists that go with them
param(
    [string]$Folder,
    [ValidateSet('Ambient', 'Dungeon', 'Combat', 'Elite', 'Boss')]
    [string]$Playlist,
    [switch]$NoSync,
    [switch]$SyncAll,
    [switch]$NoNormalize,
    [switch]$RemoveAll
)
$ErrorActionPreference = 'Stop'
$root       = Split-Path -Parent $MyInvocation.MyCommand.Path
$sounds     = Join-Path $root 'Sounds'
$sourcesFile = Join-Path $root 'Sources.json'

$PLAYLISTS = [ordered]@{
    Ambient = 'AmbianceMode'
    Dungeon = 'DungeonMode'
    Combat  = 'CombatMode'
    Elite   = 'EliteMode'
    Boss    = 'BossMode'
}
$playable    = '.mp3', '.wav', '.ogg'
$convertible = '.wma', '.m4a', '.aac', '.flac', '.opus', '.aif', '.aiff'

# ---------------------------------------------------------------- output (console or window log)
$script:LogSink = { param($text, $color) if ($color) { Write-Host $text -ForegroundColor $color } else { Write-Host $text } }
function Log([string]$text, [string]$color) { & $script:LogSink $text $color }

# ---------------------------------------------------------------- ffmpeg (for converting)
function Find-FFmpeg {
    $cmd = Get-Command ffmpeg -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $link = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\ffmpeg.exe'
    if (Test-Path -LiteralPath $link) { return $link }
    $pkgs = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'
    if (Test-Path -LiteralPath $pkgs) {
        $exe = Get-ChildItem -LiteralPath $pkgs -Recurse -Filter ffmpeg.exe -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($exe) { return $exe.FullName }
    }
    return $null
}
$ffmpeg = Find-FFmpeg

function Convert-ToMp3([string]$src, [string]$dst) {
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $ffmpeg
    $a = @('-hide_banner', '-nostdin', '-y', '-i', $src, '-map', '0:a:0', '-map_metadata', '0',
           '-ar', '44100', '-c:a', 'libmp3lame', '-b:a', '192k', $dst)
    $psi.Arguments = ($a | ForEach-Object { '"' + ($_ -replace '"', '\"') + '"' }) -join ' '
    $psi.UseShellExecute = $false
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardOutput = $true
    $psi.CreateNoWindow = $true
    $p = [Diagnostics.Process]::Start($psi)
    $o = $p.StandardOutput.ReadToEndAsync()
    [void]$p.StandardError.ReadToEnd()
    $p.WaitForExit()
    [void]$o.Result
    return ($p.ExitCode -eq 0 -and (Test-Path -LiteralPath $dst))
}

# ---------------------------------------------------------------- remembered folders
# Sources.json: [ { folder, playlist, copied: [ paths inside that folder already copied ] } ]
function Read-Sources {
    if (-not (Test-Path -LiteralPath $sourcesFile)) { return @() }
    $raw = Get-Content -LiteralPath $sourcesFile -Raw
    if (-not $raw -or -not $raw.Trim()) { return @() }
    # (PowerShell 5 hands a JSON list over as one object: foreach takes it apart again)
    $list = @()
    foreach ($s in (ConvertFrom-Json -InputObject $raw)) {
        $s | Add-Member copied ([string[]]@($s.copied | Where-Object { $_ })) -Force
        $list += $s
    }
    return $list
}

function Save-Sources($list) {
    $json = if (@($list).Count -eq 0) { '[]' } else { ConvertTo-Json @($list) -Depth 4 }
    [IO.File]::WriteAllText($sourcesFile, $json, (New-Object Text.UTF8Encoding $false))
}

function Find-Source($list, [string]$folder) {
    foreach ($s in $list) { if ($s.folder.TrimEnd('\') -ieq $folder.TrimEnd('\')) { return $s } }
    return $null
}

# The folder name the songs go under: Sounds\<playlist>\<this>\...
function Get-GroupName([string]$folder) {
    $leaf = Split-Path -Leaf $folder.TrimEnd('\')
    if (-not $leaf -or $leaf -match ':') { $leaf = 'Music' }
    return $leaf
}

# ---------------------------------------------------------------- copying
# Copies songs from $folder into the playlist. $copied lists songs (paths inside $folder) copied
# before; they're skipped even if they were removed from Jukebox since. Returns the updated list.
function Copy-Songs([string]$folder, [string]$playlistName, $copied) {
    $mode = $PLAYLISTS[$playlistName]
    $known = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($c in @($copied)) { if ($c) { [void]$known.Add($c) } }

    if (-not (Test-Path -LiteralPath $folder -PathType Container)) {
        Log "  Folder not found: $folder" 'Yellow'
        return ,([string[]]@($known))
    }
    $full = (Resolve-Path -LiteralPath $folder).ProviderPath.TrimEnd('\')
    if ($full.StartsWith($sounds, [StringComparison]::OrdinalIgnoreCase)) {
        Log "  That folder is already inside Jukebox's Sounds folder." 'Yellow'
        return ,([string[]]@($known))
    }

    $destBase = Join-Path (Join-Path $sounds $mode) (Get-GroupName $full)
    $files = Get-ChildItem -LiteralPath $full -Recurse -File |
        Where-Object { $_.Extension -in $playable -or $_.Extension -in $convertible } | Sort-Object FullName
    $added, $converted, $already, $failed = 0, 0, 0, 0
    foreach ($f in $files) {
        $rel = $f.FullName.Substring($full.Length).TrimStart('\')
        if ($known.Contains($rel)) { $already++; continue }
        $needsConvert = $f.Extension -in $convertible
        $dest = Join-Path $destBase $rel
        if ($needsConvert) { $dest = [IO.Path]::ChangeExtension($dest, '.mp3') }
        if (Test-Path -LiteralPath $dest) { [void]$known.Add($rel); $already++; continue }
        $destDir = Split-Path -Parent $dest
        if (-not (Test-Path -LiteralPath $destDir)) { New-Item -ItemType Directory -Path $destDir | Out-Null }
        if ($needsConvert) {
            if (-not $ffmpeg) {
                Log "  $rel - can't convert $($f.Extension) without ffmpeg (winget install Gyan.FFmpeg)" 'Yellow'
                $failed++
                continue
            }
            Log "  $rel  (converting to .mp3)"
            if (Convert-ToMp3 $f.FullName $dest) { $converted++ } else {
                if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Force }
                Log "    couldn't convert it" 'Yellow'
                $failed++
                continue
            }
        } else {
            Log "  $rel"
            Copy-Item -LiteralPath $f.FullName -Destination $dest
        }
        [void]$known.Add($rel)
        $added++
    }
    $msg = "  {0} new song(s) added to {1}" -f $added, $mode
    if ($converted) { $msg += " ($converted converted)" }
    if ($already) { $msg += ", $already already added before" }
    if ($failed) { $msg += ", $failed couldn't be added" }
    Log $msg $(if ($added) { 'Green' } else { $null })
    return ,([string[]]@($known))
}

# ---------------------------------------------------------------- after copying
$script:RunLine = { param($line) Log $line }
function Invoke-Script([string]$file, [string[]]$extra) {
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = 'powershell.exe'
    $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$file`" " + ($extra -join ' ')
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $p = [Diagnostics.Process]::Start($psi)
    $errTask = $p.StandardError.ReadToEndAsync()
    while ($null -ne ($line = $p.StandardOutput.ReadLine())) { & $script:RunLine $line }
    $p.WaitForExit()
    $err = $errTask.Result
    if ($err.Trim()) { Log $err.Trim() 'Yellow' }
}

function Finish([bool]$normalize) {
    Log ""
    if ($normalize -and $ffmpeg) {
        Log "Making the new songs equally loud and updating Playlist.lua..."
        Invoke-Script (Join-Path $root 'NormalizeSongs.ps1') @()
    } else {
        Log "Updating Playlist.lua..."
        Invoke-Script (Join-Path $root 'UpdatePlaylist.ps1') @()
        Log ""
        Log "Restart the game (not just /reload) so WoW can see the new songs."
    }
}

function Add-Folder([string]$folder, [string]$playlistName, [bool]$keepInSync) {
    $sources = @(Read-Sources)
    $existing = Find-Source $sources $folder
    $copied = if ($existing) { $existing.copied } else { @() }
    Log "Adding songs from $folder to the $playlistName playlist:"
    $copied = Copy-Songs $folder $playlistName $copied
    if ($keepInSync) {
        if ($existing) {
            $existing.playlist = $playlistName
            $existing.copied = $copied
        } else {
            $sources += [pscustomobject]@{ folder = $folder.TrimEnd('\'); playlist = $playlistName; copied = $copied }
        }
        Save-Sources $sources
        Log "  Remembered: later syncs add new songs from this folder."
    }
}

function Sync-All {
    $sources = @(Read-Sources)
    if ($sources.Count -eq 0) { Log "No folders are being kept in sync yet."; return $false }
    foreach ($s in $sources) {
        Log "Syncing $($s.folder) -> $($s.playlist):"
        $s.copied = Copy-Songs $s.folder $s.playlist $s.copied
    }
    Save-Sources $sources
    return $true
}

# ---------------------------------------------------------------- removing everything
# Deletes every song (and anything else) in the Sounds folder, keeping only the five playlist folders
# and their placeholder files, and forgets the folders kept in sync and the volume-matching record.
# Playlist.lua is rebuilt empty. Your own music folders are not touched.
function Remove-AllSongs {
    $keepFolders = @($PLAYLISTS.Values | ForEach-Object { Join-Path $sounds $_ })
    $keepFiles   = @(Join-Path $sounds 'PUT_MP3_AND_WAV_FILES_HERE.txt') + @($keepFolders | ForEach-Object { Join-Path $_ '.gitkeep' })
    $files, $bytes = 0, 0
    if (Test-Path -LiteralPath $sounds) {
        $doomed = @(Get-ChildItem -LiteralPath $sounds -Recurse -File -Force | Where-Object { $keepFiles -notcontains $_.FullName })
        $files = $doomed.Count
        if ($files) { $bytes = ($doomed | Measure-Object Length -Sum).Sum }
        Log "Deleting $files file(s) from the Sounds folder..."
        $doomed | Remove-Item -Force
        Get-ChildItem -LiteralPath $sounds -Recurse -Directory -Force | Where-Object { $keepFolders -notcontains $_.FullName } |
            Sort-Object { $_.FullName.Length } -Descending | Remove-Item -Recurse -Force
    }
    foreach ($name in 'Sources.json', 'Normalized.json', 'NormalizeSettings.json') {
        $f = Join-Path $root $name
        if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force; Log "Deleted $name" }
    }
    Log ("Removed {0} file(s), {1:0.0} MB freed. No folders are kept in sync any more." -f $files, ($bytes / 1MB)) 'Green'
    Log ""
    Log "Updating Playlist.lua..."
    Invoke-Script (Join-Path $root 'UpdatePlaylist.ps1') @()
    Log ""
    Log "Restart the game (not just /reload) so WoW forgets the old songs."
}

# ---------------------------------------------------------------- command line
if ($RemoveAll) {
    Write-Host "This deletes EVERY song in Jukebox's Sounds folder, the list of folders kept in sync and" -ForegroundColor Yellow
    Write-Host "the volume-matching record. Your own music folders are not touched." -ForegroundColor Yellow
    if ((Read-Host "Type YES to remove everything") -cne 'YES') { Log "Nothing was removed."; exit 1 }
    Remove-AllSongs
    exit 0
}
if ($SyncAll -or $Folder) {
    if ($Folder -and -not $Playlist) { Log "Choose a playlist with -Playlist Ambient|Dungeon|Combat|Elite|Boss" 'Red'; exit 1 }
    if ($Folder) { Add-Folder $Folder $Playlist (-not $NoSync) } else { [void](Sync-All) }
    Finish (-not $NoNormalize)
    exit 0
}

# ---------------------------------------------------------------- the window
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()

$form = New-Object Windows.Forms.Form
$form.Text = "CORKS' JUKEBOX - Add Songs"
$form.Size = New-Object Drawing.Size(640, 600)
$form.MinimumSize = New-Object Drawing.Size(560, 520)
$form.StartPosition = 'CenterScreen'
$form.Font = New-Object Drawing.Font('Segoe UI', 9)

function New-Control($type, $x, $y, $w, $h, $text) {
    $c = New-Object "Windows.Forms.$type"
    $c.Location = New-Object Drawing.Point($x, $y)
    $c.Size = New-Object Drawing.Size($w, $h)
    if ($null -ne $text) { $c.Text = $text }
    $form.Controls.Add($c)
    return $c
}

$lblFolder = New-Control Label 16 20 70 20 'Folder:'
$txtFolder = New-Control TextBox 90 17 410 24 ''
$txtFolder.ReadOnly = $true
$txtFolder.Anchor = 'Top, Left, Right'
$btnBrowse = New-Control Button 510 15 100 28 'Browse...'
$btnBrowse.Anchor = 'Top, Right'

$lblPlaylist = New-Control Label 16 56 70 20 'Playlist:'
$cmbPlaylist = New-Control ComboBox 90 52 220 24 $null
$cmbPlaylist.DropDownStyle = 'DropDownList'
foreach ($k in $PLAYLISTS.Keys) { [void]$cmbPlaylist.Items.Add("$k  ($($PLAYLISTS[$k]))") }
$cmbPlaylist.SelectedIndex = 0

$chkSync = New-Control CheckBox 90 86 520 22 'Keep in sync: remember this folder and add songs put in it later'
$chkSync.Checked = $true
$chkNorm = New-Control CheckBox 90 110 520 22 'Make new songs equally loud (NormalizeSongs)'
$chkNorm.Checked = [bool]$ffmpeg
$chkNorm.Enabled = [bool]$ffmpeg
if (-not $ffmpeg) { $chkNorm.Text += ' - needs ffmpeg' }

$btnAdd = New-Control Button 90 140 140 32 'Add Songs'
$btnAdd.Enabled = $false

$grp = New-Control GroupBox 16 186 594 170 'Folders kept in sync'
$grp.Anchor = 'Top, Left, Right'
$list = New-Object Windows.Forms.ListView
$list.Location = New-Object Drawing.Point(10, 22)
$list.Size = New-Object Drawing.Size(460, 136)
$list.Anchor = 'Top, Left, Right, Bottom'
$list.View = 'Details'
$list.FullRowSelect = $true
$list.HideSelection = $false
[void]$list.Columns.Add('Folder', 300)
[void]$list.Columns.Add('Playlist', 80)
[void]$list.Columns.Add('Songs', 60)
$grp.Controls.Add($list)
$btnSync = New-Object Windows.Forms.Button
$btnSync.Location = New-Object Drawing.Point(480, 22)
$btnSync.Size = New-Object Drawing.Size(104, 30)
$btnSync.Text = 'Sync all'
$btnSync.Anchor = 'Top, Right'
$grp.Controls.Add($btnSync)
$btnRemove = New-Object Windows.Forms.Button
$btnRemove.Location = New-Object Drawing.Point(480, 58)
$btnRemove.Size = New-Object Drawing.Size(104, 30)
$btnRemove.Text = 'Stop syncing'
$btnRemove.Anchor = 'Top, Right'
$btnRemove.Enabled = $false
$grp.Controls.Add($btnRemove)
$lblRemove = New-Object Windows.Forms.Label
$lblRemove.Location = New-Object Drawing.Point(480, 94)
$lblRemove.Size = New-Object Drawing.Size(108, 64)
$lblRemove.Text = "Songs already added stay in Jukebox."
$lblRemove.ForeColor = [Drawing.Color]::DimGray
$lblRemove.Anchor = 'Top, Right'
$grp.Controls.Add($lblRemove)

$txtLog = New-Control TextBox 16 366 594 150 ''
$txtLog.Multiline = $true
$txtLog.ReadOnly = $true
$txtLog.ScrollBars = 'Vertical'
$txtLog.Font = New-Object Drawing.Font('Consolas', 9)
$txtLog.Anchor = 'Top, Bottom, Left, Right'
$lblFoot = New-Control Label 16 524 450 20 'Restart the game (not just /reload) after adding songs so WoW can see them.'
$lblFoot.Anchor = 'Bottom, Left, Right'
$btnClear = New-Control Button 470 520 140 28 'Remove all songs...'
$btnClear.Anchor = 'Bottom, Right'
$lblFoot.ForeColor = [Drawing.Color]::DimGray

$script:LogSink = {
    param($text, $color)
    $txtLog.AppendText($text + [Environment]::NewLine)
    [Windows.Forms.Application]::DoEvents()
}

function Refresh-List {
    $list.Items.Clear()
    foreach ($s in @(Read-Sources)) {
        $item = New-Object Windows.Forms.ListViewItem($s.folder)
        [void]$item.SubItems.Add($s.playlist)
        [void]$item.SubItems.Add([string]($s.copied | Measure-Object).Count)
        [void]$list.Items.Add($item)
    }
    $btnRemove.Enabled = $false
}

function Set-Busy([bool]$busy) {
    foreach ($c in $btnBrowse, $btnAdd, $btnSync, $btnRemove, $btnClear, $cmbPlaylist, $chkSync, $chkNorm) { $c.Enabled = -not $busy }
    if (-not $busy) {
        $btnAdd.Enabled = [bool]$txtFolder.Text
        $btnRemove.Enabled = $list.SelectedItems.Count -gt 0
        $chkNorm.Enabled = [bool]$ffmpeg
    }
    $form.UseWaitCursor = $busy
    [Windows.Forms.Application]::DoEvents()
}

$btnBrowse.Add_Click({
    $dlg = New-Object Windows.Forms.FolderBrowserDialog
    $dlg.Description = 'Choose a folder of songs to add'
    $dlg.ShowNewFolderButton = $false
    if ($txtFolder.Text) { $dlg.SelectedPath = $txtFolder.Text }
    if ($dlg.ShowDialog($form) -eq 'OK') {
        $txtFolder.Text = $dlg.SelectedPath
        $btnAdd.Enabled = $true
        $known = Find-Source @(Read-Sources) $dlg.SelectedPath
        if ($known) {
            $i = @($PLAYLISTS.Keys).IndexOf($known.playlist)
            if ($i -ge 0) { $cmbPlaylist.SelectedIndex = $i }
        }
    }
})

$btnAdd.Add_Click({
    Set-Busy $true
    $txtLog.Clear()
    try {
        $name = @($PLAYLISTS.Keys)[$cmbPlaylist.SelectedIndex]
        Add-Folder $txtFolder.Text $name $chkSync.Checked
        Finish $chkNorm.Checked
    } catch { Log "Error: $($_.Exception.Message)" }
    Refresh-List
    Set-Busy $false
})

$btnSync.Add_Click({
    Set-Busy $true
    $txtLog.Clear()
    try {
        if (Sync-All) { Finish $chkNorm.Checked }
    } catch { Log "Error: $($_.Exception.Message)" }
    Refresh-List
    Set-Busy $false
})

$btnClear.Add_Click({
    $answer = [Windows.Forms.MessageBox]::Show($form,
        "Delete EVERY song from Jukebox?`n`nThis empties the Sounds folder, forgets all folders kept in sync and the volume-matching record, and rebuilds an empty Playlist.lua.`n`nYour own music folders are not touched. To get songs back, add them again.",
        'Remove all songs', 'YesNo', 'Warning', 'Button2')
    if ($answer -ne 'Yes') { return }
    Set-Busy $true
    $txtLog.Clear()
    try { Remove-AllSongs } catch { Log "Error: $($_.Exception.Message)" }
    Refresh-List
    Set-Busy $false
})

$list.Add_SelectedIndexChanged({ $btnRemove.Enabled = $list.SelectedItems.Count -gt 0 })

$btnRemove.Add_Click({
    if ($list.SelectedItems.Count -eq 0) { return }
    $folder = $list.SelectedItems[0].Text
    $answer = [Windows.Forms.MessageBox]::Show($form,
        "Stop keeping this folder in sync?`n`n$folder`n`nSongs already added stay in Jukebox.",
        'Stop syncing', 'YesNo', 'Question')
    if ($answer -ne 'Yes') { return }
    $remaining = @(Read-Sources | Where-Object { $_.folder.TrimEnd('\') -ine $folder.TrimEnd('\') })
    Save-Sources $remaining
    Refresh-List
    $txtLog.Clear()
    Log "Stopped syncing $folder. Songs already added stay in Jukebox."
})

Refresh-List
if (-not $ffmpeg) {
    Log "ffmpeg isn't installed, so .wma/.m4a/.flac files can't be converted and songs can't be made equally loud."
    Log "Install it with:  winget install Gyan.FFmpeg"
}
[void]$form.ShowDialog()
