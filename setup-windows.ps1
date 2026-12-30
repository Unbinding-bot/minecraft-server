# New-desktop bootstrap (Windows). No git needed.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File setup-windows.ps1 `
#       [-Target C:\mc-server] [-Zip path\to\minecraft-server-main.zip]
#
# The repo is PRIVATE: the zip URL below only works with a token or when
# the repo goes public. Without one, download the zip in your browser
# (GitHub -> Code -> Download ZIP) and run this script with -Zip.
# Steps: unpack the repo zip, install a portable rclone, make sure the
# 'gdrive' remote is configured, then restore everything from Drive.
param(
    [string]$Target = (Join-Path $PWD "mc-server"),
    [string]$Zip
)

$ErrorActionPreference = "Stop"
$RepoZipUrl = "https://github.com/Unbinding-bot/minecraft-server/archive/refs/heads/main.zip"

# Old Windows PowerShell 5.1 negotiates TLS 1.0, which GitHub and rclone.org
# reject ("the underlying connection was closed"). Force TLS 1.2 before any
# web request, and prefer curl.exe (bundled with Windows 10+) when present.
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch {}

function Get-RemoteFile([string]$Uri, [string]$OutFile) {
    $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
    if ($curl) {
        if ($env:GITHUB_TOKEN) {
            & $curl.Source -fsSL -H "Authorization: token $($env:GITHUB_TOKEN)" $Uri -o $OutFile
        } else {
            & $curl.Source -fsSL $Uri -o $OutFile
        }
        if ($LASTEXITCODE -ne 0) { throw "curl.exe failed ($LASTEXITCODE) for $Uri" }
    }
    else {
        $headers = @{}
        if ($env:GITHUB_TOKEN) { $headers = @{ Authorization = "token $env:GITHUB_TOKEN" } }
        Invoke-WebRequest -Uri $Uri -OutFile $OutFile -UseBasicParsing -Headers $headers
    }
}

Write-Host "[Setup] Target folder: $Target"
if ((Test-Path $Target) -and (Get-ChildItem $Target -Force)) {
    throw "Target already exists and is not empty: $Target"
}

# ---- 1. Repo scripts (zip: from -Zip, or downloaded if reachable) ----
$tmpZip = Join-Path $env:TEMP "mc-setup.zip"
$tmpExt = Join-Path $env:TEMP "mc-setup-ext"
Remove-Item $tmpZip, $tmpExt -Recurse -Force -ErrorAction SilentlyContinue
if ($Zip) {
    if (-not (Test-Path $Zip)) { throw "Zip not found: $Zip" }
    Write-Host "[Setup] Using provided zip: $Zip"
    Copy-Item $Zip $tmpZip -Force
}
else {
    Write-Host "[Setup] Downloading scripts from GitHub..."
    try {
        Get-RemoteFile $RepoZipUrl $tmpZip
    }
    catch {
        Write-Warning "Download failed: $($_.Exception.Message)"
        throw "The repo is private, so anonymous downloads fail. Download the zip in your browser (GitHub -> Code -> Download ZIP) and re-run with -Zip <path to zip>."
    }
}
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
    Get-RemoteFile "https://downloads.rclone.org/rclone-current-windows-amd64.zip" $zip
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
