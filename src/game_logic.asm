; ================================================================
; src/game_logic.asm — [成员C]（ARCHITECTURE.md §6）
; 主状态机、WASD/鼠标移动与墙面滑动碰撞、声波队列、信标与撤离门逻辑
; 阶段 2：完整实现（含 game_emit_echo 与声波扩散/衰减；
;          AI/精灵/音频模块仅以 stub 被调用，阶段 3 填充）
; ================================================================
%define MOD_GAMELOGIC
%include "externs.inc"

; ---- 本模块局部参数（报告"可调参数"素材）----
GL_SPEED_WALK    dd 3.0                 ; 行走速度（格/秒）
GL_SPEED_RUN     dd 5.0                 ; 冲刺速度
GL_PLAYER_RAD    dd 0.2                 ; 玩家碰撞半径
GL_ROT_MOUSE     dd 0.0015              ; 鼠标灵敏度（弧度/计数；0.003 偏快，减半）
GL_ROT_KEY       dd 2.5                 ; 方向键转速（弧度/秒）
GL_ECHO_SPEED    dd 6.0                 ; 声波扩张速率（§5：每秒 6.0 格）
GL_ECHO_DECAY    dd 0.7                 ; 声波强度衰减（/秒）
GL_STEP_DIST     dd 0.75                ; 脚步触发间隔（格）
GL_STEP_I_WALK   dd 0.35                ; 脚步声波强度（行走）
GL_STEP_I_RUN    dd 0.6                 ; 脚步声波强度（冲刺）
GL_ECHO_CD       dd 1.2                 ; 主动声波冷却（秒）
GL_PICK_R2       dd 0.16                ; 信标拾取半径平方（0.4^2）

section .text

; ----------------------------------------------------------------
; _gl_solid_at(tx:eax, ty:ecx) → eax=1 固体 / 0 可通行
; 固体 = 砖墙/金属墙/锁定撤离门；越界视为固体
; ----------------------------------------------------------------
_gl_solid_at:
    cmp eax, 0
    jl  .solid
    cmp eax, MAP_W - 1
    jg  .solid
    cmp ecx, 0
    jl  .solid
    cmp ecx, MAP_H - 1
    jg  .solid
    mov edx, ecx
    shl edx, 4
    add edx, eax
    movzx eax, byte [_g_map + edx]
    cmp al, TILE_WALL_BRICK
    je  .solid
    cmp al, TILE_WALL_METAL
    je  .solid
    cmp al, TILE_EXIT_LOCK
    je  .solid
    xor eax, eax                    ; 空地 / 已开启撤离门
    ret
.solid:
    mov eax, 1
    ret

; ----------------------------------------------------------------
; _game_init — 重置为标题画面并装载第 0 关（§6）
; ----------------------------------------------------------------
_game_init:
    push esi
    push edi
    cld
    mov esi, _gl_map_rom
    mov edi, _g_map
    mov ecx, MAP_SIZE / 4
    rep movsd
    mov esi, _gl_player_rom
    mov edi, _g_player
    mov ecx, SIZEOF_Player / 4
    rep movsd
    mov esi, _gl_ent_rom
    mov edi, _g_entities
    mov ecx, MAX_ENTITIES * SIZEOF_Entity / 4
    rep movsd
    mov edi, _g_echos
    xor eax, eax
    mov ecx, MAX_ECHOS * SIZEOF_Echo / 4
    rep stosd
    mov dword [_g_state + GS_mode], MODE_TITLE
    mov dword [_g_state + GS_level], 0
    mov dword [_g_state + GS_time], 0
    mov dword [_g_state + GS_fps], 0
    mov dword [_g_state + GS_target_x], 8
    mov dword [_g_state + GS_target_y], 8
    mov dword [_g_state + GS_invuln_timer], 0
    mov dword [_gl_exit_opened], 0
    pop edi
    pop esi
    ret

