# -*- coding: utf-8 -*-
# 阶段 3 AI 集成测试：
#   1) 巡逻：游戏开始后实体应自发移动
#   2) 听声追击：玩家在怪物附近拍手 → BFS 距离 ≤4 → AI_CHASE 并逼近
#   3) 接触伤害：距离 <0.45 → hp 递减（无敌 1s）
#   4) 败北：hp 置 1 → 下一击 → MODE_LOSE；Enter → 重开回 MODE_PLAYING
import ctypes, struct, sys, time, subprocess
from ctypes import wintypes

EXE = r"C:\Users\33588\Desktop\echoes-3d\build\echoes3d.exe"
OFF_ECHO = 382208
OFF_MAP = 382272
OFF_PLAYER = 382784
OFF_ENT = 382820
OFF_STATE = 383204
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
h = k32.OpenProcess(0x1F0FFF, False, pid)   # VM_READ|VM_WRITE|VM_OP|QUERY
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

OFF_INPUT = 383236

def rdst():
    mode, level, t, dt, fps = struct.unpack("<iiffi", rd(fb + OFF_STATE, 20))
    inv = struct.unpack("<f", rd(fb + OFF_STATE + 28, 4))[0]
    mask = struct.unpack("<i", rd(fb + OFF_INPUT, 4))[0]
    return mode, t, dt, inv, mask

def rdpl():
    return struct.unpack("<6f2if", rd(fb + OFF_PLAYER, 36))

def wrpl(px, py, dx, dy, plx, ply, hp, bea, cd):
    wr(fb + OFF_PLAYER, struct.pack("<6f2if", px, py, dx, dy, plx, ply, hp, bea, cd))

def wrhp(hp):
    wr(fb + OFF_PLAYER + 24, struct.pack("<i", hp))

def rdent(i):
    b = rd(fb + OFF_ENT + i * 24, 24)
    x, y = struct.unpack_from("<2f", b, 0)
    t, s = struct.unpack_from("<2i", b, 8)
    sp, tm = struct.unpack_from("<2f", b, 16)
    return x, y, t, s, sp, tm

def went(i, x, y, t, s, sp, tm):
    wr(fb + OFF_ENT + i * 24, struct.pack("<2f2i2f", x, y, t, s, sp, tm))

def key(vk, hold=0.04):
    u32.keybd_event(vk, 0, 0, 0)
    time.sleep(hold)
    u32.keybd_event(vk, 0, 2, 0)

def show(i, tag):
    x, y, t, s, sp, tm = rdent(i)
    print("  %s ent%d: pos=(%.2f,%.2f) type=%d state=%d spd=%.2f timer=%.2f" % (tag, i, x, y, t, s, sp, tm))

mode, gt, dt, inv, _m0 = rdst()
print("mode=%d dt=%.4f" % (mode, dt))
if mode != 1:
    key(0x0D)                          # Enter 开局
    time.sleep(0.5)

# ---- 1) 巡逻检查 ----
x0a, y0a, _, s0a, _, _ = rdent(0)
x1a, y1a, _, s1a, _, _ = rdent(1)
print("== patrol check: waiting 1.5s ==")
time.sleep(1.5)
x0b, y0b, _, s0b, _, _ = rdent(0)
x1b, y1b, _, s1b, _, _ = rdent(1)
d0 = ((x0b-x0a)**2 + (y0b-y0a)**2) ** 0.5
d1 = ((x1b-x1a)**2 + (y1b-y1a)**2) ** 0.5
print("ent0 moved %.2f (state %d->%d), ent1 moved %.2f (state %d->%d)" % (d0, s0a, s0b, d1, s1a, s1b))
print("PATROL %s" % ("OK" if (d0 > 0.05 or d1 > 0.05) else "FAIL"))

# ---- 2) 听声追击 ----
print("== teleport player (9.5,5.5) facing south, reset entities ==")
wrpl(9.5, 5.5, 0.0, 1.0, 0.66, 0.0, 3, 0, 0.0)
wr(fb + OFF_STATE + 28, struct.pack("<f", 0.0))   # invuln = 0
went(0, 9.5, 7.5, 1, 0, 1.2, 0.0)                  # ENEMY，速度 1.2
went(1, 7.5, 10.5, 1, 0, 1.0, 0.0)                 # ENEMY，速度 1.0
time.sleep(0.2)
print("== tap SPACE (clap at tile 9,5; ent0 tile 9,7 → BFS dist 2) ==")
key(0x20)
t0 = time.time()
hit_at = None
while time.time() - t0 < 4.5:
    x, y, t, s, sp, tm = rdent(0)
    p = rdpl()
    m, _, _, iv, mask = rdst()
    wrpl(9.5, 5.5, 0.0, 1.0, 0.66, 0.0, p[6], 0, 0.0)   # 每采样强制回位，抵抗外部输入
    print("t=%4.2f ent0=(%.2f,%.2f) st=%d | hp=%d mode=%d mask=0x%X%s" % (time.time()-t0, x, y, s, p[6], m, mask, "  <-- 外部输入!" if mask else ""))
    if s == 2 and hit_at is None:
        hit_at = time.time() - t0
        print("  → CHASE confirmed @ %.2fs" % hit_at)
    if p[6] < 3 and hit_at is not None and m == 1:
        print("  → DAMAGE confirmed: hp=%d" % p[6])
        break
    time.sleep(0.25)
p = rdpl()
ok_chase = hit_at is not None
ok_dmg = p[6] < 3
print("CHASE %s, DAMAGE %s" % ("OK" if ok_chase else "FAIL", "OK" if ok_dmg else "FAIL"))

# ---- 3) 败北 ----
print("== set hp=1, wait for MODE_LOSE ==")
wrhp(1)
wr(fb + OFF_STATE + 28, struct.pack("<f", 0.0))
lose = False
t0 = time.time()
while time.time() - t0 < 4.0:
    m, _, _, _, mk = rdst()
    if m == 3:
        lose = True
        break
    time.sleep(0.1)
print("LOSE %s (mode=%d @ %.2fs)" % ("OK" if lose else "FAIL", rdst()[0], time.time()-t0))
print("input mask during test: 0x%X %s" % (mk, "(有外部输入，结果可能被污染)" if mk else "(干净)"))

# ---- 4) 重开 ----
key(0x0D)
time.sleep(0.5)
m, _t2, _d2, _i2, mk2 = rdst()
p = rdpl()
print("RESET %s (mode=%d hp=%d pos=(%.1f,%.1f))" % ("OK" if (m == 1 and p[6] == 3) else "FAIL", m, p[6], p[0], p[1]))
