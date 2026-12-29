# Minecraft Server Management Scripts

This folder contains cross-platform launchers, backups, restore tools, and server
management scripts for a Fabric Minecraft server. Windows scripts use `.bat` and
PowerShell; Linux scripts use Bash. Both platforms share `sync.conf` for remote
paths, exclusions, backup timing, startup behavior, and menu labels.

## Requirements

### Windows

- Windows 10 or 11
- PowerShell 5.1 or newer
- Java 21, or internet access for `start.bat` to download it
- `curl` is not required; PowerShell downloads rclone and Java

### Linux

- Bash
- Java 21, or internet access for `start.sh` to download it
- `curl`, `tar`, `unzip`, `find`, `pgrep`, and standard core utilities
- Python 3 for the auto-sync timestamp parser

## Folder layout

The scripts expect this layout:

```text
server/
  fabric-server-launch.jar
  world/
  server.properties
  ...server files...
playit/
runtime/
rclone/
sync.conf
sync-config.sh
sync-config.ps1
logs/
```

The scripts stop with an error if `server/` is missing. They do not fall back to
the repository root, preventing an accidental whole-folder upload or restore.

## One-time rclone setup

1. Start from the folder containing the scripts.
2. Configure rclone:

   **Windows**

   ```bat
   .\rclone\rclone.exe config
   ```

   **Linux**

   ```bash
   ./rclone/rclone config
   ```

3. Create a remote named exactly `gdrive`.
4. Select Google Drive and complete the browser login.
5. Accept the remaining defaults.

The scripts download their portable rclone binary automatically if it is missing.
The remote base is set by `remote_base` in `sync.conf`.

## Shared configuration

Edit `sync.conf` to change:

- `remote_base`: rclone destination, default `gdrive:mc-server`
- `exclude=*`: rclone exclusion patterns
- `backup.interval_minutes`: minutes between automatic checkpoints, 1 to 1440,
  default `10`
- `backup.retention_count`: checkpoints kept on Drive, 1 to 100, default `3`
- `startup.default_ram_gb`: RAM preset used when you press Enter at the RAM
  prompt, 1 to 64, default `4`
- `startup.autosync`: run the quick auto-sync check on start, default `true`
- `startup.checkpoint_loop`: start the background checkpoint loop, default
  `true`
- `startup.final_sync_prompt`: offer the final `current/` upload after a clean
  stop, default `true`
- `map.web_port`: local port cloudflared tunnels for the squaremap quick tunnel,
  1 to 65535, default `8080` (must match `server.properties` `http-port`)
- `sync.*`: sync menu text
- `restore.*`: restore menu text

`sync-config.sh` reads the file in Bash. `sync-config.ps1` reads the same file in
PowerShell. Keep all three files beside the scripts.

Invalid values stop the scripts: whole-number settings must parse as integers
within their bounds, and toggle settings accept only `true` or `false`. Omitting
an optional setting falls back to the default.

Example:

```text
remote_base=gdrive:mc-server
backup.interval_minutes=15
startup.default_ram_gb=6
exclude=logs/**
exclude=session.lock
```

## Script reference

| Windows | Linux | Purpose |
|---|---|---|
| `start.bat` | `start.sh` | Start Java, Playit, Cloudflare if present, backup loop, and Minecraft |
| `kill_server.bat` | `kill_server.sh` | Stop server/helper processes owned by this server folder |
| `sync.bat` | `sync.sh` | Full download, full upload preview, or selective file copy |
| `restore.bat` | `restore.sh` | Compare and restore `current/` or a checkpoint |
| `backup.ps1` | `backup.sh` | Create checkpoints or sync `current/` |
| `autosync.bat` | `autosync.sh` | Compare timestamps and offer a confirmed, non-destructive transfer |
| `preflight.bat` | `preflight.sh` | Check server files, Java, disk prerequisites, and rclone |
| `status.bat` | `status.sh` | Show server state, locks, world size, disk, and recent logs |
| `schedule.bat` | `schedule.sh` | Install or remove automatic checkpoints |
| `test-scripts.bat` | `test-scripts.sh` | Run test suites and write reports |

PowerShell implementations are available alongside the launchers:

- `backup.ps1`
- `autosync.ps1`
- `sync.ps1`
- `restore.ps1`
- `preflight.ps1`
- `status.ps1`
- `schedule.ps1`
- `test-scripts.ps1`
- `sync-config.ps1`

## Starting the server

### Windows

```bat
start.bat
```

The launcher:

1. Runs quick auto-sync when `autosync.ps1` exists.
2. Finds Java 21 in Adoptium, standard JDK folders, portable runtime, or `PATH`.
3. Downloads Java 21 if necessary.
4. Starts the backup loop.
5. Starts the bundled Playit and Cloudflare tools when present.
6. Starts `server/fabric-server-launch.jar`.
7. Uploads final state after a clean stop.

### Linux

```bash
chmod +x ./*.sh
./start.sh
```

The Linux launcher uses the Java command-line FIFO for server input and sends
`stop` when interrupted.

## Stopping the server

Use the normal stop workflow rather than an immediate process kill:

**Windows**

```bat
kill_server.bat
```

**Linux**

```bash
./kill_server.sh
```

The Linux version sends the Minecraft `stop` command where the FIFO is available,
waits briefly, then stops only processes associated with this server directory.
It removes stale session locks only when this server process is not running.

