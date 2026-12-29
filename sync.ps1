param([string]$Choice)

Set-Location $PSScriptRoot
$ErrorActionPreference = "Stop"

$RcloneDir   = Join-Path $PSScriptRoot "rclone"
$RcloneExe   = Join-Path $RcloneDir "rclone.exe"
$RemoteBase  = "gdrive:mc-server"
$CurrentPath = "$RemoteBase/current"
$CheckDir    = "$RemoteBase/checkpoints"

$Excludes = @(
    "--exclude", "logs/**",
    "--exclude", "crash-reports/**",
    "--exclude", "cache/**",
    "--exclude", "libraries/**",
    "--exclude", ".fabric/**",
    "--exclude", "squaremap/web/tiles/**",
    "--exclude", "*.zip",
    "--exclude", ".tmp_sync/**",
    "--exclude", "_prev_backup*/**",
    "--exclude", "runtime/**",
    "--exclude", "playit/**",
    "--exclude", "cloudflared/**",
    "--exclude", "rclone/**",
    "--exclude", "gdrive.env",
    "--exclude", ".git/**",
    "--exclude", "session.lock"
)

function Ensure-Rclone {
    if (Test-Path $RcloneExe) { return }
    Write-Host "[rclone] Downloading portable binary..." -ForegroundColor Yellow
    New-Item -ItemType Directory -Path $RcloneDir -Force | Out-Null
    $zip = Join-Path $env:TEMP "rclone-windows.zip"
    Invoke-WebRequest -Uri "https://downloads.rclone.org/rclone-current-windows-amd64.zip" -OutFile $zip -UseBasicParsing
    Expand-Archive -Path $zip -DestinationPath $env:TEMP -Force
    $extracted = Get-ChildItem (Join-Path $env:TEMP "rclone-v*") -Directory | Select-Object -First 1
    Copy-Item (Join-Path $extracted.FullName "rclone.exe") $RcloneExe -Force
    Remove-Item $zip, $extracted.FullName -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "[rclone] Ready." -ForegroundColor Green
}

function Test-RcloneConfig {
    & $RcloneExe listremotes 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0 -or ((& $RcloneExe listremotes) -notmatch "^gdrive:")) {
        Write-Host "rclone remote 'gdrive' not found. Run: .\rclone\rclone.exe config" -ForegroundColor Red
        exit 1
    }
}

function Confirm-5s([string]$Message) {
    Write-Host ""
    Write-Host $Message -ForegroundColor Yellow
    Write-Host "Continuing in 5 seconds... (Press Ctrl+C to cancel)" -ForegroundColor DarkYellow
    Start-Sleep -Seconds 5
}

function Get-ServerPath {
    if (Test-Path ".\server") { return ".\server" }
    return "."
}

