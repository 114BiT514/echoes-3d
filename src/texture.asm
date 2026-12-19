; ================================================================
; src/texture.asm — [成员B]
; 程序化 64×64 ARGB 纹理与 32×32 精灵图生成（零外部图片依赖）
; （完整规格见 ARCHITECTURE.md §6 texture.asm，阶段 2 实现）
; 阶段 1 stub：立即返回
; ================================================================
%define MOD_TEXTURE
%include "externs.inc"

section .text
_texture_init:
    ret
