; ================================================================
; src/simd_fx.asm — [成员A]
; SSE2 后处理（环境暗角衰减/声波青光混合）+ 标量对比版本
; （完整规格见 ARCHITECTURE.md §6 simd_fx.asm，阶段 4 实现）
; 阶段 1 stub：立即返回
; ================================================================
%define MOD_SIMDFX
%include "externs.inc"

section .text
_simd_post_process:
    ret
