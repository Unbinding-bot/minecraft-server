param([string]$Choice)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "sync-config.ps1")   # defines $Root
Set-Location $Root

$RcloneDir   = Join-Path $Root "rclone"
$RcloneExe   = Join-Path $RcloneDir "rclone.exe"
$RemoteBase  = $SyncConfig["remote_base"]
$CurrentPath = "$RemoteBase/current"
$CheckDir    = "$RemoteBase/checkpoints"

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
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"  # native stderr redirect must not become terminating in PS 5.1
    $remotes = & $RcloneExe listremotes 2>$null
    $remoteExit = $LASTEXITCODE
    $ErrorActionPreference = $prevEap
    $remoteName = ($RemoteBase -split ':')[0]
    if ($remoteExit -ne 0 -or -not ($remotes -match "^${remoteName}:")) {
        Write-Host "rclone remote '$remoteName' not found. Run: .\rclone\rclone.exe config" -ForegroundColor Red
        exit 1
    }
}

function Confirm-5s([string]$Message) {
    Write-Host ""
    Write-Host $Message -ForegroundColor Yellow
    Write-Host "Continuing in 5 seconds... (Press Ctrl+C to cancel)" -ForegroundColor DarkYellow
    Start-Sleep -Seconds 5
}

function Invoke-SelectiveSync([string]$ServerPath) {
    Write-Host ""
    Write-Host " [1] $($SyncConfig['sync.choice.download_selected'])"
    Write-Host " [2] $($SyncConfig['sync.choice.upload_selected'])"
    $direction = Read-Host $SyncConfig["sync.prompt.direction"]

    if ($direction -eq "1") {
        Write-Host ""
        Write-Host " [1] $($SyncConfig['sync.source.current'])"
        Write-Host " [2] $($SyncConfig['sync.source.checkpoint'])"
        $sourceChoice = Read-Host $SyncConfig["sync.prompt.source"]
        if ($sourceChoice -eq "2") {
            $prevEap = $ErrorActionPreference
            $ErrorActionPreference = "Continue"  # PS 5.1: native stderr must not terminate
            $checkpoints = @(& $RcloneExe lsf $CheckDir --dirs-only 2>$null | Sort-Object -Descending)
            $ErrorActionPreference = $prevEap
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

    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"  # PS 5.1: native stderr must not terminate
    $files = @(& $RcloneExe lsf $source --files-only -R @Excludes 2>$null)
    $ErrorActionPreference = $prevEap
    if ($LASTEXITCODE -ne 0) {
        Write-Host "Could not list files in '$source'." -ForegroundColor Red
        return
    }
    if ($files.Count -eq 0) {
        Write-Host "No eligible files found in '$label'." -ForegroundColor Yellow
        return
    }

    $selected = @{}
    $prefix = ""
    while ($true) {
        $childTypes = @{}
        foreach ($file in $files) {
            if (-not $file.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
            $remainder = $file.Substring($prefix.Length)
            $slash = $remainder.IndexOf("/")
            if ($slash -ge 0) {
                $childTypes[$remainder.Substring(0, $slash)] = "dir"
            }
            elseif ($remainder.Length -gt 0) {
                $childTypes[$remainder] = "file"
            }
        }
        $children = @($childTypes.Keys | Sort-Object)
        $location = if ($prefix) { $prefix.TrimEnd("/") } else { "/" }
        Write-Host ""
        Write-Host ("{0}: {1} ({2} files selected)" -f $label, $location, $selected.Count)
        for ($i = 0; $i -lt $children.Count; $i++) {
            $child = [string]$children[$i]
            $number = $i + 1
            if ($childTypes[$child] -eq "dir") {
                $childPath = "$prefix$child/"
                $descendants = @($files | Where-Object { $_.StartsWith($childPath, [System.StringComparison]::OrdinalIgnoreCase) })
                $selectedCount = @($descendants | Where-Object { $selected.ContainsKey($_) }).Count
                if ($selectedCount -eq 0) { $mark = " " }
                elseif ($selectedCount -eq $descendants.Count) { $mark = "x" }
                else { $mark = "-" }
                Write-Host (" [{0}] {1} {2}/" -f $mark, $number, $child)
            }
            else {
                $filePath = "$prefix$child"
                $mark = if ($selected.ContainsKey($filePath)) { "x" } else { " " }
                Write-Host (" [{0}] {1} {2}" -f $mark, $number, $child)
            }
        }

        $command = (Read-Host $SyncConfig["sync.prompt.browser"]).Trim().ToLowerInvariant()
        if ($command -eq "..") {
            if ($prefix) {
                $prefix = $prefix.TrimEnd("/")
                $prefix = $prefix.Substring(0, $prefix.LastIndexOf("/") + 1)
            }
            else { Write-Host "Already at the root." }
            continue
        }
        if ($command -match '^o\s+(\d+)$') {
            $folderNumber = [int]$Matches[1]
            if ($folderNumber -lt 1 -or $folderNumber -gt $children.Count) {
                Write-Host "Invalid folder number." -ForegroundColor Red
            }
            elseif ($childTypes[[string]$children[$folderNumber - 1]] -ne "dir") {
                Write-Host "That entry is a file, not a folder."
            }
            else {
                $prefix += [string]$children[$folderNumber - 1] + "/"
            }
            continue
        }
        if ($command -eq "a") {
            foreach ($file in $files) { $selected[$file] = $true }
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
            if ($token.Trim() -notmatch '^(\d+)(?:-(\d+))?$') {
                $invalid = $true
                break
            }
            $start = [int]$Matches[1]
            $end = if ($Matches[2]) { [int]$Matches[2] } else { $start }
            if ($start -lt 1 -or $end -lt $start -or $end -gt $children.Count) {
                $invalid = $true
                break
            }
            for ($i = $start - 1; $i -lt $end; $i++) {
                $child = [string]$children[$i]
                if ($childTypes[$child] -eq "dir") {
                    $childPath = "$prefix$child/"
                    $descendants = @($files | Where-Object { $_.StartsWith($childPath, [System.StringComparison]::OrdinalIgnoreCase) })
                    $selectedCount = @($descendants | Where-Object { $selected.ContainsKey($_) }).Count
                    if ($selectedCount -eq $descendants.Count) {
                        foreach ($file in $descendants) { $null = $selected.Remove($file) }
                    }
                    else {
                        foreach ($file in $descendants) { $selected[$file] = $true }
                    }
                }
                else {
                    $filePath = "$prefix$child"
                    if ($selected.ContainsKey($filePath)) { $null = $selected.Remove($filePath) }
                    else { $selected[$filePath] = $true }
                }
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
            $killBat = Join-Path $Root "windows\kill_server.bat"
            if ($answer -eq "1" -and (Test-Path $killBat)) {
                & $killBat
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
        $selectedFiles = @($files | Where-Object { $selected.ContainsKey($_) })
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
            exit $LASTEXITCODE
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
    Write-Host "     $($SyncConfig['sync.title'])" -ForegroundColor Cyan
    Write-Host "=================================================="
    Write-Host " [1] $($SyncConfig['sync.choice.download'])"
    Write-Host " [2] $($SyncConfig['sync.choice.upload'])"
    Write-Host " [3] $($SyncConfig['sync.choice.select'])"
    Write-Host "=================================================="
    $Choice = Read-Host $SyncConfig["sync.prompt.choice"]
}

$src = $Root
Acquire-ScriptLock "sync"
trap { Release-ScriptLock }
Ensure-Rclone
Test-RcloneConfig

if ($Choice -eq "3") {
    Invoke-SelectiveSync $src
}
elseif ($Choice -eq "1") {
    # ----- DOWNLOAD -----
    Write-Host ""
    Write-Host "What do you want to download?" -ForegroundColor Cyan
    Write-Host " [1] $($SyncConfig['sync.source.current'])"
    Write-Host " [2] $($SyncConfig['sync.source.checkpoint'])"

    $sub = Read-Host $SyncConfig["sync.prompt.source"]
    if ($sub -ne "1" -and $sub -ne "2") {
    Write-Host "Invalid source choice." -ForegroundColor Red
    exit 1
    }
    if ($sub -eq "2") {
        Write-Host ""
        Write-Host "Fetching checkpoint list..." -ForegroundColor DarkGray
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = "Continue"  # PS 5.1: native stderr must not terminate
        $checkpoints = & $RcloneExe lsf $CheckDir --dirs-only 2>$null | Sort-Object -Descending
        $ErrorActionPreference = $prevEap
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
        $pickNum = 0
        if (-not [int]::TryParse($pick, [ref]$pickNum) -or -not $map.ContainsKey($pickNum)) {
            Write-Host "Invalid selection." -ForegroundColor Red
            exit 1
        }
        $remote = "$CheckDir/$($map[$pickNum])"
        $label = $map[$pickNum]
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
            if (Test-Path (Join-Path $Root "windows\kill_server.bat")) { & (Join-Path $Root "windows\kill_server.bat") }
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
        exit $LASTEXITCODE
    }
}
elseif ($Choice -eq "2") {
    # ----- UPLOAD -----
    Confirm-5s "About to UPLOAD local server → current/ on Drive.`nOnly different/missing files will be transferred."
    Write-Host "Previewing upload/deletion plan..." -ForegroundColor Cyan
    & $RcloneExe sync $src $CurrentPath @Excludes --dry-run --create-empty-src-dirs -P --stats-one-line
    if ($LASTEXITCODE -ne 0) {
        exit $LASTEXITCODE
    }
    $apply = Read-Host "Apply this upload and remove the Drive-only files shown above? [y/N]"
    if ($apply -notmatch '^[Yy]$') {
        Write-Host "Cancelled." -ForegroundColor Yellow
        exit 0
    }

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
        exit $LASTEXITCODE
    }
}
else {
    Write-Host "Invalid choice." -ForegroundColor Red
    exit 1
}
