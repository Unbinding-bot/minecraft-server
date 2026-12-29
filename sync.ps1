param([string]$Choice)

Set-Location $PSScriptRoot
$ErrorActionPreference = "Stop"

$RcloneDir   = Join-Path $PSScriptRoot "rclone"
$RcloneExe   = Join-Path $RcloneDir "rclone.exe"
$RemoteBase  = "gdrive:mc-server"
$CurrentPath = "$RemoteBase/current"
$CheckDir    = "$RemoteBase/checkpoints"

$Excludes = @(
    "--exclude", "logs/**",
    "--exclude", "crash-reports/**",
    "--exclude", "cache/**",
    "--exclude", "libraries/**",
    "--exclude", ".fabric/**",
    "--exclude", "squaremap/web/tiles/**",
    "--exclude", "*.zip",
    "--exclude", ".tmp_sync/**",
    "--exclude", "_prev_backup*/**",
    "--exclude", "runtime/**",
    "--exclude", "playit/**",
    "--exclude", "cloudflared/**",
    "--exclude", "rclone/**",
    "--exclude", "gdrive.env",
    "--exclude", ".git/**",
    "--exclude", "session.lock"
)

function Ensure-Rclone {
    if (Test-Path $RcloneExe) { return }
    Write-Host "[rclone] Downloading portable binary..." -ForegroundColor Yellow
    New-Item -ItemType Directory -Path $RcloneDir -Force | Out-Null
    $zip = Join-Path $env:TEMP "rclone-windows.zip"
    Invoke-WebRequest -Uri "https://downloads.rclone.org/rclone-current-windows-amd64.zip" -OutFile $zip -UseBasicParsing
    Expand-Archive -Path $zip -DestinationPath $env:TEMP -Force
    $extracted = Get-ChildItem (Join-Path $env:TEMP "rclone-v*") -Directory | Select-Object -First 1
    Copy-Item (Join-Path $extracted.FullName "rclone.exe") $RcloneExe -Force
    Remove-Item $zip, $extracted.FullName -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "[rclone] Ready." -ForegroundColor Green
}

function Test-RcloneConfig {
    & $RcloneExe listremotes 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0 -or ((& $RcloneExe listremotes) -notmatch "^gdrive:")) {
        Write-Host "rclone remote 'gdrive' not found. Run: .\rclone\rclone.exe config" -ForegroundColor Red
        exit 1
    }
}

function Confirm-5s([string]$Message) {
    Write-Host ""
    Write-Host $Message -ForegroundColor Yellow
    Write-Host "Continuing in 5 seconds... (Press Ctrl+C to cancel)" -ForegroundColor DarkYellow
    Start-Sleep -Seconds 5
}

function Get-ServerPath {
    if (Test-Path ".\server") { return ".\server" }
    return "."
}

# ========== Menu ==========
if (-not $Choice) {
    Clear-Host
    Write-Host "==================================================" -ForegroundColor Cyan
    Write-Host "     MC-SERVER SYNC (rclone)" -ForegroundColor Cyan
    Write-Host "=================================================="
    Write-Host " [1] Download  (update local from Drive)"
    Write-Host " [2] Upload    (push local to Drive)"
    Write-Host "=================================================="
    $Choice = Read-Host "Select an option (1 or 2)"
}

Ensure-Rclone
Test-RcloneConfig

$src = Get-ServerPath

if ($Choice -eq "1") {
    # ----- DOWNLOAD -----
    Write-Host ""
    Write-Host "What do you want to download?" -ForegroundColor Cyan
    Write-Host " [1] current (latest live state)"
    Write-Host " [2] Choose a checkpoint"

    $sub = Read-Host "Choice"
    if ($sub -eq "2") {
        Write-Host ""
        Write-Host "Fetching checkpoint list..." -ForegroundColor DarkGray
        $checkpoints = & $RcloneExe lsf $CheckDir --dirs-only 2>$null | Sort-Object -Descending
        if (-not $checkpoints) {
            Write-Host "No checkpoints found." -ForegroundColor Red
            exit 1
        }
        $i = 1
        $map = @{}
        foreach ($c in $checkpoints) {
            $name = $c.TrimEnd("/")
            Write-Host (" [{0}] {1}" -f $i, $name)
            $map[$i] = $name
            $i++
        }
        $pick = Read-Host "Select checkpoint number"
        if (-not $map.ContainsKey([int]$pick)) {
            Write-Host "Invalid selection." -ForegroundColor Red
            exit 1
        }
        $remote = "$CheckDir/$($map[[int]$pick])"
        $label = $map[[int]$pick]
    }
    else {
        $remote = $CurrentPath
        $label = "current"
    }

    Confirm-5s "About to DOWNLOAD from '$label' → local server folder.`nOnly different/missing files will be transferred."

    # Safety: stop server if running
    $javaRunning = Get-CimInstance Win32_Process -Filter "Name='java.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like '*fabric-server-launch.jar*' -or $_.CommandLine -like '*server-intermediary.jar*' }
    if ($javaRunning) {
        Write-Host "Minecraft server is running! It is strongly recommended to stop it first." -ForegroundColor Red
        $ans = Read-Host "[1] Stop server and continue  [2] Cancel"
        if ($ans -eq "1") {
            if (Test-Path ".\kill_server.bat") { & .\kill_server.bat }
            Start-Sleep -Seconds 2
        } else {
            Write-Host "Cancelled." -ForegroundColor Yellow
            exit 0
        }
    }

    Write-Host "Downloading (only differences)..." -ForegroundColor Cyan
    & $RcloneExe sync $remote $src @Excludes --create-empty-src-dirs -P --stats-one-line
    if ($LASTEXITCODE -eq 0) {
        Write-Host "SUCCESS! Local server updated from $label." -ForegroundColor Green
    } else {
        Write-Host "Finished with exit code $LASTEXITCODE" -ForegroundColor Red
    }
}
elseif ($Choice -eq "2") {
    # ----- UPLOAD -----
    Confirm-5s "About to UPLOAD local server → current/ on Drive.`nOnly different/missing files will be transferred."

    # Remove stale lock if server is not running
    $javaRunning = Get-CimInstance Win32_Process -Filter "Name='java.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like '*fabric-server-launch.jar*' -or $_.CommandLine -like '*server-intermediary.jar*' }
    if (-not $javaRunning) {
        Remove-Item "server\world\session.lock","world\session.lock" -Force -ErrorAction SilentlyContinue
    } else {
        Write-Host "Server appears to be running. Uploading while it is running is usually fine for the world, but be careful." -ForegroundColor Yellow
    }

    Write-Host "Uploading (only differences)..." -ForegroundColor Cyan
    & $RcloneExe sync $src $CurrentPath @Excludes --create-empty-src-dirs -P --stats-one-line
    if ($LASTEXITCODE -eq 0) {
        Write-Host "SUCCESS! current/ updated on Drive." -ForegroundColor Green
    } else {
        Write-Host "Finished with exit code $LASTEXITCODE" -ForegroundColor Red
    }
}
else {
    Write-Host "Invalid choice." -ForegroundColor Red
    exit 1
}
