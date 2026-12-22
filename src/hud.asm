; ================================================================
; src/hud.asm — [成员C] UI 与小地图（ARCHITECTURE.md §6）
; hud_render（PLAYING 中）：
;   屏幕中央准星；右上角 64×64 半透明小地图（4×4 px/格：墙体、玩家点、
;   朝向点、信标、声波雷达圈）；左上 5×7 点阵字库文本
;   （BEACON n/3、HP n、FPS 与 SSE2/SCALAR 标签——F3 开关）
; hud_render_overlay（标题/胜负界面）：
;   按模式填背景色并居中渲染 ECHOES IN THE DARK / YOU WIN / YOU LOSE
;   与闪烁的 PRESS ENTER —— 死亡后画面不再静默定格
; 依赖 main.asm 已将 FPU 舍入设为截断（FISTP 即取地板）
; ================================================================
%define MOD_HUD
%include "externs.inc"

section .text

; ----------------------------------------------------------------
; _hud_clamp_tile(eax) → eax 钳到 [0, MAP_W-1]
; ----------------------------------------------------------------
_hud_clamp_tile:
    test eax, eax
    jns .hct1
    xor eax, eax
    ret
.hct1:
    cmp eax, MAP_W - 1
    jbe .hct2
    mov eax, MAP_W - 1
.hct2:
    ret

; ----------------------------------------------------------------
; _hud_px(ecx=x, edx=y) — 以 [_hud_col] 画 [_hud_scale]² 方块
; ----------------------------------------------------------------
_hud_px:
    push eax
    push ebx
    push ecx
    push edx
    push edi
    mov ebx, [_hud_scale]
    imul ecx, ebx
    imul edx, ebx
    mov eax, edx
    imul eax, eax, SCREEN_W
    add eax, ecx                       ; 像素索引 = y*320 + x
    mov edi, _g_framebuffer
    lea edi, [edi + eax*4]
    mov eax, [_hud_col]                ; 颜色（索引算完再取）
    mov edx, ebx                       ; 块高
.hpx_row:
    mov ecx, ebx
.hpx_col:
    mov [edi], eax
    add edi, 4
    dec ecx
    jnz .hpx_col
    mov ecx, ebx
    shl ecx, 2                         ; scale×4（回退本行）
    sub edi, ecx
    add edi, SCREEN_W*4
    dec edx
    jnz .hpx_row
    pop edi
    pop edx
    pop ecx
    pop ebx
    pop eax
    ret

; ----------------------------------------------------------------
; _hud_block4(ecx=x, edx=y) — 画 4×4 实心块 [_hud_col]（小地图格）
; ----------------------------------------------------------------
_hud_block4:
    push eax
    push ebx
    push ecx
    push edx
    push edi
    mov eax, edx
    imul eax, eax, SCREEN_W
    add eax, ecx                       ; 像素索引 = y*320 + x
    mov edi, _g_framebuffer
    lea edi, [edi + eax*4]
    mov eax, [_hud_col]                ; 颜色（索引算完再取）
    mov ebx, 4
.hb4_row:
    mov ecx, 4
.hb4_col:
    mov [edi], eax
    add edi, 4
    dec ecx
    jnz .hb4_col
    add edi, SCREEN_W*4 - 16
    dec ebx
    jnz .hb4_row
    pop edi
    pop edx
    pop ecx
    pop ebx
    pop eax
    ret

; ----------------------------------------------------------------
; _hud_char(edi=字形指针, ecx=x, edx=y) — 画一个 5×7 字形
; 字形 7 行，bit4=最左列；保持 ebx
; ----------------------------------------------------------------
_hud_char:
    push ebx
    mov [_hud_cx], ecx
    mov [_hud_cy], edx
    xor ebx, ebx                       ; 行 0..6
.hc_row:
    movzx eax, byte [edi + ebx]
    mov dword [_hud_ci], 4
.hc_col:
    mov ecx, [_hud_ci]
    bt eax, ecx
    jnc .hc_off
    mov edx, 4
    sub edx, ecx
    mov ecx, [_hud_cx]
    add ecx, edx
    mov edx, [_hud_cy]
    add edx, ebx
    call _hud_px
