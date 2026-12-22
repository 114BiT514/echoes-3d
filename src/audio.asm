; ================================================================
; src/audio.asm — [成员A] 程序化 PCM 音效（ARCHITECTURE.md §6）
; audio_init：在 .bss 合成 4 段 8-bit 11025Hz 单声道内存 WAV（44 字节头）
;   0 脚步：75Hz 低频脉冲 + 短噪声，0.12s
;   1 声波：900→320Hz 扫频 Ping，0.5s
;   2 信标：660/990Hz 双音和弦，0.4s
;   3 警报：LFSR 噪声 + 110Hz 低鸣，0.35s
; audio_play(id)：PlaySoundA(ptr, NULL, SND_MEMORY|SND_ASYNC) 异步播放
; 全部确定性合成（16-bit xorshift 噪声 + x87 相位累加），零外部资源
; ================================================================
%define MOD_AUDIO
%include "externs.inc"

extern _PlaySoundA@12

section .text

; ----------------------------------------------------------------
; _au_max0 — st0 = max(0, st0)（不动栈上更深的元素，平衡返回）
; ----------------------------------------------------------------
_au_max0:
    fldz
    fcomip st1                         ; CF=1 ⇔ 0 < st0（弹出 0）
    jc  .m0
    fstp st0
    fldz
.m0:
    ret

; ----------------------------------------------------------------
; _au_lfsr — 16-bit xorshift（ebx = 状态），返回 eax = 0..255 噪声字节
; ----------------------------------------------------------------
_au_lfsr:
    mov eax, ebx
    shl eax, 7
    xor ebx, eax
    mov eax, ebx
    shr eax, 9
    xor ebx, eax
    mov eax, ebx
    shl eax, 8
    xor ebx, eax
    and ebx, 0xFFFF
    mov eax, ebx
    shr eax, 8
    ret

; ----------------------------------------------------------------
; _au_emit — st0 = 采样值（未加直流），写 clamp(128+v) 字节到 [edi]
; eax/ecx 不保存；edi 前进 1
; ----------------------------------------------------------------
_au_emit:
    fiadd dword [_au_128]
    fistp dword [_au_v]
    mov eax, [_au_v]
    cmp eax, 1
    jge .em1
    mov eax, 1
.em1:
    cmp eax, 255
    jle .em2
    mov eax, 255
.em2:
    stosb
    ret

; ----------------------------------------------------------------
; _audio_init — 合成 4 段 WAV（§6）
; ----------------------------------------------------------------
_audio_init:
    push ebx
    push esi
    push edi
    cld

    ; ================= 0 脚步（1323 样本，0.12s）=================
    mov esi, _au_hdr0
    mov edi, _au_wav0
    mov ecx, 44 / 4
    rep movsd
    mov ebx, 0x1ACE                    ; LFSR 种子
    xor eax, eax                       ; i
.au0_loop:
    mov [_au_i], eax
    fild dword [_au_i]
    fmul dword [_au_dt]
    fstp dword [_au_t]
    ; A = max(0, 60 − 700·t)（脉冲包络）
    fld dword [_au_60]
    fld dword [_au_t]
    fmul dword [_au_700]
    fsubp st1, st0
    call _au_max0
    fstp dword [_au_A]
    ; s = sin(p0)·A；p0 += 2π·75·dt
    fld dword [_au_p0]
    fsincos
    fstp st0
    fmul dword [_au_A]
    fstp dword [_au_s]
    fld dword [_au_p0]
    fadd dword [_au_p0d]
    fstp dword [_au_p0]
    ; 噪声：n̂·B，B = max(0, 40 − 1300·t)
    call _au_lfsr
    mov [_au_n], eax
    fild dword [_au_n]
    fmul dword [_au_inv128]            ; n̂ ∈ [−1,1)
    fld dword [_au_40]
    fld dword [_au_t]
    fmul dword [_au_1300]
    fsubp st1, st0
    call _au_max0
    fmulp st1, st0                     ; n̂·B
    fadd dword [_au_s]
    fstp dword [_au_s]
    fld dword [_au_s]
    call _au_emit
    mov eax, [_au_i]
    inc eax
    cmp eax, 1323
    jb  .au0_loop

    ; ================= 1 声波扫频（5512 样本，0.5s）=================
    mov esi, _au_hdr1
    mov edi, _au_wav1
    mov ecx, 44 / 4
    rep movsd
    mov ebx, 0x2BEE
    xor eax, eax
.au1_loop:
    mov [_au_i], eax
    fild dword [_au_i]
    fmul dword [_au_dt]
    fstp dword [_au_t]
    ; f = 900 − 1160·t；p1 += 2π·f·dt
    fld dword [_au_900]
    fld dword [_au_t]
    fmul dword [_au_1160]
    fsubp st1, st0
    fmul dword [_au_2pi]
    fmul dword [_au_dt]
    fadd dword [_au_p1]
    fstp dword [_au_p1]
    ; A = max(0, 80 − 160·t)
    fld dword [_au_80]
    fld dword [_au_t]
    fmul dword [_au_160]
    fsubp st1, st0
    call _au_max0
    ; s = sin(p1)·A
    fld dword [_au_p1]
    fsincos
    fstp st0
    fmulp st1, st0
    call _au_emit
    mov eax, [_au_i]
    inc eax
    cmp eax, 5512
    jb  .au1_loop

    ; ================= 2 信标双音（4410 样本，0.4s）=================
    mov esi, _au_hdr2
    mov edi, _au_wav2
    mov ecx, 44 / 4
    rep movsd
    mov ebx, 0x3CFE
    mov dword [_au_p1], 0              ; 复用相位累加器，从 0 开始
    xor eax, eax
