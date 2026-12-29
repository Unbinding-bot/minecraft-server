@echo off
cd /d "%~dp0"
title MC Server Auto-Sync

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0autosync.ps1"
set "SCRIPT_EXIT=%ERRORLEVEL%"
pause
exit /b %SCRIPT_EXIT%
