@echo off
setlocal
title Battery Power Diagnostics
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0BatteryProfiler.ps1" -KeepOpen
endlocal
