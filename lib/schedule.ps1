$ErrorActionPreference = "Stop"

# Absolute paths to the engine - they must exist regardless of where the task runs.
$backupEngine  = Join-Path $PSScriptRoot "backup.ps1"
$restoreEngine = Join-Path $PSScriptRoot "restore.ps1"

Write-Host "Choose automatic schedule:"
Write-Host " [1] Checkpoint every 30 minutes"
Write-Host " [2] Checkpoint every hour"
Write-Host " [3] Checkpoint every 6 hours"
Write-Host " [4] Restore current/ every 6 hours (disaster recovery)"
Write-Host " [5] Remove all MC schedules"
$choice = Read-Host "Choice"
$taskCheckpoint = "MinecraftServer-Checkpoint"
$taskRestore    = "MinecraftServer-Restore"

if ($choice -eq "5") {
    Unregister-ScheduledTask -TaskName $taskCheckpoint -Confirm:$false -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $taskRestore    -Confirm:$false -ErrorAction SilentlyContinue
    Write-Host "Schedules removed."
    exit 0
}

if ($choice -eq "4") {
    # Non-interactive: -Backup current -Action restore. Refuses to run if the
    # server is up, so it only recovers a stopped/corrupted world.
    $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Hours 6) -RepetitionDuration ([TimeSpan]::MaxValue)
    $action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$restoreEngine`" -Backup current -Action restore"
    Register-ScheduledTask -TaskName $taskRestore -Action $action -Trigger $trigger -Force | Out-Null
    Write-Host "Scheduled restore installed."
    exit 0
}

if ($choice -inotmatch '^[123]$') { Write-Host "Invalid choice."; exit 1 }

$trigger = switch ($choice) {
    "1" { New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 30) -RepetitionDuration ([TimeSpan]::MaxValue) }
    "2" { New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Hours 1) -RepetitionDuration ([TimeSpan]::MaxValue) }
    "3" { New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Hours 6) -RepetitionDuration ([TimeSpan]::MaxValue) }
}
$action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$backupEngine`" -Mode checkpoint"
Register-ScheduledTask -TaskName $taskCheckpoint -Action $action -Trigger $trigger -Force | Out-Null
Write-Host "Scheduled checkpoint installed."
