import ctypes
from ctypes import wintypes
from collections import deque, defaultdict
import json
import os
from pathlib import Path
import queue
import re
import shutil
import sys
import threading
import time
import tkinter as tk
from tkinter import messagebox
from urllib.parse import urlsplit

import requests
from PIL import ImageGrab, ImageOps
import pytesseract
from idle_input import ActivityTimer, WindowsActivity
import updater

VERSION='0.6.1'
BASE = Path(getattr(sys, '_MEIPASS', Path(__file__).resolve().parent))
DATA = BASE
CFG = DATA / 'settings.json'
LEGACY_CFG = Path(os.environ.get('LOCALAPPDATA', str(Path.home()))) / 'FCOnlineAlert' / 'settings.json'
DEFAULT_PATTERN = '귓속말|받은 귓속말'

def valid_webhook(value):
    try:
        u = urlsplit(value)
        return (u.scheme == 'https' and u.netloc == 'discord.com'
                and bool(re.fullmatch(r'/api/webhooks/\d+/[A-Za-z0-9_-]+', u.path))
                and not u.query and not u.fragment)
    except ValueError:
        return False

def normalize(text):
    return ' '.join(text.split())

def valid_box(box):
    return len(box) == 4 and box[2] - box[0] >= 10 and box[3] - box[1] >= 10

def game_title(title):
    s = re.sub(r'[^a-z0-9]', '', title.lower())
    return s in ('fconline', 'easportsfconline', 'fifaonline4', 'easportsfifaonline4')

def chat_header(text):
    s = re.sub(r'\s+', '', text)
    return bool(re.search(r'[1Il][:\-：;][1Il]채팅', s))

def panel_from_header(game, header):
    x, y, w, h = header
    height = game[3] - game[1]
    # Reference layout: 1:1 title starts after the game chat sidebar.
    # The panel scales with the game client height and follows the title.
    left = round(x - 0.096 * height)
    top = round(y - 0.015 * height)
    panel = (left, top, left + round(.42 * height), top + round(.43 * height))
    if (panel[0] < game[0] or panel[1] < game[1] or
        panel[2] > game[2] or panel[3] > game[3]):
        return None
    return panel

def read_cfg():
    try:
        source = CFG if CFG.exists() else LEGACY_CFG
        c = json.loads(source.read_text(encoding='utf8'))
        return c if isinstance(c, dict) else {}
    except (OSError, ValueError):
        return {}

def write_cfg(c):
    DATA.mkdir(parents=True, exist_ok=True)
    tmp = CFG.with_suffix('.tmp')
    tmp.write_text(json.dumps(c, ensure_ascii=False), encoding='utf8')
    os.replace(tmp, CFG)

def send(token, message):
    if not valid_webhook(token):
        raise ValueError('웹후크 URL 형식 확인')
    r = requests.post(token, json={'content': message[:2000], 'allowed_mentions': {'parse': []}},
                      timeout=12, allow_redirects=False)
    if not 200 <= r.status_code < 300:
        raise RuntimeError('Discord HTTP ' + str(r.status_code))

def safe_error(error, token=''):
    if isinstance(error, requests.RequestException):
        return type(error).__name__
    message = str(error)
    return message.replace(token, '[웹후크]') if token else message

def setup_win32():
    if os.name != 'nt':
        return None
    try:
        ctypes.windll.shcore.SetProcessDpiAwareness(2)
    except Exception:
        pass
    api = ctypes.windll.user32
    api.GetWindowTextLengthW.argtypes = [wintypes.HWND]
    api.GetWindowTextLengthW.restype = ctypes.c_int
    api.GetWindowTextW.argtypes = [wintypes.HWND, wintypes.LPWSTR, ctypes.c_int]
    api.GetClientRect.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.RECT)]
    api.ClientToScreen.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.POINT)]
    api.IsWindowVisible.argtypes = [wintypes.HWND]
    api.IsIconic.argtypes = [wintypes.HWND]
    api.SetWindowPos.argtypes = [wintypes.HWND, wintypes.HWND, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int, wintypes.UINT]
    api.SetWindowPos.restype = wintypes.BOOL
    api.GetAncestor.argtypes = [wintypes.HWND, wintypes.UINT]
    api.GetAncestor.restype = wintypes.HWND
    api.WindowFromPoint.argtypes = [wintypes.POINT]
    api.WindowFromPoint.restype = wintypes.HWND
    return api

