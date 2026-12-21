; ================================================================
; src/raycast.asm — [成员B] 3D 软光栅核心（ARCHITECTURE.md §6）
; 逐列 DDA 光线投射：
;   cameraX = x/160 - 1；rayDir = dir + plane*cameraX（无鱼眼，§1）
;   perpWallDist 写入 _g_zbuffer[x]；纹理列采样 _g_textures
;   声波动态光照（§6 公式）：
;     base_light = 0.08（DBG_FULLBRIGHT 时 1.0）
;     delta = |d - echo.radius|；delta < 1.2 → wave += (1-delta/1.2)*intensity
;     fog = 1/(1 + perpWallDist*0.18)；wave 侧重 G/B 通道
;   先填充深暗天花板/地板渐变底色
; 依赖 main.asm 已将 FPU 舍入设为截断（FISTP 即取地板）
; ================================================================
%define MOD_RAYCAST
%include "externs.inc"

section .text
_raycast_render:
    push ebx
    push esi
    push edi
    push ebp
    cld
    call _rc_fill_bg                ; 深暗背景渐变（§6）

    ; ---- base_light：F2 全亮开关（§4 DBG_FULLBRIGHT）----
    mov eax, [_g_debug_flags]
    test eax, DBG_FULLBRIGHT
    jz  .base_norm
    mov eax, [_f_base1]
    jmp .base_store
.base_norm:
    mov eax, [_f_base008]
.base_store:
    mov [_rc_base], eax

    ; ================= 逐列 DDA =================
    xor ebx, ebx                    ; x = 0
.colloop:
    ; cameraX = x/160 - 1
    mov [_rc_tmpi], ebx
    fild dword [_rc_tmpi]
    fmul dword [_f_inv160]
    fsub dword [_f_one]
    fstp dword [_rc_camx]
    ; rayDir = dir + plane*cameraX
    fld dword [_g_player + Player_plane_x]
    fmul dword [_rc_camx]
    fadd dword [_g_player + Player_dir_x]
    fstp dword [_rc_rayx]
    fld dword [_g_player + Player_plane_y]
    fmul dword [_rc_camx]
    fadd dword [_g_player + Player_dir_y]
    fstp dword [_rc_rayy]
    ; 起始格 = floor(pos)（FPU 截断模式）
    fld dword [_g_player + Player_x]
    fistp dword [_rc_mapx]
    fld dword [_g_player + Player_y]
    fistp dword [_rc_mapy]
    ; deltaDist = |1/ray|
    fld dword [_f_one]
    fld dword [_rc_rayx]
    fabs
    fdivp st1                       ; st1 = st1/st0 = 1/|rayx|
    fstp dword [_rc_ddx]
    fld dword [_f_one]
    fld dword [_rc_rayy]
    fabs
    fdivp st1
    fstp dword [_rc_ddy]
    ; stepX / sideDistX
    mov eax, [_rc_rayx]
    test eax, eax
    js  .stepx_neg
    mov dword [_rc_stepx], 1
    fild dword [_rc_mapx]
    fld1
    faddp st1                       ; map+1
    fsub dword [_g_player + Player_x]
    fmul dword [_rc_ddx]
    fstp dword [_rc_sdx]
    jmp .stepx_done
.stepx_neg:
    mov dword [_rc_stepx], -1
    fld dword [_g_player + Player_x]
    fisub dword [_rc_mapx]
    fmul dword [_rc_ddx]
    fstp dword [_rc_sdx]
.stepx_done:
    ; stepY / sideDistY
    mov eax, [_rc_rayy]
    test eax, eax
    js  .stepy_neg
    mov dword [_rc_stepy], 1
    fild dword [_rc_mapy]
    fld1
    faddp st1
    fsub dword [_g_player + Player_y]
    fmul dword [_rc_ddy]
    fstp dword [_rc_sdy]
    jmp .stepy_done
.stepy_neg:
    mov dword [_rc_stepy], -1
    fld dword [_g_player + Player_y]
    fisub dword [_rc_mapy]
    fmul dword [_rc_ddy]
    fstp dword [_rc_sdy]
.stepy_done:
    ; ---- DDA 主循环 ----
    mov dword [_rc_tile], 1         ; 越界兜底：按砖墙
.dda:
    mov eax, [_rc_sdx]
    mov edx, [_rc_sdy]
    cmp eax, edx                    ; 正浮点按位比较合法
    jae .dday
    fld dword [_rc_sdx]
    fadd dword [_rc_ddx]
    fstp dword [_rc_sdx]
    mov eax, [_rc_stepx]
    add [_rc_mapx], eax
    mov dword [_rc_side], 0
    jmp .ddachk
.dday:
    fld dword [_rc_sdy]
    fadd dword [_rc_ddy]
    fstp dword [_rc_sdy]
    mov eax, [_rc_stepy]
    add [_rc_mapy], eax
    mov dword [_rc_side], 1
