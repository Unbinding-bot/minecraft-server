Set-Location $PSScriptRoot
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "sync-config.ps1")

$failures = 0
function Check([string]$Name, [bool]$Passed) {
    if ($Passed) { Write-Host "[PASS] $Name" -ForegroundColor Green }
    else { Write-Host "[FAIL] $Name" -ForegroundColor Red; $script:failures++ }
}

$serverPath = Join-Path $PSScriptRoot "server"
Check "Server folder: $serverPath" (Test-Path $serverPath -PathType Container)
Check "Server launcher: server/fabric-server-launch.jar" (Test-Path (Join-Path $serverPath "fabric-server-launch.jar") -PathType Leaf)
Check "World folder: server/world" (Test-Path (Join-Path $serverPath "world") -PathType Container)
$java = Get-Command java -ErrorAction SilentlyContinue
$java21 = $false
if ($java) {
    $javaOutput = (& java -version 2>&1 | Out-String)
    $java21 = $javaOutput -match 'version "21'
}
Check "Java 21 available" $java21
$rclone = Join-Path $PSScriptRoot "rclone\rclone.exe"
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
