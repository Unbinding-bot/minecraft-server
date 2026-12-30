param(
    # Backup to use: menu index, 'current', or a checkpoint name (e.g. 2026-01-01_12-00).
    [string]$Backup,
    # Action: 'diffs' | 'restore' | 'cancel'. Omit for interactive menus.
    [string]$Action
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "sync-config.ps1")   # defines $Root
Set-Location $Root

$RcloneDir   = Join-Path $Root "rclone"
$RcloneExe   = Join-Path $RcloneDir "rclone.exe"
$RemoteBase  = $SyncConfig["remote_base"]
$CurrentPath = "$RemoteBase/current"
$CheckDir    = "$RemoteBase/checkpoints"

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
}

function Test-RcloneConfig {
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"  # native stderr redirect must not become terminating in PS 5.1
    $remotes = & $RcloneExe listremotes 2>$null
    $remoteExit = $LASTEXITCODE
    $ErrorActionPreference = $prevEap
    $remoteName = ($RemoteBase -split ':')[0]
    if ($remoteExit -ne 0 -or -not ($remotes -match "^${remoteName}:")) {
        Write-Host "rclone remote '$remoteName' not found. Run: .\rclone\rclone.exe config" -ForegroundColor Red
        exit 1
    }
}

function Show-Diffs([string]$RemotePath, [string]$Label) {
    $src = $Root
    Write-Host ""
    Write-Host "Comparing local ↔ $Label  (this may take a moment)..." -ForegroundColor Cyan
    Write-Host "------------------------------------------------------------"

    # Use rclone check with combined output.
    # Exit codes: 0 = identical, 1 = differences found, >=2 = real error.
    $tmp = Join-Path $env:TEMP "rclone_check_$([guid]::NewGuid().ToString('N')).txt"
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    & $RcloneExe check $src $RemotePath @Excludes --combined $tmp 2>$null
    $checkExit = $LASTEXITCODE
    $ErrorActionPreference = $prevEap  # (guard already set before the call)
    if ($checkExit -ge 2) {
        Remove-Item $tmp -Force -ErrorAction SilentlyContinue
        Write-Host "Could not compare local files with this backup." -ForegroundColor Red
        return
    }

    if ($checkExit -eq 0) {
        Write-Host "No differences found - local matches this backup." -ForegroundColor Green
        Remove-Item $tmp -Force -ErrorAction SilentlyContinue
        return
    }

    if (-not (Test-Path $tmp)) {
        Write-Host "Could not generate diff list." -ForegroundColor Red
        return
    }

    $lines = Get-Content $tmp
    Remove-Item $tmp -Force -ErrorAction SilentlyContinue

    $onlyRemote = @()
    $onlyLocal  = @()
    $differ     = @()

    foreach ($line in $lines) {
        if ($line -match '^\+ (.+)$') { $onlyLocal  += $Matches[1] }
        elseif ($line -match '^\- (.+)$') { $onlyRemote += $Matches[1] }
        elseif ($line -match '^\* (.+)$') { $differ     += $Matches[1] }
    }

    if ($onlyRemote.Count -eq 0 -and $onlyLocal.Count -eq 0 -and $differ.Count -eq 0) {
        Write-Host "No differences found – local matches this backup." -ForegroundColor Green
        return
    }

    if ($differ.Count -gt 0) {
        Write-Host "`nFiles that DIFFER (content or size):" -ForegroundColor Yellow
        foreach ($f in $differ | Select-Object -First 40) {
            # Try to show timestamps
            $localFile = Join-Path $src $f
            $localTime = if (Test-Path $localFile) { (Get-Item $localFile).LastWriteTime.ToString("yyyy-MM-dd HH:mm") } else { "missing" }
            Write-Host ("  * {0,-60}  local: {1}" -f $f, $localTime)
        }
        if ($differ.Count -gt 40) { Write-Host "  ... and $($differ.Count - 40) more" }
    }

    if ($onlyRemote.Count -gt 0) {
        Write-Host "`nOnly on Drive (will be downloaded on restore):" -ForegroundColor Cyan
        $onlyRemote | Select-Object -First 30 | ForEach-Object { Write-Host "  + $_" }
        if ($onlyRemote.Count -gt 30) { Write-Host "  ... and $($onlyRemote.Count - 30) more" }
    }

    if ($onlyLocal.Count -gt 0) {
        Write-Host "`nOnly local (will remain after restore):" -ForegroundColor DarkYellow
        $onlyLocal | Select-Object -First 20 | ForEach-Object { Write-Host "  - $_" }
        if ($onlyLocal.Count -gt 20) { Write-Host "  ... and $($onlyLocal.Count - 20) more" }
    }

    Write-Host ""
    Write-Host ("Summary: {0} differ, {1} only remote, {2} only local" -f $differ.Count, $onlyRemote.Count, $onlyLocal.Count) -ForegroundColor White
}

# ========== Main ==========
$src = $Root
Acquire-ScriptLock "restore"
trap { Release-ScriptLock }
Ensure-Rclone
Test-RcloneConfig

Clear-Host
Write-Host "==================================================" -ForegroundColor Cyan
Write-Host "     $($SyncConfig['restore.title'])" -ForegroundColor Cyan
Write-Host "=================================================="
Write-Host "Fetching available backups..." -ForegroundColor DarkGray

$backups = @()

