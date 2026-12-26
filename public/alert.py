import tkinter as tk
from tkinter import messagebox
import threading,time,json,os,re,requests
from urllib.parse import urlsplit
from collections import deque
from PIL import ImageGrab,ImageOps
import pytesseract
from pathlib import Path
from idle_input import ActivityTimer, WindowsActivity
VERSION='0.5.3 (공개 자동 업데이트)'
BASE=Path(__file__).resolve().parent
CFG=BASE/'settings.json'
exe=Path(os.environ.get('ProgramFiles',r'C:\Program Files'))/'Tesseract-OCR'/'tesseract.exe'
if exe.exists(): pytesseract.pytesseract.tesseract_cmd=str(exe)
root=tk.Tk(); root.title('FC온라인 디스코드 알림 v'+VERSION); root.geometry('620x550')
try: cfg=json.loads(CFG.read_text(encoding='utf8'))
except Exception: cfg={}
fields={}
for key,label,default in [('token','디스코드 웹훅 URL',''),('pattern','귓속말 판별 정규식','귓속말'),('region','감시 영역 (x1,y1,x2,y2)','')]:
 tk.Label(root,text=label).pack(anchor='w',padx=12); v=tk.StringVar(value=cfg.get(key,default)); fields[key]=v; tk.Entry(root,textvariable=v,show='*' if key=='token' else '').pack(fill='x',padx=12)
status=tk.StringVar(value='대기 중'); running=threading.Event(); worker=None
keepalive_enabled=tk.BooleanVar(value=cfg.get('keepalive',False) is True)
keepalive_status=tk.StringVar(value='자리비움 방지: 대기 중')
activity_timer=ActivityTimer()
activity=None
last_activity_text=''
def report(s): root.after(0,lambda:status.set(s))
def values(): return {k:v.get().strip() for k,v in fields.items()}
def save():
 c=values(); c['keepalive']=keepalive_enabled.get()
 CFG.write_text(json.dumps(c,ensure_ascii=False),encoding='utf8')
def confirm_keepalive():
 if keepalive_enabled.get():
  ok=messagebox.askyesno('자리비움 방지 사용 확인',
   '이 기능은 5분 이상 입력이 없을 때 FC온라인 창에 Shift를 한 번 입력합니다.\n\n'
   '반복 자동 조작은 게임 운영정책 위반으로 판단될 수 있습니다. '
   '실제 온라인 유지 효과는 확인되지 않았습니다. 대기실에서만 사용하고 경기 전에 반드시 감시를 중지하세요.\n\n'
   '개인용 옵션을 활성화하시겠습니까?')
  if not ok: keepalive_enabled.set(False)
 save()
 keepalive_status.set('자리비움 방지: 감시 시작 시 작동' if keepalive_enabled.get() else '자리비움 방지: 꺼짐')
def start_activity():
 global activity,last_activity_text
 activity_timer.stop(); activity=None; last_activity_text=''
 if not keepalive_enabled.get():
  keepalive_status.set('자리비움 방지: 꺼짐'); return
 try:
  activity=WindowsActivity()
  activity_timer.start(time.monotonic())
  keepalive_status.set('자리비움 방지: 5분 무입력 대기')
 except Exception as e:
  keepalive_status.set('자리비움 방지 오류: '+str(e))
def stop_activity():
 global activity
 activity_timer.stop(); activity=None
 keepalive_status.set('자리비움 방지: 중지')
def activity_tick():
 global last_activity_text
 if running.is_set() and activity is not None and activity_timer.deadline is not None:
  try:
   state,value=activity_timer.check(time.monotonic(),activity.idle_seconds(),
     activity.foreground_game,lambda hwnd: running.is_set() and activity.send_shift(hwnd))
   if state=='sent':
    last_activity_text=' / 최근 전송 '+time.strftime('%H:%M:%S')+' ('+str(value)+'회)'
    keepalive_status.set('Shift 입력 전송'+last_activity_text)
   elif state=='waiting':
    keepalive_status.set('자리비움 방지: 무입력 유지 시 다음 입력까지 '+f'{value//60}:{value%60:02d}'+last_activity_text)
   elif state=='no_game':
    keepalive_status.set('자리비움 방지: FC온라인 창 활성화 대기'+last_activity_text)
   elif state=='skipped':
    keepalive_status.set('자리비움 방지: 입력 조건 변경, 대기'+last_activity_text)
  except Exception as e:
   activity_timer.stop()
   keepalive_status.set('자리비움 방지 중단: '+str(e))
 root.after(1000,activity_tick)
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
 keepalive_check.configure(state='disabled' if active else 'normal')
 if not active: stop_activity()
def stop(): running.clear(); stop_activity(); status.set('감시 중지 중...')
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
 running.set(); buttons(True); status.set('연결 테스트 중...'); worker=threading.Thread(target=loop,args=(c,box,pat),daemon=True); start_activity(); worker.start()
def test():
 c=values(); save()
 def job():
  try: send(c,'FC온라인 알림 연결 테스트'); report('테스트 전송 성공')
  except Exception as e: report('전송 실패: '+type(e).__name__)
 threading.Thread(target=job,daemon=True).start()
def close():
 save(); running.clear(); stop_activity(); root.destroy()
for label,fn in [('감시 영역 선택 (주 모니터)',select),('디스코드 테스트 전송',test),('설정 저장',save)]: tk.Button(root,text=label,command=fn).pack(fill='x',padx=12,pady=3)
keepalive_check=tk.Checkbutton(root,text='자리비움 방지 (5분 무입력 시 Shift 1회 · 대기실 전용)',variable=keepalive_enabled,command=confirm_keepalive)
keepalive_check.pack(anchor='w',padx=12,pady=4)
start_btn=tk.Button(root,command=start); start_btn.pack(fill='x',padx=12,pady=3)
stop_btn=tk.Button(root,text='감시 중지',command=stop); stop_btn.pack(fill='x',padx=12,pady=3)
buttons(False)
tk.Label(root,textvariable=status,wraplength=590).pack(padx=12,pady=8)
tk.Label(root,textvariable=keepalive_status,wraplength=590,fg='#185b35').pack(padx=12,pady=4)
root.after(1000,activity_tick)
root.protocol('WM_DELETE_WINDOW',close); root.mainloop()
