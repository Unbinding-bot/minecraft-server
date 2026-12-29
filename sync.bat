@echo off
cd /d "%~dp0"
title MC Server Sync (rclone)

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0sync.ps1"
set "SCRIPT_EXIT=%ERRORLEVEL%"
pause
exit /b %SCRIPT_EXIT%
