# -*- coding: utf-8 -*-
# 参考渲染器：逐公式复刻 raycast.asm 的算法（阶段 2 验证用）
# 输出：bright 模式（base=1.0）从出生点 (1.5,1.5) 朝东的 320x240 帧
from PIL import Image

SCREEN_W, SCREEN_H = 320, 240
TEX = 64

MAP = [
    [1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1],
    [1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1],
    [1,0,1,1,1,0,1,1,1,0,1,1,1,0,1,1],
    [1,0,1,0,0,0,0,0,1,0,0,0,2,0,1,1],
    [1,0,1,0,1,1,1,0,1,0,1,0,1,0,1,1],
    [1,0,0,0,1,0,0,0,1,0,1,0,0,0,1,1],
    [1,1,1,0,1,1,1,0,1,0,1,1,1,0,1,1],
    [1,0,0,0,0,0,0,0,0,0,1,0,0,0,1,1],
    [1,0,1,1,1,1,1,0,1,0,1,0,1,1,1,1],
    [1,0,1,0,0,0,1,0,1,0,1,0,0,0,1,1],
    [1,0,1,0,1,0,1,0,1,0,1,1,1,0,1,1],
    [1,0,0,0,1,0,0,0,1,0,0,0,1,0,1,1],
    [1,1,1,0,1,1,1,0,1,1,1,0,1,0,1,1],
    [1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1],
    [1,2,1,1,3,1,1,1,1,1,1,1,1,2,1,1],
    [1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1],
]

def clamp8(v): return max(0, min(255, v))