.hc_off:
    dec dword [_hud_ci]
    jns .hc_col
    inc ebx
    cmp ebx, 7
    jb .hc_row
    pop ebx
    ret

; ----------------------------------------------------------------
; _hud_text — 画 [_hud_strp] 的 ASCIIZ 串，笔位 [_hud_x]/[_hud_y]
; （未缩放单位，_hud_px 内乘 scale），字间步进 6 个未缩放单位
; （= 6×scale 像素；原步进 6×scale 个未缩放单位经二次缩放变成
;   6×scale² 像素，scale≥2 时文字横向溢出折行——overlay 修复记录）
; 颜色/缩放取 [_hud_col]/[_hud_scale]；未知字符→"/" 字形
; ----------------------------------------------------------------
_hud_text:
    push ebx
    push esi
    push edi
    mov esi, [_hud_strp]
.ht_loop:
    movzx eax, byte [esi]
    test eax, eax
    jz .ht_done
    mov edi, _hud_alpha
    xor ebx, ebx
.ht_find:
    cmp byte [edi], al
    je .ht_hit
    inc edi
    inc ebx
    cmp ebx, 31
    jb .ht_find
    mov ebx, 30                        ; 未命中 → 字母表末位（空格字形）
.ht_hit:
    imul ebx, ebx, 7
    mov edi, _hud_font
    add edi, ebx
    mov ecx, [_hud_x]
    mov edx, [_hud_y]
    call _hud_char
    add dword [_hud_x], 6              ; 6 个未缩放单位 = 6×scale 像素步进
    inc esi
    jmp .ht_loop
.ht_done:
    pop edi
    pop esi
    pop ebx
    ret

; ----------------------------------------------------------------
; _hud_num(eax=整数) → eax = _hud_numbuf 内十进制串指针
; ----------------------------------------------------------------
_hud_num:
    push ebx
    mov edi, _hud_numbuf + 15
    mov byte [edi], 0
    mov ebx, 10
.hn_loop:
    xor edx, edx
    div ebx
    add dl, '0'
    dec edi
    mov [edi], dl
    test eax, eax
    jnz .hn_loop
    mov eax, edi
    pop ebx
    ret

; ----------------------------------------------------------------
; _hud_tilecol(al=地图格) → eax = 小地图颜色
; ----------------------------------------------------------------
_hud_tilecol:
    cmp al, TILE_WALL_BRICK
    je .tc1
    cmp al, TILE_WALL_METAL
    je .tc2
    cmp al, TILE_EXIT_LOCK
    je .tc3
    cmp al, TILE_EXIT_OPEN
    je .tc4
    mov eax, 0x00101418                ; 空地：近黑
    ret
.tc1: mov eax, 0x005A5A62            ; 砖墙
      ret
.tc2: mov eax, 0x00687078            ; 金属墙
      ret
.tc3: mov eax, 0x00703038            ; 锁定撤离门：暗红
      ret
.tc4: mov eax, 0x0030A8B0            ; 开启撤离门：青
      ret

; ----------------------------------------------------------------
; _hud_render — PLAYING 中的游戏 HUD（§6）
; ----------------------------------------------------------------
_hud_render:
    push ebx
    push esi
    push edi

    ; ---- 准星（屏幕中央，微弱）----
    mov dword [_hud_scale], 1
    mov dword [_hud_col], 0x00283038
    mov edx, 116
.hcv:
    cmp edx, 120
    je .hcv_skip
    mov ecx, 160
    call _hud_px
.hcv_skip:
    inc edx
    cmp edx, 125
    jb .hcv
    mov ecx, 156
.hch:
    cmp ecx, 160
    je .hch_skip
    mov edx, 120
    call _hud_px
.hch_skip:
    inc ecx
    cmp ecx, 165
    jb .hch
    mov dword [_hud_col], 0x00505860
    mov ecx, 160
    mov edx, 120
    call _hud_px

    ; ---- 小地图：右上 (252,4)，16×16 格 × 4×4 px，50% 混合 ----
    mov dword [_hud_ty], 0
