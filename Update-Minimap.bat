@echo off
title Icarus Minimap - Update
if not exist "%~dp0scripts\Update-Client.ps1" (
    echo ERROR: Please EXTRACT the entire zip folder first before running Update-Minimap.bat!
    echo.
    pause
    exit /b 1
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\Update-Client.ps1"
echo.
pause
