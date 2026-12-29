@echo off
cd /d "%~dp0"

echo [kill] Stopping any running Minecraft Java processes...
taskkill /fi "WINDOWTITLE eq MC Server*" /f >nul 2>nul
powershell -NoProfile -ExecutionPolicy Bypass -Command ^
  "Get-CimInstance Win32_Process -Filter \"Name='java.exe'\" | Where-Object { $_.CommandLine -like '*fabric-server-launch.jar*' -or $_.CommandLine -like '*server-intermediary.jar*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }"

echo [kill] Stopping Playit and background backup loop...
taskkill /im playit.exe /f >nul 2>nul
taskkill /im cloudflared.exe /f >nul 2>nul
powershell -NoProfile -ExecutionPolicy Bypass -Command ^
  "Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -like '*backup.ps1*' -or $_.CommandLine -like '*playit*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }"

timeout /t 1 /nobreak >nul

if exist "%LOCALAPPDATA%\playit_gg" (
    rmdir /s /q "%LOCALAPPDATA%\playit_gg" 2>nul
    echo [kill] Cleaned up temporary Playit config.
)

if exist "server\world\session.lock" del /f /q "server\world\session.lock"
if exist "world\session.lock" del /f /q "world\session.lock"
echo [kill] Removed session.lock files.
pause
