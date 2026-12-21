; ================================================================
; src/texture.asm — [成员B] 程序化纹理与精灵生成（ARCHITECTURE.md §6）
; texture_init: 填充 _g_textures（4 张 64×64）与 _g_sprites（2 张 32×32）
;   tex0 灰暗砖墙 / tex1 铆钉金属墙 / tex2 锁定红光门 / tex3 解锁青光门
;   sprite0 暗影追踪者（发光红/琥珀眼睛）/ sprite1 青色脉冲信标
;   透明抠图色：0x00FF00FF（品红）
; 全整数确定性运算，零外部图片依赖，零随机数（可复现，利于测试）
; ================================================================
%define MOD_TEXTURE
%include "externs.inc"

section .text
_texture_init:
    push ebx
    push esi
    push edi
    push ebp
    cld

    ; ================= tex 0: 砖墙 =================
    mov edi, _g_textures
    xor ebx, ebx                    ; y
.t0_y:
    xor ecx, ecx                    ; x
.t0_x:
    ; noise = ((x*7 + y*13) & 7) - 3
    mov eax, ecx
    shl eax, 3
    sub eax, ecx                    ; x*7
    mov edx, ebx
    imul edx, edx, 13
    add eax, edx
    and eax, 7
    sub eax, 3
    mov ebp, eax                    ; ebp = noise（offset 用后重算，见下）
    ; 砖缝判定 1：y % 16 == 0
    mov eax, ebx
    and eax, 15
    jz  .t0_mortar
    ; 砖缝判定 2：(x + offset) % 16 == 0，offset = (y/16 & 1)*8
    mov eax, ebx
    shr eax, 4
    and eax, 1
    shl eax, 3                      ; offset
    add eax, ecx
    and eax, 15
    jz  .t0_mortar
    ; 砖体：bid = (row*3 + (x+offset)/16) & 3
    mov eax, ebx
    shr eax, 4
    lea eax, [eax*2 + eax]          ; row*3
    mov edx, ebx
    shr edx, 4
    and edx, 1
    shl edx, 3                      ; offset
    add edx, ecx
    shr edx, 4
    add eax, edx
    and eax, 3                      ; bid
    mov esi, eax
    lea eax, [esi + esi*4]          ; bid*5
    add eax, 0x6E                   ; R
    lea edx, [esi*4]                ; bid*4
    add edx, 0x4C                   ; G
    lea esi, [esi + esi*2]          ; bid*3
    add esi, 0x3C                   ; B
    jmp .t0_pack
.t0_mortar:
    mov eax, 0x3C                   ; R
    mov edx, 0x3A                   ; G
    mov esi, 0x38                   ; B
.t0_pack:
    add eax, ebp
    add edx, ebp
    add esi, ebp
    shl eax, 16
    shl edx, 8
    or  eax, edx
    or  eax, esi
    stosd
    inc ecx
    cmp ecx, TEX_SIZE
    jb  .t0_x
    inc ebx
    cmp ebx, TEX_SIZE
    jb  .t0_y

    ; ================= tex 1: 铆钉金属墙 =================
    mov edi, _g_textures
    add edi, TEX_PIXELS*4
    xor ebx, ebx
.t1_y:
    xor ecx, ecx
.t1_x:
    ; v = ((x*3 + y*11) & 7) - 3 + ((y*5) & 3) - 1（拉丝噪声）
    mov eax, ecx
    lea eax, [eax + eax*2]
    mov edx, ebx
    imul edx, edx, 11
    add eax, edx
    and eax, 7
    sub eax, 3
    mov esi, ebx
    lea esi, [esi + esi*4]          ; y*5
    and esi, 3
    sub esi, 1
    add eax, esi
    mov ebp, eax                    ; ebp = v
    ; 面板接缝：x%32==0 或 y%32==31
    test ecx, 31
    jnz .t1_nsx
    sub ebp, 26
.t1_nsx:
    mov eax, ebx
    and eax, 31
    cmp eax, 31
    jnz .t1_nsy
    sub ebp, 26