WIN = None

def game_window():
    if WIN is None:
        return None
    matches = []
    CALLBACK = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)
    @CALLBACK
    def visit(hwnd, _):
        if not WIN.IsWindowVisible(hwnd) or WIN.IsIconic(hwnd):
            return True
        n = WIN.GetWindowTextLengthW(hwnd)
        if n <= 0:
            return True
        title = ctypes.create_unicode_buffer(n + 1)
        WIN.GetWindowTextW(hwnd, title, n + 1)
        if not game_title(title.value):
            return True
        rect = wintypes.RECT()
        p = wintypes.POINT(0, 0)
        if WIN.GetClientRect(hwnd, ctypes.byref(rect)) and WIN.ClientToScreen(hwnd, ctypes.byref(p)):
            box = (p.x, p.y, p.x + rect.right, p.y + rect.bottom)
            if valid_box(box) and rect.right >= 320 and rect.bottom >= 200:
                matches.append((int(hwnd), box, title.value))
        return True
    WIN.EnumWindows.argtypes = [CALLBACK, wintypes.LPARAM]
    WIN.EnumWindows.restype = wintypes.BOOL
    WIN.EnumWindows(visit, 0)
    return max(matches, key=lambda m: (m[1][2]-m[1][0])*(m[1][3]-m[1][1]), default=None)

def visible_box(hwnd, box):
    if WIN is None:
        return False
    l, t, r, b = box
    for fx in (.08, .5, .92):
        for fy in (.08, .5, .92):
            p = wintypes.POINT(round(l+(r-l)*fx), round(t+(b-t)*fy))
            at = WIN.WindowFromPoint(p)
            if not at or WIN.GetAncestor(at, 2) != hwnd:
                return False
    return True

def capture(box):
    return ImageGrab.grab(bbox=box, all_screens=True)

def prep(image, scale=2):
    im = ImageOps.autocontrast(ImageOps.grayscale(image))
    return im.resize((max(1, round(im.width*scale)), max(1, round(im.height*scale))))

def ocr_lines(image, scale=1, psm=11):
    im = prep(image, scale)
    data = pytesseract.image_to_data(im, lang='kor+eng', config='--psm '+str(psm),
                                    output_type=pytesseract.Output.DICT, timeout=12)
    groups = defaultdict(list)
    for i, text in enumerate(data['text']):
        text = normalize(text)
        if not text:
            continue
        key = (data['block_num'][i], data['par_num'][i], data['line_num'][i])
        groups[key].append((text, data['left'][i], data['top'][i], data['width'][i], data['height'][i]))
    lines = []
    for words in groups.values():
        l = min(w[1] for w in words); t = min(w[2] for w in words)
        r = max(w[1]+w[3] for w in words); b = max(w[2]+w[4] for w in words)
        lines.append((' '.join(w[0] for w in words), l/scale, t/scale, (r-l)/scale, (b-t)/scale))
    if not any(chat_header(t) for t,*_ in lines):
        for a,ax,ay,aw,ah in list(lines):
            if not re.fullmatch(r'[1Il][:\-：;][1Il]', a.replace(' ','')):
                continue
            for b,bx,by,bw,bh in list(lines):
                if '채팅' in b and abs(ay-by)<=max(ah,bh) and 0<=bx-(ax+aw)<=max(40,aw*2):
                    lines.append((a+' '+b,ax,min(ay,by),bx+bw-ax,max(ay+ah,by+bh)-min(ay,by)))
                    break
    return lines

def locate_panel(hwnd, game):
    image = capture(game)
    # Search the game client, never the entire desktop. The header candidate
    # must be inside the actual visible game, and the resulting panel too.
    scale = min(1.6, 2200 / image.width)
    for text, x, y, w, h in ocr_lines(image, scale, 11):
        if not chat_header(text):
            continue
        panel = panel_from_header(game, (x+game[0], y+game[1], w, h))
        if panel and visible_box(hwnd, panel):
            return panel
    return None

