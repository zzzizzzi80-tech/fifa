"""Optional, local-only Windows lobby activity input."""
import ctypes
from ctypes import wintypes
import os
import time

INTERVAL = 300
GAME_EXES = frozenset(("fczf.exe", "fifa4zf.exe"))


class ActivityTimer:
    def __init__(self, interval=INTERVAL):
        self.interval = interval
        self.deadline = None
        self.count = 0
        self.last_sent = None

    def start(self, now):
        self.deadline = now + self.interval
        self.count = 0
        self.last_sent = None

    def stop(self):
        self.deadline = None

    def check(self, now, idle_seconds, foreground, send):
        if self.deadline is None:
            return "off", 0
        remaining = max(self.deadline - now, self.interval - idle_seconds, 0)
        if remaining > 0:
            return "waiting", int(remaining + 0.999)
        target = foreground()
        if not target:
            return "no_game", 0
        # Re-check focus and actual idleness inside the Windows sender.
        if not send(target):
            return "skipped", 0
        self.count += 1
        self.last_sent = now
        self.deadline = now + self.interval
        return "sent", self.count


class WindowsActivity:
    def __init__(self):
        if os.name != "nt":
            raise RuntimeError("Windows에서만 사용할 수 있습니다.")
        self.user = ctypes.WinDLL("user32", use_last_error=True)
        self.kernel = ctypes.WinDLL("kernel32", use_last_error=True)

        class LASTINPUTINFO(ctypes.Structure):
            _fields_ = [("cbSize", wintypes.UINT), ("dwTime", wintypes.DWORD)]

        class MOUSEINPUT(ctypes.Structure):
            _fields_ = [
                ("dx", wintypes.LONG), ("dy", wintypes.LONG),
                ("mouseData", wintypes.DWORD), ("dwFlags", wintypes.DWORD),
                ("time", wintypes.DWORD), ("dwExtraInfo", ctypes.c_size_t),
            ]

        class KEYBDINPUT(ctypes.Structure):
            _fields_ = [
                ("wVk", wintypes.WORD), ("wScan", wintypes.WORD),
                ("dwFlags", wintypes.DWORD), ("time", wintypes.DWORD),
                ("dwExtraInfo", ctypes.c_size_t),
            ]

        class HARDWAREINPUT(ctypes.Structure):
            _fields_ = [
                ("uMsg", wintypes.DWORD), ("wParamL", wintypes.WORD),
                ("wParamH", wintypes.WORD),
            ]

        class INPUTUNION(ctypes.Union):
            _fields_ = [("mi", MOUSEINPUT), ("ki", KEYBDINPUT), ("hi", HARDWAREINPUT)]

        class INPUT(ctypes.Structure):
            _anonymous_ = ("data",)
            _fields_ = [("type", wintypes.DWORD), ("data", INPUTUNION)]

        self.LASTINPUTINFO = LASTINPUTINFO
        self.INPUT = INPUT
        self.KEYBDINPUT = KEYBDINPUT
        self.user.GetLastInputInfo.argtypes = [ctypes.POINTER(LASTINPUTINFO)]
        self.user.GetLastInputInfo.restype = wintypes.BOOL
        self.user.GetForegroundWindow.argtypes = []
        self.user.GetForegroundWindow.restype = wintypes.HWND
        self.user.GetWindowThreadProcessId.argtypes = [
            wintypes.HWND, ctypes.POINTER(wintypes.DWORD)
        ]
        self.user.GetWindowThreadProcessId.restype = wintypes.DWORD
        self.user.GetAsyncKeyState.argtypes = [ctypes.c_int]
        self.user.GetAsyncKeyState.restype = ctypes.c_short
        self.user.SendInput.argtypes = [
            wintypes.UINT, ctypes.POINTER(INPUT), ctypes.c_int
        ]
        self.user.SendInput.restype = wintypes.UINT
        self.kernel.GetTickCount.argtypes = []
        self.kernel.GetTickCount.restype = wintypes.DWORD
        self.kernel.OpenProcess.argtypes = [
            wintypes.DWORD, wintypes.BOOL, wintypes.DWORD
        ]
        self.kernel.OpenProcess.restype = wintypes.HANDLE
        self.kernel.QueryFullProcessImageNameW.argtypes = [
            wintypes.HANDLE, wintypes.DWORD, wintypes.LPWSTR,
            ctypes.POINTER(wintypes.DWORD),
        ]
        self.kernel.QueryFullProcessImageNameW.restype = wintypes.BOOL
        self.kernel.CloseHandle.argtypes = [wintypes.HANDLE]
        self.kernel.CloseHandle.restype = wintypes.BOOL

    def idle_seconds(self):
        info = self.LASTINPUTINFO()
        info.cbSize = ctypes.sizeof(info)
        if not self.user.GetLastInputInfo(ctypes.byref(info)):
            raise RuntimeError("Windows 입력 대기 시간을 확인할 수 없습니다.")
        return ((self.kernel.GetTickCount() - info.dwTime) & 0xFFFFFFFF) / 1000

    def foreground_game(self):
        hwnd = self.user.GetForegroundWindow()
        if not hwnd:
            return None
        pid = wintypes.DWORD()
        if not self.user.GetWindowThreadProcessId(hwnd, ctypes.byref(pid)):
            return None
        handle = self.kernel.OpenProcess(0x1000, False, pid.value)
        if not handle:
            return None
        try:
            buffer = ctypes.create_unicode_buffer(32768)
            size = wintypes.DWORD(len(buffer))
            if not self.kernel.QueryFullProcessImageNameW(handle, 0, buffer, ctypes.byref(size)):
                return None
            exe = os.path.basename(buffer.value).casefold()
            if exe not in GAME_EXES:
                return None
        finally:
            self.kernel.CloseHandle(handle)
        if self.user.GetForegroundWindow() != hwnd:
            return None
        return hwnd

    def send_shift(self, target):
        # Never activate a window or send input into a different app.
        if self.foreground_game() != target or self.idle_seconds() < INTERVAL:
            return False
        if self.user.GetAsyncKeyState(0x10) & 0x8000:  # Shift already held
            return False
        events = (self.INPUT * 2)()
        events[0].type = events[1].type = 1  # INPUT_KEYBOARD
        events[0].ki = self.KEYBDINPUT(0xA0, 0, 0, 0, 0)  # Left Shift
        events[1].ki = self.KEYBDINPUT(0xA0, 0, 2, 0, 0)  # Key up
        if self.user.GetForegroundWindow() != target:
            return False
        sent = self.user.SendInput(2, events, ctypes.sizeof(self.INPUT))
        if sent == 1:
            # Best effort key release to avoid leaving a modifier pressed.
            self.user.SendInput(1, ctypes.byref(events[1]), ctypes.sizeof(self.INPUT))
        if sent != 2:
            raise RuntimeError("Windows 입력 전송 실패. 게임에서 차단했을 수 있습니다.")
        return True