; ----------------------------------------------------------------
; _game_reset_level — 重开当前关（§6）
; ----------------------------------------------------------------
_game_reset_level:
    push esi
    push edi
    cld
    mov esi, _gl_map_rom
    mov edi, _g_map
    mov ecx, MAP_SIZE / 4
    rep movsd
    mov esi, _gl_player_rom
    mov edi, _g_player
    mov ecx, SIZEOF_Player / 4
    rep movsd
    mov esi, _gl_ent_rom
    mov edi, _g_entities
    mov ecx, MAX_ENTITIES * SIZEOF_Entity / 4
    rep movsd
    mov edi, _g_echos
    xor eax, eax
    mov ecx, MAX_ECHOS * SIZEOF_Echo / 4
    rep stosd
    mov dword [_g_state + GS_mode], MODE_PLAYING
    mov dword [_g_state + GS_time], 0
    mov dword [_g_state + GS_invuln_timer], 0
    mov dword [_gl_exit_opened], 0
    pop edi
    pop esi
    ret

; ----------------------------------------------------------------
; _game_emit_echo(x, y, intensity) — cdecl（§6）
; 写入声波队列（满则覆盖强度最小者），更新声源格，通知 AI
; ----------------------------------------------------------------
_game_emit_echo:
    push ebp
    mov ebp, esp
    push esi
    push edi
    ; 选槽：优先复用 intensity<=0 的槽，否则覆盖最小者
    mov esi, _g_echos
    mov edi, esi                    ; 候选槽
    mov edx, [esi + Echo_intensity] ; 候选强度（正浮点可按位比较）
    mov eax, MAX_ECHOS
.gee_scan:
    mov ecx, [esi + Echo_intensity]
    test ecx, ecx
    jz  .gee_take                   ; 死槽直接用
    test ecx, ecx
    js  .gee_take                   ; 负值视为死槽
    cmp ecx, edx
    jae .gee_next
    mov edx, ecx
    mov edi, esi
    jmp .gee_next
.gee_take:
    mov edi, esi
    jmp .gee_found
.gee_next:
    add esi, SIZEOF_Echo
    dec eax
    jnz .gee_scan
.gee_found:
    mov eax, [ebp + 8]              ; x
    mov [edi + Echo_x], eax
    mov eax, [ebp + 12]             ; y
    mov [edi + Echo_y], eax
    mov dword [edi + Echo_radius], 0        ; 0.0f
    mov eax, [ebp + 16]             ; intensity
    mov [edi + Echo_intensity], eax
    ; 声源格 → GS_target，并通知 AI（§6）
    fld dword [ebp + 8]
    fistp dword [_g_state + GS_target_x]
    fld dword [ebp + 12]
    fistp dword [_g_state + GS_target_y]
    mov eax, [_g_state + GS_target_y]
    push eax
    mov eax, [_g_state + GS_target_x]
    push eax
    call _ai_on_sound               ; cdecl：调用者清栈
    add esp, 8
    pop edi
    pop esi
    leave
    ret

; ----------------------------------------------------------------
; _game_update — 每帧状态机（§6）
; ----------------------------------------------------------------
_game_update:
    push ebx
    push esi
    push edi
    mov ebx, [_g_input_mask]
    mov eax, [_g_state + GS_mode]
    cmp eax, MODE_PLAYING
    je  .playing
    ; 标题/胜负界面：Enter 开始或重开（§6）
    test ebx, INP_CONFIRM
    jz  .done
    call _game_reset_level
    jmp .done

.playing:
    ; GS_time += dt
    fld dword [_g_state + GS_time]
    fadd dword [_g_state + GS_dt]
    fstp dword [_g_state + GS_time]

    ; ---- 主动声波（Space，带冷却，§4/§5）----
    fld dword [_g_player + Player_echo_cd]
    fsub dword [_g_state + GS_dt]
    fstp dword [_g_player + Player_echo_cd]
    test ebx, INP_ECHO
    jz  .no_echo
    fld dword [_g_player + Player_echo_cd]
    fldz
    fcomip st1                      ; CF=1 ⇔ 0 < cd（冷却中）
    jnc .do_echo
    fstp st0
    jmp .no_echo
