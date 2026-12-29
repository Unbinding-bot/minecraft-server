Set-Location $PSScriptRoot
. (Join-Path $PSScriptRoot "sync-config.ps1")
$src = Get-ServerPath

Write-Host "=================================================="
Write-Host "     MC-SERVER STATUS"
Write-Host "=================================================="
Write-Host "Server folder: $src"
$java = Get-CimInstance Win32_Process -Filter "Name='java.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -like "*fabric-server-launch.jar*" }
Write-Host ("Server: {0}" -f $(if ($java) { "RUNNING" } else { "STOPPED" }))
$locks = @((Join-Path $src "world\session.lock"), (Join-Path $PSScriptRoot "world\session.lock"))
Write-Host ("Session lock: {0}" -f $(if ($locks | Where-Object { Test-Path $_ }) { "PRESENT" } else { "CLEAN" }))
$world = Join-Path $src "world"
if (Test-Path $world) {
    $size = (Get-ChildItem $world -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
    Write-Host ("World size: {0:N2} GB" -f ($size / 1GB))
}
$drive = (Get-PSDrive -Name ([IO.Path]::GetPathRoot($PSScriptRoot).TrimEnd(":\")) -ErrorAction SilentlyContinue)
if ($drive) { Write-Host ("Available disk: {0:N2} GB" -f ($drive.Free / 1GB)) }
$log = Join-Path $PSScriptRoot "logs\mc-server.log"
if (Test-Path $log) { Write-Host "Last log event:"; Get-Content $log -Tail 5 }