## Sync menu

Run:

**Windows**

```bat
sync.bat
```

**Linux**

```bash
./sync.sh
```

Options:

1. **Download:** copy missing or changed files from `current/` or a checkpoint.
2. **Upload:** preview and apply a full mirror of the local server to `current/`.
3. **Selective copy:** choose files and folders for one-way transfer.

### Selective folder browser

Commands:

- Number or `1,3-5`: toggle files/folders
- `o N`: open folder number `N`
- `..`: go to the parent folder
- `a`: select everything
- `c`: clear all selections
- `s`: copy selected files
- `q`: cancel

Folder markers:

- `[ ]` no files selected
- `[x]` all files selected
- `[-]` some files selected

Selecting a folder selects every file below it. Selecting it again clears all
selected files below it. Selective copies are non-destructive: destination-only
files are preserved.

## Restore menu

Run `restore.bat` or `restore.sh`.

You can:

- Restore `current/`
- Restore a checkpoint
- Show content, size, and timestamp differences
- Download only missing or changed files

Restore uses copy rather than mirror-sync, so local-only files are preserved.

## Backup and checkpoint behavior

The Drive layout is:

```text
gdrive:mc-server/
├── current/
└── checkpoints/
    ├── 2026-12-29_19-40/
    └── ...
```

Backups:

- Exclude logs, crash reports, cache, Fabric processed files, rclone, runtime,
  tunnels, temporary sync files, and `session.lock`
- Keep the newest checkpoints per `backup.retention_count` (default 3)
- Checkpoint every `backup.interval_minutes` (default 10)
- Remove stale `session.lock` files only when the server is stopped
- Verify checkpoint and `current/` uploads after they finish

Direct modes:

```bash
./backup.sh checkpoint
./backup.sh final
./backup.sh loop
```

Windows equivalent:

```powershell
powershell -File .\backup.ps1 -Mode checkpoint
powershell -File .\backup.ps1 -Mode final
powershell -File .\backup.ps1 -Mode loop
```

## Auto-sync

Auto-sync compares the newest local and remote timestamps. If a likely newer side
is found, it:

1. Prints the selected local or Drive direction.
2. Runs a dry-run preview.
3. Stops or prompts for server shutdown when downloading.
4. Requires confirmation before copying.

Auto-sync uses non-destructive `copy` operations. It never removes destination
files. It is not a timestamp conflict resolver; if both sides contain independent
changes, review the diff and use the selective sync menu.

## Preflight and status

Run preflight before startup or after restoring the server:

```bash
./preflight.sh
```

```bat
preflight.bat
```

Preflight checks:

- Required `server/` folder
- `server/fabric-server-launch.jar`
- `server/world/`
- Java 21
- Portable rclone
- `gdrive:` remote configuration

Status shows server running state, lock state, world size, available disk, and
recent log lines:

```bash
./status.sh
```

```bat
status.bat
```

## Scheduling checkpoints

Run:

```bash
./schedule.sh
```

or:

```bat
schedule.bat
```

Choices are 30 minutes, hourly, every six hours, or remove the schedule.

Linux uses cron. Windows uses Task Scheduler.

## Locks and logging

Sync, restore, backup, and auto-sync operations create short-lived lock files so
two copies do not run concurrently.

Linux locks use `/tmp/mc-server-*.lock`. Windows locks use
`%TEMP%\mc-server-*.lock`.

Script events are appended to:

```text
logs/mc-server.log
```

Scheduler output is written to:

```text
logs/scheduler.log
```

## Test suites

Linux:

```bash
chmod +x test-scripts.sh
./test-scripts.sh
```

Windows:

```bat
test-scripts.bat
```

The Linux suite checks Bash syntax, shared config, config validation (bad
values are rejected), missing-server guards, and auto-sync copy behavior. The
Windows suite checks PowerShell parsing, shared config, config validation,
server guards, batch wrappers, high-risk invariant strings, and management-tool
presence.

Reports:

```text
logs/linux-test-results.txt
logs/windows-test-results.txt
logs/windows-test-transcript.txt
```

The `logs/` directory is ignored by Git.

## Troubleshooting

### `gdrive: mc-server` remote is missing

Run rclone config and create a remote named exactly `gdrive`.

### Server folder is missing

Ensure `server/fabric-server-launch.jar` and `server/world/` exist. The scripts
will stop rather than treating the repository folder itself as the server.

### Java 21 is missing

Run `preflight.sh` or `preflight.bat`, then use `start.sh` or `start.bat`.
Java can be downloaded into `runtime/`.

### A transfer appears to copy the wrong files

Use a dry run or `rclone check` before applying. For selective control, use the
folder browser in the sync menu.

### A restore seems incomplete

Restore copy operations preserve local-only files. Run the detailed difference
option to review exactly what exists on Drive and locally.

### A server is running while uploading

The scripts stop lock cleanup for active processes and warn before live
uploads. Stop the server for a consistent world backup.

### An operation reports that a lock is already held

Check for another active sync/backup process. Stale locks should be removed only
after confirming no operation is running.

## Safety summary

- Server folder guard before file transfers
- Auto-sync uses previews and confirmation
- Selective and restore transfers preserve local-only files
- Full upload explicitly previews and confirms deletions
- Checkpoints and final state are verified after upload
- Session locks are removed only when the server is stopped
- Operation locks prevent concurrent transfer work
