# New-desktop bootstrap (Windows). No git needed.
#
#   PowerShell (run by hand, not pasted blindly):
#     iwr <raw-url>/setup-windows.ps1 -OutFile setup-windows.ps1
#     powershell -NoProfile -ExecutionPolicy Bypass -File setup-windows.ps1 [-Target C:\mc-server]
#
# Steps: download this repo as a zip, install a portable rclone, make sure
# the 'gdrive' remote is configured, then restore everything from Drive.
param([string]$Target = (Join-Path $PWD "mc-server"))

$ErrorActionPreference = "Stop"
$RepoZipUrl = "https://github.com/Unbinding-bot/minecraft-server/archive/refs/heads/main.zip"

Write-Host "[Setup] Target folder: $Target"
if ((Test-Path $Target) -and (Get-ChildItem $Target -Force)) {
    throw "Target already exists and is not empty: $Target"
}

# ---- 1. Repo scripts (zip download, no git required) ----
Write-Host "[Setup] Downloading scripts from GitHub..."
$tmpZip = Join-Path $env:TEMP "mc-setup.zip"
$tmpExt = Join-Path $env:TEMP "mc-setup-ext"
Remove-Item $tmpZip, $tmpExt -Recurse -Force -ErrorAction SilentlyContinue
Invoke-WebRequest -Uri $RepoZipUrl -OutFile $tmpZip -UseBasicParsing
Expand-Archive -Path $tmpZip -DestinationPath $tmpExt -Force
New-Item -ItemType Directory -Path $Target -Force | Out-Null
Move-Item (Join-Path $tmpExt "minecraft-server-main\*") $Target
Remove-Item $tmpZip, $tmpExt -Recurse -Force

# ---- 2. Portable rclone ----
$RcloneExe = Join-Path $Target "rclone\rclone.exe"
if (-not (Test-Path $RcloneExe)) {
    Write-Host "[Setup] Downloading rclone..."
    New-Item -ItemType Directory -Path (Join-Path $Target "rclone") -Force | Out-Null
    $zip = Join-Path $env:TEMP "rclone-setup.zip"
    Invoke-WebRequest -Uri "https://downloads.rclone.org/rclone-current-windows-amd64.zip" -OutFile $zip -UseBasicParsing
    Expand-Archive -Path $zip -DestinationPath $tmpExt -Force
    $inner = Get-ChildItem $tmpExt -Directory | Select-Object -First 1
    Copy-Item (Join-Path $inner.FullName "rclone.exe") $RcloneExe -Force
    Remove-Item $zip, $tmpExt -Recurse -Force
}

# ---- 3. Remote config ----
$prevEap = $ErrorActionPreference
$ErrorActionPreference = "Continue"   # native stderr must not terminate under PS 5.1
$remotes = & $RcloneExe listremotes 2>$null
$ErrorActionPreference = $prevEap
if (-not ($remotes -match "^gdrive:")) {
    Write-Host ""
    Write-Host "[Setup] No 'gdrive' remote found. rclone config will open now."
    Write-Host "        Create a Google Drive remote named exactly: gdrive"
    Write-Host ""
    & $RcloneExe config
    $remotes = & $RcloneExe listremotes 2>$null
    if (-not ($remotes -match "^gdrive:")) {
        throw "Still no 'gdrive' remote. Fix it later with: $RcloneExe config"
    }
}

# ---- 4. Restore from Drive (pull before push!) ----
Write-Host ""
Write-Host "[Setup] Restoring everything from gdrive:mc-server/current ..."
& (Join-Path $Target "lib\restore.ps1") -Backup current -Action restore
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

Write-Host ""
Write-Host "[Setup] Done. Start the server with: $Target\windows\start.bat"
