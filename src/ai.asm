; ================================================================
; src/ai.asm — [成员C] BFS 寻路与怪物听觉 AI（ARCHITECTURE.md §6）
; ai_on_sound(tx,ty)：从声源格对 _g_map 做 4-连通 BFS → _g_bfs_dist
;   （255=不可达）；距声源 ≤4 步的敌人转 AI_CHASE，≤10 步转 AI_INVESTIGATE
; ai_update：PATROL 确定性巡逻（方向轮换）；CHASE/INVESTIGATE 沿
;   _g_bfs_dist 梯度最小的相邻格中心平滑移动，到达声源格滞留后回巡逻；
;   距玩家 <0.45 格且无敌结束 → 扣血 + 警报音效；Player_hp ≤ 0 → MODE_LOSE
; 可通行判定与 game_logic _gl_solid_at 一致（空地/已开启撤离门）
; 依赖 main.asm 已将 FPU 舍入设为截断（FISTP 即取地板）
; 寻址约定：32 位缩放因子仅 ×1/2/4/8，实体遍历用指针步进（同 game_logic）
; ================================================================
%define MOD_AI
%include "externs.inc"

; ---- 听觉阈值（§6：距声源步数）----
AI_HEAR_CHASE    equ 4                 ; ≤4 步 → 追击
AI_HEAR_INVEST   equ 10                ; ≤10 步 → 调查

section .text

; ----------------------------------------------------------------
; _ai_passable(al=tile) → eax=1 可通行 / 0 固体
; ----------------------------------------------------------------
_ai_passable:
    cmp al, TILE_EMPTY
    je  .p1
    cmp al, TILE_EXIT_OPEN
    je  .p1
    xor eax, eax
    ret
.p1:
    mov eax, 1
    ret

; ----------------------------------------------------------------
; _ai_clamp_tile(eax) → eax 钳到 [0, MAP_W-1]
; ----------------------------------------------------------------
_ai_clamp_tile:
    test eax, eax
    jns .ct1
    xor eax, eax
    ret
.ct1:
    cmp eax, MAP_W - 1
    jbe .ct2
    mov eax, MAP_W - 1
.ct2:
    ret

; ----------------------------------------------------------------
; _ai_bfs — 4-连通广度优先（起始格 = _ai_bf_st）
; 结果 _g_bfs_dist（0=声源，255=不可达）；队列 _ai_q 每格至多入队一次
; ----------------------------------------------------------------
_ai_bfs:
    push ebx
    push esi
    push edi
    mov edi, _g_bfs_dist
    mov eax, -1                        ; 0xFFFFFFFF：全 255
    mov ecx, MAP_SIZE / 4
    rep stosd
    mov eax, [_ai_bf_st]
    cmp eax, MAP_SIZE
    jae .bfs_ret                       ; 越界 → 全 255
    mov ecx, [_ai_bf_st]
    mov al, [_g_map + ecx]
    call _ai_passable
    test eax, eax
    jz  .bfs_ret                       ; 起点固体 → 全 255
    mov eax, [_ai_bf_st]
    mov byte [_g_bfs_dist + eax], 0
    mov ecx, _ai_q
    mov [ecx], al                      ; al = 起始格低字节
    mov dword [_ai_head], 0
    mov dword [_ai_tail], 1
.bfs_loop:
    mov eax, [_ai_head]
    cmp eax, [_ai_tail]
    jae .bfs_ret
    movzx esi, byte [_ai_q + eax]
    inc dword [_ai_head]
    movzx eax, byte [_g_bfs_dist + esi]
    mov [_ai_bf_d], eax                ; d = 当前格距离
    cmp eax, 254
    jae .bfs_loop                      ; 距离封顶，不再扩展（避开 255 哨兵）
    mov eax, esi
    and eax, 15
    mov [_ai_bf_cx], eax
    mov eax, esi
    shr eax, 4
    mov [_ai_bf_cy], eax
    xor ebx, ebx                       ; 方向序号
.bfs_nbr:
    mov eax, [_ai_bf_cx]
    add eax, [_ai_dtab + ebx*8]
    cmp eax, 0
    jl  .bfs_next
    cmp eax, MAP_W - 1
    jg  .bfs_next
    mov ecx, eax                       ; nx
    mov eax, [_ai_bf_cy]
    add eax, [_ai_dtab + ebx*8 + 4]
    cmp eax, 0
    jl  .bfs_next
    cmp eax, MAP_H - 1
    jg  .bfs_next
    shl eax, 4
    add eax, ecx                       ; nt = ny*16+nx
    mov edi, eax
    cmp byte [_g_bfs_dist + edi], 255
    jne .bfs_next                      ; 已访问
    mov al, [_g_map + edi]
    call _ai_passable
    test eax, eax
    jz  .bfs_next
    mov eax, [_ai_bf_d]
    inc eax
    mov [_g_bfs_dist + edi], al
    mov eax, [_ai_tail]
    mov edx, edi
    mov [_ai_q + eax], dl
    inc eax
    mov [_ai_tail], eax
