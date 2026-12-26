import tkinter as tk
from tkinter import messagebox
import threading,time,json,os,re,requests
from urllib.parse import urlsplit
from collections import deque
from PIL import ImageGrab,ImageOps
import pytesseract
from pathlib import Path
VERSION='0.4'
BASE=Path(__file__).resolve().parent
CFG=BASE/'settings.json'
exe=Path(os.environ.get('ProgramFiles',r'C:\Program Files'))/'Tesseract-OCR'/'tesseract.exe'
if exe.exists(): pytesseract.pytesseract.tesseract_cmd=str(exe)
root=tk.Tk(); root.title('FC온라인 디스코드 알림 v'+VERSION); root.geometry('620x490')
try: cfg=json.loads(CFG.read_text(encoding='utf8'))
except Exception: cfg={}
fields={}
for key,label,default in [('token','디스코드 웹훅 URL',''),('pattern','귓속말 판별 정규식','귓속말'),('region','감시 영역 (x1,y1,x2,y2)','')]:
 tk.Label(root,text=label).pack(anchor='w',padx=12); v=tk.StringVar(value=cfg.get(key,default)); fields[key]=v; tk.Entry(root,textvariable=v,show='*' if key=='token' else '').pack(fill='x',padx=12)
status=tk.StringVar(value='대기 중'); running=threading.Event(); worker=None
def report(s): root.after(0,lambda:status.set(s))
def values(): return {k:v.get().strip() for k,v in fields.items()}
def save():
 CFG.write_text(json.dumps(values(),ensure_ascii=False),encoding='utf8')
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
 save(); running.clear(); root.destroy()
for label,fn in [('감시 영역 선택 (주 모니터)',select),('디스코드 테스트 전송',test),('설정 저장',save)]: tk.Button(root,text=label,command=fn).pack(fill='x',padx=12,pady=3)
start_btn=tk.Button(root,command=start); start_btn.pack(fill='x',padx=12,pady=3)
stop_btn=tk.Button(root,text='감시 중지',command=stop); stop_btn.pack(fill='x',padx=12,pady=3)
buttons(False)
tk.Label(root,textvariable=status,wraplength=590).pack(padx=12,pady=8)
root.protocol('WM_DELETE_WINDOW',close); root.mainloop()
