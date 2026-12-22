# -*- coding: utf-8 -*-
# 帧耗时 + 怪物运动双重探针：定位"怪物靠近卡顿"
#   帧耗时：轮询 _qpc_last（每帧帧首写入）→ QPC 差 = 精确帧耗时
#   阶段归因：_dbg_ms 里程碑驻留时间（9=消息泵/输入 4=game_update 5→6=sprite 8→20=PatBlt
#             20→21=StretchDIBits 21→22=BitBlt）
#   运动平滑：高频采样 ent0 位置 → 相邻时间桶速度分布（判断"走走停停"式抖动）
# 场景用 argv 选择：A=基线 B=近怪 C=贴身伤害 W=行走 P=拍手 X=真实战斗  默认全部
# 注意：游戏是全屏捕获输入，测试期间请勿操作键鼠
import ctypes, struct, sys, time, subprocess
from ctypes import wintypes

EXE = r"C:\Users\33588\Desktop\echoes-3d\build\echoes3d.exe"
OFF_MAP = 382272
OFF_PLAYER = 382784          # 组合块起点：player(36)+entities(384)+state(32)+...+_dbg_ms
BLOCK = 684                  # 382784 .. 383468
OFF_STATE = 383204
OFF_ENT = 382820
SCEN = [a for a in sys.argv[1:] if a in "ABEWPCX"] or list("ABEWPCX")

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
        raise OSError("read failed err=%d" % ctypes.get_last_error())
    return bytes(buf)

def wr(rva, b):
    got = ctypes.c_size_t()
    ok = k32.WriteProcessMemory(h, ctypes.c_void_p(base + rva), b, len(b), ctypes.byref(got))
    if not ok:
        raise OSError("write failed err=%d" % ctypes.get_last_error())

bss = rd(bss_va, bss_size)
sig = bytes([1]*16 + [1] + [0]*14 + [1] +
            [1,0,1,1,1,0,1,1,1,0,1,1,1,0,1,1] +
            [1,0,1,0,0,0,0,0,1,0,0,0,2,0,1,1] +
            [1,0,1,0,1,1,1,0,1,0,1,0,1,0,1,1])
idx = bss.find(sig)
if idx < 0:
    print("map signature NOT found"); sys.exit(1)
fb = bss_va + idx - OFF_MAP
scr_w, scr_h = struct.unpack_from("<2i", rd(fb + 383312, 8))
print("pid=%d base=0x%X fb_rva=0x%X scr=%dx%d" % (proc.pid, base, fb, scr_w, scr_h))

def wrpl(px, py, dx, dy, plx, ply, hp, bea, cd):
    wr(fb + OFF_PLAYER, struct.pack("<6f2if", px, py, dx, dy, plx, ply, hp, bea, cd))

def went(i, x, y, t, s, sp, tm):
    wr(fb + OFF_ENT + i * 24, struct.pack("<2f2i2f", x, y, t, s, sp, tm))

def key(vk, hold=0.05):
    u32.keybd_event(vk, 0, 0, 0)
    time.sleep(hold)
    u32.keybd_event(vk, 0, 2, 0)

def rdst():
    mode, _lvl, t, dt, fps = struct.unpack_from("<iiffi", rd(fb + OFF_STATE, 20), 0)
    hp, = struct.unpack("<i", rd(fb + OFF_PLAYER + 24, 4))
    return mode, t, dt, fps, hp

def reset(hp=3):
    wrpl(1.5, 1.5, 1.0, 0.0, 0.0, 0.66, hp, 0, 0.0)
    wr(fb + OFF_STATE + 28, struct.pack("<f", 0.0))

def ensure_playing():
    if rdst()[0] != 1:
        key(0x0D); time.sleep(0.5)

# ---- 组合块采样器：帧耗时 + 里程碑 + 实体运动一次读出 ----
P_QPC = 383400 - OFF_PLAYER          # _qpc_last 在组合块内偏移
P_FREQ = 383380 - OFF_PLAYER         # _qpc_freq
P_DBG = 383460 - OFF_PLAYER          # _dbg_ms
P_E0 = 36                            # ent0（player 36B 之后）
P_ST = OFF_STATE - OFF_PLAYER        # 420

