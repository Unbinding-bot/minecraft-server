@echo off
cd /d "%~dp0"
set "ROOT=%~dp0.."
title MC Server Restore

REM Usage:
REM   restore.bat              interactive menu
REM   restore.bat <backup> <action>
REM   <backup>  = menu index, "current", or checkpoint name (e.g. 2026-01-01_12-00)
REM   <action>  = diffs | restore | cancel
if "%~1"=="" goto interactive

powershell -NoProfile -ExecutionPolicy Bypass -File "%ROOT%\lib\restore.ps1" -Backup "%~1" -Action "%~2"
exit /b %ERRORLEVEL%

:interactive
powershell -NoProfile -ExecutionPolicy Bypass -File "%ROOT%\lib\restore.ps1"
set "SCRIPT_EXIT=%ERRORLEVEL%"
pause
exit /b %SCRIPT_EXIT%