def make_textures():
    texs = []
    # tex0 砖墙（通道分离 + 噪声）
    t = [[0]*TEX for _ in range(TEX)]
    for y in range(TEX):
        for x in range(TEX):
            noise = ((x*7 + y*13) & 7) - 3
            if (y % 16) == 0 or ((x + ((y//16) & 1)*8) % 16) == 0:
                r, g, b = 0x3C, 0x3A, 0x38
            else:
                bid = (((y//16)*3 + (x + ((y//16)&1)*8)//16) & 3)
                r = 0x6E + bid*5; g = 0x4C + bid*4; b = 0x3C + bid*3
            t[y][x] = (clamp8(r+noise)<<16) | (clamp8(g+noise)<<8) | clamp8(b+noise)
    texs.append(t)
    # tex1 铆钉金属墙
    t = [[0]*TEX for _ in range(TEX)]
    for y in range(TEX):
        for x in range(TEX):
            v = ((x*3 + y*11) & 7) - 3 + ((y*5) & 3) - 1
            if (x % 32) == 0: v -= 26
            if (y % 32) == 31: v -= 26
            d2 = ((x & 15) - 2)**2 + ((y & 15) - 2)**2
            if d2 <= 3:   r, g, b = 0xA8, 0xAD, 0xB5
            elif d2 <= 9: r, g, b = 0x30, 0x34, 0x3A
            else:         r, g, b = 0x56 + v, 0x5A + v, 0x62 + v
            t[y][x] = (clamp8(r)<<16) | (clamp8(g)<<8) | clamp8(b)
    texs.append(t)
    # tex2/tex3 门（打包色拆通道加噪声）
    for frame, ring, core, base in [
        (0x3A1E28, 0xA02830, 0xD84040, 0x262630),
        (0x183030, 0x28A0A8, 0x50E8E8, 0x242A34)]:
        t = [[0]*TEX for _ in range(TEX)]
        for y in range(TEX):
            for x in range(TEX):
                v = ((x*5 + y*9) & 7) - 3
                if x < 3 or x >= 61 or y < 3 or y >= 61:
                    packed = frame
                else:
                    d2 = (x-32)**2 + (y-32)**2
                    if d2 <= 49:                    packed = core
                    elif d2 <= 100:                 packed = ring
                    elif d2 > 144 and (d2 % 169) < 30: packed = ring
                    else:                           packed = base
                rr = (packed >> 16) & 255
                gg = (packed >> 8) & 255
                bb = packed & 255
                t[y][x] = (clamp8(rr+v)<<16) | (clamp8(gg+v)<<8) | clamp8(bb+v)
        texs.append(t)
    return texs

TEXS = make_textures()
fr = lambda c: (c >> 16) & 255
fg = lambda c: (c >> 8) & 255
fb_ = lambda c: c & 255

img = Image.new("RGB", (SCREEN_W, SCREEN_H))
px = img.load()

posX, posY = 1.5, 1.5
dirX, dirY = 1.0, 0.0
plX, plY = 0.0, 0.66
BASE = 1.0            # bright 模式
FOGK = 0.18
SIDEDARK = 0.75

def solid(t): return t in (1, 2, 3)

for x in range(SCREEN_W):
    camx = x / 160.0 - 1.0
    rdx = dirX + plX * camx
    rdy = dirY + plY * camx
    mx, my = int(posX), int(posY)
    ddx = abs(1.0 / rdx) if rdx != 0 else 1e9
    ddy = abs(1.0 / rdy) if rdy != 0 else 1e9
    stx = -1 if rdx < 0 else 1
    sty = -1 if rdy < 0 else 1
    sdx = (posX - mx) * ddx if rdx < 0 else (mx + 1 - posX) * ddx
    sdy = (posY - my) * ddy if rdy < 0 else (my + 1 - posY) * ddy
    side = 0; tile = 1
    for _ in range(64):
        if sdx < sdy:
            sdx += ddx; mx += stx; side = 0
        else:
            sdy += ddy; my += sty; side = 1
        if mx < 0 or mx > 15 or my < 0 or my > 15:
            tile = 1; break
        tile = MAP[my][mx]
        if solid(tile): break
    if side == 0:
        perp = (mx - posX + (0.0 if stx == 1 else 1.0)) / rdx
    else:
        perp = (my - posY + (0.0 if sty == 1 else 1.0)) / rdy
    perp = max(perp, 0.01)
    hitX, hitY = posX + rdx * perp, posY + rdy * perp
    wave = 0.0   # 无活跃声波
    lineh = int(240.0 / perp)
    if lineh > 4800: lineh = 4800
    ds = max(0, (240 - lineh) // 2)
    de = min(240, (240 + lineh) // 2)
    wallX = (posY + perp * rdy) if side == 0 else (posX + perp * rdx)
    wallX -= int(wallX)
    texX = int(wallX * 64) & 63
    if side == 0 and rdx > 0: texX = 63 - texX
    if side == 1 and rdy < 0: texX = 63 - texX
    texI = (tile - 1) & 3
    step = 64.0 / lineh
    texPos = (ds - 120 + lineh / 2.0) * step
    fog = 1.0 / (1.0 + perp * FOGK)
    light = BASE + wave
    shade = light * fog * (SIDEDARK if side == 1 else 1.0)
    shade_i = min(256, int(shade * 256))
    tex = TEXS[texI]
    for y in range(ds, de):
        ty = int(texPos) & 63
        texPos += step
        c = tex[ty][texX]
        r = clamp8((fr(c) * shade_i >> 8) + int(wave * 50))
        g = clamp8((fg(c) * shade_i >> 8) + int(wave * 110))
        b = clamp8((fb_(c) * shade_i >> 8) + int(wave * 150))
        px[x, y] = (r, g, b)
    for y in list(range(0, ds)) + list(range(de, SCREEN_H)):
        if y < 120: t = y + 1; r0, g0, b0 = 14, 16, 26
        else:       t = 240 - y; r0, g0, b0 = 22, 18, 12
        px[x, y] = (r0 * t // 120, g0 * t // 120, b0 * t // 120)

img.save(r"C:\Users\33588\AppData\Local\Temp\ref_bright.png")
print("saved ref_bright.png")
