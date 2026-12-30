# mc-server scripts

Fabric Minecraft server with Google Drive sync, checkpoints and restore.
Layout: `linux/` and `lib/` are the sync engines, `windows/` the batch
launchers, `config/sync.conf` the shared settings. The **whole server
folder** syncs (worlds, configs, scripts, the playit tunnel identity) -
only re-downloadable binaries (`rclone/`, `runtime/`, `cloudflared/`,
playit executables), logs, caches and secrets (`gdrive.env`) are excluded.

## Setting up a new desktop

Quickest path - run the bootstrap script (no git needed):

```bash
# Linux - the repo is PRIVATE, so anonymous downloads fail. Download the
# zip from GitHub in a browser (Code -> Download ZIP), then run the setup
# script from an existing copy with:
bash setup-linux.sh -z minecraft-server-main.zip   # creates ./mc-server
# (or set GITHUB_TOKEN to have it download the zip itself)
```

```powershell
# Windows - the repo is PRIVATE, so anonymous downloads fail. Download the
# zip from GitHub in a browser (Code -> Download ZIP), then either run the
# setup script from an existing copy, or unpack the zip as mc-server yourself.
powershell -NoProfile -ExecutionPolicy Bypass -File setup-windows.ps1 -Zip minecraft-server-main.zip
```

Or by hand:

1. **Get the scripts.** Either `git clone
   https://github.com/Unbinding-bot/minecraft-server.git mc-server` or
   download the zip from GitHub and unpack it as your `mc-server` folder.
   The folder IS the server folder - everything lives inside it.

2. **rclone setup** (one-time per machine). The sync engines download the
   portable rclone *binary* into `mc-server/rclone/` automatically, but the
   *remote* - the named connection to your Google Drive, including its
   OAuth token - is per-user config stored OUTSIDE the repo, in
   `~/.config/rclone/rclone.conf` (Linux) or `%APPDATA%\rclone\rclone.conf`
   (Windows). Two ways to get it:

   - **Copy it from a machine that already works** (simplest, no browser):
     copy that file to the same path on the new machine.
   - **Create it fresh**: run `mc-server/rclone/rclone config` (or any
     installed rclone) and answer exactly like this:

     | Prompt | Answer | Why |
     |---|---|---|
     | `n/s/q>` (new remote) | `n` | new connection |
     | `name>` | `gdrive` | **exactly this, lowercase** - `config/sync.conf` sets `remote_base=gdrive:mc-server` and every engine checks this name exists |
     | `Storage>` | `drive` | Google Drive |
     | `client_id>` | *Enter* (empty) | rclone's built-in app ID is fine |
     | `client_secret>` | *Enter* (empty) | same |
     | `scope>` | `1` | full read/write - restores download AND backups upload |
     | `service_account_file>` | *Enter* (empty) | not used |
     | `Edit advanced config?` | `n` | defaults are right |
     | `Use auto config?` | `y` | opens a browser for the Google sign-in (headless/SSH boxes: answer `n` and follow the paste-a-URL flow instead) |
     | browser | sign into the Google account that owns the server Drive | this grants the token |
     | `Keep this "gdrive" remote?` | `y` | |
     | `q/s/c>` | `q` | quit config |

     The remote name matters - the engines verify the `gdrive` remote
     exists before doing anything and refuse to run otherwise.

   The token in `rclone.conf` is what grants Drive access; the
   `gdrive.env` file inside the repo folder is separate and excluded from
   sync on purpose.

3. **Pull before you push.** A fresh clone timestamps every file "now", so
   `autosync` would decide local-is-newer and offer to push the bare repo
   scripts over your Drive world. Do the first download as an explicit
   restore instead:

   ```bash
   ./linux/restore.sh current restore
   ```

   (Windows: `.\lib\restore.ps1 -Backup current -Action restore`)

   This downloads everything from `gdrive:mc-server/current` - world,
   configs, scripts, `playit.toml` - and overwrites the freshly cloned
   files. After this first pull, local timestamps come from Drive and
   `autosync` behaves.

4. **Start the server** (first start downloads Java, playit and cloudflared
   automatically into `runtime/` etc. - those dirs are excluded from sync):

   ```bash
   ./linux/start.sh                     # or windows\start.bat
   ./linux/start-nobackup.sh            # no checkpoints / final sync
   ```

`playit.toml` syncs with everything else, so the tunnel comes back with
the same address on any machine. If it is your first ever machine (no
Drive backup yet), delete `playit.toml` and run playit once to claim a
new tunnel.

## The scripts

### Launchers
| Script | What it does |
|---|---|
| `linux/start.sh` / `windows/start.bat` | Full start: quick autosync check, RAM prompt, checkpoint loop in background, Java 21 auto-download, playit + squaremap tunnels, graceful stop with final-sync prompt. |
| `linux/start-nobackup.sh` / `windows/start-nobackup.bat` | Same, but forces autosync, checkpoints and final sync OFF. Use when a big upload is in flight or you just don't want Drive touched. |
| `linux/kill_server.sh` / `windows/kill_server.bat` | Kill the java server and its helper processes; removes `session.lock` only after confirming the server is dead. |

### Sync engines (Linux in `linux/`, Windows in `lib/`)
| Script | What it does |
|---|---|
| `autosync` | Non-interactive compare: newest local vs newest remote file. Whichever side is newer wins; pull runs rclone sync into the server, push runs a `--dry-run` preview then a real push. Takes a lock so it never overlaps itself. Run by schedulers/cron and by `start.sh` at launch. |
| `backup` | Checkpoint system. `backup.sh loop` snapshots the world to `gdrive:mc-server/checkpoints/` every `backup.interval_minutes`, keeping `backup.retention_count` of them; `final` uploads the whole folder to `current/` and verifies it. |
| `sync` | Interactive menu: pick upload, download, or diff view. Upload runs `--dry-run` first, shows you what would change, then asks before the real sync. |
| `restore` | Interactive (or fully scripted) restore: lists `current/` + checkpoints, shows what differs, then syncs the chosen backup DOWN into the local folder. This is the "new machine" or "world got corrupted" tool. |

### Utilities
| Script | What it does |
|---|---|
| `status` | One-screen status: server running, session.lock state, world size, disk space, last log lines. |
| `preflight` | Pre-flight check: config valid, rclone present, remote reachable, playit/cloudflared files where expected. Run this after setup if anything feels off. |
| `schedule` | Installs/removes the cron (Linux) or scheduled task (Windows) entry that runs `autosync` periodically. |

### Setup
| Script | What it does |
|---|---|
| `setup-linux.sh` / `setup-windows.ps1` | New-desktop bootstrap, no git needed: downloads this repo as a zip, installs portable rclone, opens `rclone config` if the `gdrive` remote is missing, then runs the restore-first pull. Target folder defaults to `./mc-server` next to wherever you run it. |

## Configuration

`config/sync.conf` is read by everything:

- `remote_base` - the rclone remote + folder (`gdrive:mc-server`). The
  remote part must match what you created in `rclone config`.
- `backup.interval_minutes`, `backup.retention_count` - checkpoint loop.
- `startup.default_ram_gb`, `startup.autosync`, `startup.checkpoint_loop`,
  `startup.final_sync_prompt` - launcher defaults.
- `map.web_port` - squaremap web port.
- `exclude=...` lines - rclone patterns for what never syncs.

Run the test suites with `tests/test-scripts.sh` (also runs the Windows
suite under pwsh when available).
