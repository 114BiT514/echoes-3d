# -*- coding: utf-8 -*-
# 阶段 3 综合验证：精灵（可见/遮挡/声波照亮/信标）+ WAV 头校验 + AI 回归
# 注意：游戏是全屏捕获输入，测试期间请勿操作键鼠
import ctypes, struct, sys, time, subprocess
from ctypes import wintypes

EXE = r"C:\Users\33588\Desktop\echoes-3d\build\echoes3d.exe"
OFF_ECHO = 382208
OFF_MAP = 382272
OFF_PLAYER = 382784
OFF_ENT = 382820
OFF_STATE = 383204
OFF_INPUT = 383236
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
h = k32.OpenProcess(0x1F0FFF, False, pid)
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
        print("read failed err=%d" % ctypes.get_last_error()); sys.exit(1)
    return bytes(buf)

def wr(rva, data_bytes):
    got = ctypes.c_size_t()
    ok = k32.WriteProcessMemory(h, ctypes.c_void_p(base + rva), data_bytes, len(data_bytes), ctypes.byref(got))
    if not ok:
        print("write failed err=%d" % ctypes.get_last_error()); sys.exit(1)

bss = rd(bss_va, bss_size)
sig = bytes([1]*16 + [1] + [0]*14 + [1] +
            [1,0,1,1,1,0,1,1,1,0,1,1,1,0,1,1] +
            [1,0,1,0,0,0,0,0,1,0,0,0,2,0,1,1] +
            [1,0,1,0,1,1,1,0,1,0,1,0,1,0,1,1])
idx = bss.find(sig)
if idx < 0:
    print("map signature NOT found"); sys.exit(1)
fb = bss_va + idx - OFF_MAP
print("pid=%d base=0x%X fb_rva=0x%X" % (pid, base, fb))

def rdst():
    mode = struct.unpack("<i", rd(fb + OFF_STATE, 4))[0]
    mask = struct.unpack("<i", rd(fb + OFF_INPUT, 4))[0]
    return mode, mask

def wrpl(px, py, dx, dy, plx, ply, hp, bea, cd):
    wr(fb + OFF_PLAYER, struct.pack("<6f2if", px, py, dx, dy, plx, ply, hp, bea, cd))

def went(i, x, y, t, s, sp, tm):
    wr(fb + OFF_ENT + i * 24, struct.pack("<2f2i2f", x, y, t, s, sp, tm))

def rdent(i):
    b = rd(fb + OFF_ENT + i * 24, 24)
    x, y = struct.unpack_from("<2f", b, 0)
    t, s = struct.unpack_from("<2i", b, 8)
    sp, tm = struct.unpack_from("<2f", b, 16)
    return x, y, t, s, sp, tm

def key(vk, hold=0.04):
    u32.keybd_event(vk, 0, 0, 0)
    time.sleep(hold)
    u32.keybd_event(vk, 0, 2, 0)

def classify(fbytes):
    eye = cyan = 0
    for o in range(0, FB_SIZE, 4):
        b = fbytes[o]; g = fbytes[o+1]; r = fbytes[o+2]
        if r >= 60 and r - g >= 30 and r - b >= 30:
            eye += 1
        if b >= 60 and b - r >= 30:
            cyan += 1
    return eye, cyan

def alive():
    out2 = subprocess.check_output(["tasklist", "/FI", "IMAGENAME eq echoes3d.exe", "/FO", "CSV"]).decode(errors="ignore")
    return "echoes3d.exe" in out2

def snap(pose, ents):
    wrpl(*pose)
    for i, e in enumerate(ents):
        went(i, *e)
    wr(fb + OFF_STATE + 28, struct.pack("<f", 0.0))   # invuln=0
    pl = struct.unpack("<6f2if", rd(fb + OFF_PLAYER, 36))
    print("  [snap check] pos=(%.2f,%.2f) dir=(%.2f,%.2f) hp=%d alive=%s"
          % (pl[0], pl[1], pl[2], pl[3], pl[6], alive()))

mode, _ = rdst()
if mode != 1:
    key(0x0D); time.sleep(0.5)
mode, mask = rdst()
print("mode=%d input_mask=0x%X" % (mode, mask))
def bar(tag):
    m, mk = rdst()
    hp = struct.unpack_from("<i", rd(fb + OFF_PLAYER + 24, 4))[0]
    print("-- %s: alive=%s mode=%d hp=%d" % (tag, alive(), m, hp))
bar("start")

# ============ A) 眼睛自发光（无任何声波）============
print("== A) monster ahead, no echo → eyes must self-glow ==")
snap((1.5, 1.5, 0.0, 1.0, 0.66, 0.0, 3, 0, 0.0),
     [(1.5, 4.5, 1, 0, 1.2, 1.5),   # ent0 怪物正前方 3 格，巡逻计时未到→基本不动
      (7.5, 10.5, 1, 0, 1.0, 9.9)]) # ent1 放远处且计时极大（不干扰）
time.sleep(0.35)
eye, cyan = classify(rd(fb, FB_SIZE))
print("eye_pixels=%d cyan_pixels=%d" % (eye, cyan))
print("EYES-GLOW %s, NO-ECHO %s" % ("OK" if eye > 0 else "FAIL", "OK" if cyan == 0 else "FAIL"))
bar("after A")

