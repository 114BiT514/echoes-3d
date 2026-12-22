# -*- coding: utf-8 -*-
# overlay 崩溃定位：强制切换 GS_mode 到 LOSE/WIN/TITLE，观察进程是否存活
import ctypes, struct, time, subprocess, sys
from ctypes import wintypes

EXE = r"C:\Users\33588\Desktop\echoes-3d\build\echoes3d.exe"
OFF_MAP = 382272
OFF_STATE = 383204

k32 = ctypes.WinDLL("kernel32", use_last_error=True)
psapi = ctypes.WinDLL("psapi", use_last_error=True)
u32 = ctypes.WinDLL("user32")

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

data = open(EXE, "rb").read()
pe = struct.unpack_from("<I", data, 0x3C)[0]
nsec = struct.unpack_from("<H", data, pe + 6)[0]
opt_size = struct.unpack_from("<H", data, pe + 20)[0]
sect_off = pe + 24 + opt_size
bss_va = bss_size = None
for i in range(nsec):
    o = sect_off + 40 * i
    nm = data[o:o + 8].rstrip(b"\0").decode()
    if nm == ".bss":
        bss_va = struct.unpack_from("<I", data, o + 12)[0]
        bss_size = struct.unpack_from("<I", data, o + 8)[0]

def rd(rva, n):
    buf = (ctypes.c_char * n)()
    got = ctypes.c_size_t()
    ok = k32.ReadProcessMemory(h, ctypes.c_void_p(base + rva), buf, n, ctypes.byref(got))
    if not ok:
        return None
    return bytes(buf)

def wr(rva, b):
    got = ctypes.c_size_t()
    k32.WriteProcessMemory(h, ctypes.c_void_p(base + rva), b, len(b), ctypes.byref(got))

bss = rd(bss_va, bss_size)
sig = bytes([1]*16 + [1] + [0]*14 + [1] +
            [1,0,1,1,1,0,1,1,1,0,1,1,1,0,1,1] +
            [1,0,1,0,0,0,0,0,1,0,0,0,2,0,1,1] +
            [1,0,1,0,1,1,1,0,1,0,1,0,1,0,1,1])
idx = bss.find(sig)
fb = bss_va + idx - OFF_MAP
print("pid=%d base=0x%X fb=0x%X" % (proc.pid, base, fb))

def alive():
    out = subprocess.check_output(["tasklist", "/FI", "PID eq %d" % proc.pid,
                                   "/FO", "CSV"]).decode(errors="ignore")
    return str(proc.pid) in out

def setmode(m):
    wr(fb + OFF_STATE, struct.pack("<i", m))

time.sleep(0.8)
# 标题画面运行 1s（对照，overlay 已恢复）
print("title 1s: alive=%s mode=%d" % (alive(), struct.unpack("<i", rd(fb + OFF_STATE, 4))[0]))
time.sleep(1.0)

for m, name in [(3, "LOSE"), (2, "WIN"), (1, "PLAYING"), (0, "TITLE")]:
    if not alive():
        break
    setmode(m)
    time.sleep(2.0)
    print("mode=%d(%s) 2s: alive=%s mode_now=%d" %
          (m, name, alive(), struct.unpack("<i", rd(fb + OFF_STATE, 4))[0] if alive() else -1))

try:
    proc.kill()
except Exception:
    pass
print("done")
