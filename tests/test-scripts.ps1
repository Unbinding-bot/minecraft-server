param(
    [switch]$SkipInteractive
)

$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot

# The engines are Windows scripts and use $env:TEMP directly. When the suite
# runs under pwsh on Linux/macOS, give them a real temp dir.
if (-not $env:TEMP) { $env:TEMP = if ($env:TMPDIR) { $env:TMPDIR } else { "/tmp" } }

# Repo layout: <root>/tests/ (this file), engines in <root>/lib/, launchers in
# <root>/windows/, config in <root>/config/. Fixtures mirror that tree.
$testsDir   = $PSScriptRoot
$repoRoot   = Split-Path -Parent $testsDir
$libDir     = Join-Path $repoRoot "lib"
$linuxDir   = Join-Path $repoRoot "linux"
$windowsDir = Join-Path $repoRoot "windows"
$confPath   = Join-Path (Join-Path $repoRoot "config") "sync.conf"

# Child processes need the right PowerShell for the host platform.
$psExe = if ($PSVersionTable.PSEdition -eq "Core") { "pwsh" } else { "powershell.exe" }

$logDir = Join-Path $repoRoot "logs"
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

# Build a <root>/lib + config + rclone + server/world fixture under the temp dir.
# $env:TEMP is Windows-only; TMPDIR/"/tmp" cover Linux/macOS.
$tmpRoot = if ($env:TEMP) { $env:TEMP } elseif ($env:TMPDIR) { $env:TMPDIR } else { "/tmp" }
function New-EngineFixture([string]$Tag) {
    $fx = Join-Path $tmpRoot ("mc-engine-$Tag-" + [guid]::NewGuid().ToString("N"))
    $libSub  = New-Item -ItemType Directory -Path (Join-Path $fx "lib") -Force
    $confSub = New-Item -ItemType Directory -Path (Join-Path $fx "config") -Force
    New-Item -ItemType Directory -Path (Join-Path $fx "rclone") -Force | Out-Null
    $serverSub = New-Item -ItemType Directory -Path (Join-Path $fx "server") -Force
    New-Item -ItemType Directory -Path (Join-Path $serverSub.FullName "world") -Force | Out-Null
    Copy-Item (Join-Path $libDir "sync-config.ps1") (Join-Path $libSub.FullName "sync-config.ps1") -Force
    Copy-Item $confPath (Join-Path $confSub.FullName "sync.conf") -Force
    return $fx
}

# Stub rclone.exe that honours RCLONE_STUB_EXIT, answers listremotes/lsf, and
# writes a combined diff file on check.
$script:rcloneStubSrc = @"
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
$script:stubExe = $null
function Install-RcloneStub([string]$Dir) {
    # Compile a fresh stub per fixture (fixtures get deleted between tests, so
    # no shared assembly). Unique class name per compile - Add-Type loads into
    # this process and re-defining RcloneStub would throw.
    [void]($script:rcloneStubSeq++)
    $class = "RcloneStub$($script:rcloneStubSeq)"
    $src = $script:rcloneStubSrc -replace 'class RcloneStub', "class $class"
    $candidate = Join-Path $Dir "rclone"
    if (-not (Test-Path $candidate)) { New-Item -ItemType Directory -Path $candidate -Force | Out-Null }
    $exe = Join-Path $candidate "rclone.exe"
    if ($PSVersionTable.PSEdition -eq "Core") {
        if ($env:OS -eq "Windows_NT" -or $IsWindows) {
            # pwsh on Windows can emit a native exe straight from C#.
            Add-Type -TypeDefinition $src -OutputAssembly $exe -OutputType ConsoleApplication
        }
        else {
            # pwsh on Linux/macOS cannot emit executables; a shebang script
            # named rclone.exe works, since & runs it through the shell.
            $bash = @'
#!/usr/bin/env bash
exit_code="${RCLONE_STUB_EXIT:-0}"
case "$1" in
  listremotes) echo "gdrive:"; exit 0 ;;
  lsf) echo "2026-01-01_12-00/"; exit 0 ;;
esac
prev=""
for arg in "$@"; do
  if [[ "$prev" == "--combined" ]]; then printf '* world/level.dat\n- oldsave.dat\n' > "$arg"; fi
  prev="$arg"
done
exit "$exit_code"
'@
            [IO.File]::WriteAllText($exe, $bash, [System.Text.UTF8Encoding]::new($false))
            & chmod +x $exe
        }
    }
    else {
        # PowerShell 5.1: Add-Type only emits assemblies (.dll). Use the
        # always-present .NET Framework C# compiler to build the stub exe.
        $csc = Join-Path $env:windir "Microsoft.NET\Framework64\v4.0.30319\csc.exe"
        if (-not (Test-Path $csc)) {
            $csc = Join-Path $env:windir "Microsoft.NET\Framework\v4.0.30319\csc.exe"
        }
        if (-not (Test-Path $csc)) { throw "csc.exe not found - cannot build stub rclone" }
        $srcFile = Join-Path $candidate "rclone-stub.cs"
        Set-Content -LiteralPath $srcFile -Value $src -Encoding UTF8
        & $csc /nologo /target:exe /out:"$exe" "$srcFile" 2>&1 | Out-Null
    }
    if (-not (Test-Path $exe)) { throw "stub rclone.exe failed to compile" }
}
$script:rcloneStubSeq = 0

