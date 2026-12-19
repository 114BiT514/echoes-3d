; ================================================================
; src/game_logic.asm — [成员C]
; 主状态机、WASD/鼠标移动与墙面滑动碰撞、声波队列、信标与撤离门逻辑
; （完整规格见 ARCHITECTURE.md §6 game_logic.asm，阶段 2 实现）
; 阶段 1 stub：立即返回（_g_state 保持 0 → MODE_TITLE，显示渐变背景）
; ================================================================
%define MOD_GAMELOGIC
%include "externs.inc"

section .text
_game_init:
    ret
_game_reset_level:
    ret
_game_update:
    ret
_game_emit_echo:                            ; cdecl：(float x, float y, float intensity)
    ret