function Invoke-SelectiveSync([string]$ServerPath) {
    Write-Host ""
    Write-Host " [1] Download selected files"
    Write-Host " [2] Upload selected files"
    $direction = Read-Host "Select direction"

    if ($direction -eq "1") {
        Write-Host ""
        Write-Host " [1] current (latest live state)"
        Write-Host " [2] Choose a checkpoint"
        $sourceChoice = Read-Host "Select source"
        if ($sourceChoice -eq "2") {
            $checkpoints = @(& $RcloneExe lsf $CheckDir --dirs-only 2>$null | Sort-Object -Descending)
            if ($LASTEXITCODE -ne 0 -or $checkpoints.Count -eq 0) {
                Write-Host "No checkpoints found or the list could not be read." -ForegroundColor Red
                return
            }
            for ($i = 0; $i -lt $checkpoints.Count; $i++) {
                Write-Host (" [{0}] {1}" -f ($i + 1), $checkpoints[$i].TrimEnd("/"))
            }
            $checkpointNumber = 0
            if (-not [int]::TryParse((Read-Host "Select checkpoint number"), [ref]$checkpointNumber) -or
                $checkpointNumber -lt 1 -or $checkpointNumber -gt $checkpoints.Count) {
                Write-Host "Invalid checkpoint selection." -ForegroundColor Red
                return
            }
            $checkpointName = $checkpoints[$checkpointNumber - 1].TrimEnd("/")
            $source = "$CheckDir/$checkpointName"
            $label = "checkpoint $checkpointName"
        }
        elseif ($sourceChoice -eq "1") {
            $source = $CurrentPath
            $label = "current"
        }
        else {
            Write-Host "Invalid source selection." -ForegroundColor Red
            return
        }
    }
    elseif ($direction -eq "2") {
        $source = $ServerPath
        $label = "local server"
    }
    else {
        Write-Host "Invalid direction." -ForegroundColor Red
        return
    }

    $files = @(& $RcloneExe lsf $source --files-only -R @Excludes 2>$null)
    if ($LASTEXITCODE -ne 0) {
        Write-Host "Could not list files in '$source'." -ForegroundColor Red
        return
    }
    if ($files.Count -eq 0) {
        Write-Host "No eligible files found in '$label'." -ForegroundColor Yellow
        return
    }

    $selected = @{}
    $pageSize = 25
    $page = 0
    while ($true) {
        $first = $page * $pageSize
        $last = [Math]::Min($first + $pageSize, $files.Count)
        Write-Host ""
        Write-Host ("Files in {0} (page {1}, {2} total; {3} selected)" -f $label, ($page + 1), $files.Count, $selected.Count)
        for ($i = $first; $i -lt $last; $i++) {
            $number = $i + 1
            $mark = if ($selected.ContainsKey($number)) { "x" } else { " " }
            Write-Host (" [{0}] {1} {2}" -f $mark, $number, $files[$i])
        }

        $command = (Read-Host "Toggle numbers/ranges (1,3-5), n=next, p=prev, a=all, c=clear, s=copy, q=cancel").Trim().ToLowerInvariant()
        if ($command -eq "n") {
            if ($last -lt $files.Count) { $page++ } else { Write-Host "Already on the last page." }
            continue
        }
        if ($command -eq "p") {
            if ($page -gt 0) { $page-- } else { Write-Host "Already on the first page." }
            continue
        }
        if ($command -eq "a") {
            for ($i = 1; $i -le $files.Count; $i++) { $selected[$i] = $true }
            continue
        }
        if ($command -eq "c") {
            $selected.Clear()
            continue
        }
        if ($command -eq "q") {
            Write-Host "Cancelled."
            return
        }
        if ($command -eq "s") {
            if ($selected.Count -eq 0) {
                Write-Host "Select at least one file first." -ForegroundColor Yellow
                continue
            }
            break
        }

        $invalid = $false
        foreach ($token in $command.Split(",")) {
            if ($token -notmatch '^(\d+)(?:-(\d+))?$') {
                $invalid = $true
                break
            }
            $start = [int]$Matches[1]
            $end = if ($Matches[2]) { [int]$Matches[2] } else { $start }
            if ($start -lt 1 -or $end -lt $start -or $end -gt $files.Count) {
                $invalid = $true
                break
            }
            for ($i = $start; $i -le $end; $i++) {
                if ($selected.ContainsKey($i)) { $selected.Remove($i) }
                else { $selected[$i] = $true }
            }
        }
        if ($invalid) { Write-Host "Invalid number or range." -ForegroundColor Red }
    }

    if ($direction -eq "1") {
        $javaRunning = Get-CimInstance Win32_Process -Filter "Name='java.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.CommandLine -like '*fabric-server-launch.jar*' -or $_.CommandLine -like '*server-intermediary.jar*' }
        if ($javaRunning) {
            Write-Host "Minecraft server is running. Stop it before downloading files." -ForegroundColor Yellow
            $answer = Read-Host "[1] Stop server and continue  [2] Cancel"
            if ($answer -eq "1" -and (Test-Path ".\kill_server.bat")) {
                & .\kill_server.bat
                Start-Sleep -Seconds 2
            }
            else {
                Write-Host "Cancelled."
                return
            }
        }
    }
    elseif (Get-CimInstance Win32_Process -Filter "Name='java.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like '*fabric-server-launch.jar*' -or $_.CommandLine -like '*server-intermediary.jar*' }) {
        Write-Host "Server appears to be running. Uploading while it runs may copy changing files." -ForegroundColor Yellow
    }

    $filesFrom = Join-Path $env:TEMP "mc-sync-files-$([guid]::NewGuid().ToString('N')).txt"
    try {
        $selectedFiles = for ($i = 0; $i -lt $files.Count; $i++) {
            if ($selected.ContainsKey($i + 1)) { $files[$i] }
        }
        [System.IO.File]::WriteAllLines($filesFrom, [string[]]$selectedFiles, [System.Text.UTF8Encoding]::new($false))
        if ($direction -eq "2") {
            Confirm-5s "Copying $($selected.Count) selected file(s) from the local server to Drive."
            & $RcloneExe copy $source $CurrentPath --files-from $filesFrom @Excludes -P --stats-one-line
        }
        else {
            Confirm-5s "Copying $($selected.Count) selected file(s) from '$label' to the local server."
            & $RcloneExe copy $source $ServerPath --files-from $filesFrom @Excludes -P --stats-one-line
        }
        if ($LASTEXITCODE -eq 0) {
            Write-Host "Selected files copied successfully." -ForegroundColor Green
        }
        else {
            Write-Host "Copy failed with exit code $LASTEXITCODE." -ForegroundColor Red
        }
    }
    finally {
        Remove-Item $filesFrom -Force -ErrorAction SilentlyContinue
    }
}

