; ================================================================
; include/structs.inc — 共享数据结构与精确字节偏移（ARCHITECTURE.md §5）
; 所有模块通过精确偏移访问以下结构体，严禁私自调整字段顺序。
; ================================================================
%ifndef ECHOES_STRUCTS_INC
%define ECHOES_STRUCTS_INC

; --- Player 结构体 (36 字节) ---
Player_x            equ 0    ; float: 世界坐标 X [0, 16)
Player_y            equ 4    ; float: 世界坐标 Y [0, 16)
Player_dir_x        equ 8    ; float: 单位朝向向量 X
Player_dir_y        equ 12   ; float: 单位朝向向量 Y
Player_plane_x      equ 16   ; float: 相机平面 X（FOV≈66°，长度 0.66）
Player_plane_y      equ 20   ; float: 相机平面 Y
Player_hp           equ 24   ; int32: 生命值（初始 3）
Player_beacons      equ 28   ; int32: 已收集信标数（0..3）
Player_echo_cd      equ 32   ; float: 主动声波冷却时间（秒）
SIZEOF_Player       equ 36

; --- EchoWave 结构体 (16 字节，最多 MAX_ECHOS=4 个) ---
Echo_x              equ 0    ; float: 声源世界 X
Echo_y              equ 4    ; float: 声源世界 Y
Echo_radius         equ 8    ; float: 当前扩散半径（每秒扩张 6.0 格）
Echo_intensity      equ 12   ; float: 当前强度 [0.0, 1.0]，归零时失效
SIZEOF_Echo         equ 16

; --- Entity 结构体 (24 字节，最多 MAX_ENTITIES=16 个) ---
Ent_x               equ 0    ; float: 世界 X
Ent_y               equ 4    ; float: 世界 Y
Ent_type            equ 8    ; int32: ENT_NONE / ENT_ENEMY / ENT_BEACON
Ent_state           equ 12   ; int32: AI_PATROL / AI_INVESTIGATE / AI_CHASE
Ent_speed           equ 16   ; float: 移动速度
Ent_timer           equ 20   ; float: 动画计时或巡逻计时
SIZEOF_Entity       equ 24

; --- GameState 结构体 (32 字节) ---
GS_mode             equ 0    ; int32: MODE_TITLE / PLAYING / WIN / LOSE
GS_level            equ 4    ; int32: 当前关卡索引（0 起）
GS_time             equ 8    ; float: 累计运行时间（秒）
GS_dt               equ 12   ; float: 当前帧间隔（秒，已钳位）
GS_fps              equ 16   ; int32: 最近 1 秒平均 FPS
GS_target_x         equ 20   ; int32: 怪物最近听到的声源格子 X
GS_target_y         equ 24   ; int32: 怪物最近听到的声源格子 Y
GS_invuln_timer     equ 28   ; float: 玩家受伤无敌闪烁计时
SIZEOF_GameState    equ 32

%endif
