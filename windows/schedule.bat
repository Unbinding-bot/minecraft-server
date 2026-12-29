@echo off
cd /d "%~dp0"
set "ROOT=%~dp0.."
powershell -NoProfile -ExecutionPolicy Bypass -File "%ROOT%\lib\schedule.ps1"
pause
