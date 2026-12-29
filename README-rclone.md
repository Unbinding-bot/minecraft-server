# Minecraft Server – rclone Backup System

## One-time setup

1. **Put the scripts and shared config files** into your mc-server folder (replace the old ones). Keep `sync.conf`, `sync-config.sh`, and `sync-config.ps1` beside the scripts.

2. **Create the rclone remote** (only once):

   ```bat
   :: Windows
   .\rclone\rclone.exe config
   ```

   or

   ```bash
   # Linux
   ./rclone/rclone config
   ```

   - Choose `n` (new remote)
   - Name it exactly: **gdrive**
   - Storage: Google Drive
   - Follow the browser login
   - Accept defaults for the rest

3. The first time any script runs it will automatically download the portable rclone binary into the `rclone/` folder.

## New scripts

| Script            | What it does |
|-------------------|--------------|
| `start.bat` / `start.sh` | Starts the server + background checkpoints (every 10 min, keeps last 3) + final sync on clean stop |
| `backup.ps1` / `backup.sh` | Core backup engine (`loop` / `final` / `checkpoint`) |
| `sync.bat` / `sync.ps1` / `sync.sh` | Manual **1 = Download** / **2 = Upload** / **3 = Select files to copy** |
| `restore.bat` / `restore.ps1` / `restore.sh` | Browse backups, show per-file diffs + timestamps, restore any of them |
| `autosync.bat` / `autosync.ps1` / `autosync.sh` | Automatically decides whether to push or pull based on newest file times |
| `preflight.bat` / `preflight.ps1` / `preflight.sh` | Check Java, server folders, launcher, world, and rclone configuration |
| `status.bat` / `status.ps1` / `status.sh` | Show server, lock, world size, disk, and recent log status |
| `test-scripts.sh` | Run local Linux syntax, config, missing-folder, and auto-sync safety tests |
| `schedule.bat` / `schedule.ps1` / `schedule.sh` | Install or remove automatic checkpoint scheduling |

On Linux, use `./start.sh` (not `start.bat`). The shell scripts are executable in Git; if that permission was lost when copying the files, run `chmod +x ./*.sh` once from this folder.

Shared remote, exclude rules, and sync/restore menu labels live in `sync.conf`; edit those values there so both platforms stay in sync.
The scripts stop with an explicit error if the required `server/` folder is missing, preventing uploads or restores from accidentally treating the scripts folder as server data.

## Drive layout

```
gdrive:mc-server/
├── current/                  ← always the latest state
└── checkpoints/
    ├── 2026-12-29_19-40/     ← full snapshots (only newest 3 kept)
    ├── ...
    └── ...
```

## Notes

- All transfers are **incremental** – only changed/missing files are uploaded or downloaded.
- Downloads and restores preserve local-only files; uploads and backups synchronize the Drive destination to match the local source.
- Auto-sync previews the selected direction and asks before copying. It uses non-deleting copies, so files found only on the destination are preserved.
- `kill_server.sh` / `kill_server.bat` only stop Minecraft and helper processes associated with this server folder.
- Selective sync opens a folder browser. Toggle a number or range to select files/folders; selecting a folder includes everything underneath it. Folders show `[x]` when fully selected and `[-]` when only some contents are selected. Use `o N` to open a folder, `..` to go up, `a` to select all, `c` to clear, `s` to copy, and `q` to cancel. Selected-file copies do not delete destination files.
- Checkpoints are full copies of the `server/` folder (simple & safe).
- `session.lock` is automatically cleaned when the server is not running.
- The old `gdrive.env` + zip-based system is no longer used for backups.

Enjoy the much faster & smarter backups!
