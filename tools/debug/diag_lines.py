# -*- coding: utf-8 -*-
# 诊断 v7：增亮 + 基准线标注（y=120 红线 = 正确消失点高度；y=60 黄线）
import ctypes, struct, sys, subprocess
from ctypes import wintypes
from PIL import Image, ImageDraw

EXE = r"C:\Users\33588\Desktop\echoes-3d\build\echoes3d.exe"
FB_SIZE = 320 * 240 * 4
MAP_OFF_IN_BSS = 382272

k32 = ctypes.WinDLL("kernel32", use_last_error=True)
psapi = ctypes.WinDLL("psapi", use_last_error=True)
out = subprocess.check_output(["tasklist", "/FI", "IMAGENAME eq echoes3d.exe", "/FO", "CSV"]).decode(errors="ignore")
pid = None
for line in out.splitlines():
    if line.lower().startswith('"echoes3d.exe"'):
        pid = int(line.split('","')[1])
if pid is None:
    print("GAME NOT RUNNING"); sys.exit(1)
h = k32.OpenProcess(0x10 | 0x400, False, pid)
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
    vsize, va, rawsz, rawptr = struct.unpack_from("<IIII", data, o + 8)
    if nm == ".bss":
        bss_va, bss_size = va, vsize

def rd(rva, n):
    buf = (ctypes.c_char * n)()
    got = ctypes.c_size_t()
    k32.ReadProcessMemory(h, ctypes.c_void_p(base + rva), buf, n, ctypes.byref(got))
    return bytes(buf)

bss = rd(bss_va, bss_size)
sig = bytes([1]*16 + [1] + [0]*14 + [1])
idx = bss.find(sig)
fb_rva = bss_va + idx - MAP_OFF_IN_BSS
fb = rd(fb_rva, FB_SIZE)
praw = rd(fb_rva + 382784, 36)
px, py, dx, dy, plx, ply = struct.unpack_from("<6f", praw, 0)
print("pos=(%.2f,%.2f) dir=(%.4f,%.4f)" % (px, py, dx, dy))

img = Image.new("RGB", (320, 240))
p = img.load()
for y in range(240):
    for x in range(320):
        o = (y * 320 + x) * 4
        p[x, y] = (min(255, fb[o + 2] * 4), min(255, fb[o + 1] * 4), min(255, fb[o] * 4))

d = ImageDraw.Draw(img)
d.line([(0, 120), (319, 120)], fill=(255, 0, 0), width=1)   # y=120 红线
d.line([(0, 60), (319, 60)], fill=(255, 255, 0), width=1)   # y=60 黄线
d.line([(160, 0), (160, 239)], fill=(0, 255, 0), width=1)   # x=160 绿线（画面中心列）
img.resize((1280, 960), Image.NEAREST).save(r"C:\Users\33588\AppData\Local\Temp\fb_lines.png")
print("saved fb_lines.png")
