@echo off
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0NormalizeSongs.ps1" %*
pause