.hmm_row:
    mov dword [_hud_tx], 0
.hmm_col:
    mov eax, [_hud_ty]
    shl eax, 4
    add eax, [_hud_tx]
    movzx eax, byte [_g_map + eax]
    call _hud_tilecol
    mov [_hud_tmpc], eax
    mov dword [_hud_py], 0
.hmm_py:
    mov dword [_hud_px2], 0
.hmm_px:
    mov eax, [_hud_tx]
    shl eax, 2
    add eax, [_hud_px2]
    add eax, 252                       ; 像素索引 = y*320 + x
    mov [_hud_tmpi], eax
    mov eax, [_hud_ty]
    shl eax, 2
    add eax, [_hud_py]
    add eax, 4
    imul eax, eax, SCREEN_W
    add eax, [_hud_tmpi]
    mov ecx, [_g_framebuffer + eax*4]
    shr ecx, 1
    and ecx, 0x7F7F7F
    mov edx, [_hud_tmpc]
    shr edx, 1
    and edx, 0x7F7F7F
    add ecx, edx
    mov [_g_framebuffer + eax*4], ecx
    inc dword [_hud_px2]
    cmp dword [_hud_px2], 4
    jb .hmm_px
    inc dword [_hud_py]
    cmp dword [_hud_py], 4
    jb .hmm_py
    inc dword [_hud_tx]
    cmp dword [_hud_tx], 16
    jb .hmm_col
    inc dword [_hud_ty]
    cmp dword [_hud_ty], 16
    jb .hmm_row

    ; ---- 玩家点（亮）----
    fld dword [_g_player + Player_x]
    fistp dword [_hud_ptx]
    fld dword [_g_player + Player_y]
    fistp dword [_hud_pty]
    mov eax, [_hud_ptx]
    call _hud_clamp_tile
    mov [_hud_ptx], eax
    mov eax, [_hud_pty]
    call _hud_clamp_tile
    mov [_hud_pty], eax
    mov dword [_hud_col], 0x00E0E8F0
    mov ecx, [_hud_ptx]
    shl ecx, 2
    add ecx, 252
    mov edx, [_hud_pty]
    shl edx, 2
    add edx, 4
    call _hud_block4

    ; ---- 朝向点（玩家位置 + 朝向×1.2 格）----
    fld dword [_g_player + Player_dir_x]
    fmul dword [_hud_f_12]
    fadd dword [_g_player + Player_x]
    fistp dword [_hud_ptx]
    fld dword [_g_player + Player_dir_y]
    fmul dword [_hud_f_12]
    fadd dword [_g_player + Player_y]
    fistp dword [_hud_pty]
    mov eax, [_hud_ptx]
    call _hud_clamp_tile
    mov [_hud_ptx], eax
    mov eax, [_hud_pty]
    call _hud_clamp_tile
    mov [_hud_pty], eax
    mov dword [_hud_col], 0x00FFFFFF
    mov dword [_hud_scale], 2
    ; _hud_px 会乘 scale：传半坐标使 2×2 点落在像素 (4·ptx+252, 4·pty+4)
    ; （原直接传像素坐标，经二次缩放后白点飘到屏幕中部——修复记录）
    mov ecx, [_hud_ptx]
    shl ecx, 1
    add ecx, 126
    mov edx, [_hud_pty]
    shl edx, 1
    add edx, 2
    call _hud_px
    mov dword [_hud_scale], 1

    ; ---- 信标（青色块；拾取后 type=NONE 自动消失）----
    mov esi, _g_entities
    mov edi, MAX_ENTITIES
.hb_loop:
    cmp dword [esi + Ent_type], ENT_BEACON
    jne .hb_next
    fld dword [esi + Ent_x]
    fistp dword [_hud_ptx]
    fld dword [esi + Ent_y]
    fistp dword [_hud_pty]
    mov eax, [_hud_ptx]
    call _hud_clamp_tile
    mov [_hud_ptx], eax
    mov eax, [_hud_pty]
    call _hud_clamp_tile
    mov [_hud_pty], eax
    mov dword [_hud_col], 0x0030D8E0
    mov ecx, [_hud_ptx]
    shl ecx, 2
    add ecx, 252
    mov edx, [_hud_pty]
    shl edx, 2
    add edx, 4
    call _hud_block4
