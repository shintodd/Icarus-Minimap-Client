@echo off
title Icarus Minimap - 1-Click Install
if not exist "%~dp0scripts\Install-Client.ps1" (
    echo ERROR: Please EXTRACT the entire zip folder first before running Setup-1Click.bat!
    echo.
    pause
    exit /b 1
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\Install-Client.ps1"
echo.
pause
