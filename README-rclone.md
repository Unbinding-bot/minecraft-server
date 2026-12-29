# Minecraft Server – rclone Backup System

## One-time setup

1. **Put the new scripts** into your mc-server folder (replace the old ones).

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

On Linux, use `./start.sh` (not `start.bat`). The shell scripts are executable in Git; if that permission was lost when copying the files, run `chmod +x ./*.sh` once from this folder.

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
- Selective sync pages through the eligible source files; toggle file numbers or ranges, then choose `s` to copy. `a` selects all, `c` clears, `n`/`p` change pages, and `q` cancels. Selected-file copies do not delete destination files.
- Checkpoints are full copies of the `server/` folder (simple & safe).
- `session.lock` is automatically cleaned when the server is not running.
- The old `gdrive.env` + zip-based system is no longer used for backups.

Enjoy the much faster & smarter backups!
