@echo off
cd /d "%~dp0"
title MC Server Restore

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0restore.ps1"
set "SCRIPT_EXIT=%ERRORLEVEL%"
pause
exit /b %SCRIPT_EXIT%