.t1_nsy:
    ; 铆钉：格内坐标 (x&15, y&15)，中心 (2,2)
    mov eax, ecx
    and eax, 15
    sub eax, 2
    mov edx, ebx
    and edx, 15
    sub edx, 2
    imul eax, eax
    imul edx, edx
    add eax, edx                    ; d2
    cmp eax, 3
    ja  .t1_rim
    mov eax, 0xA8                   ; 铆钉亮点
    mov edx, 0xAD
    mov esi, 0xB5
    jmp .t1_pack
.t1_rim:
    cmp eax, 9
    ja  .t1_base
    mov eax, 0x30                   ; 铆钉暗圈
    mov edx, 0x34
    mov esi, 0x3A
    jmp .t1_pack
.t1_base:
    mov eax, 0x56
    add eax, ebp
    mov edx, 0x5A
    add edx, ebp
    mov esi, 0x62
    add esi, ebp
.t1_pack:
    shl eax, 16
    shl edx, 8
    or  eax, edx
    or  eax, esi
    stosd
    inc ecx
    cmp ecx, TEX_SIZE
    jb  .t1_x
    inc ebx
    cmp ebx, TEX_SIZE
    jb  .t1_y

    ; ================= tex 2 / tex 3: 门（同一几何，两套配色）====
    ; tex2 锁定红光门
    mov dword [_tx_frame], 0x3A1E28
    mov dword [_tx_ring],  0xA02830
    mov dword [_tx_core],  0xD84040
    mov dword [_tx_base],  0x262630
    mov edi, _g_textures
    add edi, TEX_PIXELS*8
    call _tx_door
    ; tex3 解锁青光门
    mov dword [_tx_frame], 0x183030
    mov dword [_tx_ring],  0x28A0A8
    mov dword [_tx_core],  0x50E8E8
    mov dword [_tx_base],  0x242A34
    mov edi, _g_textures
    add edi, TEX_PIXELS*12
    call _tx_door

    ; ================= sprite 0: 暗影追踪者 =================
    mov edi, _g_sprites
    xor ebx, ebx
.sp0_y:
    xor ecx, ecx
.sp0_x:
    mov eax, 0x00FF00FF             ; 默认透明
    ; 左眼（红）——先于身体判定，保证覆盖
    cmp ebx, 12
    jb  .sp0_ere
    cmp ebx, 16
    ja  .sp0_ere
    cmp ecx, 9
    jb  .sp0_ere
    cmp ecx, 12
    ja  .sp0_ere
    mov eax, 0xFF2828
    jmp .sp0_put
.sp0_ere:
    ; 右眼（琥珀）
    cmp ebx, 12
    jb  .sp0_body
    cmp ebx, 16
    ja  .sp0_body
    cmp ecx, 19
    jb  .sp0_body
    cmp ecx, 22
    ja  .sp0_body
    mov eax, 0xFFA030
    jmp .sp0_put
.sp0_body:
    ; 身体：暗影圆斑（噪声锯齿边缘）
    mov edx, ecx
    sub edx, 16
    imul edx, edx
    mov esi, ebx
    sub esi, 18
    imul esi, esi
    add edx, esi                    ; d2
    mov esi, edx
    mov eax, ecx
    imul eax, eax, 5
    mov edx, ebx
    imul edx, edx, 9
    add eax, edx
    and eax, 7
    add esi, eax                    ; d2 + 锯齿
    cmp esi, 110
    ja  .sp0_put
    mov eax, 0x0D0D11
.sp0_put:
    stosd
    inc ecx
    cmp ecx, 32
    jb  .sp0_x
    inc ebx
    cmp ebx, 32
    jb  .sp0_y

    ; ================= sprite 1: 青色脉冲信标 =================
    mov edi, _g_sprites
    add edi, 32*32*4
    xor ebx, ebx
.sp1_y:
    xor ecx, ecx
.sp1_x:
    mov eax, 0x00FF00FF             ; 默认透明
    ; 核心距离 d2 = (x-16)^2 + (y-16)^2
    mov edx, ecx
    sub edx, 16
    imul edx, edx
    mov esi, ebx
    sub esi, 16
    imul esi, esi
    add edx, esi                    ; edx = d2
    cmp edx, 9
    ja  .sp1_mid
    mov eax, 0x60F0F0               ; 亮核心
    jmp .sp1_put
