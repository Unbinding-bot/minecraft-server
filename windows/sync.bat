@echo off
cd /d "%~dp0"
set "ROOT=%~dp0.."
title MC Server Sync (rclone)

powershell -NoProfile -ExecutionPolicy Bypass -File "%ROOT%\lib\sync.ps1"
set "SCRIPT_EXIT=%ERRORLEVEL%"
pause
exit /b %SCRIPT_EXIT%