.ddachk:
    mov eax, [_rc_mapx]
    cmp eax, 0
    jl  .ddaoob
    cmp eax, MAP_W - 1
    jg  .ddaoob
    mov eax, [_rc_mapy]
    cmp eax, 0
    jl  .ddaoob
    cmp eax, MAP_H - 1
    jg  .ddaoob
    mov eax, [_rc_mapy]
    shl eax, 4
    add eax, [_rc_mapx]
    movzx eax, byte [_g_map + eax]
    cmp al, TILE_EMPTY
    je  .dda                        ; 空地 → 继续
    cmp al, TILE_EXIT_OPEN
    je  .dda                        ; 开启的门透光 → 继续
    mov [_rc_tile], eax             ; 1..4 → 命中
    jmp .ddahit
.ddaoob:
    mov dword [_rc_tile], 1
.ddahit:
    ; ---- perpWallDist（无鱼眼修正距离）----
    cmp dword [_rc_side], 0
    jne .perp1
    fild dword [_rc_mapx]
    fsub dword [_g_player + Player_x]
    cmp dword [_rc_stepx], 0
    jg  .perp0_a
    fld1
    jmp .perp0_b
.perp0_a:
    fldz
.perp0_b:
    faddp st1                       ; (mapX - posX + (1-stepX)/2)
    fdiv dword [_rc_rayx]
    jmp .perp_clamp
.perp1:
    fild dword [_rc_mapy]
    fsub dword [_g_player + Player_y]
    cmp dword [_rc_stepy], 0
    jg  .perp1_a
    fld1
    jmp .perp1_b
.perp1_a:
    fldz
.perp1_b:
    faddp st1
    fdiv dword [_rc_rayy]
.perp_clamp:
    fld dword [_f_perpmin]          ; st0=0.01, st1=perp
    fcomip st1                      ; CF=1 ⇔ 0.01 < perp
    jc  .perpok
    fstp st0
    fld dword [_f_perpmin]
.perpok:
    fstp dword [_rc_perp]
    mov eax, [_rc_perp]
    mov [_g_zbuffer + ebx*4], eax   ; Z-Buffer 写入（§6）

    ; ---- 命中点世界坐标 + 声波高亮（§6 公式）----
    fld dword [_rc_rayx]
    fmul dword [_rc_perp]
    fadd dword [_g_player + Player_x]
    fstp dword [_rc_hitx]
    fld dword [_rc_rayy]
    fmul dword [_rc_perp]
    fadd dword [_g_player + Player_y]
    fstp dword [_rc_hity]
    mov dword [_rc_wave], 0
    mov esi, _g_echos
    mov edi, MAX_ECHOS
.wavloop:
    mov eax, [esi + Echo_intensity]
    test eax, eax
    js  .wnext                      ; 强度 ≤ 0 → 失效
    jz  .wnext
    fld dword [_rc_hitx]
    fsub dword [esi + Echo_x]
    fld st0
    fmulp st1                       ; dx^2
    fld dword [_rc_hity]
    fsub dword [esi + Echo_y]
    fld st0
    fmulp st1                       ; dy^2
    faddp st1                       ; d^2
    fsqrt                           ; d
    fsub dword [esi + Echo_radius]  ; d - radius
    fabs
    fmul dword [_f_invband]         ; delta/1.2
    fld1
    fsubp st1                       ; 1 - delta/1.2
    fmul dword [esi + Echo_intensity]
    fldz
    fcomip st1
    jc  .wkeep                      ; w > 0 → 累加
    fstp st0
    fldz
.wkeep:
    fadd dword [_rc_wave]
    fstp dword [_rc_wave]
.wnext:
    add esi, SIZEOF_Echo
    dec edi
    jnz .wavloop

    ; ---- 列几何：lineHeight / drawStart / drawEnd ----
    fld dword [_f_scrh]
    fdiv dword [_rc_perp]
    fld dword [_f_maxline]
    fcomip st1                      ; CF=1 ⇔ 4800 < lineh
    jnc .lh_ok
    fstp st0
    fld dword [_f_maxline]
.lh_ok:
    fistp dword [_rc_lineh]
    mov eax, SCREEN_H
    sub eax, [_rc_lineh]
    sar eax, 1
    jns .ds_ok
    xor eax, eax
.ds_ok:
    mov [_rc_ds], eax
    mov eax, SCREEN_H
    add eax, [_rc_lineh]
    sar eax, 1
    cmp eax, SCREEN_H
    jle .de_ok
    mov eax, SCREEN_H
