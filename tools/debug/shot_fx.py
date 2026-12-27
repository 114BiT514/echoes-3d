# -*- coding: utf-8 -*-
# 阶段 4 报告截图（帧缓冲 → PNG，320×240 原始分辨率）：
#   shot_fx_full_off.png    全亮(F2)静态走廊，后处理关闭（运行时把 _simd_post_process 临时 ret，仅本进程）
#   shot_fx_full_sse2.png   同一画面，后处理 SSE2 —— 与上图逐像素对比即暗角+扫描线效果
#   shot_fx_full_scalar.png 同一画面，后处理标量 —— 画面应与 SSE2 版仅 HUD 文字不同
#   shot_fx_game.png        正常光照实拍：走廊深处怪物 + 拍手后的声波青光（呼吸辉光生效）
# 符号地址用 nm 从 exe 实时解析。注意：游戏全屏运行约 10 秒，期间请勿操作键鼠
import ctypes, struct, time, subprocess, sys
from ctypes import wintypes
from PIL import Image

EXE = r"C:\Users\33588\Desktop\echoes-3d\build\echoes3d.exe"
OUT = r"C:\Users\33588\Desktop\echoes-3d\tools\debug"
PREFERRED = 0x400000
DBG_USE_SSE2, DBG_FULLBRIGHT, DBG_SHOW_FPS = 0x0001, 0x0002, 0x0004
FB_SIZE = 320 * 240 * 4

def rva_of(*names):
    out = subprocess.check_output(["nm", EXE]).decode(errors="ignore")
    d = {}
    for line in out.splitlines():
        p = line.split()
        if len(p) == 3:
            d[p[2]] = int(p[0], 16) - PREFERRED
    return [d[n] for n in names]

