import tkinter as tk
from tkinter import messagebox
import threading,time,json,os,re,requests,sys,subprocess,hashlib,tempfile
from urllib.parse import urlsplit
from collections import deque
from PIL import ImageGrab,ImageOps
import pytesseract
from pathlib import Path
VERSION='0.5.0'
BASE=Path(getattr(sys,'_MEIPASS',Path(__file__).resolve().parent))
DATA=Path(os.environ.get('LOCALAPPDATA',str(Path.home())))/'FCOnlineAlert'
DATA.mkdir(parents=True,exist_ok=True)
CFG=DATA/'settings.json'
exe=BASE/'ocr'/'tesseract.exe'
if not exe.exists(): exe=Path(os.environ.get('ProgramFiles',r'C:\Program Files'))/'Tesseract-OCR'/'tesseract.exe'
if exe.exists():
 pytesseract.pytesseract.tesseract_cmd=str(exe)
 os.environ['TESSDATA_PREFIX']=str(exe.parent/'tessdata')
if os.name=='nt':
 try:
  import ctypes
  ctypes.windll.shcore.SetProcessDpiAwareness(2)
 except Exception: pass
root=tk.Tk(); root.title('FC온라인 디스코드 알림 v'+VERSION); root.geometry('620x560')
try: cfg=json.loads(CFG.read_text(encoding='utf8'))
except Exception: cfg={}
fields={}
for key,label,default in [('token','디스코드 웹훅 URL',''),('pattern','귓속말 판별 정규식','귓속말'),('region','감시 영역 (x1,y1,x2,y2)','')]:
 tk.Label(root,text=label).pack(anchor='w',padx=12); v=tk.StringVar(value=cfg.get(key,default)); fields[key]=v; tk.Entry(root,textvariable=v,show='*' if key=='token' else '').pack(fill='x',padx=12)
status=tk.StringVar(value='대기 중'); running=threading.Event(); worker=None
def report(s): root.after(0,lambda:status.set(s))
def values(): return {k:v.get().strip() for k,v in fields.items()}
def save():
 tmp=CFG.with_suffix('.tmp'); tmp.write_text(json.dumps(values(),ensure_ascii=False),encoding='utf8'); os.replace(tmp,CFG)
def send(c,s):
 u=urlsplit(c['token'])
 if u.scheme!='https' or u.netloc!='discord.com' or not re.fullmatch(r'/api/webhooks/\d+/[A-Za-z0-9_-]+',u.path) or u.query or u.fragment: raise ValueError('웹훅 URL 확인')
 r=requests.post(c['token'],json={'content':s[:2000],'allowed_mentions':{'parse':[]}},timeout=12,allow_redirects=False)
 if not 200<=r.status_code<300: raise RuntimeError('Discord HTTP '+str(r.status_code))
def select():
 root.withdraw(); root.after(400,overlay)
def overlay():
 w=tk.Toplevel(root); w.attributes('-fullscreen',True); w.attributes('-alpha',.25); cv=tk.Canvas(w,bg='black',cursor='cross'); cv.pack(fill='both',expand=True); p=[]
 def down(e): p[:]=[e.x_root,e.y_root]; cv.delete('all'); cv.create_rectangle(e.x,e.y,e.x,e.y,outline='red',width=3,tags='r')
 def move(e):
  if p: cv.coords('r',p[0]-w.winfo_rootx(),p[1]-w.winfo_rooty(),e.x,e.y)
 def up(e):
  if p: fields['region'].set(','.join(map(str,[min(p[0],e.x_root),min(p[1],e.y_root),max(p[0],e.x_root),max(p[1],e.y_root)])))
  w.destroy(); root.deiconify(); save()
 cv.bind('<ButtonPress-1>',down); cv.bind('<B1-Motion>',move); cv.bind('<ButtonRelease-1>',up); w.bind('<Escape>',lambda e:(w.destroy(),root.deiconify()))
def buttons(active):
 start_btn.configure(bg='#228b45' if active else '#dddddd',text='감시 중' if active else '감시 시작',state='disabled' if active else 'normal',disabledforeground='white')
 stop_btn.configure(state='normal' if active else 'disabled')
def stop(): running.clear(); status.set('감시 중지 중...')
def loop(c,box,pat):
 seen=deque(maxlen=100); first=True
 try:
  if 'kor' not in pytesseract.get_languages(config=''): raise RuntimeError('한국어 OCR 언어팩 필요')
  if not running.is_set(): return
  send(c,'FC온라인 귓속말 감시가 시작되었습니다. (자동 연결 테스트)')
  while running.is_set():
   im=ImageOps.autocontrast(ImageOps.grayscale(ImageGrab.grab(bbox=box,all_screens=True))); im=im.resize((im.width*2,im.height*2))
   raw=pytesseract.image_to_string(im,lang='kor+eng',config='--psm 6',timeout=15)
   lines=[' '.join(x.split()) for x in raw.splitlines() if pat.search(x)]
   for line in lines:
    if line not in seen:
     if not first: send(c,'FC온라인 귓속말 감지 (OCR)\n'+line)
     seen.append(line)
   first=False; report('감시 중 / '+(' / '.join(lines)[-130:] or '일치 없음')); time.sleep(2)
  report('감시 중지됨')
 except Exception as e: report('중단: '+(type(e).__name__ if isinstance(e,requests.RequestException) else str(e).replace(c['token'],'[웹훅]')))
 finally:
  running.clear(); root.after(0,lambda:buttons(False))