.de_ok:
    mov [_rc_de], eax
    mov ecx, [_rc_de]
    sub ecx, [_rc_ds]
    mov [_rc_ycnt], ecx

    ; ---- wallX → texX（含镜像翻转）----
    cmp dword [_rc_side], 0
    jne .wx1
    fld dword [_rc_perp]
    fmul dword [_rc_rayy]
    fadd dword [_g_player + Player_y]
    fstp dword [_rc_wallx]
    jmp .wxfrac
.wx1:
    fld dword [_rc_perp]
    fmul dword [_rc_rayx]
    fadd dword [_g_player + Player_x]
    fstp dword [_rc_wallx]
.wxfrac:
    fld dword [_rc_wallx]
    fistp dword [_rc_tmpi]          ; floor(wallX)
    fld dword [_rc_wallx]
    fisub dword [_rc_tmpi]          ; 小数部分
    fmul dword [_f_texsize]
    fistp dword [_rc_texx]
    and dword [_rc_texx], 63
    cmp dword [_rc_side], 0
    jne .flip2
    mov eax, [_rc_rayx]
    test eax, eax
    jle .noflip
    jmp .doflip
.flip2:
    mov eax, [_rc_rayy]
    test eax, eax
    jns .noflip
.doflip:
    mov eax, 63
    sub eax, [_rc_texx]
    mov [_rc_texx], eax
.noflip:
    ; texI = tile - 1（1..4 → 0..3）
    mov eax, [_rc_tile]
    dec eax
    and eax, 3
    shl eax, 14                     ; ×16384 字节
    mov [_rc_tbase], eax
    ; texStep = 64/lineh；texPos = (ds-120+lineh/2)*step
    fld dword [_f_texsize]
    fild dword [_rc_lineh]
    fdivp st1
    fstp dword [_rc_texstep]
    mov eax, [_rc_ds]
    sub eax, SCREEN_H / 2
    mov edx, [_rc_lineh]
    shr edx, 1
    add eax, edx
    mov [_rc_tmpi], eax
    fild dword [_rc_tmpi]
    fmul dword [_rc_texstep]
    fstp dword [_rc_texpos]

    ; ---- 着色标量：shade_i = min(256, light*fog*side*256) ----
    fld dword [_rc_base]
    fadd dword [_rc_wave]
    fstp dword [_rc_light]
    fld dword [_rc_perp]
    fmul dword [_f_fogk]
    fld1
    faddp st1
    fstp dword [_rc_tmpf]
    fld dword [_f_one]
    fdiv dword [_rc_tmpf]           ; fog
    cmp dword [_rc_side], 1
    jne .rc_ns
    fmul dword [_f_sidedark]
.rc_ns:
    fmul dword [_rc_light]
    fmul dword [_f_256]
    fistp dword [_rc_shade_i]
    mov eax, [_rc_shade_i]
    cmp eax, 256
    jbe .sh_ok
    mov dword [_rc_shade_i], 256
.sh_ok:
    ; 波纹加色（侧重 G/B，§6）
    fld dword [_rc_wave]
    fmul dword [_f_wg]
    fistp dword [_rc_wave_gi]
    fld dword [_rc_wave]
    fmul dword [_f_wb]
    fistp dword [_rc_wave_bi]
    fld dword [_rc_wave]
    fmul dword [_f_wr]
    fistp dword [_rc_wave_ri]

    ; ---- 像素循环：纹理列采样 + 着色 ----
    cmp dword [_rc_ycnt], 0
    jle .nextcol
    mov edi, _g_framebuffer
    lea edi, [edi + ebx*4]          ; + 列偏移 ×4 字节/像素（像素循环关键寻址）
    mov eax, [_rc_ds]
    imul eax, eax, SCREEN_W*4       ; ds 行偏移 ×4 字节（与行步长一致）
    add edi, eax
    mov ecx, [_rc_ycnt]
.pixloop:
    fld dword [_rc_texpos]
    fistp dword [_rc_texy]
    fld dword [_rc_texpos]
    fadd dword [_rc_texstep]
    fstp dword [_rc_texpos]
    mov eax, [_rc_texy]
    and eax, 63
    shl eax, 6
    add eax, [_rc_texx]
    shl eax, 2
    add eax, [_rc_tbase]
    add eax, _g_textures
    mov eax, [eax]                  ; 0x00RRGGBB
    movzx edx, ah                   ; G
    movzx esi, al                   ; B
    shr eax, 16
    movzx eax, al                   ; R
    imul eax, [_rc_shade_i]
    shr eax, 8
    add eax, [_rc_wave_ri]
    cmp eax, 255
    jbe .pr_ok
    mov eax, 255
.pr_ok:
    imul edx, [_rc_shade_i]
    shr edx, 8
    add edx, [_rc_wave_gi]
    cmp edx, 255
    jbe .pg_ok
    mov edx, 255
.pg_ok:
    imul esi, [_rc_shade_i]
    shr esi, 8
    add esi, [_rc_wave_bi]
    cmp esi, 255
    jbe .pb_ok
    mov esi, 255
