param(
    [Parameter(Mandatory=$true)]
    [ValidateSet("loop","final","checkpoint")]
    [string]$Mode
)

Set-Location $PSScriptRoot
$ErrorActionPreference = "Stop"

# ========== Portable rclone ==========
$RcloneDir   = Join-Path $PSScriptRoot "rclone"
$RcloneExe   = Join-Path $RcloneDir "rclone.exe"
$RemoteBase  = "gdrive:mc-server"          # change if you named the remote differently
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

    Write-Host "[rclone] Portable binary not found – downloading..." -ForegroundColor Yellow
    New-Item -ItemType Directory -Path $RcloneDir -Force | Out-Null
    $zip = Join-Path $env:TEMP "rclone-windows.zip"
    $url = "https://downloads.rclone.org/rclone-current-windows-amd64.zip"

    try {
        Invoke-WebRequest -Uri $url -OutFile $zip -UseBasicParsing
        Expand-Archive -Path $zip -DestinationPath $env:TEMP -Force
        $extracted = Get-ChildItem (Join-Path $env:TEMP "rclone-v*") -Directory | Select-Object -First 1
        Copy-Item (Join-Path $extracted.FullName "rclone.exe") $RcloneExe -Force
        Remove-Item $zip -Force -ErrorAction SilentlyContinue
        Remove-Item $extracted.FullName -Recurse -Force -ErrorAction SilentlyContinue
        Write-Host "[rclone] Downloaded successfully." -ForegroundColor Green
    }
    catch {
        Write-Host "[rclone] ERROR: Failed to download rclone. $_" -ForegroundColor Red
        exit 1
    }
}

function Test-RcloneConfig {
    & $RcloneExe listremotes 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Host ""
        Write-Host "rclone is not configured yet!" -ForegroundColor Red
        Write-Host "Run this once:" -ForegroundColor Yellow
        Write-Host "  .\rclone\rclone.exe config" -ForegroundColor Cyan
        Write-Host "Create a remote named exactly 'gdrive' (Google Drive)." -ForegroundColor Yellow
        Write-Host ""
        exit 1
    }
    $remotes = & $RcloneExe listremotes
    if ($remotes -notmatch "^gdrive:") {
        Write-Host "No remote named 'gdrive' found. Please create one with: .\rclone\rclone.exe config" -ForegroundColor Red
        exit 1
    }
}

function Get-ServerPath {
    if (Test-Path ".\server") { return ".\server" }
    return "."
}

function Remove-SessionLock {
    $locks = @("server\world\session.lock", "world\session.lock")
    foreach ($l in $locks) {
        if (Test-Path $l) {
            $javaRunning = Get-CimInstance Win32_Process -Filter "Name='java.exe'" -ErrorAction SilentlyContinue |
                Where-Object { $_.CommandLine -like '*fabric-server-launch.jar*' -or $_.CommandLine -like '*server-intermediary.jar*' }
            if (-not $javaRunning) {
                Remove-Item $l -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

function Create-Checkpoint {
    Ensure-Rclone
    Test-RcloneConfig
    Remove-SessionLock

    $src = Get-ServerPath
    if (-not (Test-Path (Join-Path $src "world"))) {
        Write-Host "[Backup] No world folder found – skipping checkpoint." -ForegroundColor Yellow
        return
    }

    $ts = Get-Date -Format "yyyy-MM-dd_HH-mm"
    $dest = "$CheckDir/$ts"

    Write-Host "[Checkpoint] Creating $ts ..." -ForegroundColor Cyan
    & $RcloneExe sync $src $dest @Excludes --create-empty-src-dirs -P --stats-one-line
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[Checkpoint] rclone returned error $LASTEXITCODE" -ForegroundColor Red
        return
    }

    # Prune – keep only the newest 3
    Write-Host "[Checkpoint] Pruning old checkpoints (keeping 3)..." -ForegroundColor DarkGray
    $list = & $RcloneExe lsf "$CheckDir" --dirs-only 2>$null
    if ($list) {
        $sorted = $list | Sort-Object -Descending
        $toDelete = $sorted | Select-Object -Skip 3
        foreach ($d in $toDelete) {
            $d = $d.TrimEnd("/")
            Write-Host "  Deleting old checkpoint: $d" -ForegroundColor DarkGray
            & $RcloneExe purge "$CheckDir/$d" --quiet 2>$null
        }
    }
    Write-Host "[Checkpoint] Done → $dest" -ForegroundColor Green
}

function Sync-Current {
    Ensure-Rclone
    Test-RcloneConfig
    Remove-SessionLock

    $src = Get-ServerPath
    if (-not (Test-Path (Join-Path $src "world"))) {
        Write-Host "[Final] No world folder found – skipping." -ForegroundColor Yellow
        return
    }

    Write-Host "[Final] Syncing to current/ (only changed files)..." -ForegroundColor Cyan
    & $RcloneExe sync $src $CurrentPath @Excludes --create-empty-src-dirs -P --stats-one-line
    if ($LASTEXITCODE -eq 0) {
        Write-Host "[Final] current/ is now up to date." -ForegroundColor Green
    } else {
        Write-Host "[Final] rclone finished with code $LASTEXITCODE" -ForegroundColor Red
    }
}

# ========== Main ==========
if ($Mode -eq "loop") {
    Write-Host "[Backup] Background checkpoint loop started (every 10 min, keep last 3)." -ForegroundColor DarkCyan
    while ($true) {
        Start-Sleep -Seconds 600
        try { Create-Checkpoint } catch { Write-Host "[Backup] Checkpoint error: $_" -ForegroundColor Red }
    }
}
elseif ($Mode -eq "final") {
    Sync-Current
}
elseif ($Mode -eq "checkpoint") {
    Create-Checkpoint
}
