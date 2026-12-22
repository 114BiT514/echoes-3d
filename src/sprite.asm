; ================================================================
; src/sprite.asm — [成员B] 公告板（Billboard）实体绘制（ARCHITECTURE.md §6）
; 实体按到玩家距离平方降序冒泡排序（远→近）；相机矩阵逆变换：
;   trX = invDet·(dirY·sx − dirX·sy)，trY = invDet·(planeX·sy − planeY·sx)
;   screenX = 160·(1 + trX/trY)，底边贴地（floor 线 = 120 + 120/trY）
; 逐列 trY < _g_zbuffer[x] 深度遮挡；0x00FF00FF 透明抠图；
; 着色与 raycast 一致：(base+wave)×fog×256 + 声波加色（侧重 G/B）；
; 怪物眼睛像素（texR ≥ 0xC0）保留最小自发光 max(shaded, tex×0.45)
; 依赖 main.asm 已将 FPU 舍入设为截断（FISTP 即取地板）
; ================================================================
%define MOD_SPRITE
%include "externs.inc"

section .text
_sprite_render:
    push ebx
    push esi
    push edi
    ; ---- base light（F2 全亮开关，与 raycast 一致）----
    mov eax, [_g_debug_flags]
    test eax, DBG_FULLBRIGHT
    jz  .sp_bn
    mov eax, [_sp_f_one]
    jmp .sp_bs
.sp_bn:
    mov eax, [_sp_f_base]
.sp_bs:
    mov [_sp_base], eax

    ; ---- 收集活跃实体 → 索引表 + 距离平方 ----
    mov dword [_sp_count], 0
    mov edi, _g_entities
    xor ebx, ebx                       ; slot
.sp_collect:
    cmp ebx, MAX_ENTITIES
    jae .sp_coll_done
    cmp dword [edi + Ent_type], ENT_NONE
    je  .sp_coll_next
    mov esi, [_sp_count]
    mov [_sp_idx + esi], bl
    fld dword [edi + Ent_x]
    fsub dword [_g_player + Player_x]
    fld st0
    fmulp st1, st0                     ; dx²
    fld dword [edi + Ent_y]
    fsub dword [_g_player + Player_y]
    fld st0
    fmulp st1, st0                     ; dy²
    faddp st1, st0
    fstp dword [_sp_d2 + esi*4]
    inc dword [_sp_count]
.sp_coll_next:
    add edi, SIZEOF_Entity
    inc ebx
    jmp .sp_collect
.sp_coll_done:

    ; ---- 冒泡排序：d² 降序（正值浮点可按位比较，同 raycast）----
    mov eax, [_sp_count]
    cmp eax, 2
    jb  .sp_render
    dec eax
    mov [_sp_n1], eax                  ; count-1：轮数与内层上界
    mov dword [_sp_pass], 0
.sp_outer:
    xor ebx, ebx
.sp_inner:
    mov eax, [_sp_n1]
    cmp ebx, eax
    jae .sp_outer_next
    mov eax, [_sp_d2 + ebx*4]
    mov ecx, [_sp_d2 + ebx*4 + 4]
    cmp eax, ecx
    jae .sp_inner_next                 ; 前者更远 → 顺序已对
    mov [_sp_d2 + ebx*4], ecx
    mov [_sp_d2 + ebx*4 + 4], eax
    movzx eax, byte [_sp_idx + ebx]
    mov [_sp_tmpi], eax
    movzx eax, byte [_sp_idx + ebx + 1]
    mov [_sp_idx + ebx], al
    mov eax, [_sp_tmpi]
    mov [_sp_idx + ebx + 1], al
.sp_inner_next:
    inc ebx
    jmp .sp_inner
.sp_outer_next:
    mov eax, [_sp_pass]
    inc eax
    mov [_sp_pass], eax
    cmp eax, [_sp_n1]
    jb  .sp_outer

    ; ---- 远→近逐个渲染 ----
.sp_render:
    xor ebx, ebx                       ; 渲染序号
