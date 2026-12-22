# -*- coding: utf-8 -*-
# 抓 overlay 画面：标题/失败/胜利三张帧缓冲截图（32bpp 0x00RRGGBB → BMP）
import ctypes, struct, time, subprocess, sys
from ctypes import wintypes

EXE = r"C:\Users\33588\Desktop\echoes-3d\build\echoes3d.exe"
OUT = r"C:\Users\33588\Desktop\echoes-3d\tools\debug"
OFF_MAP = 382272
OFF_STATE = 383204
FB_SIZE = 320 * 240 * 4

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
        out = subprocess.check_output(["tasklist", "/FI", "PID eq %d" % proc.pid,
                                       "/FO", "CSV"]).decode(errors="ignore")
        raise OSError("read err=%d rva=0x%X base=0x%X pid=%d alive=%s" %
                      (ctypes.get_last_error(), rva, base, proc.pid,
                       str(proc.pid) in out))
    return bytes(buf)

def wr(rva, b):
    got = ctypes.c_size_t()
    k32.WriteProcessMemory(h, ctypes.c_void_p(base + rva), b, len(b), ctypes.byref(got))

sig = bytes([1]*16 + [1] + [0]*14 + [1] +
            [1,0,1,1,1,0,1,1,1,0,1,1,1,0,1,1] +
            [1,0,1,0,0,0,0,0,1,0,0,0,2,0,1,1] +
            [1,0,1,0,1,1,1,0,1,0,1,0,1,0,1,1])
idx = -1
for _ in range(30):                      # 等 game_init 完成后地图签名才出现
    bss = rd(bss_va, bss_size)
    idx = bss.find(sig)
    if idx >= 0:
        break
    time.sleep(0.2)
if idx < 0:
    print("map signature NOT found"); sys.exit(1)
fb = bss_va + idx - OFF_MAP
print("pid=%d base=0x%X fb=0x%X" % (proc.pid, base, fb))

def save(name):
    raw = rd(fb, FB_SIZE)
    rows = []
    for y in range(240):                 # BMP 自底向上
        row = raw[y * FB_SIZE // 240:(y + 1) * FB_SIZE // 240]
        rows.append(row)
    hdr = struct.pack("<2sIHHIIiiHHIIiiII", b"BM", 54 + FB_SIZE, 0, 0, 54,
                      40, 320, 240, 1, 32, 0, FB_SIZE, 0, 0, 0, 0)
    with open("%s\\shot_%s.bmp" % (OUT, name), "wb") as f:
        f.write(hdr)
        for row in reversed(rows):
            f.write(row)
    print("saved shot_%s.bmp" % name)

time.sleep(1.5)                          # 标题
save("title")
wr(fb + OFF_STATE, struct.pack("<i", 3)); time.sleep(0.4)
save("lose")
wr(fb + OFF_STATE, struct.pack("<i", 2)); time.sleep(0.4)
save("win")
try:
    proc.kill()
except Exception:
    pass
print("done")
