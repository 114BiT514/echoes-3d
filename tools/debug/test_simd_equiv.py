# -*- coding: utf-8 -*-
# SSE2 / 标量两条后处理内核的逐位等价性测试（在真实进程内、挂起主循环后远程调用）
#   1) 进入 PLAYING 让 _simd_post_process 完成惰性建表（FPU 截断舍入，与实机一致）
#   2) 挂起进程全部线程 → 帧缓冲不再被改写
#   3) 对每个测试图案 × glow 值：写入图案 → CreateRemoteThread 调 _simd_fx_sse2 → 读回 A
#      重写图案 → 远程调 _simd_fx_scalar → 读回 B；断言 A == B，并与独立 Python 参考实现比对
#   4) 帧缓冲前后 16 字节放哨兵，验证内核不越界写；恢复现场后恢复线程
# 符号地址用 nm 从 exe 实时解析（.bss 布局变化不影响）
# 注意：游戏全屏运行数秒（画面冻结属正常），期间请勿操作键鼠
import ctypes, struct, time, subprocess, sys, random
from ctypes import wintypes

EXE = r"C:\Users\33588\Desktop\echoes-3d\build\echoes3d.exe"
OFF_MAP = 382272          # 相对 _g_framebuffer 的 .bss 偏移
OFF_STATE = 383204
FB_SIZE = 320 * 240 * 4
PREFERRED = 0x400000      # MinGW 32 位 exe 偏好基址

def rva_of(*names):
    out = subprocess.check_output(["nm", EXE]).decode(errors="ignore")
    d = {}
    for line in out.splitlines():
        p = line.split()
        if len(p) == 3:
            d[p[2]] = int(p[0], 16) - PREFERRED
    return [d[n] for n in names]

SSE2, SCALAR, FX_FX, FX_FY, FX_GLOW, RVA_READY = rva_of(
    "_simd_fx_sse2", "_simd_fx_scalar", "_fx_fx", "_fx_fy", "_fx_glow", "_fx_ready")

k32 = ctypes.WinDLL("kernel32", use_last_error=True)
psapi = ctypes.WinDLL("psapi", use_last_error=True)
u32 = ctypes.WinDLL("user32")
k32.OpenThread.restype = wintypes.HANDLE
k32.OpenThread.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
k32.CreateRemoteThread.restype = wintypes.HANDLE
k32.CreateRemoteThread.argtypes = [wintypes.HANDLE, ctypes.c_void_p, ctypes.c_size_t,
                                   ctypes.c_void_p, ctypes.c_void_p, wintypes.DWORD, ctypes.c_void_p]
k32.WaitForSingleObject.argtypes = [wintypes.HANDLE, wintypes.DWORD]
k32.CloseHandle.argtypes = [wintypes.HANDLE]

class THREADENTRY32(ctypes.Structure):
    _fields_ = [("dwSize", wintypes.DWORD), ("cntUsage", wintypes.DWORD),
                ("th32ThreadID", wintypes.DWORD), ("th32OwnerProcessID", wintypes.DWORD),
                ("tpBasePri", wintypes.LONG), ("tpDeltaPri", wintypes.LONG), ("dwFlags", wintypes.DWORD)]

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
        raise OSError("read failed rva=0x%X err=%d" % (rva, ctypes.get_last_error()))
    return bytes(buf)

def wr(rva, b):
    got = ctypes.c_size_t()
    ok = k32.WriteProcessMemory(h, ctypes.c_void_p(base + rva), b, len(b), ctypes.byref(got))
    if not ok:
        raise OSError("write failed rva=0x%X err=%d" % (rva, ctypes.get_last_error()))

sig = bytes([1]*16 + [1] + [0]*14 + [1] +
            [1,0,1,1,1,0,1,1,1,0,1,1,1,0,1,1] +
            [1,0,1,0,0,0,0,0,1,0,0,0,2,0,1,1] +
            [1,0,1,0,1,1,1,0,1,0,1,0,1,0,1,1])