.do_echo:
    fstp st0
    mov eax, [GL_ECHO_I_FULL]
    push eax                        ; 第 3 参 intensity（cdecl 从右向左压栈）
    mov eax, [_g_player + Player_y]
    push eax                        ; 第 2 参 y
    mov eax, [_g_player + Player_x]
    push eax                        ; 第 1 参 x（原顺序压反：强度被当成 x，
    call _game_emit_echo            ;  玩家 y 被当成强度 → 拍手强度=坐标值）
    add esp, 12
    mov eax, [GL_ECHO_CD]
    mov [_g_player + Player_echo_cd], eax
    push 1                          ; 音效：声波扫频
    call _audio_play
    add esp, 4
.no_echo:

    ; ---- 视角旋转（鼠标 + 方向键，§6）----
    fild dword [_g_mouse_dx]
    fmul dword [GL_ROT_MOUSE]
    xor eax, eax
    test ebx, INP_RIGHT
    jz  .rot_nr
    inc eax
.rot_nr:
    test ebx, INP_LEFT
    jz  .rot_nl
    dec eax
.rot_nl:
    push eax
    fild dword [esp]
    add esp, 4
    fmul dword [GL_ROT_KEY]
    fmul dword [_g_state + GS_dt]
    faddp st1, st0                  ; 合计角增量
    fstp dword [_gl_ang]
    mov eax, [_gl_ang]
    test eax, eax
    jz  .no_rot
    fld dword [_gl_ang]
    fsincos                         ; st0=cos, st1=sin
    fstp dword [_gl_c]
    fstp dword [_gl_s]
    ; 旋转 dir → (t1, t2)
    fld dword [_gl_c]
    fmul dword [_g_player + Player_dir_x]
    fld dword [_gl_s]
    fmul dword [_g_player + Player_dir_y]
    fsubp st1, st0                  ; c*dx - s*dy
    fld dword [_gl_s]
    fmul dword [_g_player + Player_dir_x]
    fld dword [_gl_c]
    fmul dword [_g_player + Player_dir_y]
    faddp st1, st0                  ; s*dx + c*dy
    fxch
    fstp dword [_gl_t1]
    fstp dword [_gl_t2]
    ; 归一化 dir（单位向量，§5）
    fld dword [_gl_t1]
    fld st0
    fmulp st1, st0
    fld dword [_gl_t2]
    fld st0
    fmulp st1, st0
    faddp st1, st0
    fsqrt
    fstp dword [_gl_len]
    fld dword [_gl_t1]
    fdiv dword [_gl_len]
    fstp dword [_g_player + Player_dir_x]
    fld dword [_gl_t2]
    fdiv dword [_gl_len]
    fstp dword [_g_player + Player_dir_y]
    ; 旋转 plane → 归一化到长度 0.66（§5）
    fld dword [_gl_c]
    fmul dword [_g_player + Player_plane_x]
    fld dword [_gl_s]
    fmul dword [_g_player + Player_plane_y]
    fsubp st1, st0
    fld dword [_gl_s]
    fmul dword [_g_player + Player_plane_x]
    fld dword [_gl_c]
    fmul dword [_g_player + Player_plane_y]
    faddp st1, st0
    fxch
    fstp dword [_gl_t1]
    fstp dword [_gl_t2]
    fld dword [_gl_t1]
    fld st0
    fmulp st1, st0
    fld dword [_gl_t2]
    fld st0
    fmulp st1, st0
    faddp st1, st0
    fsqrt
    fstp dword [_gl_len]
    fld dword [GL_PLANE_LEN]
    fdiv dword [_gl_len]
    fstp dword [_gl_scale]
    fld dword [_gl_t1]
    fmul dword [_gl_scale]
    fstp dword [_g_player + Player_plane_x]
    fld dword [_gl_t2]
    fmul dword [_gl_scale]
    fstp dword [_g_player + Player_plane_y]
.no_rot:

    ; ---- 移动 + 独立 X/Y 轴滑动碰撞（§6）----
    xor esi, esi                    ; fwd = W - S
    test ebx, INP_W
    jz  .mv_nw
    inc esi
.mv_nw:
    test ebx, INP_S
    jz  .mv_ns
    dec esi