def panel_messages(image, pattern):
    lines = ocr_lines(image, 1.8, 11)
    if not any(chat_header(line[0]) for line in lines):
        return None, '채팅 제목을 다시 찾는 중'
    width, height = image.size
    # Detect the chat-list view explicitly before reading message previews.
    is_list = any('검색' in text and y < height*.28 for text,x,y,w,h in lines)
    if not is_list:
        matched = [normalize(t) for t,x,y,w,h in lines if pattern.search(t)]
        return matched, '1:1 대화창'
    rows = defaultdict(list)
    for text, x, y, w, h in lines:
        # Chat list names/previews are right of sidebar; exclude time column.
        if not (.18*width <= x < .77*width and .25*height <= y < .95*height):
            continue
        if re.fullmatch(r'[\d\s:.]+(?:[AP]M|오전|오후)?', text, flags=re.I):
            continue
        # Remove trailing time if OCR merged it into name.
        text = re.sub(r'\s+\d{1,2}:\d{2}(?:\s*[AP]M)?$', '', text, flags=re.I).strip()
        if text:
            row = int(max(0, (y/height-.25)/.205))
            rows[row].append((y, text))
    previews = [' | '.join(t for _,t in sorted(items)) for items in rows.values() if len(items) >= 2]
    return previews, '1:1 채팅 목록'

def manual_messages(box, pattern):
    raw = pytesseract.image_to_string(prep(capture(box)), lang='kor+eng',
                                      config='--psm 6', timeout=15)
    return [normalize(t) for t in raw.splitlines() if pattern.search(t)]

def new_stable_messages(seen, last, current, baseline):
    current = set(current)
    if baseline:
        seen.extend(x for x in current if x not in seen)
        return [], current
    additions = [x for x in current if x in last and x not in seen]
    return sorted(additions), current

