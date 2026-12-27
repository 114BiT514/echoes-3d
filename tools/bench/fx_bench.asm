; ================================================================
; tools/bench/fx_bench.asm — simd_fx 后处理微基准（与游戏链接同一份 build\simd_fx.obj）
;   1) 等价自检：同一图案分别经 SSE2 / 标量路径，结果须逐字节一致
;   2) 计时：每种路径 BENCH_ROUNDS 轮 × BENCH_FRAMES 帧，经 _simd_post_process 分发
;      （含每帧一次的 glow 计算，两路径相同），报告每帧平均/最小耗时（ns）
; 构建（项目根目录）：
;   nasm -f win32 -I include/ tools/bench/fx_bench.asm -o build/fx_bench.obj
;   i686-w64-mingw32-gcc -m32 build/fx_bench.obj build/simd_fx.obj -o build/fx_bench.exe
; ================================================================
%include "constants.inc"
%include "structs.inc"

extern _simd_post_process
extern _GetStdHandle@4,_WriteFile@20,_ExitProcess@4
extern _QueryPerformanceCounter@4,_QueryPerformanceFrequency@4,_wsprintfA

global _main
global _g_framebuffer,_g_echos,_g_state,_g_debug_flags   ; simd_fx.obj 引用的共享缓冲

BENCH_FRAMES   equ 2000                 ; 每轮帧数
BENCH_ROUNDS   equ 8                    ; 轮数

section .text
; ----------------------------------------------------------------
; _fill — 帧缓冲确定性图案（含非零 alpha，覆盖等价性的全部字节通道）
; ----------------------------------------------------------------
_fill:
    push ebx
    push esi
    push edi
    push ebp
    cld
    mov edi, _g_framebuffer
    xor ebx, ebx                        ; y
.fy:
    xor esi, esi                        ; x
.fx:
    mov eax, esi
    lea eax, [eax + eax*2]              ; x*3
    mov edx, ebx
    lea edx, [edx + edx*4]              ; y*5
    add eax, edx
    and eax, 255                        ; B
    mov ebp, eax
    mov eax, esi
    imul eax, eax, 7
    mov edx, ebx
    imul edx, edx, 11
    xor eax, edx
    and eax, 0x0000FF00                 ; G
    or  ebp, eax
    mov eax, esi
    add eax, ebx
    and eax, 255
    shl eax, 16
    or  ebp, eax                        ; R
    mov eax, esi
    shl eax, 3
    xor eax, ebx
    and eax, 255
    shl eax, 24
    or  ebp, eax                        ; A
    mov [edi], ebp
    add edi, 4
    inc esi
    cmp esi, SCREEN_W
    jb  .fx
    inc ebx
    cmp ebx, SCREEN_H
    jb  .fy
    pop ebp
    pop edi
    pop esi
    pop ebx
    ret

_main:
    push ebx
    push esi
    push edi
    push ebp
    cld
    ; ---- 游戏状态：时间 0.6s + 一条活跃声波（0.8）→ glow > 0 ----
    mov eax, [_t_06]
    mov [_g_state + GS_time], eax
    mov dword [_g_echos + Echo_intensity], 0x3F4CCCCD   ; 0.8f
    mov dword [_g_debug_flags], DBG_USE_SSE2
    call _simd_post_process             ; 惰性建表（首次调用）

    ; ---- 等价自检 ----
    call _fill
    call _simd_post_process             ; SSE2
    mov esi, _g_framebuffer
    mov edi, _fb_sse2
    mov ecx, SCREEN_PIXELS
    rep movsd                           ; 保存 SSE2 结果
    call _fill
    and dword [_g_debug_flags], ~DBG_USE_SSE2
    call _simd_post_process             ; SCALAR
    mov esi, _fb_sse2
    mov edi, _g_framebuffer
    mov ecx, SCREEN_PIXELS
    repe cmpsd
    mov eax, 1                          ; ZF=0 → 有差异
    jne .equiv_store
    xor eax, eax
.equiv_store:
    mov [_equiv_fail], eax

    ; ---- QPC 频率 ----
    push _qfreq
    call _QueryPerformanceFrequency@4

    ; ---- 计时：mode 0=SSE2，1=SCALAR ----
    mov dword [_mode], 0