.sp1_mid:
    cmp edx, 30
    ja  .sp1_dash
    mov eax, 0x28A8B0               ; 中环
    jmp .sp1_put
.sp1_dash:
    cmp edx, 64
    ja  .sp1_pole
    mov eax, edx
    and eax, 7
    cmp eax, 4
    jae .sp1_pole
    mov eax, 0x18707A               ; 虚线外环
    jmp .sp1_put
.sp1_pole:
    cmp ebx, 6
    jb  .sp1_stand
    cmp ebx, 11
    ja  .sp1_stand
    cmp ecx, 16
    jne .sp1_stand
    mov eax, 0x303038               ; 天线杆
    jmp .sp1_put
.sp1_stand:
    cmp ebx, 26
    jb  .sp1_put
    cmp ebx, 29
    ja  .sp1_put
    mov eax, ecx
    sub eax, 16
    cmp eax, -2
    jl  .sp1_put
    cmp eax, 2
    jg  .sp1_put
    mov eax, 0x2C2C34               ; 底座
.sp1_put:
    stosd
    inc ecx
    cmp ecx, 32
    jb  .sp1_x
    inc ebx
    cmp ebx, 32
    jb  .sp1_y

    pop ebp
    pop edi
    pop esi
    pop ebx
    ret

; ----------------------------------------------------------------
; _tx_door — 内部辅助：生成一扇门的纹理（edi = 目标基址）
; 配色取自 [_tx_frame]/[_tx_ring]/[_tx_core]/[_tx_base]（0xRRGGBB）
; 几何：边框 + 同心环带 + 中心亮核
; ----------------------------------------------------------------
_tx_door:
    push ebx
    push esi
    xor ebx, ebx
.td_y:
    xor ecx, ecx
.td_x:
    ; v = ((x*5 + y*9) & 7) - 3
    mov eax, ecx
    lea eax, [eax + eax*4]
    mov edx, ebx
    lea edx, [edx + edx*8]
    add eax, edx
    and eax, 7
    sub eax, 3
    mov ebp, eax                    ; ebp = v
    ; 边框
    cmp ecx, 3
    jb  .td_frame
    cmp ecx, 60
    jae .td_frame
    cmp ebx, 3
    jb  .td_frame
    cmp ebx, 60
    jae .td_frame
.td_frame:
    mov esi, [_tx_frame]
    jmp .td_add
    ; d2 = (x-32)^2 + (y-32)^2
    mov eax, ecx
    sub eax, 32
    imul eax, eax
    mov edx, ebx
    sub edx, 32
    imul edx, edx
    add eax, edx                    ; d2
    cmp eax, 49
    ja  .td_mid
    mov esi, [_tx_core]
    jmp .td_add
.td_mid:
    cmp eax, 100
    ja  .td_bands
    mov esi, [_tx_ring]
    jmp .td_add
.td_bands:
    cmp eax, 144
    jb  .td_base
    xor edx, edx
    mov esi, 169
    div esi                         ; edx = d2 % 169
    cmp edx, 30
    jae .td_base
    mov esi, [_tx_ring]
    jmp .td_add
.td_base:
    mov esi, [_tx_base]
.td_add:
    ; 逐通道加噪声后重打包
    mov eax, esi
    shr eax, 16
    and eax, 255
    add eax, ebp
    mov edx, esi
    shr edx, 8
    and edx, 255
    add edx, ebp
    and esi, 255
    add esi, ebp
    shl eax, 16
    shl edx, 8
    or  eax, edx
    or  eax, esi
    stosd
    inc ecx
    cmp ecx, TEX_SIZE
    jb  .td_x
    inc ebx
    cmp ebx, TEX_SIZE
    jb  .td_y
    pop esi
    pop ebx
    ret

section .data
_tx_frame dd 0
_tx_ring  dd 0
_tx_core  dd 0
_tx_base  dd 0
