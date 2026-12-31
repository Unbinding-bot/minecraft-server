@echo off
setlocal EnableExtensions EnableDelayedExpansion
cd /d "%~dp0"
for %%R in ("%~dp0..") do set "ROOT=%%~fR"
title MC Server (Fabric 1.21.1) - rclone

:: Read shared settings from sync.conf (with defaults if missing)
set "AUTOSYNC_ENABLED=true"
set "DEFAULT_RAM=4"
set "CHECKPOINTS_ENABLED=true"
set "FINAL_SYNC_PROMPT=true"
set "MAP_PORT=8080"
set "INTERVAL_MIN=10"
set "RETENTION=3"
for /f "usebackq tokens=1,* delims==" %%A in (`powershell -NoProfile -ExecutionPolicy Bypass -Command "if (Test-Path '%ROOT%\config\sync.conf') { Get-Content '%ROOT%\config\sync.conf' | ForEach-Object { if ($_ -match '^\s*([A-Za-z0-9_.]+)\s*=\s*(.+?)\s*$' -and $_ -notmatch '^\s*#') { $Matches[1] + '=' + $Matches[2] } } }"`) do (
    if "%%A"=="startup.autosync" set "AUTOSYNC_ENABLED=%%B"
    if "%%A"=="startup.default_ram_gb" set "DEFAULT_RAM=%%B"
    if "%%A"=="startup.checkpoint_loop" set "CHECKPOINTS_ENABLED=%%B"
    if "%%A"=="startup.final_sync_prompt" set "FINAL_SYNC_PROMPT=%%B"
    if "%%A"=="map.web_port" set "MAP_PORT=%%B"
    if "%%A"=="backup.interval_minutes" set "INTERVAL_MIN=%%B"
    if "%%A"=="backup.retention_count" set "RETENTION=%%B"
)

