@echo off
title Icarus Minimap - Update
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\Update-Client.ps1"
echo.
pause
