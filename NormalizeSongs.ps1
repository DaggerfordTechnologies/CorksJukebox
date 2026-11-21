# Makes every song in the Sounds mode folders equally loud, then rebuilds Playlist.lua.
#
# Uses ffmpeg's loudnorm filter (EBU R128): each song is measured, then adjusted to the target
# loudness in a second pass. The original is kept in Jukebox\Originals, so nothing is lost and the
# songs can be re-done at a different level later. Songs already done at the same level are skipped.
#
#   NormalizeSongs.bat                      every song to -16 LUFS
#   NormalizeSongs.bat -Target -14          louder (closer to 0 is louder)
#   NormalizeSongs.bat -CombatBoost 2       combat, elite and boss songs 2 dB louder than the playlists
#   NormalizeSongs.bat -Force               redo every song, even ones already done
param(
    [double]$Target = -16,
    [double]$CombatBoost = 0,
    [switch]$Force
)
$ErrorActionPreference = 'Stop'
$root      = Split-Path -Parent $MyInvocation.MyCommand.Path
$sounds    = Join-Path $root 'Sounds'
$originals = Join-Path $root 'Originals'
$manifest  = Join-Path $originals 'normalized.json'
$settingsFile = Join-Path $originals 'settings.json'

# -Target and -CombatBoost are remembered: a later run without them (for example from AddSongs.bat)
# keeps the last level used instead of going back to the defaults.
if (Test-Path -LiteralPath $settingsFile) {
    $saved = Get-Content -LiteralPath $settingsFile -Raw | ConvertFrom-Json
    if (-not $PSBoundParameters.ContainsKey('Target') -and $null -ne $saved.target) { $Target = [double]$saved.target }
    if (-not $PSBoundParameters.ContainsKey('CombatBoost') -and $null -ne $saved.combatBoost) { $CombatBoost = [double]$saved.combatBoost }
}
$modeFolders   = 'AmbianceMode', 'DungeonMode', 'CombatMode', 'EliteMode', 'BossMode'
$combatFolders = 'CombatMode', 'EliteMode', 'BossMode'
$playable      = '.mp3', '.wav', '.ogg'
$inv = [Globalization.CultureInfo]::InvariantCulture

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
if (-not $ffmpeg) {
    Write-Host "ffmpeg isn't installed. Install it with:  winget install Gyan.FFmpeg" -ForegroundColor Red
    exit 1
}

# Run ffmpeg and return its exit code and everything it printed (ffmpeg reports on stderr).
function Invoke-FFmpeg([string[]]$arguments) {
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $ffmpeg
    $psi.Arguments = ($arguments | ForEach-Object { '"' + ($_ -replace '"', '\"') + '"' }) -join ' '
    $psi.UseShellExecute = $false
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardOutput = $true
    $psi.CreateNoWindow = $true
    $p = [Diagnostics.Process]::Start($psi)
    $outTask = $p.StandardOutput.ReadToEndAsync()
    $err = $p.StandardError.ReadToEnd()
    $p.WaitForExit()
    [void]$outTask.Result
    return @{ Code = $p.ExitCode; Log = $err }
}

function Fmt([double]$n) { $n.ToString('0.0#', $inv) }

# Which songs were already done, and at what level: { "CombatMode\song.mp3": { level, size, ticks } }
$done = @{}
if (Test-Path -LiteralPath $manifest) {
    $json = Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json
    foreach ($p in $json.PSObject.Properties) { $done[$p.Name] = $p.Value }
}

$songs = foreach ($mode in $modeFolders) {
    $dir = Join-Path $sounds $mode
    if (Test-Path -LiteralPath $dir) {
        Get-ChildItem -LiteralPath $dir -Recurse -File | Where-Object { $_.Extension -in $playable }
    }
}
$songs = @($songs | Sort-Object FullName)
if ($songs.Count -eq 0) {
    Write-Host "No songs found in the Sounds mode folders."
    exit 0
}

Write-Host ("Making {0} song(s) equally loud: {1} LUFS{2}" -f $songs.Count, (Fmt $Target),
    $(if ($CombatBoost -ne 0) { ", combat/elite/boss songs $(Fmt $CombatBoost) dB louder" } else { '' }))
Write-Host "Originals are kept in $originals"
Write-Host ""

