# -*- coding: utf-8 -*-
# 慢帧抓取器 v2：复刻 X 场景完整时序（走+甩鼠标 → 松 W → 拍手 → 静止监视）
# 慢帧(>80ms 无新帧)时 dump sprite 内部值 + 十六进制位模式（判 NaN/Inf）
# 注意：游戏是全屏捕获输入，测试期间请勿操作键鼠
import ctypes, struct, time, subprocess, threading
from ctypes import wintypes

EXE = r"C:\Users\33588\Desktop\echoes-3d\build\echoes3d.exe"
OFF_MAP = 382272
OFF_PLAYER = 382784
OFF_ENT = 382820
OFF_STATE = 383204
P_QPC = 383400 - OFF_PLAYER
P_FREQ = 383380 - OFF_PLAYER
BLOCK = 624

# sprite 模块内部变量地址：用 nm 从 exe 实时解析（.bss 布局随模块增减而变，勿硬编码）
_nm = subprocess.check_output(["nm", EXE]).decode(errors="ignore")
_sym = {l.split()[2]: int(l.split()[0], 16) - 0x400000 for l in _nm.splitlines() if len(l.split()) == 3}
SP = {k: _sym["_sp_" + n] for k, n in dict(
    det="det", inv="inv", trx="trx", try_="try", sxc="sxc", hf="hf", x0="x0", x1="x1",
    top="top", bot="bot", h="h", count="count", ystep="ystep", tyfp="tyfp", xc="xc").items()}
SP_LO, SP_HI = _sym["_sp_idx"], _sym["_sp_xc"] + 4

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
        raise OSError("read err=%d" % ctypes.get_last_error())
    return bytes(buf)

def wr(rva, b):
    got = ctypes.c_size_t()
    k32.WriteProcessMemory(h, ctypes.c_void_p(base + rva), b, len(b), ctypes.byref(got))

sig = bytes([1]*16 + [1] + [0]*14 + [1] +
            [1,0,1,1,1,0,1,1,1,0,1,1,1,0,1,1] +
            [1,0,1,0,0,0,0,0,1,0,0,0,2,0,1,1] +
            [1,0,1,0,1,1,1,0,1,0,1,0,1,0,1,1])
idx = -1
for _ in range(50):                    # 等 game_init 完成后地图签名才出现（启动竞态）
    bss = rd(bss_va, bss_size)
    idx = bss.find(sig)
    if idx >= 0:
        break
    time.sleep(0.1)
if idx < 0:
    print("map signature NOT found"); proc.kill(); raise SystemExit(1)
fb = bss_va + idx - OFF_MAP
print("pid=%d base=0x%X fb=0x%X" % (proc.pid, base, fb))

def key(vk, hold=0.05):
    u32.keybd_event(vk, 0, 0, 0)
    time.sleep(hold)
    u32.keybd_event(vk, 0, 2, 0)

time.sleep(0.8)
if struct.unpack("<i", rd(fb + OFF_STATE, 4))[0] != 1:
    wr(fb + OFF_STATE, struct.pack("<i", 1))   # 标题画面 → PLAYING（等价于按 Enter）
    time.sleep(0.5)

# ---- 场景铺设（与 X 一致）----
wr(fb + OFF_PLAYER, struct.pack("<6f2if", 1.5, 1.5, 1.0, 0.0, 0.0, 0.66, 3, 0, 0.0))
wr(fb + OFF_STATE + 28, struct.pack("<f", 0.0))
wr(fb + OFF_ENT + 0, struct.pack("<2f2i2f", 7.5, 1.5, 1, 0, 1.2, 0.0))
wr(fb + OFF_ENT + 24, struct.pack("<2f2i2f", 7.5, 10.5, 1, 0, 1.0, 9.9))
time.sleep(0.3)

# 鼠标甩动线程（只在行走阶段）
wig = threading.Event()

def wiggler():
    sign = 1
    while not wig.is_set():
        u32.mouse_event(0x0001, 120 * sign, 0, 0, 0)
        sign = -sign
        time.sleep(0.15)

threading.Thread(target=wiggler, daemon=True).start()

