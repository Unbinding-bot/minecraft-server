@echo off
cd /d "%~dp0"

echo [kill] Stopping any running Minecraft Java processes...
powershell -NoProfile -ExecutionPolicy Bypass -Command ^
  "$serverJar = [IO.Path]::GetFullPath((Join-Path $PWD 'server\fabric-server-launch.jar')); " ^
  "Get-CimInstance Win32_Process -Filter \"Name='java.exe'\" | Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -like ('*' + $serverJar + '*') } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }"

echo [kill] Stopping Playit and background backup loop...
powershell -NoProfile -ExecutionPolicy Bypass -Command ^
  "$root = [IO.Path]::GetFullPath($PWD.Path); " ^
  "$playit = Join-Path $root 'playit\playit.exe'; $cloudflared = Join-Path $root 'cloudflared\cloudflared.exe'; $backup = Join-Path $root 'backup.ps1'; " ^
  "Get-CimInstance Win32_Process | Where-Object { $_.ProcessId -ne $PID -and (($_.ExecutablePath -eq $playit) -or ($_.ExecutablePath -eq $cloudflared) -or ($_.CommandLine -like ('*' + $backup + '*'))) } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }"

timeout /t 1 /nobreak >nul

if exist "server\world\session.lock" del /f /q "server\world\session.lock"
if exist "world\session.lock" del /f /q "world\session.lock"
del /f /q "%TEMP%\playit_mc.sock" >nul 2>nul
echo [kill] Removed session.lock files.
pause