.mv_ns:
    xor edi, edi                    ; str = D - A
    test ebx, INP_D
    jz  .mv_nd
    inc edi
.mv_nd:
    test ebx, INP_A
    jz  .mv_na
    dec edi
.mv_na:
    mov [_gl_fwd], esi
    mov [_gl_str], edi
    mov eax, [GL_SPEED_WALK]
    test ebx, INP_SPRINT
    jz  .mv_spd
    mov eax, [GL_SPEED_RUN]
.mv_spd:
    mov [_gl_speed], eax
    ; dx = (dirX*fwd - dirY*str) * speed * dt
    fild dword [_gl_fwd]
    fmul dword [_g_player + Player_dir_x]
    fild dword [_gl_str]
    fmul dword [_g_player + Player_dir_y]
    fsubp st1, st0
    fmul dword [_gl_speed]
    fmul dword [_g_state + GS_dt]
    fstp dword [_gl_dx]
    ; dy = (dirY*fwd + dirX*str) * speed * dt
    fild dword [_gl_fwd]
    fmul dword [_g_player + Player_dir_y]
    fild dword [_gl_str]
    fmul dword [_g_player + Player_dir_x]
    faddp st1, st0
    fmul dword [_gl_speed]
    fmul dword [_g_state + GS_dt]
    fstp dword [_gl_dy]
    ; 记录移动前位置（脚步距离用）
    mov eax, [_g_player + Player_x]
    mov [_gl_px0], eax
    mov eax, [_g_player + Player_y]
    mov [_gl_py0], eax
    ; X 轴移动尝试
    mov eax, [_gl_dx]
    test eax, eax
    jz  .mv_tryy
    fld dword [_g_player + Player_x]
    fadd dword [_gl_dx]
    fstp dword [_gl_nx]
    mov edx, [GL_PLAYER_RAD]
    mov eax, [_gl_dx]
    test eax, eax
    jns .mv_xpos
    xor edx, 0x80000000             ; 反向 → 前导边取 -r
.mv_xpos:
    mov [_gl_lead], edx
    fld dword [_gl_nx]
    fadd dword [_gl_lead]
    fistp dword [_gl_tx]
    fld dword [_g_player + Player_y]
    fsub dword [GL_PLAYER_RAD]
    fistp dword [_gl_ty1]
    fld dword [_g_player + Player_y]
    fadd dword [GL_PLAYER_RAD]
    fistp dword [_gl_ty2]
    mov eax, [_gl_tx]
    mov ecx, [_gl_ty1]
    call _gl_solid_at
    test eax, eax
    jnz .mv_tryy
    mov eax, [_gl_tx]
    mov ecx, [_gl_ty2]
    call _gl_solid_at
    test eax, eax
    jnz .mv_tryy
    mov eax, [_gl_nx]
    mov [_g_player + Player_x], eax
.mv_tryy:
    ; Y 轴移动尝试
    mov eax, [_gl_dy]
    test eax, eax
    jz  .mv_done
    fld dword [_g_player + Player_y]
    fadd dword [_gl_dy]
    fstp dword [_gl_ny]
    mov edx, [GL_PLAYER_RAD]
    mov eax, [_gl_dy]
    test eax, eax
    jns .mv_ypos
    xor edx, 0x80000000
.mv_ypos:
    mov [_gl_lead], edx
    fld dword [_gl_ny]
    fadd dword [_gl_lead]
    fistp dword [_gl_ty]
    fld dword [_g_player + Player_x]
    fsub dword [GL_PLAYER_RAD]
    fistp dword [_gl_tx1]
    fld dword [_g_player + Player_x]
    fadd dword [GL_PLAYER_RAD]
    fistp dword [_gl_tx2]
    mov eax, [_gl_tx1]
    mov ecx, [_gl_ty]
    call _gl_solid_at
    test eax, eax
    jnz .mv_done
    mov eax, [_gl_tx2]
    mov ecx, [_gl_ty]
    call _gl_solid_at
    test eax, eax
    jnz .mv_done
    mov eax, [_gl_ny]
    mov [_g_player + Player_y], eax
