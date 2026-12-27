; ================================================================
; src/simd_fx.asm — [成员A]（ARCHITECTURE.md §6）
; 全屏后处理，两条逐位等价路径（供实验报告做纯性能对比）：
;   _simd_fx_sse2   —— SSE2：movdqu/punpcklbw/pmullw/psrlw/packuswb/paddusb
;                      一次处理 4 像素（16 字节）
;   _simd_fx_scalar —— 等价纯标量逐像素循环（朴素通道拆分，参考实现）
; _simd_post_process 按 F1（DBG_USE_SSE2）分发；每帧先算一次帧内常量：
;   每像素：out_c = ((c × mul) >> 8) + glow（字节饱和），c ∈ {B,G,R,A}
;     mul(x,y) = fx[x]·fy[y] >> 8
;       fx[x] = 255·(1 − A·nx²)，nx = (x−160)/160       —— 暗角（可分离椭圆衰减）
;       fy[y] = (255·(1 − A·ny²))·scan(y) >> 8，ny = (y−120)/120
;       scan(y) = 255（偶数行）/ FX_SCAN_ODD（奇数行）—— 轻微扫描线
;     glow = FX_GLOW_MAX · breath(t) · min(1, Σ 活跃声波强度)
;       breath(t) = 0.5 + 0.5·sin(2π·GS_time/FX_BREATH_PERIOD) —— 青色呼吸辉光
;       仅加到 B/G 通道（青色）
;   fx/fy 查表系数首次调用时用 x87 生成一次（main.asm 已设 FPU 截断舍入）；
;   像素主循环为纯整数 SIMD/标量，不触碰 FPU
; ================================================================
%define MOD_SIMDFX
%include "externs.inc"

FX_SCAN_ODD   equ 230                 ; 奇数行扫描线系数（255 = 不变暗）

section .text

; ----------------------------------------------------------------
; _simd_post_process — cdecl（§6）：惰性建表 → 算 glow → 按 F1 分发
; ----------------------------------------------------------------
_simd_post_process:
    cmp dword [_fx_ready], 0
    jne .go
    call _fx_build
.go:
    ; ---- glow（每帧一次）：breath = 0.5 + 0.5·sin(2π·t/周期) ----
    fld dword [_g_state + GS_time]
    fmul dword [FX_BREATH_W]
    fsin
    fmul dword [_fx_half]
    fadd dword [_fx_half]             ; breath ∈ [0,1]
    ; Σ 活跃声波强度（intensity 位模式非正 → 失效），钳到 1
    fldz                              ; st0 = acc，st1 = breath
    mov eax, _g_echos
    mov ecx, MAX_ECHOS
.sum:
    mov edx, [eax + Echo_intensity]
    test edx, edx
    jle .sum_next
    fadd dword [eax + Echo_intensity]
.sum_next:
    add eax, SIZEOF_Echo
    dec ecx
    jnz .sum
    fld1                              ; st0 = 1，st1 = acc，st2 = breath
    fcomip st1                        ; CF=1 ⇔ 1 < acc
    jnc .sum_ok
    fstp st0
    fld1                              ; acc = 1
.sum_ok:
    fmulp st1, st0                    ; breath × acc
    fmul dword [FX_GLOW_MAX]
    fistp dword [_fx_tmpi]            ; FPU 截断舍入 → floor
    movzx eax, byte [_fx_tmpi]
    cmp eax, 255
    jbe .glow_ok
    mov eax, 255
.glow_ok:
    mov [_fx_glow], eax
    test dword [_g_debug_flags], DBG_USE_SSE2
    jz  _simd_fx_scalar
    jmp _simd_fx_sse2

; ----------------------------------------------------------------
; _fx_build — 生成 fx[x]（x=0..319）与 fy[y]（y=0..239）
; ----------------------------------------------------------------
_fx_build:
    push ebx
    xor ebx, ebx
.fx_x:
    mov [_fx_tmpi], ebx
    fild dword [_fx_tmpi]
    fisub dword [_fx_160i]
    fdiv dword [_fx_160f]             ; nx
    fld st0
    fmulp st1, st0                    ; nx²
    fmul dword [FX_VIGNETTE_A]
    fld1
    fsubrp st1, st0                   ; 1 − A·nx²
    fmul dword [_fx_255]
    fistp dword [_fx_tmpi]
    mov eax, [_fx_tmpi]
    mov [_fx_fx + ebx], al
    inc ebx
    cmp ebx, SCREEN_W
    jb  .fx_x
    xor ebx, ebx
.fx_y:
    mov [_fx_tmpi], ebx
    fild dword [_fx_tmpi]
    fisub dword [_fx_120i]
    fdiv dword [_fx_120f]             ; ny
    fld st0
    fmulp st1, st0
    fmul dword [FX_VIGNETTE_A]
    fld1
    fsubrp st1, st0
    fmul dword [_fx_255]
    fistp dword [_fx_tmpi]
    mov eax, [_fx_tmpi]               ; vy
    mov edx, 255
    test ebx, 1
    jz  .fx_even
    mov edx, FX_SCAN_ODD
.fx_even:
    imul eax, edx
    shr eax, 8
    mov [_fx_fy + ebx], al
    inc ebx
    cmp ebx, SCREEN_H
    jb  .fx_y
    mov dword [_fx_ready], 1
    pop ebx
    ret

