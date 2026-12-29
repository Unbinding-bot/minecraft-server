Set-Location $PSScriptRoot
$ErrorActionPreference = "Stop"

$RcloneDir   = Join-Path $PSScriptRoot "rclone"
$RcloneExe   = Join-Path $RcloneDir "rclone.exe"
$RemoteBase  = "gdrive:mc-server"
$CurrentPath = "$RemoteBase/current"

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

function Get-NewestModTime([string]$Path, [bool]$IsRemote) {
    if ($IsRemote) {
        # Get the most recent ModTime from remote
        $json = & $RcloneExe lsjson $Path --files-only -R --max-depth 5 2>$null | ConvertFrom-Json -ErrorAction SilentlyContinue
        if (-not $json) { return $null }
        $times = $json | ForEach-Object { [datetime]$_.ModTime } | Sort-Object -Descending
        return $times | Select-Object -First 1
    }
    else {
        $files = Get-ChildItem $Path -Recurse -File -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -notmatch '\\(logs|cache|libraries|\.fabric|crash-reports)\\' }
        if (-not $files) { return $null }
        return ($files | Sort-Object LastWriteTime -Descending | Select-Object -First 1).LastWriteTime
    }
}

# ========== Main ==========
Ensure-Rclone
Test-RcloneConfig

$src = Get-ServerPath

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

Write-Host "Continuing in 5 seconds... (Ctrl+C to cancel)" -ForegroundColor DarkYellow
Start-Sleep -Seconds 5

if ($action -eq "pull") {
    $javaRunning = Get-CimInstance Win32_Process -Filter "Name='java.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like '*fabric-server-launch.jar*' -or $_.CommandLine -like '*server-intermediary.jar*' }
    if ($javaRunning) {
        Write-Host "Server is running – it is safer to stop it before pulling." -ForegroundColor Yellow
        $a = Read-Host "[1] Stop server & continue  [2] Cancel"
        if ($a -eq "1" -and (Test-Path ".\kill_server.bat")) { & .\kill_server.bat; Start-Sleep 2 }
        else { Write-Host "Cancelled."; exit 0 }
    }
    Write-Host "Pulling differences from current/ ..." -ForegroundColor Cyan
    & $RcloneExe sync $CurrentPath $src @Excludes --create-empty-src-dirs -P --stats-one-line
}
else {
    Write-Host "Pushing differences to current/ ..." -ForegroundColor Cyan
    & $RcloneExe sync $src $CurrentPath @Excludes --create-empty-src-dirs -P --stats-one-line
}

if ($LASTEXITCODE -eq 0) {
    Write-Host "Auto-sync finished successfully." -ForegroundColor Green
} else {
    Write-Host "Finished with code $LASTEXITCODE" -ForegroundColor Red
}