# ============ B) Z-Buffer 遮挡（墙后怪物不可见）============
print("== B) monster behind wall tile (1,6) → occluded ==")
snap((1.5, 1.5, 0.0, 1.0, 0.66, 0.0, 3, 0, 0.0),
     [(1.5, 7.5, 1, 0, 1.2, 1.5),   # 视线 (1,6) 处有墙，怪物在其后
      (7.5, 10.5, 1, 0, 1.0, 9.9)])
time.sleep(0.25)
eye, cyan = classify(rd(fb, FB_SIZE))
print("eye_pixels=%d" % eye)
print("OCCLUSION %s" % ("OK" if eye == 0 else "FAIL"))
bar("after B")

# ============ C) 声波环照亮怪物与场景 ============
print("== C) clap → echo ring lights scene ==")
snap((1.5, 1.5, 0.0, 1.0, 0.66, 0.0, 3, 0, 0.0),
     [(1.5, 4.5, 1, 0, 1.2, 1.5),
      (7.5, 10.5, 1, 0, 1.0, 9.9)])
key(0x20)
time.sleep(0.4)
eye, cyan = classify(rd(fb, FB_SIZE))
print("eye_pixels=%d cyan_pixels=%d" % (eye, cyan))
print("ECHO-LIGHT %s" % ("OK" if cyan > 0 else "FAIL"))
bar("after C")

# ============ D) 信标精灵被声波照亮 ============
print("== D) beacon ahead, clap → beacon sprite lit ==")
snap((13.5, 3.0, 0.0, 1.0, 0.66, 0.0, 3, 0, 0.0),
     [(9.5, 7.5, 1, 0, 1.2, 9.9),           # 怪物挪远不干扰
      (7.5, 10.5, 1, 0, 1.0, 9.9),
      (13.5, 4.5, 2, 0, 0.0, 0.0)])         # slot2 = 信标正前方 1.5 格
key(0x20)
for wait in (0.15, 0.30):
    time.sleep(wait)
    eye, cyan = classify(rd(fb, FB_SIZE))
    print("  +%.2fs cyan_pixels=%d" % (wait, cyan))
print("BEACON-LIT %s" % ("OK" if cyan > 0 else "FAIL"))
bar("after D")

# ============ E) WAV 内存校验 ============
print("== E) WAV buffers ==")
bss2 = rd(bss_va, bss_size)
offs = []
at = 0
while True:
    p = bss2.find(b"RIFF", at)
    if p < 0:
        break
    offs.append(p); at = p + 1
print("RIFF count = %d" % len(offs))
ok = len(offs) == 4
names = ["step", "ping", "chime", "alarm"]
sizes = [1323, 5512, 4410, 3858]
for k, p in enumerate(offs[:4]):
    hdr = bss2[p:p+44]
    riff_sz, = struct.unpack_from("<I", hdr, 4)
    tag = hdr[8:12]
    fmt_sz, = struct.unpack_from("<I", hdr, 16)
    fmt_tag, ch = struct.unpack_from("<HH", hdr, 20)
    rate, brate = struct.unpack_from("<II", hdr, 24)
    align, bits = struct.unpack_from("<HH", hdr, 32)
    dsz, = struct.unpack_from("<I", hdr, 40)
    wav = bss2[p+44:p+44+dsz]
    nonsil = sum(1 for c in wav if c != 128)
    good = (tag == b"WAVE" and hdr[12:16] == b"fmt " and fmt_sz == 16 and
            fmt_tag == 1 and ch == 1 and rate == 11025 and bits == 8 and
            riff_sz == 36 + dsz and dsz == sizes[k] and nonsil > dsz // 4)
    print("  wav%d %-6s data=%d non-silence=%4.1f%% fmt=%s %s" %
          (k, names[k], dsz, 100.0*nonsil/dsz, (tag, fmt_tag, ch, rate, bits),
           "OK" if good else "FAIL"))
    ok = ok and good
print("WAV %s" % ("OK" if ok else "FAIL"))
bar("after E")

# ============ F) AI 回归 ============
print("== F) AI regression: clap near ent0 → CHASE ==")
snap((9.5, 5.5, 0.0, 1.0, 0.66, 0.0, 3, 0, 0.0),
     [(9.5, 7.5, 1, 0, 1.2, 0.0),
      (7.5, 10.5, 1, 0, 1.0, 9.9)])
time.sleep(0.15)
m, mk = rdst()
pl = rd(fb + OFF_PLAYER, 36)
print("pre-clap: mode=%d hp=%d mask=0x%X" % (m, struct.unpack_from("<i", pl, 24)[0], mk))
key(0x20)
for wait in (0.1, 0.2, 0.3, 0.6):
    time.sleep(wait)
    e = rd(fb + OFF_ECHO, 64)
    slots = [(round(s[2],2), round(s[3],2)) for s in
             [struct.unpack_from("<4f", e, i*16) for i in range(4)] if s[3] > 0]
    tx, ty = struct.unpack_from("<2i", rd(fb + OFF_STATE + 20, 8))
    x, y, t, s, sp, tm = rdent(0)
    print("  +%.1fs echo=%s target=(%d,%d) ent0=(%.2f,%.2f) st=%d" % (wait, slots, tx, ty, x, y, s))
print("ent0 state=%d %s" % (s, "OK" if s == 2 else "FAIL"))

# 游戏留在 PLAYING 状态，交还给用户
print("done — game left running for manual play")
