# -*- coding: utf-8 -*-
# 诊断 v3：用 zbuffer[319] 的浮点位模式在 .bss 中反查 raycast 状态槽基址，
# 然后逐项对比最后一列(x=319)的实际状态 vs Python 参考
import ctypes, struct, sys, subprocess, re
from ctypes import wintypes

EXE = r"C:\Users\33588\Desktop\echoes-3d\build\echoes3d.exe"
MAP_OFF_IN_BSS = 382272
MAIN_BSS_SIZE = 383356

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
print("pid=%d base=0x%X" % (pid, base))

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
    ok = k32.ReadProcessMemory(h, ctypes.c_void_p(base + rva), buf, n, ctypes.byref(got))
    if not ok:
        print("read fail"); sys.exit(1)
    return bytes(buf)

bss = rd(bss_va, bss_size)
sig = bytes([1]*16 + [1] + [0]*14 + [1])
idx = bss.find(sig)
fb_rva = bss_va + idx - MAP_OFF_IN_BSS

sraw = rd(fb_rva + 383204, 32)
mode = struct.unpack_from("<i", sraw, 0)[0]
praw = rd(fb_rva + 382784, 36)
px, py, dx, dy, plx, ply = struct.unpack_from("<6f", praw, 0)
print("mode=%d pos=(%.3f,%.3f) dir=(%.4f,%.4f) plane=(%.4f,%.4f)" % (mode, px, py, dx, dy, plx, ply))

zb = rd(fb_rva + 307200, 320 * 4)
zact = struct.unpack("<320f", zb)

# ---- 地图（从进程 .bss 的 _g_map 读出）----
MAP = [[bss[idx + r * 16 + c] for c in range(16)] for r in range(16)]

def ref_column(x):
    camx = x / 160.0 - 1.0
    rdx = dx + plx * camx
    rdy = dy + ply * camx
    mx, my = int(px), int(py)
    ddx = abs(1.0 / rdx) if rdx != 0 else 1e9
    ddy = abs(1.0 / rdy) if rdy != 0 else 1e9
    stx = -1 if rdx < 0 else 1
    sty = -1 if rdy < 0 else 1
    sdx = (px - mx) * ddx if rdx < 0 else (mx + 1 - px) * ddx
    sdy = (py - my) * ddy if rdy < 0 else (my + 1 - py) * ddy
    side = 0; tile = 1
    for _ in range(64):
        if sdx < sdy:
            sdx += ddx; mx += stx; side = 0
        else:
            sdy += ddy; my += sty; side = 1
        if mx < 0 or mx > 15 or my < 0 or my > 15:
            tile = 1; break
        tile = MAP[my][mx]
        if tile in (1, 2, 3): break
    if side == 0:
        perp = max((mx - px + (0.0 if stx == 1 else 1.0)) / rdx, 0.01)
    else:
        perp = max((my - py + (0.0 if sty == 1 else 1.0)) / rdy, 0.01)
    lineh = int(240.0 / perp)
    if lineh > 4800: lineh = 4800
    ds = max(0, (240 - lineh) // 2)
    de = min(240, (240 + lineh) // 2)
    wallX = (py + perp * rdy) if side == 0 else (px + perp * rdx)
    wallX -= int(wallX)
    texX = int(wallX * 64) & 63
    if side == 0 and rdx > 0: texX = 63 - texX
    if side == 1 and rdy < 0: texX = 63 - texX
    texI = (tile - 1) & 3
    return dict(camx=camx, rayx=rdx, rayy=rdy, mapx=mx, mapy=my, ddx=ddx, ddy=ddy,
                sdx=sdx, sdy=sdy, stepx=stx, stepy=sty, side=side, tile=tile, perp=perp,
                lineh=lineh, ds=ds, de=de, ycnt=de - ds,
                texx=texX, texi=texI, tbase=texI * 16384)

X = 319
ref = ref_column(X)
pat = struct.pack("<f", zact[X])
print("searching float bits of zbuffer[319]=%.6f in .bss..." % zact[X])
found = []
off = bss.find(pat)
while off >= 0:
    found.append(off)
    off = bss.find(pat, off + 1)
print("candidates:", found)

SLOT_BASE = None
for P in found:
    try:
        side = struct.unpack_from("<i", bss, P - 8)[0]
        tile = struct.unpack_from("<i", bss, P - 4)[0]
        lineh = struct.unpack_from("<i", bss, P + 16)[0]
        ds = struct.unpack_from("<i", bss, P + 20)[0]
        de = struct.unpack_from("<i", bss, P + 24)[0]
        ycnt = struct.unpack_from("<i", bss, P + 28)[0]
    except Exception:
        continue
    print("  P=%d: side=%d tile=%d lineh=%d ds=%d de=%d ycnt=%d" % (P, side, tile, lineh, ds, de, ycnt))
    if tile == ref["tile"] and lineh == ref["lineh"] and ycnt == ref["ycnt"]:
        SLOT_BASE = P - 13 * 4
if SLOT_BASE is None:
    print("slot base not identified"); sys.exit(1)
print("SLOT_BASE(bss offset) =", SLOT_BASE)

slots = struct.unpack("<36I", bss[SLOT_BASE:SLOT_BASE + 144])
names = ["camx","rayx","rayy","mapx","mapy","ddx","ddy","sdx","sdy","stepx","stepy",
         "side","tile","perp","hitx","hity","wave","lineh","ds","de","ycnt","wallx",
         "texx","texy","texi","tbase","texstep","texpos","tmpi","tmpf","base","light",
         "shade_i","wave_gi","wave_bi","wave_ri"]
print("---- last column state: game vs reference ----")
for n, v in zip(names, slots):
    is_int = n in ("mapx","mapy","stepx","stepy","side","tile","texx","texy","texi","tbase",
                   "shade_i","wave_gi","wave_bi","wave_ri","tmpi","ds","de","ycnt","lineh")
    gv = struct.unpack("<i", struct.pack("<I", v))[0] if is_int else struct.unpack("<f", struct.pack("<I", v))[0]
    rv = ref.get(n, None)
    mark = ""
    if rv is not None:
        if is_int:
            mark = "OK" if gv == rv else "DIFF"
        else:
            mark = "OK" if abs(gv - rv) < 1e-3 else ("DIFF" if abs(gv - rv) > 0.05 else "~")
    print("  %-9s game=%-14s ref=%-14s %s" % (
        n, ("%d" % gv) if is_int else ("%.6f" % gv),
        ("%d" % rv) if rv is not None else "-",
        mark))