.hb_next:
    add esi, SIZEOF_Entity
    dec edi
    jnz .hb_loop

    ; ---- 声波雷达圈（每波 24 个采样点）----
    mov esi, _g_echos
    mov edi, MAX_ECHOS
.he_loop:
    cmp dword [esi + Echo_intensity], 0
    jle .he_next
    mov dword [_hud_ci], 0
.he_ang:
    fild dword [_hud_ci]
    fmul dword [_hud_2pi24]
    fsincos                            ; st0=cos, st1=sin
    fmul dword [esi + Echo_radius]
    fadd dword [esi + Echo_x]
    fmul dword [_hud_f_4]
    fadd dword [_hud_f_252]
    fistp dword [_hud_tmpi]            ; 屏幕像素 x
    fmul dword [esi + Echo_radius]
    fadd dword [esi + Echo_y]
    fmul dword [_hud_f_4]
    fadd dword [_hud_f_4]
    fistp dword [_hud_pty]             ; 屏幕像素 y
    mov eax, [_hud_tmpi]
    sub eax, 252
    cmp eax, 0
    jl .he_aplot                       ; 地图外 → 跳过
    cmp eax, 64
    jge .he_aplot
    mov eax, [_hud_pty]
    sub eax, 4
    cmp eax, 0
    jl .he_aplot
    cmp eax, 64
    jge .he_aplot
    mov dword [_hud_col], 0x0060E8F0
    mov dword [_hud_scale], 1
    mov ecx, [_hud_tmpi]
    mov edx, [_hud_pty]
    call _hud_px
.he_aplot:
    inc dword [_hud_ci]
    cmp dword [_hud_ci], 24
    jb .he_ang
.he_next:
    add esi, SIZEOF_Echo
    dec edi
    jnz .he_loop

    ; ---- 文本（左上，5×7 字库）----
    mov dword [_hud_scale], 1
    mov dword [_hud_col], 0x00A8C4CC
    ; BEACON n/3
    mov esi, _hud_s_beacon
    mov edi, _hud_numbuf
    mov ecx, 10
    cld
    rep movsb                          ; "BEACON /3\0"
    mov eax, [_g_player + Player_beacons]
    add al, '0'
    mov byte [_hud_numbuf + 6], al
    mov dword [_hud_strp], _hud_numbuf
    mov dword [_hud_x], 4
    mov dword [_hud_y], 4
    call _hud_text
    ; HP n
    mov esi, _hud_s_hp
    mov edi, _hud_numbuf
    mov ecx, 4
    rep movsb                          ; "HP \0"
    mov eax, [_g_player + Player_hp]
    test eax, eax
    jns .hptxt_ok
    xor eax, eax                       ; 钳 0
.hptxt_ok:
    add al, '0'
    mov byte [_hud_numbuf + 3], al
    mov byte [_hud_numbuf + 4], 0
    mov dword [_hud_strp], _hud_numbuf
    mov dword [_hud_x], 4
    mov dword [_hud_y], 13
    call _hud_text
    ; FPS 与渲染模式标签（F3 开关）
    mov eax, [_g_debug_flags]
    test eax, DBG_SHOW_FPS
    jz .hf_skip
    mov esi, _hud_s_fps
    mov edi, _hud_numbuf
    mov ecx, 5
    rep movsb                          ; "FPS \0"（含占位 0）
    mov eax, [_g_state + GS_fps]
    call _hud_num
    mov esi, eax
    mov edi, _hud_numbuf + 4
    cld
.hf_copy:
    lodsb
    stosb
    test al, al
    jnz .hf_copy
    mov dword [_hud_strp], _hud_numbuf
    mov dword [_hud_x], 4
    mov dword [_hud_y], 22
    call _hud_text
    mov eax, [_g_debug_flags]
    test eax, DBG_USE_SSE2
    jz .hf_scalar
    mov dword [_hud_strp], _hud_s_sse2
    jmp .hf_mode
