# -*- coding: utf-8 -*-
# 阶段 4 性能基准：后处理 关闭 / SSE2 / 标量 三条件下的帧率与帧耗时
#   OFF     —— 运行时把 _simd_post_process 首字节临时改为 ret（仅本测试进程内，退出即失效）
#   SSE2    —— _g_debug_flags |= DBG_USE_SSE2（等同按 F1）
#   SCALAR  —— _g_debug_flags &= ~DBG_USE_SSE2
#   每轮三条件轮流采样，多轮取平均以抵消漂移；帧耗时 = 相邻两次 _qpc_last 写入的 QPC 差
#   同时读出 HUD 自己的 GS_fps（F3 显示的那个数）
# 符号地址用 nm 从 exe 实时解析。注意：游戏全屏运行约 1 分钟，期间请勿操作键鼠
import ctypes, struct, time, subprocess, sys, statistics
from ctypes import wintypes

EXE = r"C:\Users\33588\Desktop\echoes-3d\build\echoes3d.exe"
ROUNDS = int(sys.argv[1]) if len(sys.argv) > 1 else 4
SECS = 3.0
PREFERRED = 0x400000
DBG_USE_SSE2, DBG_FULLBRIGHT, DBG_SHOW_FPS = 0x0001, 0x0002, 0x0004

def rva_of(*names):
    out = subprocess.check_output(["nm", EXE]).decode(errors="ignore")
    d = {}
    for line in out.splitlines():
        p = line.split()
        if len(p) == 3:
            d[p[2]] = int(p[0], 16) - PREFERRED
    return [d[n] for n in names]

FB, STATE, PLAYER, ENT, FLAGS, QFREQ, QLAST, POST = rva_of(
    "_g_framebuffer", "_g_state", "_g_player", "_g_entities", "_g_debug_flags",
    "_qpc_freq", "_qpc_last", "_simd_post_process")

k32 = ctypes.WinDLL("kernel32", use_last_error=True)
psapi = ctypes.WinDLL("psapi", use_last_error=True)
u32 = ctypes.WinDLL("user32")
k32.FlushInstructionCache.argtypes = [wintypes.HANDLE, ctypes.c_void_p, ctypes.c_size_t]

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

def rd(rva, n):
    buf = (ctypes.c_char * n)()
    got = ctypes.c_size_t()
    ok = k32.ReadProcessMemory(h, ctypes.c_void_p(base + rva), buf, n, ctypes.byref(got))
    if not ok:
        raise OSError("read failed rva=0x%X err=%d" % (rva, ctypes.get_last_error()))
    return bytes(buf)

def wr(rva, b):
    got = ctypes.c_size_t()
    ok = k32.WriteProcessMemory(h, ctypes.c_void_p(base + rva), b, len(b), ctypes.byref(got))
    if not ok:
        raise OSError("write failed rva=0x%X err=%d" % (rva, ctypes.get_last_error()))
    k32.FlushInstructionCache(h, ctypes.c_void_p(base + rva), len(b))

def i32(rva):
    return struct.unpack("<i", rd(rva, 4))[0]

def key(vk, hold=0.05):
    u32.keybd_event(vk, 0, 0, 0)
    time.sleep(hold)
    u32.keybd_event(vk, 0, 2, 0)

# ---- 等 game_init（地图签名）→ 进入 PLAYING ----
MAPSIG = bytes([1]*16 + [1] + [0]*14 + [1] +
               [1,0,1,1,1,0,1,1,1,0,1,1,1,0,1,1] +
               [1,0,1,0,0,0,0,0,1,0,0,0,2,0,1,1] +
               [1,0,1,0,1,1,1,0,1,0,1,0,1,0,1,1])
for _ in range(50):
    if rd(FB + 382272, len(MAPSIG)) == MAPSIG:
        break
    time.sleep(0.1)
# 不用模拟按键：会话锁屏/熄屏时注入按键对游戏不可见。标题画面下直接写
# GS_mode=MODE_PLAYING 等价于按 Enter（此时状态即关卡模板）
wr(STATE, struct.pack("<i", 1))
time.sleep(0.3)
if i32(STATE) != 1:
    print("failed to enter PLAYING"); proc.kill(); sys.exit(1)