.mv_done:
    ; ---- 脚步：累计实际位移，达到阈值发弱声波（§2 冲刺噪音更大）----
    fld dword [_g_player + Player_x]
    fsub dword [_gl_px0]
    fld st0
    fmulp st1, st0
    fld dword [_g_player + Player_y]
    fsub dword [_gl_py0]
    fld st0
    fmulp st1, st0
    faddp st1, st0
    fsqrt
    fadd dword [_gl_acc]
    fstp dword [_gl_acc]
    fld dword [_gl_acc]
    fcomp dword [GL_STEP_DIST]
    fstsw ax
    sahf
    jb  .no_step
    mov dword [_gl_acc], 0
    mov eax, [GL_STEP_I_WALK]
    test ebx, INP_SPRINT
    jz  .st_i
    mov eax, [GL_STEP_I_RUN]
.st_i:
    push eax                        ; 强度
    mov eax, [_g_player + Player_y]
    push eax
    mov eax, [_g_player + Player_x]
    push eax
    call _game_emit_echo
    add esp, 12
    push 0                          ; 音效：脚步
    call _audio_play
    add esp, 4
.no_step:

    ; ---- 声波扩散与衰减（§5：半径每秒 +6.0，强度衰减）----
    fld dword [GL_ECHO_DECAY]
    fmul dword [_g_state + GS_dt]
    fstp dword [_gl_decay_dt]
    mov esi, _g_echos
    mov edi, MAX_ECHOS
.eu_loop:
    mov eax, [esi + Echo_intensity]
    test eax, eax
    js  .eu_next
    jz  .eu_next
    fld dword [GL_ECHO_SPEED]
    fmul dword [_g_state + GS_dt]     ; 半径增量 = 6.0 格/秒 × dt（§5）
    fadd dword [esi + Echo_radius]    ; radius += 6.0*dt（原误为 (radius+6)*dt，
    fstp dword [esi + Echo_radius]    ;  递推不动点使波前永不扩张，全屏泛白）
    fld dword [esi + Echo_intensity]
    fsub dword [_gl_decay_dt]
    fldz
    fcomip st1                      ; CF=1 ⇔ 0 < 新强度
    jc  .eu_keep
    fstp st0
    fldz
.eu_keep:
    fstp dword [esi + Echo_intensity]
.eu_next:
    add esi, SIZEOF_Echo
    dec edi
    jnz .eu_loop

    ; ---- 信标拾取（§6：接近即收，集齐 3 个开撤离门）----
    mov esi, _g_entities
    mov edi, MAX_ENTITIES
.pk_loop:
    cmp dword [esi + Ent_type], ENT_BEACON
    jne .pk_next
    fld dword [_g_player + Player_x]
    fsub dword [esi + Ent_x]
    fld st0
    fmulp st1, st0
    fld dword [_g_player + Player_y]
    fsub dword [esi + Ent_y]
    fld st0
    fmulp st1, st0
    faddp st1, st0
    fcomp dword [GL_PICK_R2]
    fstsw ax
    sahf
    jae .pk_next                    ; d2 >= r^2 → 太远
    mov dword [esi + Ent_type], ENT_NONE
    inc dword [_g_player + Player_beacons]
    push 2                          ; 音效：信标双音
    call _audio_play
    add esp, 4
.pk_next:
    add esi, SIZEOF_Entity
    dec edi
    jnz .pk_loop
    cmp dword [_g_player + Player_beacons], TOTAL_BEACONS
    jb  .no_exit
    cmp dword [_gl_exit_opened], 0
    jne .no_exit
    mov dword [_gl_exit_opened], 1
    mov esi, _g_map
    mov ecx, MAP_SIZE
.ex_conv:
    cmp byte [esi], TILE_EXIT_LOCK
    jne .ex_next
    mov byte [esi], TILE_EXIT_OPEN
.ex_next:
    inc esi
    loop .ex_conv