.mode_loop:
    mov dword [_g_debug_flags], DBG_USE_SSE2
    cmp dword [_mode], 0
    je  .m_flags_ok
    and dword [_g_debug_flags], ~DBG_USE_SSE2
.m_flags_ok:
    mov ecx, 64                         ; 预热
.warm:
    push ecx
    call _simd_post_process
    pop ecx
    loop .warm
    mov dword [_round], 0
    mov dword [_sum], 0
    mov dword [_sum+4], 0
    mov dword [_min], 0x7FFFFFFF
    mov dword [_min+4], 0
.round_loop:
    push _qpc0
    call _QueryPerformanceCounter@4
    mov ecx, BENCH_FRAMES
.fr_loop:
    push ecx
    call _simd_post_process
    pop ecx
    loop .fr_loop
    push _qpc1
    call _QueryPerformanceCounter@4
    mov eax, [_qpc1]
    mov edx, [_qpc1+4]
    sub eax, [_qpc0]
    sbb edx, [_qpc0+4]
    mov [_dt], eax
    mov [_dt+4], edx
    fild qword [_dt]                    ; 本轮总 ns = dt × 1e9 / freq
    fmul dword [_f_1e9]
    fidiv dword [_qfreq]
    fistp qword [_ns]
    mov eax, [_ns]
    mov edx, [_ns+4]
    add [_sum], eax
    adc [_sum+4], edx
    cmp edx, [_min+4]
    jl  .new_min
    jg  .no_min
    cmp eax, [_min]
    jb  .new_min
    jmp .no_min
.new_min:
    mov [_min], eax
    mov [_min+4], edx
.no_min:
    inc dword [_round]
    cmp dword [_round], BENCH_ROUNDS
    jb  .round_loop
    mov ecx, [_mode]
    fild qword [_sum]
    fidiv dword [_n_total]              ; 平均 ns/帧
    fistp qword [_ns]
    mov eax, [_ns]
    mov [_res + ecx*8], eax
    fild qword [_min]
    fidiv dword [_n_frames]             ; 最小轮的 ns/帧
    fistp qword [_ns]
    mov eax, [_ns]
    mov [_res + ecx*8 + 4], eax
    inc dword [_mode]
    cmp dword [_mode], 2
    jb  .mode_loop

    ; ---- 输出 ----
    push -11                           ; STD_OUTPUT_HANDLE
    call _GetStdHandle@4
    mov [_hout], eax
    push dword [_res + 12]              ; SCALAR min
    push dword [_res + 8]               ; SCALAR avg
    push dword [_res + 4]               ; SSE2 min
    push dword [_res]                   ; SSE2 avg
    push dword [_equiv_fail]
    push _fmt
    push _obuf
    call _wsprintfA                     ; cdecl 变参
    add esp, 28
    push 0
    push _written
    push eax
    push _obuf
    push dword [_hout]
    call _WriteFile@20
    push 0
    call _ExitProcess@4

section .data
_fmt    db "EQUIV_FAIL=%d  SSE2: avg %d ns/frame, min %d  |  SCALAR: avg %d ns/frame, min %d", 13, 10, 0
_t_06   dd 0.6
_f_1e9  dd 1000000000.0
_n_total dd BENCH_ROUNDS * BENCH_FRAMES
_n_frames dd BENCH_FRAMES

section .bss align=16
alignb 16
_g_framebuffer: resd SCREEN_PIXELS     ; 307200 B
_g_echos:       resb MAX_ECHOS * SIZEOF_Echo
_g_state:       resb SIZEOF_GameState
_g_debug_flags: resd 1
alignb 16
_fb_sse2:       resd SCREEN_PIXELS     ; 等价自检用副本
_qfreq:         resq 1
_qpc0:          resq 1
_qpc1:          resq 1
_dt:            resq 1
_ns:            resq 1
_sum:           resq 1
_min:           resq 1
_res:           resd 4
_mode:          resd 1
_round:         resd 1
_equiv_fail:    resd 1
_hout:          resd 1
_written:       resd 1
_obuf:          resb 256
