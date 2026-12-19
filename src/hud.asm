; ================================================================
; src/hud.asm — [成员C]
; 右上角小地图、声波雷达圈、5×7 位图字库、准星、标题/结束界面
; （完整规格见 ARCHITECTURE.md §6 hud.asm，阶段 4 实现）
; 阶段 1 stub：立即返回
; ================================================================
%define MOD_HUD
%include "externs.inc"

section .text
_hud_render:
    ret
_hud_render_overlay:
    ret