idx = -1
for _ in range(50):                      # 等 game_init 完成后地图签名才出现
    bss = rd(bss_va, bss_size)
    idx = bss.find(sig)
    if idx >= 0:
        break
    time.sleep(0.1)
if idx < 0:
    print("map signature NOT found"); sys.exit(1)
fb = bss_va + idx - OFF_MAP
print("pid=%d base=0x%X fb_rva=0x%X  sse2=0x%x scalar=0x%x" % (proc.pid, base, fb, SSE2, SCALAR))

def key(vk, hold=0.05):
    u32.keybd_event(vk, 0, 0, 0)
    time.sleep(hold)
    u32.keybd_event(vk, 0, 2, 0)

def i32_at(rva):
    return struct.unpack("<i", rd(rva, 4))[0]

# ---- 进入 PLAYING 并等到惰性建表完成（否则测试是空洞的）----
# 不用模拟按键：会话锁屏/熄屏时注入按键对游戏不可见（GetAsyncKeyState 恒 0）。
# 标题画面下直接写 GS_mode=MODE_PLAYING 等价于按 Enter（此时状态即关卡模板）
wr(fb + OFF_STATE, struct.pack("<i", 1))
for _ in range(30):
    if i32_at(RVA_READY) == 1:
        break
    time.sleep(0.1)
print("mode=%d ready=%d" % (i32_at(fb + OFF_STATE), i32_at(RVA_READY)))

# ---- 查表系数自检 ----
fx = rd(FX_FX, 320)
fy = rd(FX_FY, 240)
print("fx[0]=%d fx[160]=%d fx[319]=%d | fy[0]=%d fy[120]=%d fy[121]=%d fy[239]=%d" %
      (fx[0], fx[160], fx[319], fy[0], fy[120], fy[121], fy[239]))
print("中心 mul=%d  边中 mul=%d  角落 mul=%d  奇数行中心 mul=%d" %
      ((fx[160]*fy[120]) >> 8, (fx[0]*fy[120]) >> 8, (fx[0]*fy[0]) >> 8, (fx[160]*fy[121]) >> 8))
if fx[160] != 255 or fx[0] != 183 or fy[120] != 254 or fy[121] != 228 or fy[0] != 182:
    print("TABLE SELF-CHECK FAILED — 查表系数与设计不符，测试无意义");
    proc.kill(); sys.exit(1)

# ---- 挂起进程全部线程 ----
snap = k32.CreateToolhelp32Snapshot(0x4, 0)
te = THREADENTRY32(); te.dwSize = ctypes.sizeof(te)
tids = []
ok = k32.Thread32First(wintypes.HANDLE(snap), ctypes.byref(te))
while ok:
    if te.th32OwnerProcessID == proc.pid:
        tids.append(te.th32ThreadID)
    ok = k32.Thread32Next(wintypes.HANDLE(snap), ctypes.byref(te))
k32.CloseHandle(wintypes.HANDLE(snap))
ths = [k32.OpenThread(0x0002, False, t) for t in tids]
for t in ths:
    k32.SuspendThread(t)
print("suspended %d thread(s)" % len(ths))

def call(rva):
    th = k32.CreateRemoteThread(h, None, 0, base + rva, None, 0, None)
    if not th:
        raise OSError("CreateRemoteThread failed err=%d" % ctypes.get_last_error())
    k32.WaitForSingleObject(th, 10000)
    code = wintypes.DWORD()
    k32.GetExitCodeThread(th, ctypes.byref(code))
    k32.CloseHandle(th)
    return code.value

def reference(px, g):
    out = bytearray(FB_SIZE)
    i = 0
    for y in range(240):
        f = fy[y]
        row = [(v * f) >> 8 for v in fx]
        o = y * 1280
        for x in range(320):
            p = px[i]; i += 1
            m = row[x]
            b = (((p & 255) * m) >> 8) + g
            gg = ((((p >> 8) & 255) * m) >> 8) + g
            r = (((p >> 16) & 255) * m) >> 8
            a = (((p >> 24) & 255) * m) >> 8
            out[o:o+4] = bytes((min(b, 255), min(gg, 255), r, a))
            o += 4
    return bytes(out)