; ----------------------------------------------------------------
; _simd_fx_sse2 — 每次 4 像素（16 字节），_g_framebuffer 原地改写
; xmm7 恒为 0；xmm5 = 每像素青色加色 [B G R A] = [g g 0 0]
; ----------------------------------------------------------------
_simd_fx_sse2:
    push ebx
    push esi
    push edi
    pxor xmm7, xmm7
    mov eax, [_fx_glow]
    mov edx, eax
    shl eax, 8
    or  eax, edx                      ; 0x0000GGGG（G<<8 | B）
    movd xmm5, eax
    pshufd xmm5, xmm5, 0              ; 广播到 4 个像素位
    mov edi, _g_framebuffer
    xor esi, esi                      ; y
.sse_row:
    ; xmm6 = 行系数 fy 广播到 8 个字
    movzx eax, byte [_fx_fy + esi]
    movd xmm6, eax
    punpcklbw xmm6, xmm7              ; 字：fy 0 0 0 …
    pshuflw xmm6, xmm6, 0             ; fy fy fy fy | 0 0 0 0
    punpcklqdq xmm6, xmm6             ; fy ×8
    xor ebx, ebx                      ; x
.sse_col:
    movd xmm0, [_fx_fx + ebx]         ; 字节：fx0 fx1 fx2 fx3
    punpcklbw xmm0, xmm7              ; → 4 个字
    pmullw xmm0, xmm6                 ; fx·fy
    psrlw xmm0, 8                     ; mul ×4
    punpcklwd xmm0, xmm0              ; m0 m0 m1 m1 m2 m2 m3 m3
    movdqa xmm1, xmm0
    punpckldq xmm0, xmm0              ; m0 m0 m0 m0 m1 m1 m1 m1
    punpckhdq xmm1, xmm1              ; m2 m2 m2 m2 m3 m3 m3 m3
    movdqu xmm2, [edi]
    movdqa xmm3, xmm2
    punpcklbw xmm2, xmm7              ; 像素 0,1 → 字
    punpckhbw xmm3, xmm7              ; 像素 2,3 → 字
    pmullw xmm2, xmm0
    pmullw xmm3, xmm1
    psrlw xmm2, 8
    psrlw xmm3, 8
    packuswb xmm2, xmm3
    paddusb xmm2, xmm5                ; 青色加色（字节饱和）
    movdqu [edi], xmm2
    add edi, 16
    add ebx, 4
    cmp ebx, SCREEN_W
    jb  .sse_col
    inc esi
    cmp esi, SCREEN_H
    jb  .sse_row
    pop edi
    pop esi
    pop ebx
    ret

; ----------------------------------------------------------------
; _simd_fx_scalar — 等价纯标量参考实现（逐像素，朴素通道拆分）
; 四个字节通道（含 A）均与 SSE2 路径同样处理，保证逐位一致
; ----------------------------------------------------------------
_simd_fx_scalar:
    push ebx
    push esi
    push edi
    push ebp
    mov edi, _g_framebuffer
    xor esi, esi                      ; y
.sc_row:
    xor ebx, ebx                      ; x
.sc_col:
    movzx eax, byte [_fx_fx + ebx]
    movzx edx, byte [_fx_fy + esi]
    imul eax, edx
    shr eax, 8                        ; mul = fx·fy >> 8（16 位乘法截断，同 SSE2）
    movzx ebp, byte [edi]             ; B
    imul ebp, eax
    shr ebp, 8
    add ebp, [_fx_glow]
    cmp ebp, 255
    jbe .sc_b
    mov ebp, 255
.sc_b:
    movzx edx, byte [edi + 1]         ; G
    imul edx, eax
    shr edx, 8
    add edx, [_fx_glow]
    cmp edx, 255
    jbe .sc_g
    mov edx, 255
.sc_g:
    shl edx, 8
    or  ebp, edx
    movzx edx, byte [edi + 3]         ; A（游戏内恒 0；为逐位等价同样处理）
    imul edx, eax
    shr edx, 8
    shl edx, 24
    or  ebp, edx
    movzx edx, byte [edi + 2]         ; R
    imul edx, eax
    shr edx, 8
    shl edx, 16
    or  ebp, edx
    mov [edi], ebp
    add edi, 4
    inc ebx
    cmp ebx, SCREEN_W
    jb  .sc_col
    inc esi
    cmp esi, SCREEN_H
    jb  .sc_row
    pop ebp
    pop edi
    pop esi
    pop ebx
    ret

section .data
FX_VIGNETTE_A    dd 0.28              ; 暗角强度（0 = 关闭；边缘 ≈ 1−A）
FX_GLOW_MAX      dd 8.0               ; 呼吸辉光峰值（0 = 关闭）
FX_BREATH_PERIOD dd 3.0               ; 呼吸周期（秒）
FX_BREATH_W      dd 2.0943951         ; 2π/3.0
_fx_160i         dd 160
_fx_160f         dd 160.0
_fx_120i         dd 120
_fx_120f         dd 120.0
_fx_255          dd 255.0
_fx_half         dd 0.5

section .bss align=16
alignb 16
_fx_fx:    resb SCREEN_W              ; 列系数
alignb 16
_fx_fy:    resb SCREEN_H              ; 行系数（含扫描线）
alignb 16
_fx_glow:  resd 1                     ; 本帧青色加色（字节）
_fx_ready: resd 1                     ; 查表系数已生成
_fx_tmpi:  resd 1
