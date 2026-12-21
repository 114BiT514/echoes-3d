# -*- coding: utf-8 -*-
# 诊断 v5：帧缓冲增亮 + 关键点采样
import ctypes, struct, sys, subprocess
from ctypes import wintypes
from PIL import Image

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
    k32.ReadProcessMemory(h, ctypes.c_void_p(base + rva), buf, n, ctypes.byref(ctypes.c_size_t()))
    return bytes(buf)

bss = rd(bss_va, bss_size)
sig = bytes([1]*16 + [1] + [0]*14 + [1])
idx = bss.find(sig)
fb_rva = bss_va + idx - MAP_OFF_IN_BSS
fb = rd(fb_rva, FB_SIZE)

def pix(x, y):
    o = (y * 320 + x) * 4
    b, g, r = fb[o], fb[o + 1], fb[o + 2]
    return (r, g, b)

print("== 关键点采样 (r,g,b) ==")
for (x, y) in [(0,0), (0,100), (0,150), (40,150), (40,200), (85,30), (85,100), (160,120),
               (200,150), (319,100), (319,150), (319,180), (319,220), (160,50), (160,60), (160,70)]:
    print("  (%3d,%3d) = %s" % (x, y, pix(x, y)))

# 统计非零像素行分布
print("== 每行非黑像素计数（增亮前）==")
for y in range(0, 240, 20):
    cnt = sum(1 for x in range(320) if pix(x, y) != (0, 0, 0))
    print("  y=%3d nonblack=%d" % (y, cnt))

img = Image.new("RGB", (320, 240))
p = img.load()
for y in range(240):
    for x in range(320):
        r, g, b = pix(x, y)
        p[x, y] = (min(255, r * 8), min(255, g * 8), min(255, b * 8))
img.resize((960, 720), Image.NEAREST).save(r"C:\Users\33588\AppData\Local\Temp\fb_boost.png")
print("saved fb_boost.png")