.sp_rloop:
    mov eax, [_sp_count]
    cmp ebx, eax
    jae .sp_done
    movzx esi, byte [_sp_idx + ebx]    ; slot
    imul ecx, esi, 24
    add ecx, _g_entities               ; ecx = 实体指针

    ; ---- 相机逆变换 ----
    fld dword [_g_player + Player_plane_x]
    fmul dword [_g_player + Player_dir_y]
    fld dword [_g_player + Player_dir_x]
    fmul dword [_g_player + Player_plane_y]
    fsubp st1, st0                     ; det
    fstp dword [_sp_det]
    fld1
    fdiv dword [_sp_det]
    fstp dword [_sp_inv]               ; invDet
    fld dword [ecx + Ent_x]
    fsub dword [_g_player + Player_x]
    fstp dword [_sp_sx]
    fld dword [ecx + Ent_y]
    fsub dword [_g_player + Player_y]
    fstp dword [_sp_sy]
    ; trX = inv·(dirY·sx − dirX·sy)
    fld dword [_g_player + Player_dir_y]
    fmul dword [_sp_sx]
    fld dword [_g_player + Player_dir_x]
    fmul dword [_sp_sy]
    fsubp st1, st0
    fmul dword [_sp_inv]
    fstp dword [_sp_trx]
    ; trY = inv·(planeX·sy − planeY·sx)
    fld dword [_g_player + Player_plane_x]
    fmul dword [_sp_sy]
    fld dword [_g_player + Player_plane_y]
    fmul dword [_sp_sx]
    fsubp st1, st0
    fmul dword [_sp_inv]
    fstp dword [_sp_try]
    ; trY ≤ 0.1 → 背面/贴面跳过
    fld dword [_sp_try]
    fld dword [_sp_f_min]
    fcomip st1                         ; CF=1 ⇔ 0.1 < trY
    fstp st0
    jnc .sp_next

    ; ---- 实体位置处声波强度（每实体一次）----
    mov dword [_sp_wave], 0
    mov esi, _g_echos
    mov edx, MAX_ECHOS
.sp_wloop:
    cmp dword [esi + Echo_intensity], 0
    jle .sp_wnext
    fld dword [ecx + Ent_x]
    fsub dword [esi + Echo_x]
    fld st0
    fmulp st1, st0
    fld dword [ecx + Ent_y]
    fsub dword [esi + Echo_y]
    fld st0
    fmulp st1, st0
    faddp st1, st0
    fsqrt
    fsub dword [esi + Echo_radius]
    fabs
    fmul dword [_sp_f_invb]
    fld1
    fsubp st1, st0
    fmul dword [esi + Echo_intensity]
    fldz
    fcomip st1                         ; CF=1 ⇔ 0 < w
    jc  .sp_wkeep
    fstp st0
    fldz
.sp_wkeep:
    fadd dword [_sp_wave]
    fstp dword [_sp_wave]
.sp_wnext:
    add esi, SIZEOF_Echo
    dec edx
    jnz .sp_wloop

    ; ---- 屏幕几何：screenX / h / 底边贴地 ----
    fld dword [_sp_trx]
    fdiv dword [_sp_try]
    fld1
    faddp st1, st0
    fmul dword [_sp_f_160]
    fstp dword [_sp_sxc]
    fld dword [_sp_f_144]              ; h = 144/trY（0.6 格高 × 240px/格）
    fdiv dword [_sp_try]
    fstp dword [_sp_hf]
    fld dword [_sp_hf]
    fld dword [_sp_f_2]
    fcomip st1                         ; CF=1 ⇔ 2 < h
    fstp st0
    jnc .sp_next                       ; 太远（亚像素）→ 跳过
    fld dword [_sp_f_maxh]
    fcomp dword [_sp_hf]
    fstsw ax
    sahf
    jb  .sp_hclamp                     ; h > 1440 → 钳位
    jmp .sp_hok
.sp_hclamp:
    mov eax, [_sp_f_maxh]
    mov [_sp_hf], eax
.sp_hok:
    fld dword [_sp_f_120]              ; bottom = 120 + 120/trY（地面线）
    fdiv dword [_sp_try]
    fadd dword [_sp_f_120]
    fstp dword [_sp_botf]
    fld dword [_sp_botf]               ; top = bottom − h
    fsub dword [_sp_hf]
    fstp dword [_sp_topf]
    fld dword [_sp_hf]
    fistp dword [_sp_h]
    fld dword [_sp_sxc]
    fld dword [_sp_hf]
    fmul dword [_sp_half]
    fsubp st1, st0                     ; screenX − h/2
    fistp dword [_sp_x0]
    mov eax, [_sp_x0]
    add eax, [_sp_h]
    mov [_sp_x1], eax
    fld dword [_sp_topf]
    fistp dword [_sp_top]
    fld dword [_sp_botf]
    fistp dword [_sp_bot]

    ; ---- 着色标量（每实体一次）：shade_i = min(256,(base+wave)·fog·256) ----
    fld dword [_sp_base]
    fadd dword [_sp_wave]
    fstp dword [_sp_light]
    fld dword [_sp_try]
    fmul dword [_sp_f_fogk]
    fld1
    faddp st1, st0
    fstp dword [_sp_tmpf]
    fld1
    fdiv dword [_sp_tmpf]              ; fog
    fmul dword [_sp_light]
    fmul dword [_sp_f_256]
    fistp dword [_sp_shade]
    mov eax, [_sp_shade]
    cmp eax, 256
    jbe .sp_shok
    mov dword [_sp_shade], 256
