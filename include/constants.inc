; ================================================================
; include/constants.inc — 全局常量（ARCHITECTURE.md §4，唯一权威定义）
; 任何模块不得在本文件之外重复定义这些常量。
; ================================================================
%ifndef ECHOES_CONSTANTS_INC
%define ECHOES_CONSTANTS_INC

SCREEN_W        equ 320
SCREEN_H        equ 240
SCREEN_PIXELS   equ (SCREEN_W * SCREEN_H)     ; 76800

MAP_W           equ 16
MAP_H           equ 16
MAP_SIZE        equ (MAP_W * MAP_H)           ; 256

TEX_SIZE        equ 64
TEX_PIXELS      equ (TEX_SIZE * TEX_SIZE)     ; 4096
TEX_COUNT       equ 4                         ; 0:砖墙 1:金属墙 2:信标门 3:撤离门

MAX_ECHOS       equ 4
MAX_ENTITIES    equ 16
TOTAL_BEACONS   equ 3

; 游戏状态枚举 (GameState.mode)
MODE_TITLE      equ 0
MODE_PLAYING    equ 1
MODE_WIN        equ 2
MODE_LOSE       equ 3

; 地图格子枚举 (g_map[])
TILE_EMPTY      equ 0
TILE_WALL_BRICK equ 1
TILE_WALL_METAL equ 2
TILE_EXIT_LOCK  equ 3                         ; 集齐信标前为实墙
TILE_EXIT_OPEN  equ 4                         ; 集齐信标后可通过并通关

; 实体类型枚举 (Entity.type)
ENT_NONE        equ 0
ENT_ENEMY       equ 1
ENT_BEACON      equ 2

; 怪物 AI 状态 (Entity.state)
AI_PATROL       equ 0
AI_INVESTIGATE  equ 1
AI_CHASE        equ 2

; 输入位掩码 (g_input_mask)
INP_W           equ 0x0001
INP_S           equ 0x0002
INP_A           equ 0x0004
INP_D           equ 0x0008
INP_LEFT        equ 0x0010
INP_RIGHT       equ 0x0020
INP_ECHO        equ 0x0040                    ; Space: 主动拍手/发声探测
INP_SPRINT      equ 0x0080                    ; Shift: 冲刺（噪音更大）
INP_CONFIRM     equ 0x0100                    ; Enter: 开始/重开
INP_QUIT        equ 0x0200                    ; Esc: 退出

; 调试与报告对比快捷键 (g_debug_flags)
DBG_USE_SSE2    equ 0x0001                    ; F1: 切换 SSE2 / 标量后处理（用于 FPS 对比）
DBG_FULLBRIGHT  equ 0x0002                    ; F2: 全亮模式（用于调试 Raycasting 纹理）
DBG_SHOW_FPS    equ 0x0004                    ; F3: 左上角显示实时 FPS 与模式

%endif
