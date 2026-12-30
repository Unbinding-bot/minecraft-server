# This file lives in <ROOT>/lib/. ROOT is the live server folder that holds
# server/, rclone/, playit/, cloudflared/, runtime/, logs/ and config/.
$Root = Split-Path -Parent $PSScriptRoot
if (-not (Test-Path $Root -PathType Container)) {
    throw "Could not locate the server root folder (parent of lib/)."
}

$configPath = Join-Path $Root "config\sync.conf"
if (-not (Test-Path $configPath -PathType Leaf)) {
    throw "Shared config not found: $configPath`n  (expected config\sync.conf under $Root)"
}

$SyncConfig = @{}
$Excludes = @()
foreach ($line in Get-Content $configPath) {
    if ([string]::IsNullOrWhiteSpace($line) -or $line.TrimStart().StartsWith("#")) {
        continue
    }

    $separator = $line.IndexOf("=")
    if ($separator -lt 1) {
        throw "Invalid line in shared config: $line"
    }
    $key = $line.Substring(0, $separator)
    $value = $line.Substring($separator + 1)
    if ($key -eq "exclude") {
        $Excludes += @("--exclude", $value)
    }
    else {
        $SyncConfig[$key] = $value
    }
}

if (-not $SyncConfig["remote_base"]) {
    throw "Shared config is missing remote_base."
}

$requiredKeys = @(
    "sync.title","sync.choice.download","sync.choice.upload","sync.choice.select","sync.prompt.choice",
    "sync.choice.download_selected","sync.choice.upload_selected","sync.prompt.direction",
    "sync.source.current","sync.source.checkpoint","sync.prompt.source","sync.prompt.browser",
    "restore.title","restore.choice.diffs","restore.choice.restore","restore.choice.cancel","restore.choice.quit",
    "restore.prompt.backup","restore.prompt.action"
)
foreach ($key in $requiredKeys) {
    if (-not $SyncConfig[$key]) {
        throw "Shared config is missing required key: $key"
    }
}

# Whole-number settings with bounds. Keys listed here are optional; a value
# present must be a positive integer within its bounds.
function Test-ConfigInt([string]$Key, [int]$Min, [int]$Max) {
    $value = $SyncConfig[$Key]
    if (-not $value) { return }
    $parsed = 0
    if (-not [int]::TryParse($value, [ref]$parsed)) {
        throw "Config value for $Key must be a whole number, got: $value"
    }
    if ($parsed -lt $Min -or $parsed -gt $Max) {
        throw "Config value for $Key must be between $Min and $Max, got: $value"
    }
}
Test-ConfigInt "backup.interval_minutes" 1 1440
Test-ConfigInt "backup.retention_count" 1 100
Test-ConfigInt "startup.default_ram_gb" 1 64
Test-ConfigInt "map.web_port" 1 65535

# true/false settings. Keys listed here are optional; a value present must be
# true or false exactly.
function Test-ConfigBool([string]$Key) {
    $value = $SyncConfig[$Key]
    if (-not $value) { return }
    if ($value -ne "true" -and $value -ne "false") {
        throw "Config value for $Key must be true or false, got: $value"
    }
}
Test-ConfigBool "startup.autosync"
Test-ConfigBool "startup.checkpoint_loop"
Test-ConfigBool "startup.final_sync_prompt"

# Helper: read an integer setting with a default (used by backup/start).
function Get-ConfigInt([string]$Key, [int]$Default) {
    $value = $SyncConfig[$Key]
    if (-not $value) { return $Default }
    $parsed = 0
    if (-not [int]::TryParse($value, [ref]$parsed)) { return $Default }
    return $parsed
}

# Helper: read a boolean setting with a default (used by start).
function Get-ConfigBool([string]$Key, [bool]$Default) {
    $value = $SyncConfig[$Key]
    if ($value -eq "true") { return $true }
    if ($value -eq "false") { return $false }
    return $Default
}

function Get-ServerPath {
    $serverPath = Join-Path $Root "server"
    if (-not (Test-Path $serverPath -PathType Container)) {
        throw "Required server folder is missing: $serverPath`n  (expected server\ under $Root - run the launcher to set it up)"
    }
    return $serverPath
}

$ScriptLockPath = $null
function Write-ScriptLog([string]$Message) {
    $logDir = Join-Path $Root "logs"
    New-Item -ItemType Directory -Path $logDir -Force | Out-Null
    $line = "[{0}] {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Message
    Add-Content -LiteralPath (Join-Path $logDir "mc-server.log") -Value $line -Encoding UTF8
}

function Acquire-ScriptLock([string]$Operation) {
    # $env:TEMP is Windows-only; fall back to TMPDIR//tmp so pwsh on Linux works too.
    $tmpRoot = if ($env:TEMP) { $env:TEMP } elseif ($env:TMPDIR) { $env:TMPDIR } else { "/tmp" }
    $script:ScriptLockPath = Join-Path $tmpRoot "mc-server-$Operation.lock"
    if (Test-Path $script:ScriptLockPath) {
        # PowerShell traps don't fire on `exit`, so a previous run can leave a
        # stale lock. Treat a lock whose recorded pid no longer exists as stale.
        $stale = $false
        try {
            $lockPid = Get-Content (Join-Path $script:ScriptLockPath "pid") -ErrorAction Stop
            if (-not (Get-Process -Id $lockPid -ErrorAction SilentlyContinue)) { $stale = $true }
        } catch { $stale = $true }
        if ($stale) {
            Write-ScriptLog "removing stale lock: $Operation"
            Remove-Item $script:ScriptLockPath -Recurse -Force -ErrorAction SilentlyContinue
        } else {
            throw "Another $Operation operation is already running."
        }
    }
    New-Item -ItemType Directory -Path $script:ScriptLockPath -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $script:ScriptLockPath "pid") -Value $PID
    Write-ScriptLog "acquired lock: $Operation"
}

function Release-ScriptLock {
    if ($script:ScriptLockPath -and (Test-Path $script:ScriptLockPath)) {
        Write-ScriptLog "released lock"
        Remove-Item $script:ScriptLockPath -Recurse -Force -ErrorAction SilentlyContinue
    }
}