def start():
 global worker
 if worker and worker.is_alive(): return
 c=values()
 try:
  box=tuple(map(int,c['region'].split(','))); assert len(box)==4 and box[2]>box[0] and box[3]>box[1]; pat=re.compile(c['pattern']); assert c['token'] and c['pattern']; save()
 except Exception: messagebox.showerror('설정 오류','웹훅 URL, 감시 영역, 판별식을 확인하세요.'); return
 running.set(); buttons(True); status.set('연결 테스트 중...'); worker=threading.Thread(target=loop,args=(c,box,pat),daemon=True); worker.start()
def test():
 c=values(); save()
 def job():
  try: send(c,'FC온라인 알림 연결 테스트'); report('테스트 전송 성공')
  except Exception as e: report('전송 실패: '+type(e).__name__)
 threading.Thread(target=job,daemon=True).start()
def close():
 try: save()
 except OSError:
  if not messagebox.askyesno('설정 저장 실패','설정을 저장하지 못했습니다. 종료할까요?'): return
 running.clear(); root.destroy()

REPO='zzzizzzi80-tech/fifa'
checking=False
def version_tuple(s):
 return tuple(map(int,s.lstrip('v').split('.')))
def check_update(automatic=False):
 global checking
 if checking: return
 checking=True
 update_btn.configure(state='disabled')
 update_status.set('업데이트 확인 중...')
 def job():
  try:
   r=requests.get('https://api.github.com/repos/'+REPO+'/releases/latest',timeout=15)
   if r.status_code==404:
    root.after(0,lambda:finish_check('현재 공개된 업데이트가 없습니다.')); return
   r.raise_for_status()
   rel=r.json(); tag=rel['tag_name']
   if not re.fullmatch(r'v\d+\.\d+\.\d+',tag): raise ValueError('버전 정보 오류')
   if version_tuple(tag)<=version_tuple(VERSION):
    root.after(0,lambda:finish_check('최신 버전입니다.')); return
   expected='https://github.com/'+REPO+'/releases/download/'+tag+'/FIFA_Alert_Setup.exe'
   asset=next(a for a in rel['assets'] if a['name']=='FIFA_Alert_Setup.exe' and a['browser_download_url']==expected)
   digest=asset.get('digest') or ''
   if not re.fullmatch(r'sha256:[0-9a-f]{64}',digest): raise ValueError('업데이트 무결성 정보 없음')
   root.after(0,lambda:offer_update(tag,expected,digest[7:]))
  except Exception:
   root.after(0,lambda:finish_check('업데이트 확인 실패. 기존 버전 사용 가능.'))
 threading.Thread(target=job,daemon=True).start()
def finish_check(text):
 global checking
 checking=False; update_btn.configure(state='normal'); update_status.set(text)
def offer_update(tag,url,digest):
 if worker and worker.is_alive(): finish_check(tag+' 업데이트 가능 (감시 중지 후 확인)'); return
 if not messagebox.askyesno('업데이트',tag+' 버전이 있습니다. 내려받고 설치할까요?'):
  finish_check(tag+' 업데이트 가능'); return
 update_status.set('설치 파일 다운로드 중...')
 start_btn.configure(state='disabled')
 def job():
  try:
   folder=Path(tempfile.mkdtemp(prefix='FCOnlineAlert-'))
   target=folder/'FIFA_Alert_Setup.exe'; h=hashlib.sha256(); size=0
   with requests.get(url,stream=True,timeout=(15,60)) as r:
    r.raise_for_status()
    with target.open('wb') as f:
     for chunk in r.iter_content(1024*256):
      size+=len(chunk)
      if size>300*1024*1024: raise ValueError('설치 파일 크기 초과')
      h.update(chunk); f.write(chunk)
   if h.hexdigest()!=digest: target.unlink(missing_ok=True); raise ValueError('해시 검증 실패')
   root.after(0,lambda:launch_update(target))
  except Exception:
   root.after(0,lambda:update_failed())
 threading.Thread(target=job,daemon=True).start()
def update_failed():
 start_btn.configure(state='normal'); finish_check('다운로드 또는 검증 실패. 기존 버전 유지.')
def launch_update(target):
 try:
  save(); subprocess.Popen([str(target)],cwd=str(target.parent))
 except OSError: update_failed(); return
 root.destroy()
for label,fn in [('감시 영역 선택 (주 모니터)',select),('디스코드 테스트 전송',test),('설정 저장',save)]: tk.Button(root,text=label,command=fn).pack(fill='x',padx=12,pady=3)
start_btn=tk.Button(root,command=start); start_btn.pack(fill='x',padx=12,pady=3)
stop_btn=tk.Button(root,text='감시 중지',command=stop); stop_btn.pack(fill='x',padx=12,pady=3)
buttons(False)
tk.Label(root,textvariable=status,wraplength=590).pack(padx=12,pady=8)
update_status=tk.StringVar(value='업데이트 확인 대기')
update_btn=tk.Button(root,text='최신 버전 확인',command=check_update); update_btn.pack(fill='x',padx=12,pady=3)
tk.Label(root,textvariable=update_status,wraplength=590).pack(padx=12,pady=4)
root.protocol('WM_DELETE_WINDOW',close)
root.after(1000,lambda:check_update(True))
root.mainloop()