.au2_loop:
    mov [_au_i], eax
    fild dword [_au_i]
    fmul dword [_au_dt]
    fstp dword [_au_t]
    ; s = sin(p1)·0.55 + sin(p2)·0.35；p1 += 2π·660·dt；p2 += 2π·990·dt
    fld dword [_au_p1]
    fsincos
    fstp st0
    fmul dword [_au_055]
    fstp dword [_au_s]
    fld dword [_au_p1]
    fadd dword [_au_p1d2]
    fstp dword [_au_p1]
    fld dword [_au_p2]
    fsincos
    fstp st0
    fmul dword [_au_035]
    fadd dword [_au_s]
    fstp dword [_au_s]
    fld dword [_au_p2]
    fadd dword [_au_p2d]
    fstp dword [_au_p2]
    ; A = max(0, 75 − 187.5·t)
    fld dword [_au_75]
    fld dword [_au_t]
    fmul dword [_au_1875]
    fsubp st1, st0
    call _au_max0
    fld dword [_au_s]
    fmulp st1, st0
    call _au_emit
    mov eax, [_au_i]
    inc eax
    cmp eax, 4410
    jb  .au2_loop

    ; ================= 3 受伤警报（3858 样本，0.35s）=================
    mov esi, _au_hdr3
    mov edi, _au_wav3
    mov ecx, 44 / 4
    rep movsd
    mov ebx, 0x4D0E
    xor eax, eax
.au3_loop:
    mov [_au_i], eax
    fild dword [_au_i]
    fmul dword [_au_dt]
    fstp dword [_au_t]
    ; s = (n̂ + sin(p3)·0.26)·A；A = max(0, 85 − 242.857·t)
    call _au_lfsr
    mov [_au_n], eax
    fild dword [_au_n]
    fmul dword [_au_inv128]
    fld dword [_au_p3]
    fsincos
    fstp st0
    fmul dword [_au_026]
    faddp st1, st0                     ; n̂ + sin·0.26
    fld dword [_au_85]
    fld dword [_au_t]
    fmul dword [_au_2428]
    fsubp st1, st0
    call _au_max0
    fmulp st1, st0
    fstp dword [_au_s]
    fld dword [_au_p3]
    fadd dword [_au_p3d]
    fstp dword [_au_p3]
    fld dword [_au_s]
    call _au_emit
    mov eax, [_au_i]
    inc eax
    cmp eax, 3858
    jb  .au3_loop

    pop edi
    pop esi
    pop ebx
    ret

; ----------------------------------------------------------------
; _audio_play(id) — cdecl（§6）：PlaySoundA(wav[id], NULL, SND_MEMORY|SND_ASYNC)
; ----------------------------------------------------------------
_audio_play:
    mov eax, [esp+4]                   ; id（压寄存器前读取）
    cmp eax, 3
    ja  .pl_done                       ; 无符号越界（含负数）→ 忽略
    mov eax, [_au_tab + eax*4]
    push 5                             ; SND_MEMORY(0x4) | SND_ASYNC(0x1)
    push 0
    push eax
    call _PlaySoundA@12                ; stdcall：callee 清栈
.pl_done:
    ret

section .data
; ---- WAV 头模板（44 字节：RIFF/WAVE/fmt(PCM,mono,11025Hz,8bit)/data）----
_au_hdr0:                              ; 脚步：data=1323
    db "RIFF"
    dd 1359
    db "WAVEfmt "
    dd 16
    dw 1, 1
    dd 11025, 11025
    dw 1, 8
    db "data"
    dd 1323
_au_hdr1:                              ; 声波：data=5512
    db "RIFF"
    dd 5548
    db "WAVEfmt "
    dd 16
    dw 1, 1
    dd 11025, 11025
    dw 1, 8
    db "data"
    dd 5512
_au_hdr2:                              ; 信标：data=4410
    db "RIFF"
    dd 4446
    db "WAVEfmt "
    dd 16
    dw 1, 1
    dd 11025, 11025
    dw 1, 8
    db "data"
    dd 4410
_au_hdr3:                              ; 警报：data=3858
    db "RIFF"
    dd 3894
    db "WAVEfmt "
    dd 16
    dw 1, 1
    dd 11025, 11025
    dw 1, 8
    db "data"
    dd 3858
_au_tab:   dd _au_wav0, _au_wav1, _au_wav2, _au_wav3

; ---- 合成常量 ----
_au_dt     dd 0.0000907029             ; 1/11025
_au_2pi    dd 6.2831853
_au_128    dd 128
_au_inv128 dd 0.0078125
_au_60     dd 60.0
_au_700    dd 700.0
_au_40     dd 40.0
_au_1300   dd 1300.0
_au_900    dd 900.0
_au_1160   dd 1160.0
_au_80     dd 80.0
_au_160    dd 160.0
_au_75     dd 75.0
_au_1875   dd 187.5
_au_85     dd 85.0
_au_2428   dd 242.857
_au_055    dd 0.55
_au_035    dd 0.35
_au_026    dd 0.26
_au_p0d    dd 0.0427433                ; 2π·75·dt
_au_p1d2   dd 0.376138                 ; 2π·660·dt
_au_p2d    dd 0.564207                 ; 2π·990·dt
_au_p3d    dd 0.062689                 ; 2π·110·dt

section .bss
_au_wav0:  resb 1367                   ; 44+1323
_au_wav1:  resb 5556                   ; 44+5512
_au_wav2:  resb 4454                   ; 44+4410
_au_wav3:  resb 3902                   ; 44+3858
_au_i:     resd 1
_au_n:     resd 1
_au_v:     resd 1
_au_t:     resd 1
_au_s:     resd 1
_au_A:     resd 1
_au_p0:    resd 1
_au_p1:    resd 1
_au_p2:    resd 1
_au_p3:    resd 1
