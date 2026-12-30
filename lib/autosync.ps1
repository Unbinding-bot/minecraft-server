$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "sync-config.ps1")   # defines $Root
Set-Location $Root

$RcloneDir   = Join-Path $Root "rclone"
$RcloneExe   = Join-Path $RcloneDir "rclone.exe"
$RemoteBase  = $SyncConfig["remote_base"]
$CurrentPath = "$RemoteBase/current"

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
    $remoteName = ($RemoteBase -split ':')[0]
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"  # native stderr redirect must not become terminating in PS 5.1
    & $RcloneExe listremotes 2>$null | Out-Null
    $remoteExit = $LASTEXITCODE
    $remotes = & $RcloneExe listremotes 2>$null
    $ErrorActionPreference = $prevEap
    if ($remoteExit -ne 0 -or -not ($remotes -match "^${remoteName}:")) {
        Write-Host "rclone remote '$remoteName' not found. Run: .\rclone\rclone.exe config" -ForegroundColor Red
        exit 1
    }
}

function Get-NewestModTime([string]$Path, [bool]$IsRemote) {
    if ($IsRemote) {
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = "Continue"  # native stderr redirect must not become terminating in PS 5.1
        $jsonText = & $RcloneExe lsjson $Path --files-only -R --max-depth 5 2>$null
        $exitCode = $LASTEXITCODE
        $ErrorActionPreference = $prevEap
        if ($exitCode -ne 0) {
            # Missing remote folder is normal on first-ever sync — treat as empty.
            if ($jsonText) { throw "Failed to read remote file timestamps from $Path (rclone exit code $exitCode)." }
            return $null
        }
        $json = $jsonText | ConvertFrom-Json -ErrorAction Stop
        if (-not $json) { return $null }
        $times = $json | ForEach-Object { [datetime]::Parse($_.ModTime).ToUniversalTime() } | Sort-Object -Descending
        return $times | Select-Object -First 1
    }
    else {
        $files = Get-ChildItem $Path -Recurse -File -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -notmatch '\\(rclone|runtime|playit|cloudflared|logs|cache|libraries|\.fabric|crash-reports)\\' }
        if (-not $files) { return $null }
        # UTC: remote side is UTC; mixing local-time ticks with UTC ticks
        # skews the comparison by the timezone offset.
        return ($files | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1).LastWriteTimeUtc
    }
}

# ========== Main ==========
$src = $Root   # whole server folder: worlds, configs, scripts
Acquire-ScriptLock "autosync"
trap { Release-ScriptLock }
Ensure-Rclone
Test-RcloneConfig

Write-Host "==================================================" -ForegroundColor Cyan
Write-Host "     MC-SERVER AUTO-SYNC" -ForegroundColor Cyan
Write-Host "=================================================="
Write-Host "Comparing local vs current/ on Drive..." -ForegroundColor DarkGray

$localTime  = Get-NewestModTime $src $false
$remoteTime = Get-NewestModTime $CurrentPath $true

if (-not $localTime -and -not $remoteTime) {
    Write-Host "Neither side has data. Nothing to do." -ForegroundColor Yellow
    exit 0
}

Write-Host ""
if ($localTime)  { Write-Host ("Local newest file : {0}" -f $localTime.ToString("yyyy-MM-dd HH:mm:ss")) }
else             { Write-Host "Local newest file : (none)" }
if ($remoteTime) { Write-Host ("Remote newest file: {0}" -f $remoteTime.ToString("yyyy-MM-dd HH:mm:ss")) }
else             { Write-Host "Remote newest file: (none)" }
Write-Host ""

$threshold = [TimeSpan]::FromMinutes(2)   # ignore tiny differences

if ($remoteTime -and (-not $localTime -or ($remoteTime -gt $localTime.Add($threshold)))) {
    Write-Host "→ Remote is newer. Will PULL (download differences)." -ForegroundColor Green
    $action = "pull"
}
elseif ($localTime -and (-not $remoteTime -or ($localTime -gt $remoteTime.Add($threshold)))) {
    Write-Host "→ Local is newer. Will PUSH (upload differences)." -ForegroundColor Green
    $action = "push"
}
else {
    Write-Host "→ Both sides look roughly the same. Nothing to do." -ForegroundColor DarkGray
    exit 0
}

if ($action -eq "pull") {
    Write-Host "Previewing non-destructive download; destination-only files will be kept..." -ForegroundColor Cyan
    & $RcloneExe copy $CurrentPath $src @Excludes --dry-run -P --stats-one-line
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

    $javaRunning = Get-CimInstance Win32_Process -Filter "Name='java.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like '*fabric-server-launch.jar*' -or $_.CommandLine -like '*server-intermediary.jar*' }
    if ($javaRunning) {
        Write-Host "Server is running – it is safer to stop it before pulling." -ForegroundColor Yellow
        $a = Read-Host "[1] Stop server & continue  [2] Cancel"
        $killBat = Join-Path $Root "windows\kill_server.bat"
        if ($a -eq "1" -and (Test-Path $killBat)) { & $killBat; Start-Sleep 2 }
        else { Write-Host "Cancelled."; exit 0 }
    }
    $confirm = Read-Host "Apply this download? [y/N]"
    if ($confirm -notmatch '^[Yy]$') { Write-Host "Cancelled."; exit 0 }
    Write-Host "Downloading missing or changed files from current/ ..." -ForegroundColor Cyan
    & $RcloneExe copy $CurrentPath $src @Excludes --create-empty-src-dirs -P --stats-one-line
}
else {
    Write-Host "Previewing non-destructive upload; Drive-only files will be kept..." -ForegroundColor Cyan
    & $RcloneExe copy $src $CurrentPath @Excludes --dry-run -P --stats-one-line
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    $confirm = Read-Host "Apply this upload? [y/N]"
    if ($confirm -notmatch '^[Yy]$') { Write-Host "Cancelled."; exit 0 }
    Write-Host "Uploading missing or changed files to current/ ..." -ForegroundColor Cyan
    & $RcloneExe copy $src $CurrentPath @Excludes --create-empty-src-dirs -P --stats-one-line
}

if ($LASTEXITCODE -eq 0) {
    Write-Host "Auto-sync finished successfully." -ForegroundColor Green
} else {
    Write-Host "Finished with code $LASTEXITCODE" -ForegroundColor Red
    exit $LASTEXITCODE
}
