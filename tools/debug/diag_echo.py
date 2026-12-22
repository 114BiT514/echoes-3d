# -*- coding: utf-8 -*-
# 诊断声波环：按下 Space 后按时间采样
#   1) _g_echos 4 个槽的 (x, y, radius, intensity) —— 验证半径是否以 ~6 格/秒扩张
#   2) 帧缓冲列亮度分布（8 个列桶）—— 验证亮带是否向屏幕中心（远处）移动
# 用法：先手动启动游戏并在标题画面停留（或由脚本发 Enter 开始）
import ctypes, struct, sys, time, subprocess
from ctypes import wintypes

EXE = r"C:\Users\33588\Desktop\echoes-3d\build\echoes3d.exe"
MAP_OFF_IN_BSS = 382272
ECHOS_OFF_IN_BSS = 382208      # 4 槽 × 16B：x,y,radius,intensity
STATE_OFF_IN_BSS = 383204
FB_SIZE = 320 * 240 * 4

k32 = ctypes.WinDLL("kernel32", use_last_error=True)
psapi = ctypes.WinDLL("psapi", use_last_error=True)
u32 = ctypes.WinDLL("user32")

out = subprocess.check_output(["tasklist", "/FI", "IMAGENAME eq echoes3d.exe", "/FO", "CSV"]).decode(errors="ignore")
pid = None
for line in out.splitlines():
    if line.lower().startswith('"echoes3d.exe"'):
        pid = int(line.split('","')[1])
if pid is None:
    print("GAME NOT RUNNING"); sys.exit(1)
h = k32.OpenProcess(0x10 | 0x400, False, pid)
if not h:
    print("OpenProcess failed", ctypes.get_last_error()); sys.exit(1)
hmods = (ctypes.c_void_p * 1024)()
cb = wintypes.DWORD()
psapi.EnumProcessModulesEx(h, ctypes.byref(hmods), ctypes.sizeof(hmods), ctypes.byref(cb), 0x03)
name_buf = ctypes.create_unicode_buffer(512)
base = None
for i in range(cb.value // ctypes.sizeof(ctypes.c_void_p)):
    psapi.GetModuleFileNameExW(h, ctypes.c_void_p(hmods[i]), name_buf, 512)
    if name_buf.value.lower() == EXE.lower():
        base = hmods[i]; break
if base is None:
    print("module base not found"); sys.exit(1)
print("pid=%d base=0x%X" % (pid, base))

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
if bss_va is None:
    print("no .bss"); sys.exit(1)

def rd(rva, n):
    buf = (ctypes.c_char * n)()
    got = ctypes.c_size_t()
    ok = k32.ReadProcessMemory(h, ctypes.c_void_p(base + rva), buf, n, ctypes.byref(got))
    if not ok:
        print("read failed rva=0x%X err=%d" % (rva, ctypes.get_last_error())); sys.exit(1)
    return bytes(buf)

bss = rd(bss_va, bss_size)
sig_rows = [
    [1]*16, [1]+[0]*14+[1],
    [1,0,1,1,1,0,1,1,1,0,1,1,1,0,1,1],
    [1,0,1,0,0,0,0,0,1,0,0,0,2,0,1,1],
    [1,0,1,0,1,1,1,0,1,0,1,0,1,0,1,1],
]
sig = bytes(b for row in sig_rows for b in row)
idx = bss.find(sig)
if idx < 0:
    print("map signature NOT found"); sys.exit(1)
fb_rva = bss_va + idx - MAP_OFF_IN_BSS
print("fb_rva=0x%X (map at bss+%d)" % (fb_rva, idx))

def read_state():
    s = rd(fb_rva + STATE_OFF_IN_BSS, 32)
    mode, level, t, dt, fps = struct.unpack_from("<iiffi", s, 0)
    return mode, t, dt

def read_echos():
    e = rd(fb_rva + ECHOS_OFF_IN_BSS, 64)
    slots = []
    for i in range(4):
        x, y, r, inten = struct.unpack_from("<4f", e, i * 16)
        slots.append((x, y, r, inten))
    return slots

def col_lum(fb):
    # 每列平均亮度（全 240 行），返回 320 个 0~255 值
    lum = []
    for x in range(320):
        s = 0
        for y in range(240):
            o = (y * 320 + x) * 4
            s += fb[o] + fb[o + 1] + fb[o + 2]
        lum.append(s / (240 * 3))
    return lum

def key(vk, hold=0.03):
    u32.keybd_event(vk, 0, 0, 0)
    time.sleep(hold)
    u32.keybd_event(vk, 0, 2, 0)

mode, t, dt = read_state()
print("start mode=%d time=%.2f dt=%.4f" % (mode, t, dt))
if mode != 1:
    print("sending Enter to start game...")
    key(0x0D)
    time.sleep(0.5)
    mode, t, dt = read_state()
    print("now mode=%d" % mode)
    if mode != 1:
        print("NOT PLAYING, abort"); sys.exit(1)

slots = read_echos()
if any(s[3] > 0 for s in slots):
    print("WARNING: echoes already active:", slots)

print("\n== tap SPACE, sampling every 0.1s ==")
key(0x20)
t0 = time.time()
print("%-6s %-28s %-7s | %s" % ("t", "echo(radius,intensity)", "mean", "column luminance buckets (8x40col)"))
while time.time() - t0 < 2.3:
    slots = read_echos()
    fb = rd(fb_rva, FB_SIZE)
    lum = col_lum(fb)
    mean = sum(lum) / 320
    buckets = [sum(lum[i * 40:(i + 1) * 40]) / 40 for i in range(8)]
    es = " ".join("r=%.2f,i=%.2f" % (s[2], s[3]) for s in slots if s[3] > 0.005) or "(none)"
    bs = " ".join("%5.1f" % b for b in buckets)
    print("%-6.2f %-28s %-7.2f | %s" % (time.time() - t0, es, mean, bs))
    time.sleep(0.1)
mode, t, dt = read_state()
print("end mode=%d" % mode)
