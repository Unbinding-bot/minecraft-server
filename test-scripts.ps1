param(
    [switch]$SkipInteractive
)

$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot

$logDir = Join-Path $PSScriptRoot "logs"
New-Item -ItemType Directory -Path $logDir -Force | Out-Null
$reportPath = Join-Path $logDir "windows-test-results.txt"
$startedAt = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
"[$startedAt] Windows test suite started" | Set-Content -LiteralPath $reportPath -Encoding UTF8

$transcriptPath = Join-Path $logDir "windows-test-transcript.txt"
$transcriptStarted = $false
try {
    Start-Transcript -LiteralPath $transcriptPath -Append | Out-Null
    $transcriptStarted = $true
}
catch {
    "[$startedAt] Transcript unavailable: $($_.Exception.Message)" | Add-Content -LiteralPath $reportPath -Encoding UTF8
}

Write-Host "Test report: $reportPath"
if ($transcriptStarted) {
    Write-Host "Test transcript: $transcriptPath"
}

$passCount = 0
$failCount = 0

function Test-Step([string]$Name, [scriptblock]$Test) {
    try {
        & $Test
        Write-Host "[PASS] $Name" -ForegroundColor Green
        "[{0}] [PASS] {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Name |
            Add-Content -LiteralPath $reportPath -Encoding UTF8
        $script:passCount++
    }
    catch {
        Write-Host "[FAIL] $Name" -ForegroundColor Red
        Write-Host "       $($_.Exception.Message)" -ForegroundColor DarkRed
        "[{0}] [FAIL] {1}: {2}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Name, $_.Exception.Message |
            Add-Content -LiteralPath $reportPath -Encoding UTF8
        $script:failCount++
    }
}

$powershellFiles = @(
    "sync-config.ps1","backup.ps1","autosync.ps1","sync.ps1","restore.ps1",
    "preflight.ps1","status.ps1","schedule.ps1","test-scripts.ps1"
)
$batchFiles = @(
    "autosync.bat","sync.bat","restore.bat","kill_server.bat","start.bat",
    "preflight.bat","status.bat","schedule.bat"
)

Test-Step "PowerShell scripts parse" {
    foreach ($file in $powershellFiles) {
        if (-not (Test-Path (Join-Path $PSScriptRoot $file))) {
            throw "Missing script: $file"
        }
        $tokens = $null
        $errors = $null
        [System.Management.Automation.Language.Parser]::ParseFile(
            (Join-Path $PSScriptRoot $file),
            [ref]$tokens,
            [ref]$errors
        ) | Out-Null
        if ($errors.Count -gt 0) {
            throw "$file has parse errors: $($errors[0].Message)"
        }
    }
}

Test-Step "Shared config parses and validates" {
    . (Join-Path $PSScriptRoot "sync-config.ps1")
    if ($SyncConfig["remote_base"] -ne "gdrive:mc-server") {
        throw "Unexpected remote_base"
    }
    $excludeCount = @($Excludes | Where-Object { $_ -eq "--exclude" }).Count
    if ($excludeCount -ne 16) {
        throw "Expected 16 exclude rules, found $excludeCount"
    }
    if ((Get-ConfigInt "backup.interval_minutes" 10) -ne 10) {
        throw "Unexpected backup.interval_minutes"
    }
    if ((Get-ConfigInt "backup.retention_count" 3) -ne 3) {
        throw "Unexpected backup.retention_count"
    }
    if ((Get-ConfigInt "startup.default_ram_gb" 4) -ne 4) {
        throw "Unexpected startup.default_ram_gb"
    }
    if ((Get-ConfigInt "map.web_port" 8080) -ne 8080) {
        throw "Unexpected map.web_port"
    }
    if (-not (Get-ConfigBool "startup.autosync" $true)) {
        throw "Unexpected startup.autosync"
    }
    if (-not (Get-ConfigBool "startup.checkpoint_loop" $true)) {
        throw "Unexpected startup.checkpoint_loop"
    }
    if (-not (Get-ConfigBool "startup.final_sync_prompt" $true)) {
        throw "Unexpected startup.final_sync_prompt"
    }
}