blk = fb + OFF_PLAYER
freq = struct.unpack("<q", rd(fb + P_FREQ + OFF_PLAYER, 8))[0]

stop = threading.Event()
dumps = [0]
n_frames = [0]

def watcher():
    global_last = None
    last_change = time.perf_counter()
    t_end = time.perf_counter() + 26.0
    while time.perf_counter() < t_end and not stop.is_set():
        b = rd(blk, BLOCK)
        q = struct.unpack_from("<q", b, P_QPC)[0]
        if global_last is None or q != global_last:
            if global_last is not None:
                n_frames[0] += 1
            global_last = q
            last_change = time.perf_counter()
        hp = struct.unpack_from("<i", b, 24)[0]
        if hp < 3:
            wr(fb + OFF_PLAYER + 24, struct.pack("<i", 3))
        now = time.perf_counter()
        if now - last_change > 0.08 and dumps[0] < 20:
            dump_one(b, dumps[0])
            dumps[0] += 1
            last_change = now
        time.sleep(0.002)

def dump_one(b, n):
    sp = rd(SP_LO, SP_HI - SP_LO)
    def i32(k):
        return struct.unpack_from("<i", sp, SP[k] - SP_LO)[0]
    def f32(k):
        return struct.unpack_from("<f", sp, SP[k] - SP_LO)[0]
    def hx(k):
        return struct.unpack_from("<I", sp, SP[k] - SP_LO)[0]
    pl = struct.unpack("<6f2if", b[:36])
    ex, ey, et, es = struct.unpack_from("<2f2i", b, 36)
    det = pl[4] * pl[3] - pl[2] * pl[5]
    print("SLOW#%d | player=(%.3f,%.3f)[%08X %08X] dir=(%g %g)[%08X %08X] plane=(%g %g)[%08X %08X] det=%.4f" %
          (n, pl[0], pl[1],
           struct.unpack_from("<I", b, 0)[0], struct.unpack_from("<I", b, 4)[0],
           pl[2], pl[3], struct.unpack_from("<I", b, 8)[0], struct.unpack_from("<I", b, 12)[0],
           pl[4], pl[5], struct.unpack_from("<I", b, 16)[0], struct.unpack_from("<I", b, 20)[0], det))
    print("   ent0=(%.3f,%.3f)[%08X %08X] type=%d state=%d | count=%d det=%.6g inv=%.6g" %
          (ex, ey, struct.unpack_from("<I", b, 36)[0], struct.unpack_from("<I", b, 40)[0],
           et, es, i32("count"), f32("det"), f32("inv")))
    print("   trx=%g[%08X] try=%g[%08X] sxc=%g[%08X] hf=%g[%08X]" %
          (f32("trx"), hx("trx"), f32("try_"), hx("try_"), f32("sxc"), hx("sxc"), f32("hf"), hx("hf")))
    print("   h=%d(0x%X) x0=%d(0x%08X) x1=%d(0x%08X) xc=%d(0x%08X) top=%d bot=%d ystep=%d tyfp=%d" %
          (i32("h"), i32("h") & 0xFFFFFFFF, i32("x0"), i32("x0") & 0xFFFFFFFF,
           i32("x1"), i32("x1") & 0xFFFFFFFF, i32("xc"), i32("xc") & 0xFFFFFFFF,
           i32("top"), i32("bot"), i32("ystep"), i32("tyfp")))

threading.Thread(target=watcher, daemon=True).start()

key(0x20)                       # 拍手 → CHASE
u32.keybd_event(0x57, 0, 0, 0)  # 按住 W 走 6 秒（监视线程全程保护 hp，保持 PLAYING）
time.sleep(6.0)
u32.keybd_event(0x57, 0, 2, 0)
wig.set()
key(0x20)                       # 松 W 后再拍一次
print("-- 行走结束，进入静止监视（怪物滞留贴身期）--")
time.sleep(19.0)

print("\nframes=%d dumps=%d mode=%d" % (n_frames[0], dumps[0],
      struct.unpack("<i", rd(fb + OFF_STATE, 4))[0]))
try:
    proc.kill()
except Exception:
    pass
print("done")
