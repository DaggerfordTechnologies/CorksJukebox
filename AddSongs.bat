@echo off
rem With no options this opens the Add Songs window; options (see AddSongs.ps1) run it without one.
if "%~1"=="" (
    start "" powershell -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0AddSongs.ps1"
) else (
    powershell -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0AddSongs.ps1" %*
    pause
)