.sp_shok:
    fld dword [_sp_wave]
    fmul dword [_sp_f_wr]
    fistp dword [_sp_wri]
    fld dword [_sp_wave]
    fmul dword [_sp_f_wg]
    fistp dword [_sp_wgi]
    fld dword [_sp_wave]
    fmul dword [_sp_f_wb]
    fistp dword [_sp_wbi]
    ; 纹理基址：type-1（1 敌人→0，2 信标→1），每张 4096 字节
    mov eax, [ecx + Ent_type]
    dec eax
    and eax, 1
    shl eax, 12
    mov [_sp_tbase], eax
    ; 眼睛自发光仅对敌人
    cmp dword [ecx + Ent_type], ENT_ENEMY
    jne .sp_nglow
    mov dword [_sp_glow], 1
    jmp .sp_glowd
.sp_nglow:
    mov dword [_sp_glow], 0
.sp_glowd:
    ; ---- 像素循环范围与纹理步进 ----
    mov eax, [_sp_top]
    cmp eax, 0
    jns .sp_y0ok
    xor eax, eax
.sp_y0ok:
    mov [_sp_y0], eax
    mov eax, [_sp_bot]
    cmp eax, SCREEN_H
    jle .sp_y1ok
    mov eax, SCREEN_H
.sp_y1ok:
    mov [_sp_y1], eax
    mov dword [_sp_tmpi], 32*65536
    fild dword [_sp_tmpi]
    fild dword [_sp_h]
    fdivp st1, st0                     ; (32<<16)/h，16.16 定点
    fistp dword [_sp_ystep]
    mov eax, [_sp_y0]
    sub eax, [_sp_top]
    imul eax, [_sp_ystep]
    mov [_sp_tyfp], eax

    ; ---- 列循环 ----
    mov eax, [_sp_x0]
    cmp eax, 0
    jns .sp_x0ok
    xor eax, eax
.sp_x0ok:
    mov [_sp_xc], eax
.sp_col:
    mov eax, [_sp_xc]
    cmp eax, [_sp_x1]
    jge .sp_next                      ; 有符号比较：x1 = x0+h 可为负（精灵完全在
                                      ; 屏幕左侧外，x0<0 时 xc 从 0 起步）。原无符号
                                      ; jae 会把负 x1 当 ~4e9，xc 空转 2^32 次 ≈ 1.1s/帧
                                      ; → 怪物绕到身侧/身后时整局卡顿（§6 修复记录）
    cmp eax, SCREEN_W
    jae .sp_colnext
    ; zbuffer 遮挡：trY < zbuf[x] 才绘制
    fld dword [_sp_try]
    fcomp dword [_g_zbuffer + eax*4]
    fstsw ax
    sahf
    jae .sp_colnext                    ; trY ≥ zbuf → 被墙挡住
    ; texX = (xc − x0)·32/h
    mov eax, [_sp_xc]
    sub eax, [_sp_x0]
    mov [_sp_tmpi], eax
    fild dword [_sp_tmpi]
    fmul dword [_sp_f_32]
    fild dword [_sp_h]
    fdivp st1, st0
    fistp dword [_sp_texx]
    and dword [_sp_texx], 31
    ; fb 游标 = framebuffer + xc*4 + y0*stride
    mov edi, _g_framebuffer
    mov eax, [_sp_xc]
    lea edi, [edi + eax*4]
    mov eax, [_sp_y0]
    imul eax, eax, SCREEN_W*4
    add edi, eax
    mov eax, [_sp_y1]
    sub eax, [_sp_y0]
    mov ecx, eax                       ; 像素数（ecx 已完成实体指针使命）
    jle .sp_colnext
.sp_pix:
    ; 取 texel：sprites[tbase + (ty<<5 + texX)*4]
    mov eax, [_sp_tyfp]
    shr eax, 16
    and eax, 31
    shl eax, 5
    add eax, [_sp_texx]
    shl eax, 2
    add eax, [_sp_tbase]
    add eax, _g_sprites
    mov eax, [eax]
    mov [_sp_tex], eax
    and eax, 0x00FFFFFF
    cmp eax, 0x00FF00FF                ; 品红 = 透明
    je  .sp_pskip
    ; 通道拆分着色：out = clamp(tex·shade>>8 + wave_add)
    mov eax, [_sp_tex]
    movzx edx, ah                      ; G
    movzx esi, al                      ; B
    shr eax, 16
    movzx eax, al                      ; R
    imul eax, [_sp_shade]
    shr eax, 8
    add eax, [_sp_wri]
    cmp eax, 255
    jbe .sp_pr
    mov eax, 255
