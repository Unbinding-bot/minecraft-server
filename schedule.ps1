Set-Location $PSScriptRoot
$ErrorActionPreference = "Stop"

Write-Host "Choose automatic checkpoint schedule:"
Write-Host " [1] Every 30 minutes"
Write-Host " [2] Every hour"
Write-Host " [3] Every 6 hours"
Write-Host " [4] Remove schedule"
$choice = Read-Host "Choice"
$taskName = "MinecraftServer-Checkpoint"

if ($choice -eq "4") {
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
    Write-Host "Schedule removed."
    exit 0
}

$trigger = switch ($choice) {
    "1" { New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 30) -RepetitionDuration ([TimeSpan]::MaxValue) }
    "2" { New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Hours 1) -RepetitionDuration ([TimeSpan]::MaxValue) }
    "3" { New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Hours 6) -RepetitionDuration ([TimeSpan]::MaxValue) }
    default { Write-Host "Invalid choice."; exit 1 }
}
$action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$PSScriptRoot\backup.ps1`" -Mode checkpoint"
Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Force | Out-Null
Write-Host "Scheduled checkpoint installed."