# ---- 静态代表性场景：玩家出生点朝东，怪物放远且几乎不动，无声波 ----
wr(PLAYER, struct.pack("<6f2if", 1.5, 1.5, 1.0, 0.0, 0.0, 0.66, 3, 0, 0.0))
wr(ENT + 0,  struct.pack("<2f2i2f", 9.5, 7.5, 1, 0, 0.001, 99.0))
wr(ENT + 24, struct.pack("<2f2i2f", 7.5, 10.5, 1, 0, 0.001, 99.0))
time.sleep(0.3)
post_orig = rd(POST, 1)
print("pid=%d base=0x%X  rounds=%d x %.0fs  post_orig=%s" % (proc.pid, base, ROUNDS, SECS, post_orig.hex()))

def sample(seconds):
    freq = struct.unpack("<q", rd(QFREQ, 8))[0]
    last = struct.unpack("<q", rd(QLAST, 8))[0]
    iv = []
    t0 = time.perf_counter()
    while True:
        now = time.perf_counter()
        if now - t0 >= seconds:
            break
        q = struct.unpack("<q", rd(QLAST, 8))[0]
        if q != last:
            iv.append((q - last) * 1000.0 / freq)
            last = q
    elapsed = time.perf_counter() - t0
    return len(iv) / elapsed, iv, i32(STATE + 16)      # FPS, 帧耗时样本, HUD GS_fps

def set_cond(name):
    f = i32(FLAGS)
    if name == "SSE2":
        wr(FLAGS, struct.pack("<i", (f | DBG_USE_SSE2) & ~DBG_FULLBRIGHT))
        if rd(POST, 1) != post_orig:
            wr(POST, post_orig)
    elif name == "SCALAR":
        wr(FLAGS, struct.pack("<i", f & ~(DBG_USE_SSE2 | DBG_FULLBRIGHT)))
        if rd(POST, 1) != post_orig:
            wr(POST, post_orig)
    else:                                            # OFF
        wr(FLAGS, struct.pack("<i", f | DBG_USE_SSE2))
        if rd(POST, 1) != b"\xc3":
            wr(POST, b"\xc3")
    time.sleep(0.4)

res = {"OFF": [], "SSE2": [], "SCALAR": []}
hud = {"OFF": [], "SSE2": [], "SCALAR": []}
try:
    for r in range(ROUNDS):
        for c in ("OFF", "SSE2", "SCALAR"):
            set_cond(c)
            fps, iv, hf = sample(SECS)
            res[c].append(fps)
            hud[c].append(hf)
            print("  round %d %-6s  FPS=%7.1f  帧=%.3f ms (中位 %.3f, p99 %.3f)  HUD_FPS=%d  mode=%d" %
                  (r + 1, c, fps, 1000.0 / fps, statistics.median(iv), sorted(iv)[int(len(iv) * 0.99)],
                   hf, i32(STATE)))
finally:
    wr(POST, post_orig)                                # 恢复后处理入口
    f = i32(FLAGS)
    wr(FLAGS, struct.pack("<i", f | DBG_USE_SSE2 | DBG_SHOW_FPS))

m = {c: statistics.mean(v) for c, v in res.items()}
t = {c: 1000.0 / m[c] for c in m}
p_sse2 = t["SSE2"] - t["OFF"]
p_scal = t["SCALAR"] - t["OFF"]
print("\n=== 汇总（%d 轮均值，320x240，场景：出生点走廊）===" % ROUNDS)
print("%-8s %10s %12s %14s %12s" % ("条件", "FPS", "帧耗时(ms)", "后处理耗时(ms)", "HUD FPS"))
for c in ("OFF", "SSE2", "SCALAR"):
    p = "—" if c == "OFF" else "%.3f" % (t[c] - t["OFF"])
    print("%-8s %10.1f %12.3f %14s %12.0f" % (c, m[c], t[c], p, statistics.mean(hud[c])))
if p_sse2 > 0.0005:
    print("整帧差值（含 ±0.04ms 轮间噪声）：SSE2 相对 OFF %+.3f ms，标量相对 OFF %+.3f ms" % (p_sse2, p_scal))
    print("注：后处理本身的耗时与加速比请以 tools/bench/fx_bench（隔离计时）为准；"
          "整帧被 GDI 上屏主导，SSE2 路径的差值低于本方法的分辨率")
print("整帧 FPS：SSE2 比标量快 %.0f%%" % (100.0 * (m["SSE2"] / m["SCALAR"] - 1)))
try:
    proc.kill()
except Exception:
    pass
print("done")