# ---- 哨兵：帧缓冲前后 16 字节 ----
GUARD = b"\xDE\xAD\xBE\xEF" * 4
g_lo, g_hi = rd(fb - 16, 16), rd(fb + FB_SIZE, 16)
wr(fb - 16, GUARD); wr(fb + FB_SIZE, GUARD)

rnd = random.Random(1234)
def pat_words(fn):
    return b"".join(struct.pack("<I", fn(i) & 0xFFFFFFFF) for i in range(76800))

P_ALL1   = pat_words(lambda i: 0xFFFFFFFF)
P_ZERO   = pat_words(lambda i: 0)
P_GRAY   = pat_words(lambda i: 0x00808080)
P_GRAD   = pat_words(lambda i: ((i * 7) & 0xFF) | (((i * 3) & 0xFF) << 8) | ((i & 0xFF) << 16))
P_RAND   = pat_words(lambda i: rnd.getrandbits(32))

cases = [("全 0xFFFFFFFF", P_ALL1, 255), ("全 0xFFFFFFFF", P_ALL1, 0),
         ("全 0", P_ZERO, 7), ("全 0x00808080", P_GRAY, 5),
         ("渐变", P_GRAD, 5), ("渐变", P_GRAD, 255),
         ("随机(含 alpha)", P_RAND, 0), ("随机(含 alpha)", P_RAND, 113),
         ("随机(含 alpha)", P_RAND, 255)]

fails = 0
try:
    for name, pat, g in cases:
        wr(fb, pat); wr(FX_GLOW, struct.pack("<I", g)); ra = call(SSE2)
        A = rd(fb, FB_SIZE)
        wr(fb, pat); wr(FX_GLOW, struct.pack("<I", g)); rb = call(SCALAR)
        B = rd(fb, FB_SIZE)
        E = reference(struct.unpack("<76800I", pat), g)
        ok_ab = (A == B)
        ok_ae = (A == E)
        ok_in = (rd(fb, FB_SIZE) != pat)           # 确认内核确实改写了帧缓冲
        changed = sum(1 for i in range(0, FB_SIZE, 4) if A[i:i+4] != pat[i:i+4])
        status = "OK" if (ok_ab and ok_ae and ok_in) else "FAIL"
        if status == "FAIL":
            fails += 1
        print("  [%s] %-16s glow=%3d  SSE2==SCALAR:%s  SSE2==参考:%s  改写像素=%5d  退出码=%d/%d" %
              (status, name, g, ok_ab, ok_ae, changed, ra, rb))
        if not ok_ab:
            for i in range(0, FB_SIZE, 4):
                if A[i:i+4] != B[i:i+4]:
                    print("     首个差异 @像素%d: sse2=%s scalar=%s" %
                          ((i // 4), A[i:i+4].hex(), B[i:i+4].hex()))
                    break
        if not ok_ae:
            for i in range(0, FB_SIZE, 4):
                if A[i:i+4] != E[i:i+4]:
                    print("     首个差异 @像素%d: sse2=%s 参考=%s" %
                          ((i // 4), A[i:i+4].hex(), E[i:i+4].hex()))
                    break
finally:
    lo_ok = rd(fb - 16, 16) == GUARD
    hi_ok = rd(fb + FB_SIZE, 16) == GUARD
    wr(fb - 16, g_lo); wr(fb + FB_SIZE, g_hi)
    for t in ths:
        k32.ResumeThread(t)
        k32.CloseHandle(t)
print("越界哨兵: 前方=%s 后方=%s" % ("完好" if lo_ok else "被改写!!", "完好" if hi_ok else "被改写!!"))
if not (lo_ok and hi_ok):
    fails += 1
try:
    proc.kill()
except Exception:
    pass
print("\n%s (%d/%d 用例通过)" % ("EQUIVALENCE OK" if fails == 0 else "EQUIVALENCE FAIL",
                               len(cases) - fails if fails <= len(cases) else 0, len(cases)))
sys.exit(1 if fails else 0)