# ========== Menu ==========
if (-not $Choice) {
    Clear-Host
    Write-Host "==================================================" -ForegroundColor Cyan
    Write-Host "     MC-SERVER SYNC (rclone)" -ForegroundColor Cyan
    Write-Host "=================================================="
    Write-Host " [1] Download  (update local from Drive)"
    Write-Host " [2] Upload    (push local to Drive)"
    Write-Host " [3] Select files to copy"
    Write-Host "=================================================="
    $Choice = Read-Host "Select an option (1, 2, or 3)"
}

Ensure-Rclone
Test-RcloneConfig

$src = Get-ServerPath

if ($Choice -eq "3") {
    Invoke-SelectiveSync $src
}
elseif ($Choice -eq "1") {
    # ----- DOWNLOAD -----
    Write-Host ""
    Write-Host "What do you want to download?" -ForegroundColor Cyan
    Write-Host " [1] current (latest live state)"
    Write-Host " [2] Choose a checkpoint"

    $sub = Read-Host "Choice"
    if ($sub -eq "2") {
        Write-Host ""
        Write-Host "Fetching checkpoint list..." -ForegroundColor DarkGray
        $checkpoints = & $RcloneExe lsf $CheckDir --dirs-only 2>$null | Sort-Object -Descending
        if (-not $checkpoints) {
            Write-Host "No checkpoints found." -ForegroundColor Red
            exit 1
        }
        $i = 1
        $map = @{}
        foreach ($c in $checkpoints) {
            $name = $c.TrimEnd("/")
            Write-Host (" [{0}] {1}" -f $i, $name)
            $map[$i] = $name
            $i++
        }
        $pick = Read-Host "Select checkpoint number"
        if (-not $map.ContainsKey([int]$pick)) {
            Write-Host "Invalid selection." -ForegroundColor Red
            exit 1
        }
        $remote = "$CheckDir/$($map[[int]$pick])"
        $label = $map[[int]$pick]
    }
    else {
        $remote = $CurrentPath
        $label = "current"
    }

    Confirm-5s "About to DOWNLOAD from '$label' → local server folder.`nOnly different/missing files will be transferred."

    # Safety: stop server if running
    $javaRunning = Get-CimInstance Win32_Process -Filter "Name='java.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like '*fabric-server-launch.jar*' -or $_.CommandLine -like '*server-intermediary.jar*' }
    if ($javaRunning) {
        Write-Host "Minecraft server is running! It is strongly recommended to stop it first." -ForegroundColor Red
        $ans = Read-Host "[1] Stop server and continue  [2] Cancel"
        if ($ans -eq "1") {
            if (Test-Path ".\kill_server.bat") { & .\kill_server.bat }
            Start-Sleep -Seconds 2
        } else {
            Write-Host "Cancelled." -ForegroundColor Yellow
            exit 0
        }
    }

    Write-Host "Downloading (only differences)..." -ForegroundColor Cyan
    & $RcloneExe copy $remote $src @Excludes --create-empty-src-dirs -P --stats-one-line
    if ($LASTEXITCODE -eq 0) {
        Write-Host "SUCCESS! Local server updated from $label." -ForegroundColor Green
    } else {
        Write-Host "Finished with exit code $LASTEXITCODE" -ForegroundColor Red
    }
}
elseif ($Choice -eq "2") {
    # ----- UPLOAD -----
    Confirm-5s "About to UPLOAD local server → current/ on Drive.`nOnly different/missing files will be transferred."

    # Remove stale lock if server is not running
    $javaRunning = Get-CimInstance Win32_Process -Filter "Name='java.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like '*fabric-server-launch.jar*' -or $_.CommandLine -like '*server-intermediary.jar*' }
    if (-not $javaRunning) {
        Remove-Item "server\world\session.lock","world\session.lock" -Force -ErrorAction SilentlyContinue
    } else {
        Write-Host "Server appears to be running. Uploading while it is running is usually fine for the world, but be careful." -ForegroundColor Yellow
    }

    Write-Host "Uploading (only differences)..." -ForegroundColor Cyan
    & $RcloneExe sync $src $CurrentPath @Excludes --create-empty-src-dirs -P --stats-one-line
    if ($LASTEXITCODE -eq 0) {
        Write-Host "SUCCESS! current/ updated on Drive." -ForegroundColor Green
    } else {
        Write-Host "Finished with exit code $LASTEXITCODE" -ForegroundColor Red
    }
}
else {
    Write-Host "Invalid choice." -ForegroundColor Red
    exit 1
}