.sp_pr:
    imul edx, [_sp_shade]
    shr edx, 8
    add edx, [_sp_wgi]
    cmp edx, 255
    jbe .sp_pg
    mov edx, 255
.sp_pg:
    imul esi, [_sp_shade]
    shr esi, 8
    add esi, [_sp_wbi]
    cmp esi, 255
    jbe .sp_pb
    mov esi, 255
.sp_pb:
    mov [_sp_oR], eax
    mov [_sp_oG], edx
    mov [_sp_oB], esi
    ; 敌人眼睛自发光：texR ≥ 0xC0 → 各通道 max(shaded, tex·115>>8)
    cmp dword [_sp_glow], 0
    je  .sp_put
    mov eax, [_sp_tex]
    shr eax, 16
    and eax, 255
    imul eax, eax, 115
    shr eax, 8
    cmp [_sp_oR], eax
    jae .sp_gg1
    mov [_sp_oR], eax
.sp_gg1:
    mov eax, [_sp_tex]
    shr eax, 8
    and eax, 255
    imul eax, eax, 115
    shr eax, 8
    cmp [_sp_oG], eax
    jae .sp_gg2
    mov [_sp_oG], eax
.sp_gg2:
    mov eax, [_sp_tex]
    and eax, 255
    imul eax, eax, 115
    shr eax, 8
    cmp [_sp_oB], eax
    jae .sp_gg3
    mov [_sp_oB], eax
.sp_gg3:
.sp_put:
    mov eax, [_sp_oR]
    shl eax, 16
    mov edx, [_sp_oG]
    shl edx, 8
    or  eax, edx
    or  eax, esi                       ; esi = oB（glow 块只动 eax/edx）
    mov [edi], eax
.sp_pskip:
    add edi, SCREEN_W*4
    mov eax, [_sp_ystep]
    add [_sp_tyfp], eax
    dec ecx
    jnz .sp_pix
.sp_colnext:
    inc dword [_sp_xc]
    jmp .sp_col
.sp_next:
    inc ebx
    jmp .sp_rloop
.sp_done:
    pop edi
    pop esi
    pop ebx
    ret

section .data
_sp_f_one   dd 1.0
_sp_f_base  dd 0.08
_sp_f_min   dd 0.1                   ; trY 近平面裁剪
_sp_f_144   dd 144.0                 ; 0.6 格 × 240px/格
_sp_f_2     dd 2.0                   ; 最小像素高度
_sp_f_maxh  dd 1440.0
_sp_f_120   dd 120.0                 ; 地平线 y
_sp_f_160   dd 160.0
_sp_f_32    dd 32.0
_sp_f_256   dd 256.0
_sp_f_fogk  dd 0.18
_sp_f_invb  dd 0.8333333             ; 1/1.2 波前带宽
_sp_f_wr    dd 50.0                  ; R 加色系数（与 raycast 一致）
_sp_f_wg    dd 110.0
_sp_f_wb    dd 150.0
_sp_half    dd 0.5

section .bss
_sp_idx:    resb MAX_ENTITIES        ; 排序后实体槽号
_sp_d2:     resd MAX_ENTITIES        ; 距离平方
_sp_count:  resd 1
_sp_n1:     resd 1
_sp_pass:   resd 1
_sp_tmpi:   resd 1
_sp_base:   resd 1
_sp_det:    resd 1
_sp_inv:    resd 1
_sp_sx:     resd 1
_sp_sy:     resd 1
_sp_trx:    resd 1
_sp_try:    resd 1
_sp_wave:   resd 1
_sp_sxc:    resd 1
_sp_hf:     resd 1
_sp_botf:   resd 1
_sp_topf:   resd 1
_sp_x0:     resd 1
_sp_x1:     resd 1
_sp_top:    resd 1
_sp_bot:    resd 1
_sp_h:      resd 1
_sp_light:  resd 1
_sp_tmpf:   resd 1
_sp_shade:  resd 1
_sp_wri:    resd 1
_sp_wgi:    resd 1
_sp_wbi:    resd 1
_sp_tbase:  resd 1
_sp_glow:   resd 1
_sp_y0:     resd 1
_sp_y1:     resd 1
_sp_ystep:  resd 1
_sp_tyfp:   resd 1
_sp_xc:     resd 1
_sp_texx:   resd 1
_sp_tex:    resd 1
_sp_oR:     resd 1
_sp_oG:     resd 1
_sp_oB:     resd 1
