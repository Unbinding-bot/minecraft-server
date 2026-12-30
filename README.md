# mc-server scripts

Fabric Minecraft server with Google Drive sync, checkpoints and restore.
Layout: `linux/` and `lib/` are the sync engines, `windows/` the batch
launchers, `config/sync.conf` the shared settings. The **whole server
folder** syncs (worlds, configs, scripts) - only re-downloadable tools
(`rclone/`, `runtime/`, `playit/`, `cloudflared/`), logs, caches and
`gdrive.env` are excluded.

## Setting up a new desktop

Quickest path - run the bootstrap script (no git needed; downloads the
scripts, installs rclone, opens `rclone config` if needed, restores from
Drive):

```bash
# Linux
curl -fsSL https://raw.githubusercontent.com/Unbinding-bot/minecraft-server/main/setup-linux.sh -o setup-linux.sh
bash setup-linux.sh            # creates ./mc-server
```

```powershell
# Windows
iwr https://raw.githubusercontent.com/Unbinding-bot/minecraft-server/main/setup-windows.ps1 -OutFile setup-windows.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File setup-windows.ps1   # creates .\mc-server
```

Or by hand:

1. Clone this repo - it is the server folder:

   ```bash
   git clone https://github.com/Unbinding-bot/minecraft-server.git mc-server
   ```

2. Give it the rclone remote. The `gdrive:` remote (with its OAuth token)
   is NOT in the repo - it lives in `~/.config/rclone/rclone.conf`
   (Windows: `%APPDATA%\rclone\rclone.conf`). Either copy that file from a
   working machine, or create the remote once:

   ```bash
   rclone config        # create a Google Drive remote named exactly: gdrive
   ```

3. **Pull before you push.** A fresh clone timestamps every file "now", so
   `autosync` would decide local-is-newer and offer to push the bare repo
   scripts over your Drive world. Do the first download as an explicit
   restore instead:

   ```bash
   ./linux/restore.sh current restore
   ```

   (Windows: `.\lib\restore.ps1 -Backup current -Action restore`)

   This downloads everything from `gdrive:mc-server/current` - world,
   configs and scripts - and overwrites the freshly cloned files. After
   this first pull, local timestamps come from Drive and `autosync` works
   normally.

4. Start the server. First start re-downloads Java, playit and cloudflared
   into `runtime/` etc. automatically (those dirs are excluded from sync):

   ```bash
   ./linux/start.sh                     # or windows\start.bat
   ./linux/start-nobackup.sh            # no checkpoints / final sync
   ```

## Daily use

| Task | Linux | Windows |
|---|---|---|
| Auto-sync (compare, pull or push) | `./linux/autosync.sh` | `windows\autosync.bat` |
| Manual sync menu | `./linux/sync.sh` | `windows\sync.bat` |
| Checkpoints (loop / now / final) | `./linux/backup.sh loop` | `windows\autosync.bat` |
| Restore from backup | `./linux/restore.sh` | `windows\restore.bat` |
| Status | `./linux/status.sh` | `windows\status.bat` |
| Preflight check | `./linux/preflight.sh` | `windows\preflight.bat` |

Settings live in `config/sync.conf` (remote name, backup interval,
retention, RAM, map port). Run the test suites with
`tests/test-scripts.sh` (also runs the Windows suite under pwsh when
available).
