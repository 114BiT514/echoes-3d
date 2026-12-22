# -*- coding: utf-8 -*-
# 用 gdb 抓 LOSE overlay 崩溃现场：
#   启动游戏 → EnumProcessModules 拿实际基址 → gdb attach → 写 GS_mode=3 →
#   continue → SIGSEGV 后打印 EIP/寄存器/反汇编
import ctypes, struct, time, subprocess, sys
from ctypes import wintypes

EXE = r"C:\Users\33588\Desktop\echoes-3d\build\echoes3d.exe"
GDB = r"F:\mingw32\bin\gdb.exe"
PREFERRED = 0x400000
GS_MODE_PREFERRED = 0x46a724      # 偏好基址下的 VA（objdump 确认）

k32 = ctypes.WinDLL("kernel32", use_last_error=True)
psapi = ctypes.WinDLL("psapi", use_last_error=True)

proc = subprocess.Popen([EXE])
h = None
for _ in range(50):
    time.sleep(0.1)
    h = k32.OpenProcess(0x1F0FFF, False, proc.pid)
    if h:
        break
hmods = (ctypes.c_void_p * 1024)()
cb = wintypes.DWORD()
psapi.EnumProcessModulesEx(h, ctypes.byref(hmods), ctypes.sizeof(hmods), ctypes.byref(cb), 0x03)
name_buf = ctypes.create_unicode_buffer(512)
base = None
for i in range(cb.value // ctypes.sizeof(ctypes.c_void_p)):
    psapi.GetModuleFileNameExW(h, ctypes.c_void_p(hmods[i]), name_buf, 512)
    if name_buf.value.lower() == EXE.lower():
        base = hmods[i]; break
print("pid=%d base=0x%X" % (proc.pid, base))
gs_mode_va = base + (GS_MODE_PREFERRED - PREFERRED)
print("GS_mode VA = 0x%X" % gs_mode_va)
time.sleep(0.5)   # 稳定在标题画面

cmds = [
    "set pagination off",
    "attach %d" % proc.pid,
    "set {int}0x%x = 3" % gs_mode_va,
    "continue",
    "echo \\n=== CRASH CAUGHT ===\\n",
    "info registers eip eax ebx ecx edx esi edi esp ebp",
    "x/12i $eip-24",
    "info frame",
    "detach",
    "quit",
]
p = subprocess.run([GDB, "-nx", "-batch"] + sum([["-ex", c] for c in cmds], []),
                   capture_output=True, text=True, timeout=60)
out = p.stdout + p.stderr
print(out[-3000:])
try:
    proc.kill()
except Exception:
    pass