# current
$currentExists = $false
try {
    $null = & $RcloneExe lsf $CurrentPath --max-depth 1 2>$null
    if ($LASTEXITCODE -eq 0) { $currentExists = $true }
} catch {}
if ($currentExists) {
    $backups += [pscustomobject]@{ Index = 1; Label = "current"; Path = $CurrentPath; Kind = "current" }
}

# checkpoints
$prevEap = $ErrorActionPreference
$ErrorActionPreference = "Continue"  # PS 5.1: native stderr must not terminate
$cps = @(& $RcloneExe lsf $CheckDir --dirs-only 2>$null) | Sort-Object -Descending
$ErrorActionPreference = $prevEap
$idx = 2
foreach ($c in $cps) {
    $name = $c.TrimEnd("/")
    $backups += [pscustomobject]@{ Index = $idx; Label = "checkpoint $name"; Path = "$CheckDir/$name"; Kind = "checkpoint" }
    $idx++
}

if ($backups.Count -eq 0) {
    Write-Host "No backups found on Drive." -ForegroundColor Red
    exit 1
}

# Backup selection: -Backup when given, otherwise interactive.
# -Backup = menu index, 'current', or a checkpoint name (e.g. 2026-01-01_12-00).
function Resolve-Selection([string]$Spec, $Backups) {
    foreach ($b in $Backups) {
        if ("$($b.Index)" -eq $Spec -or $b.Label -eq $Spec -or $b.Label -eq "checkpoint $Spec") {
            return $b
        }
    }
    return $null
}

Write-Host ""
foreach ($b in $backups) {
    Write-Host (" [{0}] {1}" -f $b.Index, $b.Label)
}

$chosen = $null
if ($Backup) {
    $chosen = Resolve-Selection $Backup $backups
    if (-not $chosen) {
        Write-Host "Backup '$Backup' not found among available backups." -ForegroundColor Red
        exit 1
    }
    Write-Host "Selected (from argument): $Backup"
} else {
    Write-Host " [Q] $($SyncConfig['restore.choice.quit'])"
    Write-Host ""
    $sel = Read-Host $SyncConfig["restore.prompt.backup"]
    if ($sel -eq "Q" -or $sel -eq "q") { exit 0 }
    $chosen = Resolve-Selection $sel $backups
    if (-not $chosen) {
        Write-Host "Invalid selection." -ForegroundColor Red
        exit 1
    }
}

Write-Host ""
Write-Host "Selected: $($chosen.Label)" -ForegroundColor Green
# Action: -Action when given, otherwise interactive.
# -Action = diffs | restore | cancel
if ($Action) {
    switch ($Action.ToLower()) {
        'diffs'   { $action = '1' }
        'diff'    { $action = '1' }
        'restore' { $action = '2' }
        'cancel'  { $action = '3' }
        default {
            Write-Host "Invalid action '$Action'. Use: diffs | restore | cancel" -ForegroundColor Red
            exit 1
        }
    }
} else {
    Write-Host "What do you want to do?"
    Write-Host " [1] $($SyncConfig['restore.choice.diffs'])"
    Write-Host " [2] $($SyncConfig['restore.choice.restore'])"
    Write-Host " [3] $($SyncConfig['restore.choice.cancel'])"
    $action = Read-Host $SyncConfig["restore.prompt.action"]
}

if ($action -eq "1") {
    Show-Diffs -RemotePath $chosen.Path -Label $chosen.Label
    Write-Host ""
    Read-Host "Press Enter to return..."
    # Re-run the menu in a fresh run. Our lock must go first or the re-run
    # rejects itself as "another restore operation already running".
    Release-ScriptLock
    & $PSCommandPath
}
elseif ($action -eq "2") {
    Write-Host ""
    Write-Host "About to RESTORE from '$($chosen.Label)'" -ForegroundColor Yellow
    Write-Host "Only different/missing files will be downloaded." -ForegroundColor Yellow
    if (-not $Backup) {
        Write-Host "Continuing in 5 seconds... (Ctrl+C to cancel)" -ForegroundColor DarkYellow
        Start-Sleep -Seconds 5
    }

    $javaRunning = Get-CimInstance Win32_Process -Filter "Name='java.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like '*fabric-server-launch.jar*' -or $_.CommandLine -like '*server-intermediary.jar*' }
    if ($javaRunning) {
        if ($Backup) {
            Write-Host "Server is running - refusing to restore from a scheduled/non-interactive run. Stop the server first." -ForegroundColor Red
            exit 1
        }
        Write-Host "Server is running! Stop it first?" -ForegroundColor Red
        $a = Read-Host "[1] Yes, stop it  [2] Cancel restore"
        $killBat = Join-Path $Root "windows\kill_server.bat"
        if ($a -eq "1" -and (Test-Path $killBat)) {
            & $killBat
            Start-Sleep 2
        } else {
            Write-Host "Cancelled." -ForegroundColor Yellow
            exit 0
        }
    }

    $src = $Root
    Write-Host "Restoring..." -ForegroundColor Cyan
    & $RcloneExe copy $chosen.Path $src @Excludes --create-empty-src-dirs -P --stats-one-line
    if ($LASTEXITCODE -eq 0) {
        Write-Host "SUCCESS! Restored from $($chosen.Label)" -ForegroundColor Green
    } else {
        Write-Host "Finished with code $LASTEXITCODE" -ForegroundColor Red
        exit $LASTEXITCODE
    }
}
else {
    Write-Host "Cancelled." -ForegroundColor Yellow
}