.hf_scalar:
    mov dword [_hud_strp], _hud_s_scalar
.hf_mode:
    mov dword [_hud_x], 4
    mov dword [_hud_y], 31
    call _hud_text
.hf_skip:
    pop edi
    pop esi
    pop ebx
    ret

; ----------------------------------------------------------------
; _hud_render_overlay — 标题 / 胜利 / 失败界面（§6）
; ----------------------------------------------------------------
_hud_render_overlay:
    push ebx
    push esi
    push edi
    cld
    ; ---- 背景填充（按模式）----
    mov eax, [_g_state + GS_mode]
    cmp eax, MODE_WIN
    je .ov_win
    cmp eax, MODE_LOSE
    je .ov_lose
    mov eax, 0x00090C13                ; 标题：深蓝黑
    jmp .ov_fill
.ov_win:
    mov eax, 0x00071211                ; 胜利：暗青
    jmp .ov_fill
.ov_lose:
    mov eax, 0x00110808                ; 失败：暗红
.ov_fill:
    mov edi, _g_framebuffer
    mov ecx, SCREEN_PIXELS
    rep stosd

    ; ---- 闪烁累加 ----
    fld dword [_hud_acc]
    fadd dword [_g_state + GS_dt]
    fstp dword [_hud_acc]
    fld dword [_hud_acc]
    fmul dword [_hud_two]
    fistp dword [_hud_tmpi]
    test dword [_hud_tmpi], 1
    jz .ov_press                       ; 偶数半秒 → 显示

    mov dword [_hud_scale], 1
    mov dword [_hud_col], 0x0090A0A8
    mov dword [_hud_strp], _hud_s_press
    mov dword [_hud_x], 127
    mov dword [_hud_y], 190
    call _hud_text
.ov_press:

    ; ---- 按模式渲染主文本 ----
    mov eax, [_g_state + GS_mode]
    cmp eax, MODE_WIN
    je .ov_t_win
    cmp eax, MODE_LOSE
    je .ov_t_lose
    ; ---- 标题 ----（坐标为未缩放单位：像素位 = 值×scale，须保证
    ;  值×scale+scale ≤ 320/240，否则 _hud_px 越界写崩溃——修复记录）
    mov dword [_hud_scale], 3
    mov dword [_hud_col], 0x00C8D8E0
    mov dword [_hud_strp], _hud_s_echoes
    mov dword [_hud_x], 35             ; 像素 x=105..210
    mov dword [_hud_y], 20             ; 像素行 60..80
    call _hud_text
    mov dword [_hud_scale], 2
    mov dword [_hud_col], 0x00607888
    mov dword [_hud_strp], _hud_s_dark
    mov dword [_hud_x], 47             ; 像素 x=94..224
    mov dword [_hud_y], 48             ; 像素行 96..109
    call _hud_text
    jmp .ov_done
.ov_t_win:
    mov dword [_hud_scale], 3
    mov dword [_hud_col], 0x0048E0D0
    mov dword [_hud_strp], _hud_s_win
    mov dword [_hud_x], 32             ; 像素 x=96..219
    mov dword [_hud_y], 36             ; 像素行 108..126
    call _hud_text
    jmp .ov_done
.ov_t_lose:
    mov dword [_hud_scale], 3
    mov dword [_hud_col], 0x00D85858
    mov dword [_hud_strp], _hud_s_lose
    mov dword [_hud_x], 29             ; 像素 x=87..228
    mov dword [_hud_y], 36             ; 像素行 108..126
    call _hud_text
.ov_done:
    pop edi
    pop esi
    pop ebx
    ret