def sample(seconds, tag, motion=False, hp_guard=False):
    freq = struct.unpack("<q", rd(fb + OFF_FREQ if False else fb + P_FREQ + OFF_PLAYER, 8))[0]
    frames = []
    dbg_ev = []
    trace = []                         # (t, ent0x, ent0y, state, hp)
    last_qpc = None
    last_dbg = -1
    t_end = time.perf_counter() + seconds
    blk = fb + OFF_PLAYER
    t0 = time.perf_counter()
    while True:
        now = time.perf_counter()
        if now >= t_end:
            break
        b = rd(blk, BLOCK)
        q = struct.unpack_from("<q", b, P_QPC)[0]
        d = struct.unpack_from("<i", b, P_DBG)[0]
        if last_qpc is not None and q != last_qpc:
            frames.append(((q - last_qpc) * 1000.0 / freq, now))
        if q != last_qpc:
            last_qpc = q
        if d != last_dbg:
            dbg_ev.append((now, d))
            last_dbg = d
        if motion:
            ex, ey = struct.unpack_from("<2f", b, P_E0)
            st = struct.unpack_from("<i", b, P_E0 + 12)[0]
            trace.append((now, ex, ey, st))
        if hp_guard:
            hp = struct.unpack_from("<i", b, 24)[0]
            if hp < 3:
                wr(fb + OFF_PLAYER + 24, struct.pack("<i", 3))
    dwell = {}
    for (ta, da), (tb, _db) in zip(dbg_ev, dbg_ev[1:]):
        dwell[da] = dwell.get(da, 0.0) + (tb - ta)
    tot = sum(dwell.values())
    fr = sorted(f for f, _t in frames)
    n = len(fr)
    def pct(p):
        return fr[min(n - 1, int(n * p))] if n else 0.0
    print("[%s] 帧=%d (~%.0f FPS)  p50=%.2f p90=%.2f p99=%.2f max=%.1f ms  >16.7ms: %d  >50ms: %d" %
          (tag, n, n / seconds, pct(0.5), pct(0.9), pct(0.99),
           fr[-1] if n else 0, sum(1 for f in fr if f > 16.7), sum(1 for f in fr if f > 50)))
    order = sorted(((v, k) for k, v in dwell.items() if k >= 0), reverse=True)
    print("  里程碑驻留: " + "  ".join("ms%d=%.0f%%" % (d, 100.0 * v / tot) for v, d in order[:8]))
    if motion and len(trace) > 10:
        # 40ms 时间桶速度
        bins = {}
        for t, ex, ey, st in trace:
            k = int((t - t0) / 0.04)
            bins.setdefault(k, []).append((ex, ey, st))
        speeds = []
        states = {}
        prev = None
        for k in sorted(bins):
            arr = bins[k]
            ex, ey, st = arr[-1]
            states[st] = states.get(st, 0) + 1
            if prev is not None:
                dt = 0.04
                v = ((ex - prev[0])**2 + (ey - prev[1])**2) ** 0.5 / dt
                speeds.append(v)
            prev = (ex, ey)
        sp = sorted(speeds)
        moving = [v for v in sp if v > 0.05]
        frozen = len(speeds) - len(moving)
        print("  ent0运动: 状态占比=%s 速度桶: p10=%.2f p50=%.2f p90=%.2f 格/s 停滞桶=%d/%d" %
              (states, moving[0] if moving else 0, moving[len(moving)//2] if moving else 0,
               moving[int(len(moving)*0.9)-1] if moving else 0, frozen, len(speeds)))

mode, *_ = rdst()
if mode != 1:
    key(0x0D); time.sleep(0.5)
print("mode=%d  场景=%s" % (rdst()[0], "".join(SCEN)))

if "A" in SCEN:
    reset(); went(0, 9.5, 7.5, 1, 0, 1.2, 9.9); went(1, 7.5, 10.5, 1, 0, 1.0, 9.9)
    time.sleep(0.3); sample(4.0, "A 基线(怪物远)")

if "B" in SCEN:
    reset(); went(0, 1.98, 1.5, 1, 0, 0.01, 9.9); went(1, 7.5, 10.5, 1, 0, 1.0, 9.9)
    time.sleep(0.3); sample(4.0, "B 怪物近0.48格")

if "E" in SCEN:
    reset(); went(0, 1.98, 1.4, 1, 0, 0.01, 9.9); went(1, 1.98, 1.6, 1, 0, 0.01, 9.9)
    time.sleep(0.3); sample(4.0, "E 双怪近")

if "C" in SCEN:
    for burst in range(2):
        ensure_playing(); reset()
        went(0, 1.6, 1.5, 1, 0, 0.01, 9.9); went(1, 7.5, 10.5, 1, 0, 1.0, 9.9)
        time.sleep(0.2); sample(2.0, "C 贴身伤害#%d" % (burst + 1), hp_guard=True)

if "W" in SCEN:
    ensure_playing(); reset(); time.sleep(0.2)
    u32.keybd_event(0x57, 0, 0, 0)
    sample(3.0, "W 行走(脚步音效)")
    u32.keybd_event(0x57, 0, 2, 0)

if "P" in SCEN:
    ensure_playing(); reset(); time.sleep(0.2)
    for i in range(6):
        key(0x20)
        sample(0.8, "P 拍手#%d" % (i + 1))

if "X" in SCEN:
    # 真实战斗：怪物 6 格外自然追击（拍手触发 CHASE），玩家走动+转向+拍手
    ensure_playing(); reset()
    went(0, 7.5, 1.5, 1, 0, 1.2, 0.0)     # 怪物在行 1 走廊 6 格外
    went(1, 7.5, 10.5, 1, 0, 1.0, 9.9)
    time.sleep(0.3)
    key(0x20)                              # 拍手 → 怪物 CHASE
    u32.keybd_event(0x57, 0, 0, 0)         # 按住 W 前进（被怪追着跑）
    # 战斗中鼠标左右甩（转向）
    t_end = time.perf_counter() + 9.0
    while time.perf_counter() < t_end:
        u32.mouse_event(0x0001, 120, 0, 0, 0)   # MOUSEEVENTF_MOVE 相对
        time.sleep(0.15)
        u32.mouse_event(0x0001, -120, 0, 0, 0)
        time.sleep(0.15)
        if time.perf_counter() < t_end - 1.0:
            pass
    u32.keybd_event(0x57, 0, 2, 0)
    key(0x20)                              # 结束前再拍一次
    sample(6.0, "X 战斗(追击+行走+转向)", motion=True, hp_guard=True)

mode, t, dt, fps, hp = rdst()
print("\nfinal: mode=%d fps=%d dt=%.4f hp=%d" % (mode, fps, dt, hp))
try:
    proc.kill()
except Exception:
    pass
print("done")
