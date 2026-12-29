@echo off
cd /d "%~dp0"
set "ROOT=%~dp0.."

echo [kill] Stopping any running Minecraft Java processes...
powershell -NoProfile -ExecutionPolicy Bypass -Command ^
  "$serverJar = [IO.Path]::GetFullPath((Join-Path '%ROOT%' 'server\fabric-server-launch.jar')); " ^
  "$pids = Get-CimInstance Win32_Process -Filter \"Name='java.exe'\" | Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -like ('*' + $serverJar + '*') } | Select-Object -ExpandProperty ProcessId; " ^
  "foreach ($p in $pids) { Stop-Process -Id $p -Force -ErrorAction SilentlyContinue }; " ^
  "Start-Sleep -Seconds 2; " ^
  "$alive = $pids | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue }; " ^
  "if ($alive) { Write-Host '[kill] WARNING: server process still running - keeping session.lock.' -ForegroundColor Yellow } " ^
  "else { " ^
  "  if (Test-Path (Join-Path '%ROOT%' 'server\world\session.lock')) { Remove-Item (Join-Path '%ROOT%' 'server\world\session.lock') -Force -ErrorAction SilentlyContinue }; " ^
  "  Write-Host '[kill] Removed session.lock files.' " ^
  "}"

echo [kill] Stopping Playit and background backup loop...
powershell -NoProfile -ExecutionPolicy Bypass -Command ^
  "$root = [IO.Path]::GetFullPath('%ROOT%'); " ^
  "$playit = Join-Path $root 'playit\playit.exe'; $cloudflared = Join-Path $root 'cloudflared\cloudflared.exe'; $backupScript = Join-Path $root 'lib\backup.ps1'; " ^
  "Get-CimInstance Win32_Process | Where-Object { $_.ProcessId -ne $PID -and (($_.ExecutablePath -eq $playit) -or ($_.ExecutablePath -eq $cloudflared) -or ($_.CommandLine -like ('powershell* *\"' + $backupScript + '\"*'))) } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }"

del /f /q "%TEMP%\playit_mc.sock" >nul 2>nul
echo [kill] Finished stopping processes owned by this server.
pause
