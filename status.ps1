Set-Location $PSScriptRoot
. (Join-Path $PSScriptRoot "sync-config.ps1")
$src = Get-ServerPath

Write-Host "=================================================="
Write-Host "     MC-SERVER STATUS"
Write-Host "=================================================="
Write-Host "Server folder: $src"
$serverJar = Join-Path $src "fabric-server-launch.jar"
$intermediaryJar = Join-Path $src "server-intermediary.jar"
$java = Get-CimInstance Win32_Process -Filter "Name='java.exe' OR Name='javaw.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -and ($_.CommandLine -like "*$serverJar*" -or $_.CommandLine -like "*$intermediaryJar*") }
Write-Host ("Server: {0}" -f $(if ($java) { "RUNNING" } else { "STOPPED" }))
$lock = Join-Path $src "world\session.lock"
Write-Host ("Session lock: {0}" -f $(if (Test-Path $lock) { "PRESENT" } else { "CLEAN" }))
$world = Join-Path $src "world"
if (Test-Path $world) {
    $size = (Get-ChildItem $world -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
    $sizeGb = if ($size) { $size / 1GB } else { 0 }
    Write-Host ("World size: {0:N2} GB" -f $sizeGb)
}
$drive = (Get-PSDrive -Name ([IO.Path]::GetPathRoot($PSScriptRoot).TrimEnd(":\")) -ErrorAction SilentlyContinue)
if ($drive) { Write-Host ("Available disk: {0:N2} GB" -f ($drive.Free / 1GB)) }
$log = Join-Path $PSScriptRoot "logs\mc-server.log"
if (Test-Path $log) { Write-Host "Last log event:"; Get-Content $log -Tail 5 }