.bfs_next:
    inc ebx
    cmp ebx, 4
    jb  .bfs_nbr
    jmp .bfs_loop
.bfs_ret:
    pop edi
    pop esi
    pop ebx
    ret

; ----------------------------------------------------------------
; _ai_on_sound(tx, ty) — cdecl（§6）
; 越界/固体声源回退为玩家所在格；BFS 后按听觉距离切换敌人状态
; edi = 实体指针步进，ebx = slot
; ----------------------------------------------------------------
_ai_on_sound:
    mov eax, [esp+4]                   ; tx（压寄存器前读取，偏移稳定）
    mov [_ai_argx], eax
    mov eax, [esp+8]                   ; ty
    mov [_ai_argy], eax
    push ebx
    push esi
    push edi
    mov eax, [_ai_argx]
    cmp eax, 0
    jl  .snd_fallback
    cmp eax, MAP_W - 1
    jg  .snd_fallback
    mov eax, [_ai_argy]
    cmp eax, 0
    jl  .snd_fallback
    cmp eax, MAP_H - 1
    jg  .snd_fallback
    mov ecx, [_ai_argy]
    shl ecx, 4
    add ecx, [_ai_argx]
    mov al, [_g_map + ecx]
    call _ai_passable
    test eax, eax
    jz  .snd_fallback
    jmp .snd_have
.snd_fallback:
    fld dword [_g_player + Player_x]
    fistp dword [_ai_argx]
    fld dword [_g_player + Player_y]
    fistp dword [_ai_argy]
.snd_have:
    mov eax, [_ai_argy]
    shl eax, 4
    add eax, [_ai_argx]
    mov [_ai_bf_st], eax
    call _ai_bfs
    ; ---- 听觉判定：每敌人按所在格 BFS 距离切换状态 ----
    mov edi, _g_entities
    xor ebx, ebx                       ; slot
.snd_loop:
    cmp ebx, MAX_ENTITIES
    jae .snd_done
    cmp dword [edi + Ent_type], ENT_ENEMY
    jne .snd_next
    fld dword [edi + Ent_x]
    fistp dword [_ai_argx]
    fld dword [edi + Ent_y]
    fistp dword [_ai_argy]
    mov eax, [_ai_argx]
    call _ai_clamp_tile
    mov [_ai_argx], eax
    mov eax, [_ai_argy]
    call _ai_clamp_tile
    mov [_ai_argy], eax
    mov ecx, [_ai_argy]
    shl ecx, 4
    add ecx, [_ai_argx]
    movzx eax, byte [_g_bfs_dist + ecx]
    cmp eax, AI_HEAR_CHASE
    ja  .snd_inv
    mov dword [edi + Ent_state], AI_CHASE
    mov dword [edi + Ent_timer], 0
    jmp .snd_next
.snd_inv:
    cmp eax, AI_HEAR_INVEST
    ja  .snd_next                      ; 太远听不见 → 保持原状态
    mov dword [edi + Ent_state], AI_INVESTIGATE
    mov dword [edi + Ent_timer], 0
.snd_next:
    add edi, SIZEOF_Entity
    inc ebx
    jmp .snd_loop
.snd_done:
    pop edi
    pop esi
    pop ebx
    ret

; ----------------------------------------------------------------
; _ai_step — 实体（_ai_ent）向目标点（_ai_tgx/y）平移 _ai_stp 格；
; 距离小于步长则贴齐目标（防中心点抖动）
; ----------------------------------------------------------------
_ai_step:
    mov eax, [_ai_ent]
    fld dword [_ai_tgx]
    fsub dword [eax + Ent_x]
    fstp dword [_ai_dx]
    fld dword [_ai_tgy]
    fsub dword [eax + Ent_y]
    fstp dword [_ai_dy]
    fld dword [_ai_dx]
    fld st0
    fmulp st1, st0                     ; dx²
    fld dword [_ai_dy]
    fld st0
    fmulp st1, st0                     ; dy²
    faddp st1, st0
    fsqrt
    fstp dword [_ai_d]
    fld dword [_ai_stp]
    fcomp dword [_ai_d]
    fstsw ax
    sahf
    jnb .step_snap                     ; 步长 ≥ d → 贴齐
    fld dword [_ai_stp]
    fdiv dword [_ai_d]
    fstp dword [_ai_k]                 ; k = step/d
    mov eax, [_ai_ent]
    fld dword [_ai_dx]
    fmul dword [_ai_k]
    fadd dword [eax + Ent_x]
    fstp dword [eax + Ent_x]
    fld dword [_ai_dy]
    fmul dword [_ai_k]
    fadd dword [eax + Ent_y]
    fstp dword [eax + Ent_y]
    ret