.no_exit:

    ; ---- 通关判定：玩家所在格为已开启撤离门（§6）----
    fld dword [_g_player + Player_x]
    fistp dword [_gl_ptx]
    fld dword [_g_player + Player_y]
    fistp dword [_gl_pty]
    mov eax, [_gl_pty]
    shl eax, 4
    add eax, [_gl_ptx]
    cmp byte [_g_map + eax], TILE_EXIT_OPEN
    jne .no_win
    mov dword [_g_state + GS_mode], MODE_WIN
.no_win:
    call _ai_update                 ; 怪物行为（阶段 3 实现，现为 stub）
.done:
    pop edi
    pop esi
    pop ebx
    ret

section .data
; ---- 第 0 关 16×16 地图（行主序 y*16+x；0 空 1 砖 2 金属 3 锁定撤离门）----
_gl_map_rom:
    db 1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1
    db 1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1
    db 1,0,1,1,1,0,1,1,1,0,1,1,1,0,1,1
    db 1,0,1,0,0,0,0,0,1,0,0,0,2,0,1,1
    db 1,0,1,0,1,1,1,0,1,0,1,0,1,0,1,1
    db 1,0,0,0,1,0,0,0,1,0,1,0,0,0,1,1
    db 1,1,1,0,1,1,1,0,1,0,1,1,1,0,1,1
    db 1,0,0,0,0,0,0,0,0,0,1,0,0,0,1,1
    db 1,0,1,1,1,1,1,0,1,0,1,0,1,1,1,1
    db 1,0,1,0,0,0,1,0,1,0,1,0,0,0,1,1
    db 1,0,1,0,1,0,1,0,1,0,1,1,1,0,1,1
    db 1,0,0,0,1,0,0,0,1,0,0,0,1,0,1,1
    db 1,1,1,0,1,1,1,0,1,1,1,0,1,0,1,1
    db 1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1
    db 1,2,1,1,3,1,1,1,1,1,1,1,1,2,1,1
    db 1,1,1,1,1,1,1,1,1,1,1,1,1,1,1,1
; ---- 玩家模板（出生点 (1.5,1.5)，朝东，FOV 66°）----
_gl_player_rom:
    dd 1.5, 1.5                     ; x, y
    dd 1.0, 0.0                     ; dirX, dirY
    dd 0.0, 0.66                    ; planeX, planeY
    dd 3                            ; hp
    dd 0                            ; beacons
    dd 0.0                          ; echo_cd
; ---- 实体模板：2 怪物 + 3 信标，其余空槽 ----
_gl_ent_rom:
    dd 9.5, 7.5,  1, 0, 1.2, 0.0    ; ENEMY（速度 1.2）
    dd 7.5, 10.5, 1, 0, 1.0, 0.0    ; ENEMY（速度 1.0）
    dd 13.5, 4.5, 2, 0, 0.0, 0.0    ; BEACON
    dd 3.5, 3.5,  2, 0, 0.0, 0.0    ; BEACON
    dd 11.5, 13.5, 2, 0, 0.0, 0.0   ; BEACON
    times 11*6 dd 0.0               ; ENT_NONE 空槽
GL_ECHO_I_FULL dd 1.0               ; 主动拍手强度
GL_PLANE_LEN   dd 0.66              ; 相机平面长度（§5）

section .bss
_gl_fwd:        resd 1
_gl_str:        resd 1
_gl_speed:      resd 1
_gl_dx:         resd 1
_gl_dy:         resd 1
_gl_nx:         resd 1
_gl_ny:         resd 1
_gl_lead:       resd 1              ; 前导边偏移（±r 的浮点位模式）
_gl_tx:         resd 1
_gl_ty:         resd 1
_gl_tx1:        resd 1
_gl_tx2:        resd 1
_gl_ty1:        resd 1
_gl_ty2:        resd 1
_gl_px0:        resd 1
_gl_py0:        resd 1
_gl_acc:        resd 1              ; 脚步位移累计
_gl_ang:        resd 1
_gl_c:          resd 1
_gl_s:          resd 1
_gl_t1:         resd 1
_gl_t2:         resd 1
_gl_len:        resd 1
_gl_scale:      resd 1
_gl_decay_dt:   resd 1
_gl_ptx:        resd 1
_gl_pty:        resd 1
_gl_exit_opened: resd 1