FB, STATE, PLAYER, ENT, FLAGS, POST, GLOW = rva_of(
    "_g_framebuffer", "_g_state", "_g_player", "_g_entities", "_g_debug_flags",
    "_simd_post_process", "_fx_glow")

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
hmods = (ctypes.c_void_p * 1024)()
cb = wintypes.DWORD()
psapi.EnumProcessModulesEx(h, ctypes.byref(hmods), ctypes.sizeof(hmods), ctypes.byref(cb), 0x03)
name_buf = ctypes.create_unicode_buffer(512)
base = None
for i in range(cb.value // ctypes.sizeof(ctypes.c_void_p)):
    psapi.GetModuleFileNameExW(h, ctypes.c_void_p(hmods[i]), name_buf, 512)
    if name_buf.value.lower() == EXE.lower():
        base = hmods[i]; break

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

def save(name, raw):
    Image.frombytes("RGB", (320, 240), raw, "raw", "BGRX").save("%s\\%s.png" % (OUT, name))  # 内存序 B,G,R,A(0)

def snap(count=8):
    """连读 count 次取"多数票"：完整帧（后处理+HUD 都已画完）是出现最多的版本，
    避免拿到写到一半的撕裂帧。返回的同一份原始数据既用于保存也用于比较。"""
    from collections import Counter
    c = Counter()
    for _ in range(count):
        c[rd(FB, FB_SIZE)] += 1
        time.sleep(0.004)
    raw, n = c.most_common(1)[0]
    return raw, n, count

MAPSIG = bytes([1]*16 + [1] + [0]*14 + [1] +
               [1,0,1,1,1,0,1,1,1,0,1,1,1,0,1,1] +
               [1,0,1,0,0,0,0,0,1,0,0,0,2,0,1,1] +
               [1,0,1,0,1,1,1,0,1,0,1,0,1,0,1,1])
for _ in range(50):
    if rd(FB + 382272, len(MAPSIG)) == MAPSIG:
        break
    time.sleep(0.1)
# 不用模拟按键（会话锁屏/熄屏时注入按键对游戏不可见）：标题画面下直接写
# GS_mode=MODE_PLAYING 等价于按 Enter（此时状态即关卡模板）
wr(STATE, struct.pack("<i", 1))
time.sleep(0.3)
print("mode=%d" % i32(STATE))

# ---- 静态走廊场景：玩家 (13.5,2.5) 朝南看 1 格宽走廊；信标 (13.5,4.5)；无怪物 ----
wr(PLAYER, struct.pack("<6f2if", 13.5, 2.5, 0.0, 1.0, -0.66, 0.0, 3, 0, 0.0))
for i in range(16):
    wr(ENT + i * 24, struct.pack("<2f2i2f", 7.5, 10.5, 0, 0, 0.0, 0.0))
wr(ENT + 2 * 24, struct.pack("<2f2i2f", 13.5, 4.5, 2, 0, 0.0, 0.0))
wr(FB + 382208, b"\0" * 64)                                   # 清声波
post_orig = rd(POST, 1)

# OFF（全亮）
wr(FLAGS, struct.pack("<i", DBG_USE_SSE2 | DBG_FULLBRIGHT | DBG_SHOW_FPS))
wr(POST, b"\xc3"); time.sleep(0.3)
off, n0, _ = snap(); save("shot_fx_full_off", off)
# SSE2（全亮）
wr(POST, post_orig); time.sleep(0.3)
sse2, n1, _ = snap(); save("shot_fx_full_sse2", sse2)
# SCALAR（全亮）
wr(FLAGS, struct.pack("<i", DBG_FULLBRIGHT | DBG_SHOW_FPS)); time.sleep(0.3)
scal, n2, _ = snap(); save("shot_fx_full_scalar", scal)
wr(FLAGS, struct.pack("<i", DBG_USE_SSE2 | DBG_SHOW_FPS))
print("完整帧多数票: OFF %d/8  SSE2 %d/8  SCALAR %d/8" % (n0, n1, n2))

# ---- 逐像素核对（左上 HUD 文字区 x<64,y<40 除外：FPS 数字与 SSE2/SCALAR 标签会变）----
def diff(a, b, skip_hud):
    n = 0
    for i in range(0, FB_SIZE, 4):
        px = (i // 4) % 320; py = (i // 4) // 320
        if skip_hud and px < 64 and py < 40:
            continue
        if a[i:i+4] != b[i:i+4]:
            n += 1
    return n
print("SSE2 vs SCALAR 画面差异像素（HUD 文字区除外）: %d" % diff(sse2, scal, True))
print("SSE2 vs OFF   画面差异像素: %d / 76800（后处理确实生效）" % diff(sse2, off, False))

# ---- 正常光照实拍：怪物在走廊深处 (13.5,6.5)，"拍手"= 直接写一条声波（等同 Space）----
wr(ENT + 0, struct.pack("<2f2i2f", 13.5, 6.5, 1, 0, 0.001, 99.0))
# 等呼吸相位离开谷值：breath = 0.5+0.5·sin(2π·t/3)，t≈2.25s 时为 0（辉光不可见）
while struct.unpack("<f", rd(STATE + 8, 4))[0] < 2.2:
    time.sleep(0.02)
time.sleep(1.25)                        # 安静期：不读内存，让 HUD 的 FPS 统计回归真实值
wr(FB + 382208, struct.pack("<4f", 13.5, 2.5, 0.0, 1.0))   # _g_echos[0]: x y radius intensity
time.sleep(0.22)
g1 = i32(GLOW); game1, _, _ = snap(8); save("shot_fx_game", game1)
time.sleep(0.16)
g2 = i32(GLOW); game2, _, _ = snap(8); save("shot_fx_game2", game2)
print("glow（青色加色字节）@0.22s=%d  @0.38s=%d  GS_time@clap≈%.2f" % (g1, g2, struct.unpack("<f", rd(STATE + 8, 4))[0]))

wr(POST, post_orig)
wr(FLAGS, struct.pack("<i", DBG_USE_SSE2 | DBG_SHOW_FPS))
try:
    proc.kill()
except Exception:
    pass
print("done")