:: Optional quick autosync check on start (comment out if you don't want it)
if "%AUTOSYNC_ENABLED%"=="true" if exist "%ROOT%\lib\autosync.ps1" (
    echo [Start] Auto-sync enabled. Run now? (Y/n, auto-runs in 5s, Ctrl+C to skip)
    choice /c YN /t 5 /d Y /n >nul
    if errorlevel 2 (
        echo [Start] Skipped.
    ) else (
        echo [Start] Running quick auto-sync check...
        powershell -NoProfile -ExecutionPolicy Bypass -File "%ROOT%\lib\autosync.ps1"
    )
    echo.
)

set "JAVA_CMD="
for /d %%D in ("C:\Program Files\Eclipse Adoptium\jdk-21*" "C:\Program Files\Java\jdk-21*" "C:\Program Files\Microsoft\jdk-21*") do (
    if exist "%%~D\bin\java.exe" set "JAVA_CMD=%%~D\bin\java.exe"
)

if not defined JAVA_CMD (
    if exist "%ROOT%\runtime\java21-win\bin\java.exe" (
        set "JAVA_CMD=%ROOT%\runtime\java21-win\bin\java.exe"
    )
)

if not defined JAVA_CMD set "JAVA_VERSION="
if not defined JAVA_CMD for /f "tokens=3" %%V in ('java -version 2^>^&1 ^| findstr /C:"version"') do set "JAVA_VERSION=%%~V"
if not defined JAVA_CMD if "%JAVA_VERSION:~0,3%"=="21." set "JAVA_CMD=java"

if not defined JAVA_CMD (
    echo [Java] Java 21 not found -- downloading Eclipse Temurin 21...
    powershell -NoProfile -ExecutionPolicy Bypass -Command ^
      "$ErrorActionPreference = 'Stop'; " ^
      "$zip = Join-Path $env:TEMP 'temurin21.zip'; $ext = Join-Path $env:TEMP 'temurin21_ext'; " ^
      "Remove-Item $zip, $ext -Recurse -Force -ErrorAction SilentlyContinue; " ^
      "New-Item -ItemType Directory -Path '%ROOT%\runtime' -Force | Out-Null; " ^
      "Invoke-WebRequest -Uri 'https://api.adoptium.net/v3/binary/latest/21/ga/windows/x64/jdk/hotspot/normal/eclipse' -OutFile $zip; " ^
      "Expand-Archive -Path $zip -DestinationPath $ext -Force; " ^
      "$inner = Get-ChildItem $ext -Directory | Select-Object -First 1; " ^
      "if (-not $inner) { throw 'Java archive did not contain a JDK directory.' }; " ^
      "if (Test-Path '%ROOT%\runtime\java21-win') { Remove-Item '%ROOT%\runtime\java21-win' -Recurse -Force }; " ^
      "Move-Item $inner.FullName '%ROOT%\runtime\java21-win'; " ^
      "Remove-Item $zip, $ext -Recurse -Force -ErrorAction SilentlyContinue"
    if exist "%ROOT%\runtime\java21-win\bin\java.exe" (
        set "JAVA_CMD=%ROOT%\runtime\java21-win\bin\java.exe"
    ) else (
        echo ERROR: Failed to download Java 21!
        pause
        exit /b 1
    )
)

set /p RAM="Enter RAM allocation in GB (press Enter for %DEFAULT_RAM%): "
if "%RAM%"=="" set "RAM=%DEFAULT_RAM%"
echo %RAM%| findstr /r "^[0-9][0-9]*$" >nul 2>nul || (
    echo [Start] Invalid RAM value "%RAM%" - using default %DEFAULT_RAM%GB.
    set "RAM=%DEFAULT_RAM%"
)
if %RAM% LSS 1 (
    echo [Start] Invalid RAM value "%RAM%" - using default %DEFAULT_RAM%GB.
    set "RAM=%DEFAULT_RAM%"
)
if %RAM% GTR 64 (
    echo [Start] Invalid RAM value "%RAM%" - using default %DEFAULT_RAM%GB.
    set "RAM=%DEFAULT_RAM%"
)

:: Create temporary silent launcher helper
echo CreateObject("WScript.Shell").Run WScript.Arguments(0), 0, False > "%TEMP%\run_hidden.vbs"

:: Start background checkpoint loop (rclone)
if "%CHECKPOINTS_ENABLED%"=="true" if exist "%ROOT%\lib\backup.ps1" (
    wscript //nologo "%TEMP%\run_hidden.vbs" "powershell -NoProfile -ExecutionPolicy Bypass -File ""%ROOT%\lib\backup.ps1"" -Mode ""loop"""
    echo [Backup] Checkpoint loop started - every %INTERVAL_MIN% min, keep last %RETENTION%.
)

:: Playit (goto-flow: paren blocks + PowerShell inside them crash cmd.exe)
if not exist "%ROOT%\playit\playit.toml" goto playit_done
if exist "%ROOT%\playit\playit.exe" goto playit_start
echo [playit] playit.exe not found -- downloading v2.1.1...
powershell -NoProfile -ExecutionPolicy Bypass -Command "New-Item -ItemType Directory -Path '%ROOT%\playit' -Force | Out-Null; try { Invoke-WebRequest -Uri 'https://github.com/playit-cloud/playit-agent/releases/download/v2.1.1/playit-windows-x86_64.exe' -OutFile '%ROOT%\playit\playit.exe' -UseBasicParsing } catch { curl.exe -fsSL 'https://github.com/playit-cloud/playit-agent/releases/download/v2.1.1/playit-windows-x86_64.exe' -o '%ROOT%\playit\playit.exe' }" >nul 2>&1
if not exist "%ROOT%\playit\playit.exe" (
    echo ERROR: Failed to download playit.exe. Get it from https://playit.gg/download
    echo        into %ROOT%\playit\ and re-run start.bat.
    pause
    exit /b 1
)
:playit_start
:: Windows playit v2 reads secret from a fixed path ("playit secret-path").
:: Install our secret there (overwrite any claim-generated one), then run
:: the daemon with stdout logging ("-s") captured to %TEMP%\playit.log.
set "PSECRET="
for /f "usebackq tokens=*" %%P in (`"%ROOT%\playit\playit.exe" secret-path 2^>nul`) do set "PSECRET=%%P"
if not defined PSECRET (
    echo [playit] ERROR: could not determine secret path
    echo [playit] Trying fallback: %%LOCALAPPDATA%%\playit_gg\playit.toml
    set "PSECRET=%LOCALAPPDATA%\playit_gg\playit.toml"
)
:: Trim trailing whitespace/CR from PSECRET
set "PSECRET=!PSECRET: =!"
echo [playit] Secret path: !PSECRET!
if not exist "!PSECRET!" (
    :: Ensure parent directory exists
    for %%D in ("!PSECRET!") do set "PSECRETDIR=%%~dpD"
    if not exist "!PSECRETDIR!" mkdir "!PSECRETDIR!" 2>nul
)
copy /y "%ROOT%\playit\playit.toml" "!PSECRET!" 2>&1
if not exist "!PSECRET!" (
    echo [playit] ERROR: failed to copy playit.toml to !PSECRET!
    goto playit_done
)
echo [playit] Secret installed.
:playit_run
wscript //nologo "%TEMP%\run_hidden.vbs" "cmd /c """"%ROOT%\playit\playit.exe"" -s > ""%TEMP%\playit.log"" 2>&1"""
echo [playit] Started portable tunnel silently in the background ^(log: %TEMP%\playit.log^).
:playit_done

:: Cloudflare / squaremap (optional; auto-download if missing)
if exist "%ROOT%\cloudflared\cloudflared.exe" goto cf_start
echo [cloudflared] Not found -- downloading (squaremap live-map tunnel)...
powershell -NoProfile -ExecutionPolicy Bypass -Command "New-Item -ItemType Directory -Path '%ROOT%\cloudflared' -Force | Out-Null; try { Invoke-WebRequest -Uri 'https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-windows-amd64.exe' -OutFile '%ROOT%\cloudflared\cloudflared.exe' -UseBasicParsing } catch { curl.exe -fsSL 'https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-windows-amd64.exe' -o '%ROOT%\cloudflared\cloudflared.exe' }" >nul 2>&1
if exist "%ROOT%\cloudflared\cloudflared.exe" goto cf_start
echo [cloudflared] Download failed - continuing without the live-map URL.
goto cf_done
:cf_start
del /f /q "%TEMP%\cf_map.log" >nul 2>nul

wscript //nologo "%TEMP%\run_hidden.vbs" "cmd /c """"%ROOT%\cloudflared\cloudflared.exe"" tunnel --url http://localhost:!MAP_PORT! > ""%TEMP%\cf_map.log"" 2>&1"""
powershell -NoProfile -ExecutionPolicy Bypass -Command "$log = Join-Path $env:TEMP 'cf_map.log'; for ($i=0; $i -lt 30; $i++) { Start-Sleep -Seconds 1; if (Test-Path $log) { $m = Select-String -Path $log -Pattern 'https://[a-z0-9-]+\.trycloudflare\.com' | Select-Object -First 1; if ($m) { $url = $m.Matches[0].Value; Write-Host ('[squaremap] Live map URL: ' + $url) -ForegroundColor Green; try { Invoke-WebRequest -Uri 'https://mincecraft-bot.onrender.com/update-map' -Method POST -ContentType 'application/json' -Headers @{'X-Map-Secret'='imsolonely72'} -Body ('{\"url\":\"' + $url + '\"}') -UseBasicParsing } catch {}; break } } }"
:cf_done

del /f /q "%TEMP%\run_hidden.vbs" >nul 2>nul

if not exist "%ROOT%\server\fabric-server-launch.jar" (
    echo ERROR: fabric-server-launch.jar not found in "%ROOT%\server\"!
    powershell -NoProfile -ExecutionPolicy Bypass -Command "$root = [IO.Path]::GetFullPath('%~dp0..'); $playit = Join-Path $root 'playit\playit.exe'; $cloudflared = Join-Path $root 'cloudflared\cloudflared.exe'; Get-CimInstance Win32_Process | Where-Object { $_.ProcessId -ne $PID -and (($_.ExecutablePath -eq $playit) -or ($_.ExecutablePath -eq $cloudflared)) } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }"
    pause
    exit /b 1
)

echo Starting MC Server with %RAM%GB RAM (rclone checkpoints every %INTERVAL_MIN% min, keep last %RETENTION%)...

:: Fabric libraries are excluded from sync - regenerate via the official
:: self-installing launcher if they are missing (ClassNotFoundException guard)
:: Loader version pinned to 0.20.1 = version this server was installed with.
if exist "%ROOT%\server\libraries\net\fabricmc" goto fabric_ok
echo [Fabric] Server libraries missing - downloading self-installing launcher...
del /f /q "%ROOT%\server\fabric-server-launch.jar" >nul 2>&1
curl.exe -fsSL "https://meta.fabricmc.net/v2/versions/loader/1.21.1/0.20.1/1.1.0/server/jar" -o "%ROOT%\server\fabric-server-launch.jar"
if errorlevel 1 powershell -NoProfile -ExecutionPolicy Bypass -Command "Invoke-WebRequest -Uri 'https://meta.fabricmc.net/v2/versions/loader/1.21.1/0.20.1/1.1.0/server/jar' -OutFile '%ROOT%\server\fabric-server-launch.jar' -UseBasicParsing"
if not exist "%ROOT%\server\fabric-server-launch.jar" (
    echo ERROR: Could not download the Fabric launcher jar. Check internet.
    pause
    exit /b 1
)
echo [Fabric] Launcher downloaded - libraries install on this first boot.
:fabric_ok

pushd "%ROOT%\server"
call "%JAVA_CMD%" -Xms%RAM%G -Xmx%RAM%G -XX:+UseG1GC -XX:+ParallelRefProcEnabled -XX:MaxGCPauseMillis=200 -XX:+UnlockExperimentalVMOptions -XX:+DisableExplicitGC -XX:G1NewSizePercent=30 -XX:G1MaxNewSizePercent=40 -XX:G1HeapRegionSize=8M -XX:G1ReservePercent=20 -XX:G1HeapWastePercent=5 -XX:G1MixedGCCountTarget=4 -XX:InitiatingHeapOccupancyPercent=15 -XX:G1MixedGCLiveThresholdPercent=90 -XX:G1RSetUpdatingPauseTimePercent=5 -XX:SurvivorRatio=32 -XX:+PerfDisableSharedMem -XX:MaxTenuringThreshold=1 -jar "%ROOT%\server\fabric-server-launch.jar" nogui
set "MC_EXIT=%ERRORLEVEL%"
if "%MC_EXIT%"=="123" set "MC_EXIT=0"
popd

:: Cleanup
powershell -NoProfile -ExecutionPolicy Bypass -Command "$root = [IO.Path]::GetFullPath('%~dp0..'); $playit = Join-Path $root 'playit\playit.exe'; $cloudflared = Join-Path $root 'cloudflared\cloudflared.exe'; $backup = Join-Path $root 'lib\backup.ps1'; Get-CimInstance Win32_Process | Where-Object { $_.ProcessId -ne $PID -and (($_.ExecutablePath -eq $playit) -or ($_.ExecutablePath -eq $cloudflared) -or ($_.CommandLine -like ('*' + $backup + '*'))) } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }"
timeout /t 1 /nobreak >nul
del /f /q "%TEMP%\playit_mc.sock" >nul 2>nul

if exist "%ROOT%\server\world\session.lock" del /f /q "%ROOT%\server\world\session.lock" >nul 2>nul

echo Server stopped!
cd /d "%ROOT%"
set "SCRIPT_EXIT=%MC_EXIT%"
if "%MC_EXIT%"=="0" (
    if "%FINAL_SYNC_PROMPT%"=="true" if exist "%ROOT%\lib\backup.ps1" (
        echo Uploading final state to current/ on Drive...
        powershell -NoProfile -ExecutionPolicy Bypass -Command "Set-Location -LiteralPath '%ROOT%'; & (Join-Path '%ROOT%' 'lib\backup.ps1') -Mode final"
        if errorlevel 1 set "SCRIPT_EXIT=!ERRORLEVEL!"
    )
) else (
    echo Server exited with code %MC_EXIT% -- skipping final sync.
)
pause
exit /b !SCRIPT_EXIT!