$libPs1Files = @(
    "sync-config.ps1","backup.ps1","autosync.ps1","sync.ps1","restore.ps1",
    "preflight.ps1","status.ps1","schedule.ps1"
)
$batchFiles = @(
    "start.bat","kill_server.bat","autosync.bat","sync.bat","restore.bat",
    "preflight.bat","status.bat","schedule.bat"
)

Test-Step "PowerShell scripts parse" {
    foreach ($file in $libPs1Files) {
        $path = Join-Path $libDir $file
        if (-not (Test-Path $path)) {
            throw "Missing script: lib\$file"
        }
        $tokens = $null
        $errors = $null
        [System.Management.Automation.Language.Parser]::ParseFile(
            $path, [ref]$tokens, [ref]$errors
        ) | Out-Null
        if ($errors.Count -gt 0) {
            throw "$file has parse errors: $($errors[0].Message)"
        }
    }
}

Test-Step "Shared config parses and validates" {
    . (Join-Path $libDir "sync-config.ps1")
    if ($SyncConfig["remote_base"] -ne "gdrive:mc-server") {
        throw "Unexpected remote_base"
    }
    $excludeCount = @($Excludes | Where-Object { $_ -eq "--exclude" }).Count
    if ($excludeCount -ne 18) {
        throw "Expected 18 exclude rules, found $excludeCount"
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
    $fx = New-EngineFixture "config"
    try {
        $libSub = Join-Path $fx "lib"
        $confSub = Join-Path $fx "config"
        foreach ($bad in @("backup.interval_minutes=0",
                           "backup.interval_minutes=abc",
                           "backup.retention_count=101",
                           "startup.default_ram_gb=-4",
                           "startup.autosync=maybe",
                           "map.web_port=70000")) {
            Copy-Item $confPath (Join-Path $confSub "sync.conf") -Force
            Add-Content -LiteralPath (Join-Path $confSub "sync.conf") -Value $bad
            $outFile = Join-Path $fx "err.txt"
            # PS 5.1: with ErrorActionPreference=Stop, a redirected child's
            # stderr becomes a terminating error here. The child is SUPPOSED
            # to fail (and write to stderr), so judge it by exit code only.
            $prevEap = $ErrorActionPreference
            $ErrorActionPreference = "Continue"
            try {
                & $psExe -NoProfile -ExecutionPolicy Bypass -Command `
                    ". (Join-Path '$libSub' 'sync-config.ps1')" *> $outFile
            }
            finally {
                $ErrorActionPreference = $prevEap
            }
            if ($LASTEXITCODE -eq 0) {
                throw "Config with '$bad' was accepted"
            }
            Remove-Item (Join-Path $confSub "sync.conf") -Force
            Copy-Item $confPath (Join-Path $confSub "sync.conf") -Force
        }
    }
    finally {
        Remove-Item $fx -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Test-Step "Engines sync the whole server root" {
    foreach ($script in @("backup.ps1","autosync.ps1","sync.ps1","restore.ps1")) {
        $content = Get-Content (Join-Path $libDir $script) -Raw
        if ($content -notmatch '\$src\s*=\s*\$Root') {
            throw "$script does not scope the sync to the whole root"
        }
    }
    foreach ($script in @("backup.sh","autosync.sh","sync.sh","restore.sh")) {
        $content = Get-Content (Join-Path $linuxDir $script) -Raw
        if ($content -match 'server_path') {
            throw "$script still scopes the sync via server_path"
        }
    }
}

Test-Step "Batch launchers and targets exist" {
    foreach ($file in $batchFiles) {
        $path = Join-Path $windowsDir $file
        if (-not (Test-Path $path)) {
            throw "Missing batch script: windows\$file"
        }
        $content = Get-Content $path -Raw
        if ($content.Length -eq 0) {
            throw "$file is empty"
        }
        if ($file -eq "start.bat" -and $content -notlike "*server\fabric-server-launch.jar*") {
            throw "start.bat does not reference the server launcher"
        }
    }
}

Test-Step "Batch wrappers preserve PowerShell exit codes" {
    foreach ($file in @("autosync.bat","sync.bat","restore.bat","preflight.bat")) {
        $content = Get-Content (Join-Path $windowsDir $file) -Raw
        if ($content -notmatch "SCRIPT_EXIT" -or $content -notmatch "exit /b %SCRIPT_EXIT%") {
            throw "$file does not preserve SCRIPT_EXIT"
        }
    }
}

Test-Step "Destructive auto-sync preview is configured" {
    $ps = Get-Content (Join-Path $libDir "autosync.ps1") -Raw
    if ($ps -notmatch "--dry-run") {
        throw "autosync.ps1 lacks a dry-run preview"
    }
    if ($ps -notmatch "RcloneExe copy") {
        throw "autosync.ps1 does not use copy"
    }
    $sh = Get-Content (Join-Path $linuxDir "autosync.sh") -Raw
    if ($sh -notmatch "LC_ALL=C sort -nr") {
        throw "autosync.sh timestamp sort is locale-dependent"
    }
}

Test-Step "Preflight and status tools are present" {
    $expected = @(
        (Join-Path $libDir "preflight.ps1"), (Join-Path $windowsDir "preflight.bat"),
        (Join-Path $linuxDir "preflight.sh"),
        (Join-Path $libDir "status.ps1"),    (Join-Path $windowsDir "status.bat"),
        (Join-Path $linuxDir "status.sh"),
        (Join-Path $libDir "schedule.ps1"),  (Join-Path $windowsDir "schedule.bat"),
        (Join-Path $linuxDir "schedule.sh"),
        (Join-Path $linuxDir "start.sh"),    (Join-Path $windowsDir "start.bat"),
        (Join-Path $linuxDir "kill_server.sh"), (Join-Path $windowsDir "kill_server.bat"),
        (Join-Path $testsDir "test-scripts.ps1"), (Join-Path $testsDir "test-scripts.sh")
    )
    foreach ($path in $expected) {
        if (-not (Test-Path $path)) {
            throw "Missing management tool: $path"
        }
    }
}

Test-Step "No engines silently narrow the sync to server/" {
    foreach ($file in @("backup.ps1","autosync.ps1","sync.ps1","restore.ps1")) {
        $content = Get-Content (Join-Path $libDir $file) -Raw
        if ($content -match 'Get-ServerPath') {
            throw "$file still narrows the sync scope with Get-ServerPath"
        }
    }
}

Test-Step "High-risk script invariants" {
    $startBat = Get-Content (Join-Path $windowsDir "start.bat") -Raw
    if ($startBat -match "temurin21-binaries/releases/latest/download") {
        throw "start.bat still uses the stale Java download URL"
    }
    if ($startBat -notmatch "api\.adoptium\.net/v3/binary/latest/21") {
        throw "start.bat is missing the Java 21 download endpoint"
    }

    $killBat = Get-Content (Join-Path $windowsDir "kill_server.bat") -Raw
    if ($killBat -match "taskkill\s+/im\s+(playit|cloudflared)") {
        throw "kill_server.bat uses broad executable-name termination"
    }
    if ($killBat -notmatch "keeping session.lock") {
        throw "kill_server.bat deletes session.lock without checking the server is dead"
    }

    $killSh = Get-Content (Join-Path $linuxDir "kill_server.sh") -Raw
    if ($killSh -match 'pkill\s+-f\s+"(playit|cloudflared|backup)') {
        throw "kill_server.sh uses broad process-name termination"
    }

    $backupPs = Get-Content (Join-Path $libDir "backup.ps1") -Raw
    if ($backupPs -notmatch "Verification failed" -or $backupPs -notmatch "throw \`"\[Final\]") {
        throw "backup.ps1 is missing verification or final failure propagation"
    }

    $syncPs = Get-Content (Join-Path $libDir "sync.ps1") -Raw
    if ($syncPs -notmatch "--dry-run" -or $syncPs -notmatch 'exit \$LASTEXITCODE') {
        throw "sync.ps1 is missing upload preview or exit propagation"
    }

    $restorePs = Get-Content (Join-Path $libDir "restore.ps1") -Raw
    if ($restorePs -notmatch "Could not compare local files" -or $restorePs -notmatch 'exit \$LASTEXITCODE') {
        throw "restore.ps1 is missing diff failure handling or exit propagation"
    }

    $restoreSh = Get-Content (Join-Path $linuxDir "restore.sh") -Raw
    if ($restoreSh -notmatch "show_diffs .* \|\| true") {
        throw "restore.sh does not survive a failed diff view"
    }
}

Test-Step "Engines use the configured remote name, not a hardcoded one" {
    foreach ($file in @("autosync.ps1","backup.ps1","restore.ps1","sync.ps1")) {
        $content = Get-Content (Join-Path $libDir $file) -Raw
        if ($content -match '\^gdrive:') {
            throw "$file still hardcodes the 'gdrive:' remote name"
        }
    }
    $preflightPs = Get-Content (Join-Path $libDir "preflight.ps1") -Raw
    if ($preflightPs -notmatch 'remote_base') {
        throw "preflight.ps1 does not derive the remote name from sync.conf"
    }
}

Test-Step "Scheduled tools accept non-interactive restore" {
    $restorePs = Get-Content (Join-Path $libDir "restore.ps1") -Raw
    if ($restorePs -notmatch '\[string\]\$Backup' -or $restorePs -notmatch '\[string\]\$Action') {
        throw "restore.ps1 lacks -Backup/-Action for scheduled restores"
    }
    $restoreSh = Get-Content (Join-Path $linuxDir "restore.sh") -Raw
    if ($restoreSh -notmatch '\$1' -or $restoreSh -notmatch 'resolve_selection') {
        throw "restore.sh does not accept a backup argument"
    }
    $schedulePs = Get-Content (Join-Path $libDir "schedule.ps1") -Raw
    if ($schedulePs -notmatch "MinecraftServer-Restore" -or $schedulePs -notmatch "-Backup current -Action restore") {
        throw "schedule.ps1 does not offer a scheduled disaster-recovery restore"
    }
    $scheduleSh = Get-Content (Join-Path $linuxDir "schedule.sh") -Raw
    if (-not $scheduleSh.Contains('\"$BACKUP\" checkpoint') -or -not $scheduleSh.Contains('\"$RESTORE\" current restore')) {
        throw "schedule.sh does not install quoted checkpoint/restore cron lines"
    }
}

Test-Step "Restore diff view treats rclone exit 1 as differences" {
    $fx = New-EngineFixture "diffs"
    try {
        $libSub = Join-Path $fx "lib"
        Copy-Item (Join-Path $libDir "restore.ps1") (Join-Path $libSub "restore.ps1") -Force
        Install-RcloneStub $fx

        $inFile = Join-Path $fx "input.txt"
        [IO.File]::WriteAllText($inFile, "1`r`n1`r`n")
        $outFile = Join-Path $fx "out.txt"
        $errFile = Join-Path $fx "err.txt"

        $env:RCLONE_STUB_EXIT = "1"  # differences found - must render the diff view
        $null = Start-Process -FilePath $psExe -ArgumentList @(
            "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", (Join-Path $libSub "restore.ps1")
        ) -Wait -PassThru -RedirectStandardInput $inFile -RedirectStandardOutput $outFile -RedirectStandardError $errFile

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
        Remove-Item $fx -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Test-Step "Restore diff view surfaces real rclone errors" {
    $fx = New-EngineFixture "restoreerr"
    try {
        $libSub = Join-Path $fx "lib"
        Copy-Item (Join-Path $libDir "restore.ps1") (Join-Path $libSub "restore.ps1") -Force
        Install-RcloneStub $fx

        $inFile = Join-Path $fx "input.txt"
        [IO.File]::WriteAllText($inFile, "1`r`n1`r`n")
        $outFile = Join-Path $fx "out.txt"
        $errFile = Join-Path $fx "err.txt"

        $env:RCLONE_STUB_EXIT = "3"  # a real rclone error
        $null = Start-Process -FilePath $psExe -ArgumentList @(
            "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", (Join-Path $libSub "restore.ps1")
        ) -Wait -PassThru -RedirectStandardInput $inFile -RedirectStandardOutput $outFile -RedirectStandardError $errFile

        $output = (Get-Content $outFile -Raw) + (Get-Content $errFile -Raw)
        if ($output -notmatch "Could not compare") {
            throw "real rclone error (exit 3) was not reported as a comparison failure"
        }
    }
    finally {
        Remove-Item Env:RCLONE_STUB_EXIT -ErrorAction SilentlyContinue
        Remove-Item $fx -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ""
Write-Host "Windows test suite: $passCount passed, $failCount failed." -ForegroundColor $(if ($failCount) { "Red" } else { "Green" })
if ($failCount -gt 0) { exit 1 }
