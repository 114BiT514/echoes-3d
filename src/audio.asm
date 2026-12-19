; ================================================================
; src/audio.asm — [成员A]
; 程序化 PCM 音效生成（脚步、回声、信标、心跳）与 PlaySoundA 播放
; （完整规格见 ARCHITECTURE.md §6 audio.asm，阶段 3 实现）
; 阶段 1 stub：立即返回
; ================================================================
%define MOD_AUDIO
%include "externs.inc"

section .text
_audio_init:
    ret
_audio_play:                                ; cdecl：int32 sound_id 由调用者清栈
    ret
