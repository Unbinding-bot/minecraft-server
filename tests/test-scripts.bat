@echo off
setlocal
cd /d "%~dp0"
set "ROOT=%~dp0.."

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0test-scripts.ps1"
set "TEST_EXIT=%ERRORLEVEL%"

REM The ps1 already wrote its report to <root>\logs\windows-test-results.txt.
for /f "tokens=1-3 delims= " %%A in ("%DATE% %TIME%") do set "TEST_TIME=%%A %%B"
if not exist "%ROOT%\logs" mkdir "%ROOT%\logs"
echo [%TEST_TIME%] Windows test suite finished with exit code %TEST_EXIT%>>"%ROOT%\logs\windows-test-results.txt"
echo.
echo Test exit code: %TEST_EXIT%
pause
exit /b %TEST_EXIT%
