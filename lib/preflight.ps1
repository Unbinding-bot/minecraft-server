$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "sync-config.ps1")   # defines $Root
Set-Location $Root

$failures = 0
function Check([string]$Name, [bool]$Passed) {
    if ($Passed) { Write-Host "[PASS] $Name" -ForegroundColor Green }
    else { Write-Host "[FAIL] $Name" -ForegroundColor Red; $script:failures++ }
}

$serverPath = Join-Path $Root "server"
Check "Server folder: $serverPath" (Test-Path $serverPath -PathType Container)
Check "Server launcher: server/fabric-server-launch.jar" (Test-Path (Join-Path $serverPath "fabric-server-launch.jar") -PathType Leaf)
Check "World folder: server/world" (Test-Path (Join-Path $serverPath "world") -PathType Container)
$java = Get-Command java -ErrorAction SilentlyContinue
$java21 = $false
if ($java) {
    # java -version writes to stderr; under PS 5.1 with EAP=Stop that redirect
    # surfaces as a terminating NativeCommandError. Judge by output text only.
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try { $javaOutput = (& java -version 2>&1 | Out-String) } catch { $javaOutput = "" }
    finally { $ErrorActionPreference = $prevEap }
    $java21 = $javaOutput -match 'version "21'
}
Check "Java 21 available" $java21
# Playit / Cloudflare tunnels (optional - server runs without them)
$playitExe = Join-Path $Root "playit\playit.exe"
$playitToml = Join-Path $Root "playit\playit.toml"
if (Test-Path $playitExe) {
    Check "Playit tunnel: playit\playit.exe" $true
    Check "Playit config: playit\playit.toml" (Test-Path $playitToml)
} else {
    Write-Host "[WARN] playit\playit.exe not found - remote-access tunnel will not start" -ForegroundColor Yellow
}
$cfExe = Join-Path $Root "cloudflared\cloudflared.exe"
if (Test-Path $cfExe) {
    Check "Cloudflare tunnel: cloudflared\cloudflared.exe" $true
} else {
    Write-Host "[WARN] cloudflared\cloudflared.exe not found - live map tunnel will not start" -ForegroundColor Yellow
}
$rclone = Join-Path $Root "rclone\rclone.exe"
if (Test-Path $rclone) {
    $remoteName = ($SyncConfig["remote_base"] -split ":")[0]
    $remotes = & $rclone listremotes 2>$null
    Check "rclone remote $remoteName" (($LASTEXITCODE -eq 0) -and ($remotes -match "^${remoteName}:`$"))
}
else {
    Check "Portable rclone binary" $false
}

if ($failures -gt 0) { exit 1 }
Write-Host "Preflight passed." -ForegroundColor Green
