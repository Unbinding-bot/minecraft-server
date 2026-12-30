param(
    [Parameter(Mandatory=$true)]
    [ValidateSet("loop","final","checkpoint")]
    [string]$Mode
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "sync-config.ps1")   # defines $Root
Set-Location $Root

# ========== Portable rclone ==========
$RcloneDir   = Join-Path $Root "rclone"
$RcloneExe   = Join-Path $RcloneDir "rclone.exe"
$RemoteBase  = $SyncConfig["remote_base"]
$CurrentPath = "$RemoteBase/current"
$CheckDir    = "$RemoteBase/checkpoints"
$IntervalMin = Get-ConfigInt "backup.interval_minutes" 10
$Retention   = Get-ConfigInt "backup.retention_count" 3
$IntervalSecs = $IntervalMin * 60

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
    $remoteName = ($RemoteBase -split ':')[0]
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"  # native stderr redirect must not become terminating in PS 5.1
    & $RcloneExe listremotes 2>$null | Out-Null
    $remoteExit = $LASTEXITCODE
    $remotes = & $RcloneExe listremotes 2>$null
    $ErrorActionPreference = $prevEap
    if ($remoteExit -ne 0) {
        Write-Host ""
        Write-Host "rclone is not configured yet!" -ForegroundColor Red
        Write-Host "Run this once:" -ForegroundColor Yellow
        Write-Host "  .\rclone\rclone.exe config" -ForegroundColor Cyan
        Write-Host "Create a remote named exactly '$remoteName' (Google Drive)." -ForegroundColor Yellow
        Write-Host ""
        exit 1
    }
    if ($remotes -notmatch "^${remoteName}:") {
        Write-Host "No remote named '$remoteName' found. Please create one with: .\rclone\rclone.exe config" -ForegroundColor Red
        exit 1
    }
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

    $src = $Root
    if (-not (Test-Path (Join-Path $Root "server" "world"))) {
        Write-Host "[Backup] No world folder found – skipping checkpoint." -ForegroundColor Yellow
        return
    }

    $ts = Get-Date -Format "yyyy-MM-dd_HH-mm"
    $dest = "$CheckDir/$ts"

    # PS 5.1: native stderr under EAP=Stop is a terminating error. rclone
    # writes progress/warnings to stderr on success, so run with EAP=Continue.
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"

    Write-Host "[Checkpoint] Creating $ts ..." -ForegroundColor Cyan
    & $RcloneExe sync $src $dest @Excludes --create-empty-src-dirs -P --stats-one-line
    if ($LASTEXITCODE -ne 0) {
        $ErrorActionPreference = $prevEap
        throw "[Checkpoint] rclone returned error $LASTEXITCODE"
    }
    & $RcloneExe check $src $dest @Excludes --one-way --download 2>$null
    if ($LASTEXITCODE -ne 0) {
        $ErrorActionPreference = $prevEap
        throw "[Checkpoint] Verification failed for $dest."
    }
    Write-ScriptLog "checkpoint created and verified: $ts"

    # Prune – keep only the newest N
    Write-Host "[Checkpoint] Pruning old checkpoints (keeping $Retention)..." -ForegroundColor DarkGray
    $list = & $RcloneExe lsf "$CheckDir" --dirs-only 2>$null
    if ($LASTEXITCODE -ne 0) {
        $ErrorActionPreference = $prevEap
        throw "[Checkpoint] Could not list checkpoints for pruning (rclone exit code $LASTEXITCODE)."
    }
    if ($list) {
        $sorted = $list | Sort-Object -Descending
        $toDelete = $sorted | Select-Object -Skip $Retention
        foreach ($d in $toDelete) {
            $d = $d.TrimEnd("/")
            Write-Host "  Deleting old checkpoint: $d" -ForegroundColor DarkGray
            & $RcloneExe purge "$CheckDir/$d" --quiet 2>$null
            if ($LASTEXITCODE -ne 0) {
                $ErrorActionPreference = $prevEap
                throw "[Checkpoint] Failed to delete old checkpoint $d (rclone exit code $LASTEXITCODE)."
            }
        }
    }
    $ErrorActionPreference = $prevEap
    Write-Host "[Checkpoint] Done → $dest" -ForegroundColor Green
}

function Sync-Current {
    Ensure-Rclone
    Test-RcloneConfig
    Remove-SessionLock

    $src = $Root
    if (-not (Test-Path (Join-Path $Root "server" "world"))) {
        Write-Host "[Final] No world folder found – skipping." -ForegroundColor Yellow
        return
    }

    Write-Host "[Final] Syncing to current/ (only changed files)..." -ForegroundColor Cyan
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"  # PS 5.1: native stderr must not terminate
    & $RcloneExe sync $src $CurrentPath @Excludes --create-empty-src-dirs -P --stats-one-line
    if ($LASTEXITCODE -eq 0) {
        Write-Host "[Final] current/ is now up to date." -ForegroundColor Green
        & $RcloneExe check $src $CurrentPath @Excludes --one-way --download 2>$null
        if ($LASTEXITCODE -ne 0) {
            $ErrorActionPreference = $prevEap
            throw "[Final] Verification failed for current/."
        }
        Write-ScriptLog "current sync completed and verified"
    } else {
        $ErrorActionPreference = $prevEap
        throw "[Final] rclone finished with code $LASTEXITCODE"
    }
    $ErrorActionPreference = $prevEap
}

# ========== Main ==========
$src = $Root   # whole server folder: worlds, configs, scripts
if ($Mode -eq "loop") {
    Acquire-ScriptLock "backup"
    trap { Release-ScriptLock }
    Write-Host "[Backup] Background checkpoint loop started (every $IntervalMin min, keep last $Retention)." -ForegroundColor DarkCyan
    while ($true) {
        Start-Sleep -Seconds $IntervalSecs
        try { Create-Checkpoint } catch { Write-Host "[Backup] Checkpoint error: $_" -ForegroundColor Red }
    }
}
elseif ($Mode -eq "final") {
    Acquire-ScriptLock "sync"
    trap { Release-ScriptLock }
    Sync-Current
}
elseif ($Mode -eq "checkpoint") {
    Acquire-ScriptLock "backup"
    trap { Release-ScriptLock }
    Create-Checkpoint
}