.pb_ok:
    shl eax, 16
    shl edx, 8
    or  eax, edx
    or  eax, esi
    mov [edi], eax
    add edi, SCREEN_W*4             ; 行步长 = 320 像素 × 4 字节（关键：字节 stride）
    dec ecx
    jnz near .pixloop               ; LOOP 无 near 形式，列体超过 127 字节
.nextcol:
    inc ebx
    cmp ebx, SCREEN_W
    jb  .colloop
    pop ebp
    pop edi
    pop esi
    pop ebx
    ret

; ----------------------------------------------------------------
; _rc_fill_bg — 深暗天花板/地板渐变底色（§6）
; 天花板基色 (14,16,26) 蓝黑；地板基色 (22,18,12) 暖黑；
; 亮度随靠近地平线（y=120）增强
; ----------------------------------------------------------------
_rc_fill_bg:
    push ebx
    push esi
    push edi
    push ebp
    cld
    mov edi, _g_framebuffer
    xor ebx, ebx                    ; y
.bgrow:
    mov eax, ebx
    cmp eax, SCREEN_H / 2
    jb  .bgceil
    ; ---- 地板行：t = 240 - y，暖黑 (22,18,12) ----
    mov ecx, SCREEN_H
    sub ecx, eax                    ; t
    mov esi, SCREEN_H / 2
    mov eax, ecx
    imul eax, eax, 22
    xor edx, edx
    div esi
    mov ebp, eax                    ; r
    shl ebp, 16                     ; r → bits 16-23（0x00RRGGBB；否则与 B 撞低字节）
    mov eax, ecx
    imul eax, eax, 18
    xor edx, edx
    div esi
    shl eax, 8
    or  ebp, eax                    ; g<<8
    mov eax, ecx
    imul eax, eax, 12
    xor edx, edx
    div esi
    or  ebp, eax                    ; b
    jmp .bgwrite
.bgceil:
    ; ---- 天花板行：t = y + 1，蓝黑 (14,16,26) ----
    lea ecx, [eax + 1]              ; t
    mov esi, SCREEN_H / 2
    mov eax, ecx
    imul eax, eax, 14
    xor edx, edx
    div esi
    mov ebp, eax                    ; r
    shl ebp, 16                     ; r → bits 16-23（0x00RRGGBB）
    mov eax, ecx
    imul eax, eax, 16
    xor edx, edx
    div esi
    shl eax, 8
    or  ebp, eax                    ; g<<8
    mov eax, ecx
    imul eax, eax, 26
    xor edx, edx
    div esi
    or  ebp, eax                    ; b
.bgwrite:
    mov eax, ebp                    ; !! 打包色在 EBP，rep stosd 存的是 EAX（阶段 2 关键修复）
    mov ecx, SCREEN_W
    rep stosd
    inc ebx
    cmp ebx, SCREEN_H
    jb  .bgrow
    pop ebp
    pop edi
    pop esi
    pop ebx
    ret

section .data
_f_one       dd 1.0
_f_base008   dd 0.08
_f_base1     dd 1.0
_f_inv160    dd 0.00625
_f_perpmin   dd 0.01
_f_maxline   dd 4800.0
_f_scrh      dd 240.0
_f_texsize   dd 64.0
_f_fogk      dd 0.18
_f_invband   dd 0.8333333          ; 1/1.2
_f_256       dd 256.0
_f_sidedark  dd 0.75
_f_wg        dd 110.0              ; G 通道波纹系数
_f_wb        dd 150.0              ; B 通道波纹系数
_f_wr        dd 50.0               ; R 通道波纹系数

section .bss
_rc_camx:    resd 1
_rc_rayx:    resd 1
_rc_rayy:    resd 1
_rc_mapx:    resd 1
_rc_mapy:    resd 1
_rc_ddx:     resd 1
_rc_ddy:     resd 1
_rc_sdx:     resd 1
_rc_sdy:     resd 1
_rc_stepx:   resd 1
_rc_stepy:   resd 1
_rc_side:    resd 1
_rc_tile:    resd 1
_rc_perp:    resd 1
_rc_hitx:    resd 1
_rc_hity:    resd 1
_rc_wave:    resd 1
_rc_lineh:   resd 1
_rc_ds:      resd 1
_rc_de:      resd 1
_rc_ycnt:    resd 1
_rc_wallx:   resd 1
_rc_texx:    resd 1
_rc_texy:    resd 1
_rc_texi:    resd 1
_rc_tbase:   resd 1
_rc_texstep: resd 1
_rc_texpos:  resd 1
_rc_tmpi:    resd 1
_rc_tmpf:    resd 1
_rc_base:    resd 1
_rc_light:   resd 1
_rc_shade_i: resd 1
_rc_wave_gi: resd 1
_rc_wave_bi: resd 1
_rc_wave_ri: resd 1
