; ================================================================
; include/externs.inc — 跨模块 global/extern 符号声明汇总
; （ARCHITECTURE.md §5 全局缓冲表 + §6 模块接口，唯一声明来源）
;
; 用法：每个 src/*.asm 在文件头部先定义本模块的拥有者宏，再包含本文件：
;     %define MOD_MAIN        ; 只有符号"拥有者"定义自己的 MOD_*
;     %include "externs.inc"
; 未定义任何 MOD_* 的文件会把全部跨模块符号视为 extern。
; 严禁在本文件之外另行声明跨模块 global/extern 符号。
;
; 调用约定提醒（§3）：
;   自研函数一律 cdecl（调用者清栈）；Win32 API 一律 stdcall；
;   Win32 COFF 外部可见符号均带前导下划线（_foo）。
; ================================================================
%ifndef ECHOES_EXTERNS_INC
%define ECHOES_EXTERNS_INC

%include "constants.inc"
%include "structs.inc"

; ---- 全局缓冲区（拥有者：main.asm，§5；SSE 访问者须 16 字节对齐）----
%ifdef MOD_MAIN
global _g_framebuffer,_g_zbuffer,_g_textures,_g_sprites,_g_map,_g_bfs_dist,_g_player,_g_echos,_g_entities,_g_state,_g_input_mask,_g_mouse_dx,_g_debug_flags
%else
extern _g_framebuffer,_g_zbuffer,_g_textures,_g_sprites,_g_map,_g_bfs_dist,_g_player,_g_echos,_g_entities,_g_state,_g_input_mask,_g_mouse_dx,_g_debug_flags
%endif

; ---- main.asm（_WndProc@16 为 main 内部符号，不进本汇总）----
%ifdef MOD_MAIN
global _WinMain@16
%endif

; ---- texture.asm（§6）----
%ifdef MOD_TEXTURE
global _texture_init
%else
extern _texture_init
%endif

; ---- audio.asm（§6）----
%ifdef MOD_AUDIO
global _audio_init,_audio_play
%else
extern _audio_init,_audio_play
%endif

; ---- game_logic.asm（§6）----
%ifdef MOD_GAMELOGIC
global _game_init,_game_reset_level,_game_update,_game_emit_echo
%else
extern _game_init,_game_reset_level,_game_update,_game_emit_echo
%endif

; ---- raycast.asm（§6）----
%ifdef MOD_RAYCAST
global _raycast_render
%else
extern _raycast_render
%endif

; ---- sprite.asm（§6）----
%ifdef MOD_SPRITE
global _sprite_render
%else
extern _sprite_render
%endif

; ---- ai.asm（§6）----
%ifdef MOD_AI
global _ai_on_sound,_ai_update
%else
extern _ai_on_sound,_ai_update
%endif

; ---- simd_fx.asm（§6）----
%ifdef MOD_SIMDFX
global _simd_post_process
%else
extern _simd_post_process
%endif

; ---- hud.asm（§6）----
%ifdef MOD_HUD
global _hud_render,_hud_render_overlay
%else
extern _hud_render,_hud_render_overlay
%endif

%endif