$changed, $skipped, $failed = 0, 0, 0
foreach ($song in $songs) {
    $rel  = $song.FullName.Substring($sounds.Length + 1)
    $mode = $rel.Split('\')[0]
    $level = if ($combatFolders -contains $mode) { $Target + $CombatBoost } else { $Target }
    $levelText = Fmt $level

    $entry = $done[$rel]
    if (-not $Force -and $entry -and [double]$entry.level -eq $level -and
        [long]$entry.size -eq $song.Length -and [long]$entry.ticks -eq $song.LastWriteTimeUtc.Ticks) {
        $skipped++
        continue
    }

    # Always start from the untouched original: back it up the first time, reuse the backup after.
    $backup = Join-Path $originals $rel
    if ($entry -and (Test-Path -LiteralPath $backup)) {
        if (-not ([long]$entry.size -eq $song.Length -and [long]$entry.ticks -eq $song.LastWriteTimeUtc.Ticks)) {
            # The song was replaced since it was last done: the new file is the new original.
            Copy-Item -LiteralPath $song.FullName -Destination $backup -Force
        }
    } else {
        $backupDir = Split-Path -Parent $backup
        if (-not (Test-Path -LiteralPath $backupDir)) { New-Item -ItemType Directory -Path $backupDir | Out-Null }
        Copy-Item -LiteralPath $song.FullName -Destination $backup -Force
    }

    Write-Host ("  {0}" -f $rel) -NoNewline
    $filter = "loudnorm=I=$levelText`:TP=-1.5:LRA=11"

    # Pass 1: measure.
    $measure = Invoke-FFmpeg @('-hide_banner', '-nostdin', '-i', $backup, '-af', "$filter`:print_format=json", '-f', 'null', '-')
    $m = [regex]::Match($measure.Log, '(?s)\{[^{}]*"input_i"[^{}]*\}')
    if ($measure.Code -ne 0 -or -not $m.Success) {
        Write-Host "  - couldn't measure it, left unchanged" -ForegroundColor Yellow
        $failed++
        continue
    }
    $stats = $m.Value | ConvertFrom-Json
    if ($stats.input_i -match 'inf') {
        Write-Host "  - silent, left unchanged" -ForegroundColor Yellow
        $failed++
        continue
    }

    # Pass 2: adjust, keeping the same file type so Playlist.lua's paths stay the same.
    $codec = switch ($song.Extension.ToLower()) {
        '.mp3' { @('-c:a', 'libmp3lame', '-b:a', '192k') }
        '.ogg' { @('-c:a', 'libvorbis', '-q:a', '6') }
        '.wav' { @('-c:a', 'pcm_s16le') }
    }
    $temp = Join-Path $song.DirectoryName ('.normalizing' + $song.Extension)
    $apply = "$filter`:measured_I=$($stats.input_i):measured_TP=$($stats.input_tp):measured_LRA=$($stats.input_lra)" +
             ":measured_thresh=$($stats.input_thresh):offset=$($stats.target_offset):linear=true"
    $args2 = @('-hide_banner', '-nostdin', '-y', '-i', $backup, '-map', '0:a:0', '-map_metadata', '0',
               '-af', $apply, '-ar', '44100') + $codec + @($temp)
    $result = Invoke-FFmpeg $args2
    if ($result.Code -ne 0 -or -not (Test-Path -LiteralPath $temp)) {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force }
        Write-Host "  - ffmpeg failed, left unchanged" -ForegroundColor Yellow
        $failed++
        continue
    }
    Move-Item -LiteralPath $temp -Destination $song.FullName -Force

    $now = Get-Item -LiteralPath $song.FullName
    $done[$rel] = [pscustomobject]@{ level = $level; size = $now.Length; ticks = $now.LastWriteTimeUtc.Ticks }
    Write-Host ("  {0} -> {1} LUFS" -f (Fmt ([double]$stats.input_i)), $levelText) -ForegroundColor Green
    $changed++
}

# Forget songs that no longer exist.
foreach ($key in @($done.Keys)) {
    if (-not (Test-Path -LiteralPath (Join-Path $sounds $key))) { $done.Remove($key) }
}
if (-not (Test-Path -LiteralPath $originals)) { New-Item -ItemType Directory -Path $originals | Out-Null }
$ordered = [ordered]@{}
foreach ($key in ($done.Keys | Sort-Object)) { $ordered[$key] = $done[$key] }
[IO.File]::WriteAllText($manifest, ($ordered | ConvertTo-Json -Depth 3), (New-Object Text.UTF8Encoding $false))
[IO.File]::WriteAllText($settingsFile, (@{ target = $Target; combatBoost = $CombatBoost } | ConvertTo-Json),
    (New-Object Text.UTF8Encoding $false))

Write-Host ""
Write-Host ("Done: {0} adjusted, {1} already done, {2} left unchanged." -f $changed, $skipped, $failed)
Write-Host ""
Write-Host "Updating Playlist.lua..."
& (Join-Path $root 'UpdatePlaylist.ps1')
Write-Host ""
Write-Host "Restart the game (not just /reload) so WoW loads the adjusted songs."
