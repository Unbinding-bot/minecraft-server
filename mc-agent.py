import time,json,subprocess,os,glob,shutil,urllib.request
BOT_URL="https://mincecraft-bot.onrender.com/agent/poll"
SECRET="imsolonely72"
SRV=os.path.dirname(os.path.abspath(__file__))
TMUX=['tmux','-L','mc-server','-f','/dev/null']
run=lambda:subprocess.run(['pgrep','-f','fabric-server-launch.jar'],capture_output=True).returncode==0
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
while True:
 try:
  rq=urllib.request.Request(BOT_URL,data=json.dumps({'status':'running' if run() else 'stopped'}).encode(),headers={'Content-Type':'application/json','X-Map-Secret':SECRET},method='POST')
  with urllib.request.urlopen(rq,timeout=10) as r:
   p=json.loads(r.read().decode());act,ram=p.get('action'),int(p.get('ram_gb',5))
   if act=='start' and not run():start_mc(ram)
   elif act=='stop' and run():subprocess.run(TMUX+['send-keys','-t','mc','C-c'])
   elif act=='restart':
    if run():
     subprocess.run(TMUX+['send-keys','-t','mc','C-c'])
     for _ in range(40):
      if not run():break
      time.sleep(1)
    start_mc(ram)
 except Exception:pass
 time.sleep(5)
