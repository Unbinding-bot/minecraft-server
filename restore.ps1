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
}

function Test-RcloneConfig {
    & $RcloneExe listremotes 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0 -or ((& $RcloneExe listremotes) -notmatch "^gdrive:")) {
        Write-Host "rclone remote 'gdrive' not found. Run: .\rclone\rclone.exe config" -ForegroundColor Red
        exit 1
    }
}

function Get-ServerPath {
    if (Test-Path ".\server") { return ".\server" }
    return "."
}

function Show-Diffs([string]$RemotePath, [string]$Label) {
    $src = Get-ServerPath
    Write-Host ""
    Write-Host "Comparing local ↔ $Label  (this may take a moment)..." -ForegroundColor Cyan
    Write-Host "------------------------------------------------------------"

    # Use rclone check with combined output
    $tmp = Join-Path $env:TEMP "rclone_check_$([guid]::NewGuid().ToString('N')).txt"
    & $RcloneExe check $src $RemotePath @Excludes --combined $tmp --one-way 2>$null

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
        if ($line -match '^\+ (.+)$') { $onlyRemote += $Matches[1] }
        elseif ($line -match '^\- (.+)$') { $onlyLocal  += $Matches[1] }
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
        Write-Host "`nOnly local (will stay unless you delete them):" -ForegroundColor DarkYellow
        $onlyLocal | Select-Object -First 20 | ForEach-Object { Write-Host "  - $_" }
        if ($onlyLocal.Count -gt 20) { Write-Host "  ... and $($onlyLocal.Count - 20) more" }
    }

    Write-Host ""
    Write-Host ("Summary: {0} differ, {1} only remote, {2} only local" -f $differ.Count, $onlyRemote.Count, $onlyLocal.Count) -ForegroundColor White
}

# ========== Main ==========
Ensure-Rclone
Test-RcloneConfig

Clear-Host
Write-Host "==================================================" -ForegroundColor Cyan
Write-Host "     MC-SERVER RESTORE" -ForegroundColor Cyan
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
$cps = & $RcloneExe lsf $CheckDir --dirs-only 2>$null | Sort-Object -Descending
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

Write-Host ""
foreach ($b in $backups) {
    Write-Host (" [{0}] {1}" -f $b.Index, $b.Label)
}
Write-Host " [Q] Quit"
Write-Host ""

$sel = Read-Host "Select a backup"
if ($sel -eq "Q" -or $sel -eq "q") { exit 0 }

$chosen = $backups | Where-Object { $_.Index -eq [int]$sel }
if (-not $chosen) {
    Write-Host "Invalid selection." -ForegroundColor Red
    exit 1
}

Write-Host ""
Write-Host "Selected: $($chosen.Label)" -ForegroundColor Green
Write-Host "What do you want to do?"
Write-Host " [1] Show detailed file differences + timestamps"
Write-Host " [2] Restore it (only downloads what is different)"
Write-Host " [3] Back / Cancel"
$action = Read-Host "Choice"

if ($action -eq "1") {
    Show-Diffs -RemotePath $chosen.Path -Label $chosen.Label
    Write-Host ""
    Read-Host "Press Enter to return..."
    # simple re-run
    & $PSCommandPath
}
elseif ($action -eq "2") {
    Write-Host ""
    Write-Host "About to RESTORE from '$($chosen.Label)'" -ForegroundColor Yellow
    Write-Host "Only different/missing files will be downloaded." -ForegroundColor Yellow
    Write-Host "Continuing in 5 seconds... (Ctrl+C to cancel)" -ForegroundColor DarkYellow
    Start-Sleep -Seconds 5

    $javaRunning = Get-CimInstance Win32_Process -Filter "Name='java.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like '*fabric-server-launch.jar*' -or $_.CommandLine -like '*server-intermediary.jar*' }
    if ($javaRunning) {
        Write-Host "Server is running! Stop it first?" -ForegroundColor Red
        $a = Read-Host "[1] Yes, stop it  [2] Cancel restore"
        if ($a -eq "1" -and (Test-Path ".\kill_server.bat")) {
            & .\kill_server.bat
            Start-Sleep 2
        } else {
            Write-Host "Cancelled." -ForegroundColor Yellow
            exit 0
        }
    }

    $src = Get-ServerPath
    Write-Host "Restoring..." -ForegroundColor Cyan
    & $RcloneExe sync $chosen.Path $src @Excludes --create-empty-src-dirs -P --stats-one-line
    if ($LASTEXITCODE -eq 0) {
        Write-Host "SUCCESS! Restored from $($chosen.Label)" -ForegroundColor Green
    } else {
        Write-Host "Finished with code $LASTEXITCODE" -ForegroundColor Red
    }
}
else {
    Write-Host "Cancelled." -ForegroundColor Yellow
}
