# -*- coding: utf-8 -*-
# 从运行中的 echoes3d.exe 读帧缓冲：.bss 段整体读出 → 搜索地图 ROM 签名定位 → 布局推导
import ctypes, struct, sys
from ctypes import wintypes
from PIL import Image

EXE = r"C:\Users\33588\Desktop\echoes-3d\build\echoes3d.exe"
FB_SIZE = 320 * 240 * 4

# main.asm .bss 布局（相对段起点）：map 在 382272，fb=0，player=382784，state=383204
MAP_OFF_IN_BSS = 382272

k32 = ctypes.WinDLL("kernel32", use_last_error=True)
psapi = ctypes.WinDLL("psapi", use_last_error=True)

out = subprocess_ok = None
import subprocess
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

# ---- PE 段表 ----
data = open(EXE, "rb").read()
pe = struct.unpack_from("<I", data, 0x3C)[0]
nsec = struct.unpack_from("<H", data, pe + 6)[0]
opt_size = struct.unpack_from("<H", data, pe + 20)[0]
sect_off = pe + 24 + opt_size
bss_va = bss_size = None
seclist = []
for i in range(nsec):
    o = sect_off + 40 * i
    nm = data[o:o + 8].rstrip(b"\0").decode()
    vsize, va, rawsz, rawptr = struct.unpack_from("<IIII", data, o + 8)
    seclist.append((nm, va, vsize))
    if nm == ".bss":
        bss_va, bss_size = va, vsize
print("sections:", [(n, hex(v), hex(s)) for n, v, s in seclist])
if bss_va is None:
    print("no .bss section"); sys.exit(1)

def rd(rva, n):
    buf = (ctypes.c_char * n)()
    got = ctypes.c_size_t()
    ok = k32.ReadProcessMemory(h, ctypes.c_void_p(base + rva), buf, n, ctypes.byref(got))
    if not ok:
        print("ReadProcessMemory failed rva=0x%X err=%d" % (rva, ctypes.get_last_error())); sys.exit(1)
    return bytes(buf)

bss = rd(bss_va, bss_size)
# ---- 地图 ROM 签名（前 5 行，共 80 字节）----
sig_rows = [
    [1]*16,
    [1]+[0]*14+[1],
    [1,0,1,1,1,0,1,1,1,0,1,1,1,0,1,1],
    [1,0,1,0,0,0,0,0,1,0,0,0,2,0,1,1],
    [1,0,1,0,1,1,1,0,1,0,1,0,1,0,1,1],
]
sig = bytes(b for row in sig_rows for b in row)
idx = bss.find(sig)
if idx < 0:
    print("map signature NOT found in .bss"); sys.exit(1)
print("map found at bss offset", idx, "(expect %d)" % MAP_OFF_IN_BSS)
fb_rva = bss_va + idx - MAP_OFF_IN_BSS
print("fb_rva=0x%X" % fb_rva)

# ---- 玩家 / 状态 ----
praw = rd(fb_rva + 382784, 36)
px, py, dx, dy, plx, ply = struct.unpack_from("<6f", praw, 0)
hp, bea = struct.unpack_from("<2i", praw, 24)
print("player pos=(%.3f,%.3f) dir=(%.4f,%.4f) plane=(%.4f,%.4f) hp=%d beacons=%d" % (px, py, dx, dy, plx, ply, hp, bea))
sraw = rd(fb_rva + 383204, 32)
mode, level = struct.unpack_from("<2i", sraw, 0)
print("state mode=%d level=%d" % (mode, level))

# ---- 帧缓冲 → PNG ----
fb = rd(fb_rva, FB_SIZE)
img = Image.new("RGB", (320, 240))
p = img.load()
for y in range(240):
    for x in range(320):
        o = (y * 320 + x) * 4
        p[x, y] = (fb[o + 2], fb[o + 1], fb[o])
img.save(r"C:\Users\33588\AppData\Local\Temp\fb_dump.png")
print("saved fb_dump.png")
