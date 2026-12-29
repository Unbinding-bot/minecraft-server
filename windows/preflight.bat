@echo off
cd /d "%~dp0"
set "ROOT=%~dp0.."
powershell -NoProfile -ExecutionPolicy Bypass -File "%ROOT%\lib\preflight.ps1"
set "SCRIPT_EXIT=%ERRORLEVEL%"
pause
exit /b %SCRIPT_EXIT%