Test-Step "Config validation rejects bad values" {
    $tempRoot = Join-Path $env:TEMP ("mc-config-tests-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null
    try {
        Copy-Item (Join-Path $PSScriptRoot "sync-config.ps1") $tempRoot -Force
        foreach ($bad in @("backup.interval_minutes=0",
                           "backup.interval_minutes=abc",
                           "backup.retention_count=101",
                           "startup.default_ram_gb=-4",
                           "startup.autosync=maybe",
                           "map.web_port=70000")) {
            Copy-Item (Join-Path $PSScriptRoot "sync.conf") $tempRoot -Force
            Add-Content -LiteralPath (Join-Path $tempRoot "sync.conf") -Value $bad
            $output = powershell -NoProfile -ExecutionPolicy Bypass -Command `
                ". (Join-Path '$tempRoot' 'sync-config.ps1')" 2>&1
            if ($LASTEXITCODE -eq 0) {
                throw "Config with '$bad' was accepted"
            }
        }
    }
    finally {
        Remove-Item $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Test-Step "Required server data is guarded" {
    $tempRoot = Join-Path $env:TEMP ("mc-windows-tests-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null
    try {
        foreach ($script in @("backup.ps1","autosync.ps1","sync.ps1","restore.ps1")) {
            $copyRoot = Join-Path $tempRoot ([IO.Path]::GetFileNameWithoutExtension($script))
            New-Item -ItemType Directory -Path $copyRoot -Force | Out-Null
            Copy-Item (Join-Path $PSScriptRoot $script) $copyRoot -Force
            Copy-Item (Join-Path $PSScriptRoot "sync-config.ps1") $copyRoot -Force
            Copy-Item (Join-Path $PSScriptRoot "sync.conf") $copyRoot -Force

            $arguments = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File",
                (Join-Path $copyRoot $script))
            if ($script -eq "backup.ps1") {
                $arguments += @("-Mode", "final")
            }
            $process = Start-Process -FilePath "powershell.exe" -ArgumentList $arguments `
                -Wait -PassThru -WindowStyle Hidden -RedirectStandardError "$env:TEMP\mc-test-$([guid]::NewGuid().ToString("N")).err"
            if ($process.ExitCode -eq 0) {
                throw "$script did not reject a missing server folder"
            }
        }
    }
    finally {
        Remove-Item $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item "$env:TEMP\mc-test-*.err" -Force -ErrorAction SilentlyContinue
    }
}

Test-Step "Batch launchers and targets exist" {
    foreach ($file in $batchFiles) {
        $path = Join-Path $PSScriptRoot $file
        if (-not (Test-Path $path)) {
            throw "Missing batch script: $file"
        }
        $content = Get-Content $path -Raw
        if ($content.Length -eq 0) {
            throw "$file is empty"
        }
        if ($file -eq "start.bat" -and $content -notmatch "server\\fabric-server-launch\.jar") {
            throw "start.bat does not reference the server launcher"
        }
    }
}

Test-Step "Batch wrappers preserve PowerShell exit codes" {
    foreach ($file in @("autosync.bat","sync.bat","restore.bat","preflight.bat")) {
        $content = Get-Content (Join-Path $PSScriptRoot $file) -Raw
        if ($content -notmatch "SCRIPT_EXIT" -or $content -notmatch "exit /b %SCRIPT_EXIT%") {
            throw "$file does not preserve SCRIPT_EXIT"
        }
    }
}

Test-Step "Destructive auto-sync preview is configured" {
    foreach ($file in @("autosync.ps1","autosync.sh")) {
        $content = Get-Content (Join-Path $PSScriptRoot $file) -Raw
        if ($file -eq "autosync.ps1" -and $content -notmatch "--dry-run") {
            throw "autosync.ps1 lacks a dry-run preview"
        }
        if ($file -eq "autosync.ps1" -and $content -notmatch "RcloneExe copy") {
            throw "autosync.ps1 does not use copy"
        }
    }
}

Test-Step "Preflight and status tools are present" {
    foreach ($file in @("preflight.ps1","preflight.bat","preflight.sh","status.ps1","status.bat","status.sh",
                        "schedule.ps1","schedule.bat","schedule.sh","test-scripts.ps1","test-scripts.sh")) {
        if (-not (Test-Path (Join-Path $PSScriptRoot $file))) {
            throw "Missing management tool: $file"
        }
    }
}

Test-Step "No scripts silently fallback to the repository root" {
    foreach ($file in @("backup.ps1","autosync.ps1","sync.ps1","restore.ps1")) {
        $content = Get-Content (Join-Path $PSScriptRoot $file) -Raw
        if ($content -match 'return\s+"\."') {
            throw "$file still returns repository root as server path"
        }
    }

    Test-Step "High-risk script invariants" {
        $startBat = Get-Content (Join-Path $PSScriptRoot "start.bat") -Raw
        if ($startBat -match "temurin21-binaries/releases/latest/download") {
            throw "start.bat still uses the stale Java download URL"
        }
        if ($startBat -notmatch "api\.adoptium\.net/v3/binary/latest/21") {
            throw "start.bat is missing the Java 21 download endpoint"
        }

        $killBat = Get-Content (Join-Path $PSScriptRoot "kill_server.bat") -Raw
        if ($killBat -match "taskkill\s+/im\s+(playit|cloudflared)") {
            throw "kill_server.bat uses broad executable-name termination"
        }

        $killSh = Get-Content (Join-Path $PSScriptRoot "kill_server.sh") -Raw
        if ($killSh -match 'pkill\s+-f\s+"(playit|cloudflared|backup)' ) {
            throw "kill_server.sh uses broad process-name termination"
        }

        $backupPs = Get-Content (Join-Path $PSScriptRoot "backup.ps1") -Raw
        if ($backupPs -notmatch "Verification failed" -or $backupPs -notmatch "throw \`"\[Final\]") {
            throw "backup.ps1 is missing verification or final failure propagation"
        }

        $syncPs = Get-Content (Join-Path $PSScriptRoot "sync.ps1") -Raw
        if ($syncPs -notmatch "--dry-run" -or $syncPs -notmatch 'exit \$LASTEXITCODE') {
            throw "sync.ps1 is missing upload preview or exit propagation"
        }

        $restorePs = Get-Content (Join-Path $PSScriptRoot "restore.ps1") -Raw
        if ($restorePs -notmatch "Could not compare local files" -or $restorePs -notmatch 'exit \$LASTEXITCODE') {
            throw "restore.ps1 is missing diff failure handling or exit propagation"
        }

        $autosyncPs = Get-Content (Join-Path $PSScriptRoot "autosync.ps1") -Raw
        if ($autosyncPs -notmatch "RcloneExe copy" -or $autosyncPs -notmatch "--dry-run") {
            throw "autosync.ps1 is missing copy/dry-run behavior"
        }
    }
}

Test-Step "Second-pass fixes: diff view, remote name, jar names, RAM validation" {
    $restorePs = Get-Content (Join-Path $PSScriptRoot "restore.ps1") -Raw
    if ($restorePs -match "--one-way") {
        throw "restore.ps1 still uses --one-way (Drive-only files would be hidden)"
    }

    $syncPs = Get-Content (Join-Path $PSScriptRoot "sync.ps1") -Raw
    if ($syncPs -notmatch "TryParse") {
        throw "sync.ps1 does not validate checkpoint selection input"
    }

    $preflightPs = Get-Content (Join-Path $PSScriptRoot "preflight.ps1") -Raw
    if ($preflightPs -notmatch 'remote_base') {
        throw "preflight.ps1 does not derive the remote name from sync.conf"
    }
    if ($preflightPs -match '\^gdrive:') {
        throw "preflight.ps1 still hardcodes the 'gdrive:' remote name"
    }

    $statusPs = Get-Content (Join-Path $PSScriptRoot "status.ps1") -Raw
    if ($statusPs -notmatch "server-intermediary" -or $statusPs -notmatch "javaw") {
        throw "status.ps1 does not cover intermediary launches or javaw.exe"
    }
    if ($statusPs -match "\*fabric-server-launch\.jar\*") {
        throw "status.ps1 matches the launcher jar globally instead of this folder's path"
    }

    $startBat = Get-Content (Join-Path $PSScriptRoot "start.bat") -Raw
    if ($startBat -notmatch 'findstr /r "\^\[0-9\]\[0-9\]\*\$"') {
        throw "start.bat does not validate the typed RAM value"
    }

    $killBat = Get-Content (Join-Path $PSScriptRoot "kill_server.bat") -Raw
    if ($killBat -notmatch "keeping session.lock") {
        throw "kill_server.bat deletes session.lock without checking the server is dead"
    }

    $restoreSh = Get-Content (Join-Path $PSScriptRoot "restore.sh") -Raw
    if ($restoreSh -notmatch "show_diffs .* \|\| true") {
        throw "restore.sh does not survive a failed diff view"
    }

    $autosyncSh = Get-Content (Join-Path $PSScriptRoot "autosync.sh") -Raw
    if ($autosyncSh -notmatch "LC_ALL=C sort -nr") {
        throw "autosync.sh timestamp sort is locale-dependent"
    }

    $scheduleSh = Get-Content (Join-Path $PSScriptRoot "schedule.sh") -Raw
    if ($scheduleSh -notmatch '\\"\$ROOT/backup.sh\\"') {
        throw "schedule.sh cron line does not quote the install path"
    }
    if ($scheduleSh -match 'grep -v "\$ROOT') {
        throw "schedule.sh removal uses regex matching on an unescaped path"
    }
}

Test-Step "Restore diff view treats rclone exit 1 as differences" {
    $tempRoot = Join-Path $env:TEMP ("mc-restore-diffs-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path (Join-Path $tempRoot "rclone"), (Join-Path $tempRoot "server\world") -Force | Out-Null
    try {
        Copy-Item (Join-Path $PSScriptRoot "restore.ps1"), (Join-Path $PSScriptRoot "sync-config.ps1"), (Join-Path $PSScriptRoot "sync.conf") $tempRoot -Force

        # Stub rclone.exe: honors RCLONE_STUB_EXIT, writes a combined diff file on check.
        $stubSrc = @"
using System;
using System.IO;
public static class RcloneStub {
    public static int Main(string[] args) {
        int exit = 0;
        var env = Environment.GetEnvironmentVariable("RCLONE_STUB_EXIT");
        if (!string.IsNullOrEmpty(env)) { int.TryParse(env, out exit); }
        if (args.Length > 0 && args[0] == "listremotes") { Console.Out.WriteLine("gdrive:"); return 0; }
        if (args.Length > 0 && args[0] == "lsf") { Console.Out.WriteLine("2026-01-01_12-00/"); return 0; }
        for (int i = 0; i < args.Length - 1; i++) {
            if (args[i] == "--combined") {
                File.WriteAllText(args[i + 1], "* world/level.dat" + Environment.NewLine + "- oldsave.dat" + Environment.NewLine);
            }
        }
        return exit;
    }
}
"@
        $stubExe = Join-Path $tempRoot "rclone\rclone.exe"
        Add-Type -TypeDefinition $stubSrc -OutputAssembly $stubExe -OutputType ConsoleApplication
        if (-not (Test-Path $stubExe)) { throw "stub rclone.exe failed to compile" }

        # Drive restore.ps1 with: select backup 1, choose diff view, press Enter
        $inFile = Join-Path $tempRoot "input.txt"
        [IO.File]::WriteAllText($inFile, "1`r`n1`r`n")
        $outFile = Join-Path $tempRoot "out.txt"
        $errFile = Join-Path $tempRoot "err.txt"

        $env:RCLONE_STUB_EXIT = "1"  # differences found - must render the diff view
        $null = Start-Process -FilePath "powershell.exe" -ArgumentList @(
            "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", (Join-Path $tempRoot "restore.ps1")
        ) -Wait -PassThru -WindowStyle Hidden -RedirectStandardInput $inFile -RedirectStandardOutput $outFile -RedirectStandardError $errFile

        $output = (Get-Content $outFile -Raw) + (Get-Content $errFile -Raw)
        if ($output -notmatch "Files that DIFFER") {
            throw "diff view not shown on exit 1 (differences); output was: $($output.Substring(0, [Math]::Min(400, $output.Length)))"
        }
        if ($output -notmatch "Only on Drive") {
            throw "Drive-only files not listed in diff view"
        }
        if ($output -match "Could not compare") {
            throw "exit 1 (differences) was misreported as an rclone error"
        }
    }
    finally {
        Remove-Item Env:RCLONE_STUB_EXIT -ErrorAction SilentlyContinue
        Remove-Item $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Test-Step "Restore diff view surfaces real rclone errors" {
    $tempRoot = Join-Path $env:TEMP ("mc-restore-err-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path (Join-Path $tempRoot "rclone"), (Join-Path $tempRoot "server\world") -Force | Out-Null
    try {
        Copy-Item (Join-Path $PSScriptRoot "restore.ps1"), (Join-Path $PSScriptRoot "sync-config.ps1"), (Join-Path $PSScriptRoot "sync.conf") $tempRoot -Force
        $stubSrc = @"
using System;
using System.IO;
public static class RcloneStub2 {
    public static int Main(string[] args) {
        int exit = 3;
        var env = Environment.GetEnvironmentVariable("RCLONE_STUB_EXIT");
        if (!string.IsNullOrEmpty(env)) { int.TryParse(env, out exit); }
        if (args.Length > 0 && args[0] == "listremotes") { Console.Out.WriteLine("gdrive:"); return 0; }
        if (args.Length > 0 && args[0] == "lsf") { Console.Out.WriteLine("2026-01-01_12-00/"); return 0; }
        return exit;
    }
}
"@
        $stubExe = Join-Path $tempRoot "rclone\rclone.exe"
        Add-Type -TypeDefinition $stubSrc -OutputAssembly $stubExe -OutputType ConsoleApplication

        $inFile = Join-Path $tempRoot "input.txt"
        [IO.File]::WriteAllText($inFile, "1`r`n1`r`n")
        $outFile = Join-Path $tempRoot "out.txt"
        $errFile = Join-Path $tempRoot "err.txt"

        $env:RCLONE_STUB_EXIT = "3"  # real rclone error - must say so, not render an empty diff
        $null = Start-Process -FilePath "powershell.exe" -ArgumentList @(
            "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", (Join-Path $tempRoot "restore.ps1")
        ) -Wait -PassThru -WindowStyle Hidden -RedirectStandardInput $inFile -RedirectStandardOutput $outFile -RedirectStandardError $errFile

        $output = (Get-Content $outFile -Raw) + (Get-Content $errFile -Raw)
        if ($output -notmatch "Could not compare") {
            throw "rclone exit 3 was not reported as a comparison failure"
        }
        Remove-Item Env:RCLONE_STUB_EXIT -ErrorAction SilentlyContinue
    }
    finally {
        Remove-Item Env:RCLONE_STUB_EXIT -ErrorAction SilentlyContinue
        Remove-Item $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ""
Write-Host "Windows test summary: $passCount passed, $failCount failed." -ForegroundColor Cyan
"[{0}] Windows test summary: {1} passed, {2} failed." -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $passCount, $failCount |
    Add-Content -LiteralPath $reportPath -Encoding UTF8
if ($transcriptStarted) {
    try { Stop-Transcript | Out-Null } catch {}
}
if ($failCount -gt 0) {
    exit 1
}
