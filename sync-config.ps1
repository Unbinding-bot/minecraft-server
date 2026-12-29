$configPath = Join-Path $PSScriptRoot "sync.conf"
if (-not (Test-Path $configPath -PathType Leaf)) {
    throw "Shared config not found: $configPath"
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

function Get-ServerPath {
    $serverPath = Join-Path $PSScriptRoot "server"
    if (-not (Test-Path $serverPath -PathType Container)) {
        throw "Required server folder is missing: $serverPath"
    }
    return $serverPath
}

$ScriptLockPath = $null
function Write-ScriptLog([string]$Message) {
    $logDir = Join-Path $PSScriptRoot "logs"
    New-Item -ItemType Directory -Path $logDir -Force | Out-Null
    $line = "[{0}] {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Message
    Add-Content -LiteralPath (Join-Path $logDir "mc-server.log") -Value $line -Encoding UTF8
}

function Acquire-ScriptLock([string]$Operation) {
    $script:ScriptLockPath = Join-Path $env:TEMP "mc-server-$Operation.lock"
    if (Test-Path $script:ScriptLockPath) {
        throw "Another $Operation operation is already running."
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
