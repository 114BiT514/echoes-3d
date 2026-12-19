; ================================================================
; src/ai.asm — [成员C]
; 16×16 网格 BFS 最短路径寻路、怪物听觉巡逻/追击状态机
; （完整规格见 ARCHITECTURE.md §6 ai.asm，阶段 3 实现）
; 阶段 1 stub：立即返回
; ================================================================
%define MOD_AI
%include "externs.inc"

section .text
_ai_on_sound:                               ; cdecl：(int32 tile_x, int32 tile_y)
    ret
_ai_update:
    ret
