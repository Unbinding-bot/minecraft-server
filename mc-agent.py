import time,json,subprocess,os,glob,shutil,urllib.request
BOT_URL="https://mincecraft-bot.onrender.com/agent/poll"
# Secret lives outside the repo: $HOME/.config/mc-agent/secret (or MC_AGENT_SECRET env)
SECRET=os.environ.get("MC_AGENT_SECRET") or next(
 (open(p).read().strip() for p in [os.path.expanduser("~/.config/mc-agent/secret")] if os.path.isfile(p)), "")
SRV=os.path.dirname(os.path.abspath(__file__))
JAR=os.path.join(SRV,'server','fabric-server-launch.jar')
TMUX=['tmux','-L','mc-server','-f','/dev/null']
def run():
 # Scope to this folder's jar path so other servers on the box don't confuse us
 try:
  out=subprocess.run(['pgrep','-fa','fabric-server-launch.jar'],capture_output=True,text=True).stdout
  return any(JAR in l for l in out.splitlines())
 except Exception:
  return False
def log(m):print(time.strftime('[%Y-%m-%d %H:%M:%S] '),m,flush=True)
def open_win():
 e=os.environ.copy();rt=f'/run/user/{os.getuid()}'
 e.setdefault('XDG_RUNTIME_DIR',rt);e.setdefault('DBUS_SESSION_BUS_ADDRESS',f'unix:path={rt}/bus');e.setdefault('DISPLAY',':0')
 wl=sorted(glob.glob(f'{rt}/wayland-[0-9]*'))
 if wl:e['WAYLAND_DISPLAY']=os.path.basename(wl[-1])
 for t,a in [('konsole',['konsole','--separate','-e']+TMUX+['attach','-t','mc']),('ptyxis',['ptyxis','--new-window','--']+TMUX+['attach','-t','mc'])]:
  if shutil.which(t):subprocess.Popen(a,env=e,start_new_session=True);return
def start_mc(r):
 subprocess.run(TMUX+['kill-session','-t','mc'],capture_output=True)
 subprocess.run(TMUX+['new-session','-d','-s','mc',f"cd '{SRV}' && ./start.sh"]);time.sleep(0.4)
 subprocess.run(TMUX+['send-keys','-t','mc',str(r),'C-m']);time.sleep(0.4);open_win()
last_start=0  # debounce: server takes a while to appear after start; don't re-send 'start'
while True:
 try:
  if not SECRET:log("no secret found — set MC_AGENT_SECRET or ~/.config/mc-agent/secret");time.sleep(30);continue
  running=run()
  rq=urllib.request.Request(BOT_URL,data=json.dumps({'status':'running' if running else 'stopped'}).encode(),headers={'Content-Type':'application/json','X-Map-Secret':SECRET},method='POST')
  with urllib.request.urlopen(rq,timeout=10) as r:
   p=json.loads(r.read().decode());act=p.get('action');ram=p.get('ram_gb',5)
   try:ram=int(ram)
   except (TypeError,ValueError):ram=5
   if act=='start' and not running and time.time()-last_start>120:
    log("start");last_start=time.time();start_mc(ram)
   elif act=='stop' and running:
    log("stop");subprocess.run(TMUX+['send-keys','-t','mc','C-c'])
   elif act=='restart':
    log("restart");last_start=time.time()
    if running:
     subprocess.run(TMUX+['send-keys','-t','mc','C-c'])
     for _ in range(120):
      if not run():break
      time.sleep(1)
    start_mc(ram)
 except Exception as e:log(f"poll error: {e}")
 time.sleep(5)