class App:
    BG='#111827'; CARD='#1d2839'; INPUT='#101827'; FG='#f2f5f9'; MUTED='#a1b1c4'
    GREEN='#34d399'; BLUE='#5865f2'; BUTTON='#334155'
    def __init__(self, root):
        self.root=root
        self.cfg=read_cfg()
        self.events=queue.Queue()
        self.running=threading.Event()
        self.worker=None
        self.checking=False
        self.busy_update=False
        self.restart_pending=False
        self.restart_requested=False
        self.pending_save=None
        self.root.title('FC온라인 알림 v'+VERSION)
        self.root.configure(bg=self.BG)
        self.root.resizable(False, False)
        self.token=tk.StringVar(value=self.cfg.get('token',''))
        prior_mode=self.cfg.get('mode')
        if prior_mode not in ('auto','manual'):
            prior_mode='manual' if self.cfg.get('region') else 'auto'
        self.mode=tk.StringVar(value=prior_mode)
        self.region=tk.StringVar(value=self.cfg.get('region',''))
        self.pattern=tk.StringVar(value=self.cfg.get('pattern',DEFAULT_PATTERN))
        self.status=tk.StringVar(value='감시 대기 중')
        self.detect=tk.StringVar(value='FC온라인 창 검색 중...')
        self.saved=tk.StringVar(value='저장됨' if valid_webhook(self.token.get()) else '주소 입력')
        self.update_status=tk.StringVar(value=os.environ.get('FC_UPDATE_STATUS','버전 확인 대기'))
        self.keepalive_enabled=tk.BooleanVar(value=self.cfg.get('keepalive',False) is True)
        self.keepalive_status=tk.StringVar(value='감시 시작 시 작동 · 대기실 전용' if self.keepalive_enabled.get() else '꺼짐')
        self.activity_timer=ActivityTimer()
        self.activity=None
        self.last_activity_text=''
        self.visible_token=False
        self.make_ui()
        for var in (self.token,self.mode,self.region,self.pattern):
            var.trace_add('write', self.queue_save)
        self.root.protocol('WM_DELETE_WINDOW',self.close)
        self.root.after(100,self.drain)
        self.root.after(350,self.refresh_window)
        if not os.environ.get('FC_UPDATE_STATUS'):
            self.root.after(1000,lambda:self.check_update(False))
        self.root.after(1000,self.activity_tick)
    def label(self,parent,text=None,var=None,fg=None,size=10,bold=False,bg=None,**kw):
        return tk.Label(parent,text=text,textvariable=var,fg=fg or self.FG,bg=bg or self.BG,
                        font=('Malgun Gothic',size,'bold' if bold else 'normal'),**kw)
    def button(self,parent,text,command,bg=None,fg=None,**kw):
        color=bg or self.BUTTON
        return tk.Button(parent,text=text,command=command,bg=color,fg=fg or self.FG,
                         activebackground='#475569' if color==self.BUTTON else color,
                         activeforeground=fg or self.FG,disabledforeground='#8996a8',
                         relief='flat',bd=0,highlightthickness=0,cursor='hand2',
                         font=('Malgun Gothic',10,'bold'),padx=9,pady=5,**kw)
    def make_ui(self):
        outer=tk.Frame(self.root,bg=self.BG,padx=15,pady=12); outer.pack(fill='both',expand=True)
        header=tk.Frame(outer,bg=self.BG); header.pack(fill='x')
        self.label(header,'FC온라인 알림',size=16,bold=True).pack(side='left')
        self.label(header,'v'+VERSION,fg=self.MUTED,size=9).pack(side='right')
        card=tk.Frame(outer,bg=self.CARD,padx=11,pady=9); card.pack(fill='x',pady=(10,8))
        row=tk.Frame(card,bg=self.CARD); row.pack(fill='x')
        self.label(row,'디스코드 웹후크',bg=self.CARD,bold=True).pack(side='left')
        self.save_mark=self.label(row,var=self.saved,bg=self.CARD,fg=self.GREEN,size=9)
        self.save_mark.pack(side='right')
        link=tk.Frame(card,bg=self.CARD); link.pack(fill='x',pady=(5,0))
        self.token_entry=tk.Entry(link,textvariable=self.token,show='•',bg=self.INPUT,fg=self.FG,
                                  insertbackground=self.FG,relief='flat',font=('Malgun Gothic',10),
                                  highlightthickness=1,highlightbackground='#43516a',highlightcolor=self.BLUE)
        self.token_entry.pack(side='left',fill='x',expand=True,ipady=5)
        self.show_button=self.button(link,'보기',self.toggle_token); self.show_button.pack(side='left',padx=(6,0))
        header2=tk.Frame(outer,bg=self.BG); header2.pack(fill='x')
        self.label(header2,'감시 대상',bold=True).pack(side='left')
        self.button(header2,'수동 지정',self.select_region).pack(side='right')
        modes=tk.Frame(outer,bg=self.BG); modes.pack(fill='x')
        self.mode_buttons=[]
        for value,text in [('auto','자동 인식'),('manual','수동 영역')]:
            radio=tk.Radiobutton(modes,text=text,variable=self.mode,value=value,bg=self.BG,fg=self.FG,
                           selectcolor=self.CARD,activebackground=self.BG,activeforeground=self.FG,
                           disabledforeground=self.MUTED,font=('Malgun Gothic',10),bd=0)
            radio.pack(side='left',padx=(0,10)); self.mode_buttons.append(radio)
        self.label(outer,var=self.detect,fg=self.MUTED,size=9,anchor='w',justify='left',
                   wraplength=350).pack(fill='x',pady=(2,8))
        idle_card=tk.Frame(outer,bg=self.CARD,padx=11,pady=5); idle_card.pack(fill='x',pady=(0,8))
        self.keepalive_check=tk.Checkbutton(idle_card,text='자리비움 방지 (5분 무입력)',variable=self.keepalive_enabled,
            command=self.confirm_keepalive,bg=self.CARD,fg=self.FG,selectcolor=self.INPUT,
            activebackground=self.CARD,activeforeground=self.FG,disabledforeground=self.MUTED,
            font=('Malgun Gothic',10,'bold'),bd=0,highlightthickness=0)
        self.keepalive_check.pack(anchor='w')
        self.label(idle_card,var=self.keepalive_status,bg=self.CARD,fg=self.MUTED,size=9,
            anchor='w',justify='left',wraplength=350,height=2).pack(fill='x')
        self.status_card=tk.Frame(outer,bg=self.CARD,padx=11,pady=8); self.status_card.pack(fill='x')
        self.state_label=self.label(self.status_card,'●  대기',fg=self.MUTED,bg=self.CARD,bold=True)
        self.state_label.pack(anchor='w')
        self.label(self.status_card,var=self.status,bg=self.CARD,fg=self.FG,size=10,
                   anchor='w',justify='left',wraplength=350,height=2).pack(fill='x')
        btns=tk.Frame(outer,bg=self.BG); btns.pack(fill='x',pady=(9,0))
        self.start_btn=self.button(btns,'감시 시작',self.start,self.BLUE); self.start_btn.pack(side='left',fill='x',expand=True)
        self.stop_btn=self.button(btns,'중지',self.stop); self.stop_btn.pack(side='left',padx=(7,0))
        self.test_btn=self.button(btns,'테스트',self.test); self.test_btn.pack(side='left',padx=(7,0))
        footer=tk.Frame(outer,bg=self.BG); footer.pack(fill='x',pady=(8,0))
        self.label(footer,var=self.update_status,fg=self.MUTED,size=9,anchor='w',wraplength=220).pack(side='left',fill='x',expand=True)
        self.update_btn=self.button(footer,'업데이트 확인',lambda:self.check_update(True)); self.update_btn.pack(side='right')
        self.button(outer,'고급 설정',self.advanced).pack(anchor='e',pady=(4,0))
        self.set_buttons(False)
        self.root.update_idletasks()
        self.root.geometry(f'{max(402,self.root.winfo_reqwidth())}x{self.root.winfo_reqheight()}')
    def toggle_token(self):
        self.visible_token=not self.visible_token
        self.token_entry.configure(show='' if self.visible_token else '•')
        self.show_button.configure(text='숨기기' if self.visible_token else '보기')
    def queue_save(self,*_):
        if self.pending_save is not None:
            self.root.after_cancel(self.pending_save)
        self.pending_save=self.root.after(400,self.auto_save)
    def config_values(self):
        return {'token':self.token.get().strip(),'mode':self.mode.get(),
                'region':self.region.get().strip(),'pattern':self.pattern.get().strip(),
                'keepalive':self.keepalive_enabled.get()}
    def save(self):
        c=self.config_values()
        # Keep the last valid URL if the current text is incomplete.
        token=c['token']
        if token and not valid_webhook(token):
            c['token']=self.cfg.get('token','')
        write_cfg(c)
        self.cfg=c
        if valid_webhook(token):
            self.saved.set('자동 저장됨'); self.save_mark.configure(fg=self.GREEN)
        elif token:
            self.saved.set('주소 형식 확인'); self.save_mark.configure(fg='#fbbf24')
        else:
            self.saved.set('주소 입력'); self.save_mark.configure(fg=self.MUTED)
    def auto_save(self):
        self.pending_save=None
        try: self.save()
        except OSError:
            self.saved.set('저장 실패'); self.save_mark.configure(fg='#f87171')
    def confirm_keepalive(self):
        if self.keepalive_enabled.get():
            ok=messagebox.askyesno('자리비움 방지 사용 확인',
                '이 기능은 5분 이상 입력이 없을 때 FC온라인 창에 Shift를 한 번 입력합니다.\n\n'
                '반복 자동 조작은 게임 운영정책 위반으로 판단될 수 있으며 실제 유지 효과는 확인되지 않았습니다. '
                '대기실에서만 사용하고 경기 전에 감시를 중지하세요.\n\n활성화하시겠습니까?')
            if not ok: self.keepalive_enabled.set(False)
        self.auto_save()
        self.keepalive_status.set('감시 시작 시 작동 · 대기실 전용' if self.keepalive_enabled.get() else '꺼짐')
    def start_activity(self):
        self.activity_timer.stop()
        self.activity=None
        self.last_activity_text=''
        if not self.keepalive_enabled.get():
            self.keepalive_status.set('꺼짐'); return
        try:
            self.activity=WindowsActivity()
            self.activity_timer.start(time.monotonic())
            self.keepalive_status.set('5분 무입력 대기 · 대기실 전용')
        except Exception as e:
            self.keepalive_status.set('자리비움 방지 오류: '+str(e))
    def stop_activity(self):
        self.activity_timer.stop()
        self.activity=None
        self.keepalive_status.set('감시 시작 시 작동 · 대기실 전용' if self.keepalive_enabled.get() else '꺼짐')
    def activity_tick(self):
        if self.running.is_set() and self.activity is not None and self.activity_timer.deadline is not None:
            try:
                state,value=self.activity_timer.check(time.monotonic(),self.activity.idle_seconds(),
                    self.activity.foreground_game,lambda hwnd:self.running.is_set() and self.activity.send_shift(hwnd))
                if state=='sent':
                    self.last_activity_text=' / 최근 '+time.strftime('%H:%M:%S')+' ('+str(value)+'회)'
                    self.keepalive_status.set('Shift 입력 전송'+self.last_activity_text)
                elif state=='waiting':
                    self.keepalive_status.set('다음 입력까지 '+f'{value//60}:{value%60:02d}'+self.last_activity_text)
                elif state=='no_game':
                    self.keepalive_status.set('FC온라인 창 활성화 대기'+self.last_activity_text)
                elif state=='skipped':
                    self.keepalive_status.set('입력 조건 변경 · 대기'+self.last_activity_text)
            except Exception as e:
                self.activity_timer.stop()
                self.keepalive_status.set('자리비움 방지 중단: '+str(e))
        self.root.after(1000,self.activity_tick)
    def advanced(self):
        w=tk.Toplevel(self.root); w.title('고급 설정'); w.configure(bg=self.BG); w.resizable(False,False); w.transient(self.root)
        self.label(w,'귓속말 판별식 (수동 영역/개별 대화)',bold=True).pack(anchor='w',padx=12,pady=(12,4))
        tk.Entry(w,textvariable=self.pattern,width=42).pack(padx=12,ipady=4)
        self.label(w,'수동 영역 좌표 (x1,y1,x2,y2)').pack(anchor='w',padx=12,pady=(10,4))
        tk.Entry(w,textvariable=self.region,width=42).pack(padx=12,ipady=4)
        self.button(w,'닫기',w.destroy).pack(padx=12,pady=12,fill='x')
    def select_region(self):
        if self.worker and self.worker.is_alive():
            messagebox.showinfo('감시 영역','감시를 중지한 뒤 지정하세요.'); return
        self.root.withdraw()
        self.root.after(350,self.overlay)
    def overlay(self):
        w=tk.Toplevel(self.root); w.overrideredirect(True); w.attributes('-topmost',True); w.attributes('-alpha',.27)
        if WIN is not None:
            sx,sy,sw,sh=(WIN.GetSystemMetrics(i) for i in (76,77,78,79))
            if sw>0 and sh>0:
                w.geometry(f'{sw}x{sh}+0+0')
                w.update_idletasks()
                hwnd=WIN.GetAncestor(w.winfo_id(),2) or w.winfo_id()
                WIN.SetWindowPos(hwnd, -1, sx, sy, sw, sh, 0x0040)
            else: w.attributes('-fullscreen',True)
        else: w.attributes('-fullscreen',True)
        cv=tk.Canvas(w,bg='black',cursor='cross',highlightthickness=0); cv.pack(fill='both',expand=True)
        p=[]
        def down(e):
            p[:]=[e.x_root,e.y_root]; cv.delete('all')
            cv.create_rectangle(e.x,e.y,e.x,e.y,outline='#34d399',width=3,tags='r')
        def move(e):
            if p: cv.coords('r',p[0]-cv.winfo_rootx(),p[1]-cv.winfo_rooty(),e.x,e.y)
        def cancel(_=None):
            w.destroy(); self.root.deiconify()
        def up(e):
            if p:
                box=(min(p[0],e.x_root),min(p[1],e.y_root),max(p[0],e.x_root),max(p[1],e.y_root))
                if valid_box(box):
                    self.region.set(','.join(map(str,box))); self.mode.set('manual'); self.auto_save()
            cancel()
        cv.bind('<ButtonPress-1>',down); cv.bind('<B1-Motion>',move); cv.bind('<ButtonRelease-1>',up)
        w.bind('<Escape>',cancel); w.focus_force()
    def refresh_window(self):
        if self.mode.get()=='manual':
            self.detect.set('수동 영역 지정됨' if self.region.get() else '수동 영역을 지정해 주세요.')
        elif not (self.worker and self.worker.is_alive()):
            game=game_window()
            self.detect.set('FC ONLINE 창 인식됨 · 채팅창 자동 탐색' if game else 'FC ONLINE 창을 열어 주세요.')
        self.root.after(2000,self.refresh_window)
    def emit(self,key,value):
        self.events.put((key,value))
    def drain(self):
        try:
            while True:
                key,value=self.events.get_nowait()
                if key=='status': self.status.set(value)
                elif key=='detect': self.detect.set(value)
                elif key=='done': self.set_buttons(False)
                elif key=='update_done': self.finish_check(value)
                elif key=='update_offer': self.offer_update(*value)
                elif key=='update_ready': self.update_completed(value)
                elif key=='update_failed': self.update_failed()
        except queue.Empty: pass
        self.root.after(100,self.drain)
    def set_buttons(self,active):
        self.start_btn.configure(text='감시 중' if active else '감시 시작',
                                 bg=self.GREEN if active else self.BLUE,
                                 fg='#10271d' if active else self.FG,
                                 disabledforeground='#10271d' if active else '#8996a8',
                                 state='disabled' if active or self.busy_update or self.restart_pending else 'normal')
        self.stop_btn.configure(state='normal' if active else 'disabled')
        for radio in self.mode_buttons: radio.configure(state='disabled' if active else 'normal')
        self.keepalive_check.configure(state='disabled' if active or self.busy_update else 'normal')
        self.state_label.configure(text='●  감시 중' if active else '●  대기',fg=self.GREEN if active else self.MUTED)
        if not active: self.stop_activity()
    def stop(self):
        self.running.clear(); self.stop_activity(); self.status.set('감시 중지 중...')
    def start(self):
        if self.busy_update or self.restart_pending or (self.worker and self.worker.is_alive()):
            return
        c=self.config_values()
        try:
            if not valid_webhook(c['token']): raise ValueError('웹후크 URL을 입력해 주세요.')
            if not c['pattern']: raise ValueError('판별식을 입력해 주세요.')
            pat=re.compile(c['pattern'])
            box=tuple(map(int,c['region'].split(','))) if c['mode']=='manual' else None
            if box is not None and not valid_box(box): raise ValueError('감시 영역을 지정해 주세요.')
            self.save()
        except Exception as e:
            messagebox.showerror('설정 확인',safe_error(e,c['token'])); return
        self.running.set(); self.set_buttons(True); self.status.set('자동 연결 테스트 중...')
        self.start_activity()
        self.worker=threading.Thread(target=self.loop,args=(c,box,pat),daemon=True); self.worker.start()
    def loop(self,c,box,pat):
        token=c['token']
        seen=deque(maxlen=300); previous=set(); baseline_count=2
        game_key=None; panel=None
        try:
            if 'kor' not in pytesseract.get_languages(config=''): raise RuntimeError('한국어 OCR 언어팩 필요')
            if not self.running.is_set(): return
            send(token,'FC온라인 귓속말 감시가 시작되었습니다. (자동 연결 테스트)')
            self.emit('status','연결 성공 · 채팅 감시 중')
            while self.running.is_set():
                if c['mode']=='auto':
                    game=game_window()
                    if not game:
                        panel=None; game_key=None
                        self.emit('detect','FC ONLINE 창을 찾는 중')
                        self.emit('status','게임 실행/창 복원 대기')
                        time.sleep(2); continue
                    hwnd,rect,title=game
                    if (hwnd,rect)!=game_key:
                        game_key=(hwnd,rect); panel=None
                    if panel is None:
                        self.emit('detect','FC ONLINE 창 인식 · 채팅창 탐색 중')
                        panel=locate_panel(hwnd,rect)
                    if panel is None or not visible_box(hwnd,panel):
                        panel=None
                        self.emit('status','1:1 채팅창을 열고 가리지 마세요.')
                        time.sleep(2); continue
                    messages,view=panel_messages(capture(panel),pat)
                    if messages is None:
                        panel=None; self.emit('status',view); time.sleep(2); continue
                    self.emit('detect','FC ONLINE 자동 인식 · '+view)
                    label='FC온라인 1:1 채팅 새 내용 감지 (OCR)' if view=='1:1 채팅 목록' else 'FC온라인 귓속말 감지 (OCR)'
                else:
                    messages=manual_messages(box,pat); label='FC온라인 귓속말 감지 (OCR)'
                additions,previous=new_stable_messages(seen,previous,messages,baseline_count>0)
                baseline_count=max(0,baseline_count-1)
                for msg in additions:
                    if not self.running.is_set(): break
                    send(token,label+'\n'+msg); seen.append(msg)
                self.emit('status','감시 중 · '+(f'최근 {len(additions)}건 전송' if additions else '새 메시지 대기'))
                time.sleep(2)
            self.emit('status','감시 중지됨')
        except Exception as e:
            self.emit('status','중단: '+safe_error(e,token))
        finally:
            self.running.clear(); self.emit('done',None)
    def test(self):
        c=self.config_values()
        if not valid_webhook(c['token']):
            messagebox.showerror('연결 확인','올바른 웹후크 URL을 입력하세요.'); return
        self.auto_save()
        def job():
            try: send(c['token'],'FC온라인 알림 연결 테스트'); self.emit('status','테스트 전송 성공')
            except Exception as e: self.emit('status','전송 실패: '+safe_error(e,c['token']))
        threading.Thread(target=job,daemon=True).start()
    def close(self):
        if self.busy_update:
            messagebox.showinfo('업데이트 중','업데이트 파일 확인 및 설치가 완료될 때까지 기다려 주세요.')
            return
        try: self.save()
        except OSError:
            if not messagebox.askyesno('설정 저장 실패','저장하지 못했습니다. 종료할까요?'): return
        self.running.clear(); self.activity_timer.stop(); self.root.destroy()
    def check_update(self,interactive=True):
        if self.restart_pending:
            self.restart_app()
            return
        if self.checking or self.busy_update: return
        self.checking=True
        self.update_btn.configure(state='disabled')
        self.update_status.set('업데이트 확인 중...')
        def job():
            try:
                candidate=updater.check_for_update(BASE)
                if candidate is None:
                    self.emit('update_done','최신 버전입니다.')
                else:
                    self.emit('update_offer',(candidate,interactive))
            except Exception:
                self.emit('update_done','확인 실패 · 기존 버전 사용')
        threading.Thread(target=job,daemon=True).start()
    def finish_check(self,text):
        self.checking=False
        self.update_btn.configure(state='normal')
        self.update_status.set(text)
    def offer_update(self,candidate,interactive):
        version=candidate[2]
        if (self.worker and self.worker.is_alive()):
            self.finish_check('v'+version+' · 감시 중지 후 업데이트'); return
        if not interactive:
            self.finish_check('v'+version+' 업데이트 가능'); return
        if not messagebox.askyesno('업데이트','v'+version+' 버전이 있습니다. 설치할까요?'):
            self.finish_check('v'+version+' 업데이트 가능'); return
        try:
            self.save()
        except OSError:
            self.finish_check('설정 저장 실패 · 업데이트 취소'); return
        self.busy_update=True
        self.set_buttons(False)
        self.update_status.set('다운로드 및 검증 중...')
        def job():
            try:
                updater.install_candidate(BASE,candidate)
                self.emit('update_ready',version)
            except Exception:
                self.emit('update_failed',None)
        # Non-daemon: do not interrupt a transactional installation on normal exit.
        threading.Thread(target=job,daemon=False).start()
    def update_failed(self):
        self.busy_update=False
        self.set_buttons(False)
        self.finish_check('다운로드 실패 · 기존 버전 유지')
    def update_completed(self,version):
        self.busy_update=False
        self.restart_pending=True
        self.checking=False
        self.set_buttons(False)
        self.update_status.set('v'+version+' 설치 완료 · 재실행 필요')
        self.update_btn.configure(text='다시 실행',state='normal')
        if messagebox.askyesno('업데이트 완료','v'+version+' 설치 완료. 지금 다시 실행할까요?'):
            self.restart_app()
    def restart_app(self):
        try: self.save()
        except OSError:
            messagebox.showerror('설정 저장 실패','설정 저장 후 다시 시도해 주세요.'); return
        self.running.clear(); self.activity_timer.stop()
        # Existing v0.5.3 launchers exit normally; the new launcher supports a restart loop.
        if os.environ.get('FC_RESTART_SUPPORTED') == '1':
            self.restart_requested=True
        else:
            messagebox.showinfo('재실행','종료 후 바탕화면 바로가기를 다시 실행하면 새 버전이 열립니다.')
        self.root.destroy()

def main():
    global WIN
    WIN=setup_win32()
    # Honor the installer-provided TESSDATA_PREFIX; do not overwrite Korean models.
    exe=BASE/'ocr'/'tesseract.exe'
    if not exe.exists():
        exe=Path(os.environ.get('FC_TESSERACT') or shutil.which('tesseract.exe') or str(Path(os.environ.get('ProgramFiles',r'C:\Program Files'))/'Tesseract-OCR'/'tesseract.exe'))
    if exe.exists():
        pytesseract.pytesseract.tesseract_cmd=str(exe)
        if not os.environ.get('TESSDATA_PREFIX') and (exe.parent/'tessdata').is_dir():
            os.environ['TESSDATA_PREFIX']=str(exe.parent/'tessdata')
    root=tk.Tk()
    app=App(root)
    root.mainloop()
    return 23 if app.restart_requested else 0

if __name__=='__main__':
    sys.exit(main())