.step_snap:
    mov eax, [_ai_ent]
    mov ecx, [_ai_tgx]
    mov [eax + Ent_x], ecx
    mov ecx, [_ai_tgy]
    mov [eax + Ent_y], ecx
    ret

; ----------------------------------------------------------------
; _ai_dir_target(eax=方向 0..3) → eax=1 目标有效 / 0 被挡
; 目标 = 当前格沿该方向的相邻格中心（写 _ai_tgx/_ai_tgy）
; ----------------------------------------------------------------
_ai_dir_target:
    mov [_ai_dir], eax                 ; 保存方向（后面 eax 被占用）
    mov ecx, [_ai_ent]
    fld dword [ecx + Ent_x]
    fistp dword [_ai_argx]
    fld dword [ecx + Ent_y]
    fistp dword [_ai_argy]
    mov eax, [_ai_argx]
    call _ai_clamp_tile
    mov [_ai_argx], eax
    mov eax, [_ai_argy]
    call _ai_clamp_tile
    mov [_ai_argy], eax
    mov eax, [_ai_dir]
    mov edx, [_ai_argx]
    add edx, [_ai_dtab + eax*8]        ; nx
    mov ecx, [_ai_argy]
    add ecx, [_ai_dtab + eax*8 + 4]    ; ny
    cmp edx, 0
    jl  .dt_no
    cmp edx, MAP_W - 1
    jg  .dt_no
    cmp ecx, 0
    jl  .dt_no
    cmp ecx, MAP_H - 1
    jg  .dt_no
    mov eax, ecx
    shl eax, 4
    add eax, edx                       ; nt
    mov al, [_g_map + eax]
    call _ai_passable                  ; ecx=ny、edx=nx 保持不动
    test eax, eax
    jz  .dt_no
    mov [_ai_txi], edx
    fild dword [_ai_txi]
    fadd dword [AI_HALF]
    fstp dword [_ai_tgx]
    mov [_ai_txi], ecx
    fild dword [_ai_txi]
    fadd dword [AI_HALF]
    fstp dword [_ai_tgy]
    mov eax, 1
    ret
.dt_no:
    xor eax, eax
    ret

; ----------------------------------------------------------------
; _ai_repick — 巡逻换向（ebx=slot、edi=实体指针，保持不动）
; dir = (dir + 1 + slot&1) & 3；timer = 巡逻基准 + 0.1×slot
; ----------------------------------------------------------------
_ai_repick:
    movzx eax, byte [_ai_pd + ebx]
    mov ecx, ebx
    and ecx, 1
    add eax, ecx
    inc eax
    and eax, 3
    mov [_ai_pd + ebx], al
    mov [_ai_tmpi], ebx
    fild dword [_ai_tmpi]
    fmul dword [AI_PT_K]
    fadd dword [AI_PATROL_T0]
    fstp dword [edi + Ent_timer]
    ret

; ----------------------------------------------------------------
; _ai_update — 每帧驱动所有 ENT_ENEMY（§6）
; edi = 实体指针步进，ebx = slot
; ----------------------------------------------------------------
_ai_update:
    push ebx
    push esi
    push edi
    ; ---- 无敌计时衰减（钳 0）----
    fld dword [_g_state + GS_invuln_timer]
    fsub dword [_g_state + GS_dt]
    fldz
    fcomip st1                         ; CF=1 ⇔ 0 < 新值
    jc  .inv_ok
    fstp st0
    fldz
.inv_ok:
    fstp dword [_g_state + GS_invuln_timer]

    mov edi, _g_entities
    xor ebx, ebx                       ; slot