section .data
; ---- 5×7 字库（31 个字形 × 7 字节，bit4=最左列；顺序 = _hud_alpha）----
_hud_alpha db "ABCDEFHIKLNOPRSTUWY0123456789/ "
_hud_font:
    db 0x0E,0x11,0x11,0x1F,0x11,0x11,0x11   ; A
    db 0x1E,0x11,0x11,0x1E,0x11,0x11,0x1E   ; B
    db 0x0E,0x11,0x10,0x10,0x10,0x11,0x0E   ; C
    db 0x1C,0x12,0x11,0x11,0x11,0x12,0x1C   ; D
    db 0x1F,0x10,0x10,0x1E,0x10,0x10,0x1F   ; E
    db 0x1F,0x10,0x10,0x1E,0x10,0x10,0x10   ; F
    db 0x11,0x11,0x11,0x1F,0x11,0x11,0x11   ; H
    db 0x0E,0x04,0x04,0x04,0x04,0x04,0x0E   ; I
    db 0x11,0x12,0x14,0x18,0x14,0x12,0x11   ; K
    db 0x10,0x10,0x10,0x10,0x10,0x10,0x1F   ; L
    db 0x11,0x19,0x15,0x13,0x11,0x11,0x11   ; N
    db 0x0E,0x11,0x11,0x11,0x11,0x11,0x0E   ; O
    db 0x1E,0x11,0x11,0x1E,0x10,0x10,0x10   ; P
    db 0x1E,0x11,0x11,0x1E,0x14,0x12,0x11   ; R
    db 0x0F,0x10,0x10,0x0E,0x01,0x01,0x1E   ; S
    db 0x1F,0x04,0x04,0x04,0x04,0x04,0x04   ; T
    db 0x11,0x11,0x11,0x11,0x11,0x11,0x0E   ; U
    db 0x11,0x11,0x11,0x15,0x15,0x15,0x0A   ; W
    db 0x11,0x11,0x0A,0x04,0x04,0x04,0x04   ; Y
    db 0x0E,0x11,0x13,0x15,0x19,0x11,0x0E   ; 0
    db 0x04,0x0C,0x04,0x04,0x04,0x04,0x0E   ; 1
    db 0x0E,0x11,0x01,0x02,0x04,0x08,0x1F   ; 2
    db 0x1E,0x11,0x01,0x02,0x01,0x11,0x0E   ; 3
    db 0x02,0x06,0x0A,0x12,0x1F,0x02,0x02   ; 4
    db 0x1F,0x10,0x1E,0x01,0x01,0x11,0x0E   ; 5
    db 0x06,0x08,0x10,0x1E,0x11,0x11,0x0E   ; 6
    db 0x1F,0x01,0x02,0x04,0x08,0x08,0x08   ; 7
    db 0x0E,0x11,0x11,0x0E,0x11,0x11,0x0E   ; 8
    db 0x0E,0x11,0x11,0x0F,0x01,0x02,0x0C   ; 9
    db 0x01,0x01,0x02,0x04,0x08,0x10,0x10   ; /
    db 0x00,0x00,0x00,0x00,0x00,0x00,0x00   ; 空格
_hud_s_beacon db "BEACON /3", 0
_hud_s_hp     db "HP ", 0
_hud_s_fps    db "FPS ", 0
_hud_s_sse2   db "SSE2", 0
_hud_s_scalar db "SCALAR", 0
_hud_s_echoes db "ECHOES", 0
_hud_s_dark   db "IN THE DARK", 0
_hud_s_press  db "PRESS ENTER", 0
_hud_s_win    db "YOU WIN", 0
_hud_s_lose   db "YOU LOSE", 0
_hud_2pi24    dd 0.26179939             ; 2π/24（雷达圈采样步长）
_hud_f_12     dd 1.2                    ; 朝向点距离（格）
_hud_f_4      dd 4.0
_hud_f_252    dd 252.0
_hud_two      dd 2.0

section .bss
_hud_scale:  resd 1
_hud_col:    resd 1
_hud_strp:   resd 1
_hud_x:      resd 1
_hud_y:      resd 1
_hud_cx:     resd 1
_hud_cy:     resd 1
_hud_ci:     resd 1                    ; 字形列位 / 雷达角度序号
_hud_numbuf: resb 16
_hud_tmpi:   resd 1
_hud_tmpc:   resd 1
_hud_ty:     resd 1
_hud_tx:     resd 1
_hud_py:     resd 1
_hud_px2:    resd 1
_hud_ptx:    resd 1
_hud_pty:    resd 1
_hud_acc:    resd 1                    ; 界面闪烁累加器
