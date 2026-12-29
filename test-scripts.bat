@echo off
setlocal
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0test-scripts.ps1"
set "TEST_EXIT=%ERRORLEVEL%"
for /f "tokens=1-3 delims= " %%A in ("%DATE% %TIME%") do set "TEST_TIME=%%A %%B"
if not exist "%~dp0logs" mkdir "%~dp0logs"
echo [%TEST_TIME%] Windows test suite finished with exit code %TEST_EXIT%>>"%~dp0logs\windows-test-results.txt"
pause
exit /b %TEST_EXIT%