.up_loop:
    cmp ebx, MAX_ENTITIES
    jae .up_done
    cmp dword [edi + Ent_type], ENT_ENEMY
    jne .up_next
    mov [_ai_ent], edi

    cmp dword [edi + Ent_state], AI_PATROL
    je  .up_patrol

    ; ============ CHASE / INVESTIGATE：沿 BFS 梯度下行 ============
    fld dword [edi + Ent_x]
    fistp dword [_ai_argx]
    fld dword [edi + Ent_y]
    fistp dword [_ai_argy]
    mov eax, [_ai_argx]
    call _ai_clamp_tile
    mov [_ai_argx], eax
    mov eax, [_ai_argy]
    call _ai_clamp_tile
    mov [_ai_argy], eax
    mov ecx, [_ai_argy]
    shl ecx, 4
    add ecx, [_ai_argx]                ; 当前格
    movzx eax, byte [_g_bfs_dist + ecx]
    cmp eax, 255
    je  .up_to_patrol                  ; 场失效（声源不在本连通域）→ 巡逻
    test eax, eax
    jz  .up_dwell                      ; 已到声源格 → 滞留
    ; 找梯度最小的相邻格（须严格小于当前格距离，防来回震荡）
    mov [_ai_bestv], eax
    mov dword [_ai_best], -1
    xor esi, esi                       ; 方向序号（edi/ebx 占用，借 esi）
.up_nbr:
    mov eax, [_ai_argx]
    add eax, [_ai_dtab + esi*8]
    cmp eax, 0
    jl  .up_nbrnext
    cmp eax, MAP_W - 1
    jg  .up_nbrnext
    mov ecx, eax
    mov eax, [_ai_argy]
    add eax, [_ai_dtab + esi*8 + 4]
    cmp eax, 0
    jl  .up_nbrnext
    cmp eax, MAP_H - 1
    jg  .up_nbrnext
    shl eax, 4
    add eax, ecx                       ; nt
    mov edx, eax
    mov al, [_g_map + edx]
    call _ai_passable
    test eax, eax
    jz  .up_nbrnext
    movzx eax, byte [_g_bfs_dist + edx]
    cmp eax, [_ai_bestv]
    jae .up_nbrnext                    ; 须严格更小
    mov [_ai_bestv], eax
    mov [_ai_best], edx
.up_nbrnext:
    inc esi
    cmp esi, 4
    jb  .up_nbr
    cmp dword [_ai_best], -1
    je  .up_to_patrol                  ; 无更近邻格 → 巡逻
    ; 目标 = 最优邻格中心
    mov eax, [_ai_best]
    and eax, 15
    mov [_ai_tmpi], eax
    fild dword [_ai_tmpi]
    fadd dword [AI_HALF]
    fstp dword [_ai_tgx]
    mov eax, [_ai_best]
    shr eax, 4
    mov [_ai_tmpi], eax
    fild dword [_ai_tmpi]
    fadd dword [AI_HALF]
    fstp dword [_ai_tgy]
    ; 步长 = 速度 × dt（追击/调查全速）
    fld dword [edi + Ent_speed]
    fmul dword [_g_state + GS_dt]
    fstp dword [_ai_stp]
    call _ai_step
    jmp .up_attack

.up_dwell:
    ; 滞留期继续逼近目标点（否则停在格边界差半格咬不到玩家）：
    ;   CHASE → 玩家实时位置；INVESTIGATE → 声源格中心（贴格边可躲过）
    fld dword [edi + Ent_timer]
    fadd dword [_g_state + GS_dt]
    fstp dword [edi + Ent_timer]
    cmp dword [edi + Ent_state], AI_CHASE
    je  .dw_chase
    mov eax, [_g_state + GS_target_x]
    mov [_ai_tmpi], eax
    fild dword [_ai_tmpi]
    fadd dword [AI_HALF]
    fstp dword [_ai_tgx]
    mov eax, [_g_state + GS_target_y]
    mov [_ai_tmpi], eax
    fild dword [_ai_tmpi]
    fadd dword [AI_HALF]
    fstp dword [_ai_tgy]
    jmp .dw_step
.dw_chase:
    mov eax, [_g_player + Player_x]
    mov [_ai_tgx], eax
    mov eax, [_g_player + Player_y]
    mov [_ai_tgy], eax
.dw_step:
    fld dword [edi + Ent_speed]
    fmul dword [_g_state + GS_dt]
    fstp dword [_ai_stp]
    call _ai_step
    ; 滞留上限判定（到限 → 巡逻）
    mov ecx, AI_DWELL_INV
    cmp dword [edi + Ent_state], AI_CHASE
    jne .dw_cmp
    mov ecx, AI_DWELL_CHS
.dw_cmp:
    fld dword [edi + Ent_timer]
    fcomp dword [ecx]
    fstsw ax
    sahf
    jb  .up_attack                     ; timer < 上限 → 继续逼近
    jmp .up_to_patrol

.up_to_patrol:
    mov dword [edi + Ent_state], AI_PATROL
    mov dword [edi + Ent_timer], 0
    jmp .up_attack

    ; ============ PATROL：确定性方向轮换巡逻 ============
.up_patrol:
    fld dword [edi + Ent_timer]
    fsub dword [_g_state + GS_dt]
    fstp dword [edi + Ent_timer]
    fld dword [edi + Ent_timer]
    fldz
    fcomip st1                         ; CF=1 ⇔ 0 < timer
    jc  .pat_keep
    fstp st0                           ; timer ≤ 0 → 换向并重置计时
    call _ai_repick
    jmp .pat_try
.pat_keep:
    fstp st0
.pat_try:
    movzx eax, byte [_ai_pd + ebx]
    call _ai_dir_target
    test eax, eax
    jnz .pat_move
    call _ai_repick                    ; 被挡 → 换向后重试一次
    movzx eax, byte [_ai_pd + ebx]
    call _ai_dir_target
    test eax, eax
    jz  .up_attack                     ; 四面皆墙 → 原地不动
.pat_move:
    fld dword [edi + Ent_speed]
    fmul dword [AI_PATROL_K]
    fmul dword [_g_state + GS_dt]
    fstp dword [_ai_stp]
    call _ai_step

    ; ============ 接触伤害（所有状态共用）============
.up_attack:
    fld dword [edi + Ent_x]
    fsub dword [_g_player + Player_x]
    fld st0
    fmulp st1, st0
    fld dword [edi + Ent_y]
    fsub dword [_g_player + Player_y]
    fld st0
    fmulp st1, st0
    faddp st1, st0                     ; d²
    fcomp dword [AI_ATK_R2]
    fstsw ax
    sahf
    jae .up_next                       ; d² ≥ r² → 未接触
    ; 无敌中则不扣血
    fld dword [_g_state + GS_invuln_timer]
    fldz
    fcomip st1                         ; CF=1 ⇔ 0 < invuln（无敌中）
    jnc .do_hit
    fstp st0
    jmp .up_next
.do_hit:
    fstp st0
    dec dword [_g_player + Player_hp]
    mov eax, [AI_ATK_CD]
    mov [_g_state + GS_invuln_timer], eax
    push 3
    call _audio_play                   ; 警报/受伤音（audio.asm）
    add esp, 4                         ; cdecl：调用者清栈
    cmp dword [_g_player + Player_hp], 0
    jg  .up_next
    mov dword [_g_state + GS_mode], MODE_LOSE
.up_next:
    add edi, SIZEOF_Entity
    inc ebx
    jmp .up_loop
.up_done:
    pop edi
    pop esi
    pop ebx
    ret

section .data
AI_ATK_R2        dd 0.2025             ; 攻击距离平方（0.45²，§6）
AI_ATK_CD        dd 1.0                ; 受伤无敌秒数
AI_PATROL_K      dd 0.55               ; 巡逻速度系数
AI_DWELL_INV     dd 1.5                ; 调查到达声源后滞留秒数
AI_DWELL_CHS     dd 2.5                ; 追击到达声源后滞留秒数
AI_PATROL_T0     dd 1.8                ; 巡逻换向基准秒数
AI_PT_K          dd 0.1                ; 换向周期个体差系数
AI_HALF          dd 0.5
_ai_dtab:        dd 1,0, -1,0, 0,1, 0,-1   ; E, W, S(y+1), N(y-1)

section .bss
_ai_q:      resb MAP_SIZE             ; BFS 队列
_ai_head:   resd 1
_ai_tail:   resd 1
_ai_bf_st:  resd 1                    ; BFS 起始格
_ai_bf_d:   resd 1
_ai_bf_cx:  resd 1
_ai_bf_cy:  resd 1
_ai_argx:   resd 1                    ; 通用整数暂存（参数/格子坐标）
_ai_argy:   resd 1
_ai_pd:     resb MAX_ENTITIES         ; 每实体巡逻方向（0..3）
_ai_ent:    resd 1                    ; 当前实体基址
_ai_dir:    resd 1
_ai_tgx:    resd 1
_ai_tgy:    resd 1
_ai_txi:    resd 1
_ai_stp:    resd 1                    ; 本帧步长
_ai_dx:     resd 1
_ai_dy:     resd 1
_ai_d:      resd 1
_ai_k:      resd 1
_ai_best:   resd 1
_ai_bestv:  resd 1
_ai_tmpi:   resd 1
