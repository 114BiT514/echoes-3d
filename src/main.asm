; ================================================================
; src/main.asm — [成员A] Win32 平台层（ARCHITECTURE.md §6）
; 全屏无边框窗口、消息循环、QPC 计时、输入采样、letterbox 上屏
; 阶段 1（骨架闭环）：渐变像素缓冲 + 其余模块 stub（§8 节点 1）
; ================================================================
%define MOD_MAIN
%include "externs.inc"

; Win32 API 导入（stdcall；NASM 不自动生成导入，须显式 extern）
extern _GetModuleHandleA@4,_RegisterClassA@4,_CreateWindowExA@48,_GetDC@4,_ReleaseDC@8
extern _ShowWindow@8,_UpdateWindow@4,_LoadIconA@8,_LoadCursorA@8
extern _DefWindowProcA@16,_PostQuitMessage@4,_PeekMessageA@20,_TranslateMessage@4,_DispatchMessageA@4
extern _ValidateRect@8,_DestroyWindow@4,_GetAsyncKeyState@4
extern _GetSystemMetrics@4,_ClipCursor@4,_ShowCursor@4,_GetFocus@0,_SetCursorPos@8
extern _QueryPerformanceCounter@4,_QueryPerformanceFrequency@4,_StretchDIBits@52
extern _SetStretchBltMode@8,_PatBlt@24,_BitBlt@36
extern _CreateCompatibleDC@4,_CreateCompatibleBitmap@12,_SelectObject@8,_DeleteObject@4,_DeleteDC@4

; ---- 平台层局部常量（仅本模块使用，勿与 constants.inc 混淆）----
WS_POPUP_       equ 0x80000000        ; 无边框全屏窗口（鼠标覆盖整个屏幕）
CS_HVREDRAW_    equ 3                 ; CS_HREDRAW|CS_VREDRAW
SW_SHOW_        equ 5
SRCCOPY_        equ 0x00CC0020
BLACKNESS_      equ 0x00000042        ; PatBlt 填黑（letterbox 黑边）
COLORONCOLOR_   equ 3                 ; SetStretchBltMode：非整数倍缩放逐点采样
WM_DESTROY_     equ 0x0002
WM_KILLFOCUS_   equ 0x0008            ; 失焦 → 立即释放光标捕获
WM_PAINT_       equ 0x000F
WM_MOUSEMOVE_   equ 0x0200
WM_QUIT_        equ 0x0012
PM_REMOVE_      equ 1
SM_CXSCREEN_    equ 0
SM_CYSCREEN_    equ 1
IDI_APP_        equ 32512             ; IDI_APPLICATION / IDC_ARROW（MAKEINTRESOURCE 值相同）
VK_W_           equ 0x57
VK_S_           equ 0x53
VK_A_           equ 0x41
VK_D_           equ 0x44
VK_LEFT_        equ 0x25
VK_RIGHT_       equ 0x27
VK_SPACE_       equ 0x20
VK_SHIFT_       equ 0x10
VK_RETURN_      equ 0x0D
VK_ESCAPE_      equ 0x1B
VK_F1_          equ 0x70
VK_F2_          equ 0x71
VK_F3_          equ 0x72

section .text

; ----------------------------------------------------------------
; _WndProc@16(hWnd, Msg, wParam, lParam) — stdcall（Windows 回调）
; WM_PAINT 仅验证区域：每帧由主循环主动 StretchDIBits 重绘
; ----------------------------------------------------------------
_WndProc@16:
    push ebp
    mov ebp, esp
    mov eax, [ebp+12]                 ; Msg
    cmp eax, WM_DESTROY_
    je  .destroy
    cmp eax, WM_KILLFOCUS_
    je  .killfocus
    cmp eax, WM_PAINT_
    je  .paint
    cmp eax, WM_MOUSEMOVE_
    je  .mousemove
    push dword [ebp+20]               ; lParam
    push dword [ebp+16]               ; wParam
    push dword [ebp+12]               ; Msg
    push dword [ebp+8]                ; hWnd
    call _DefWindowProcA@16
    leave
    ret 16
.destroy:
    push 0
    call _PostQuitMessage@4
    xor eax, eax
    leave
    ret 16
.paint:
    push 0                            ; lpRect = NULL（整个客户区）
    push dword [ebp+8]
    call _ValidateRect@8
    xor eax, eax
    leave
    ret 16
.killfocus:
    ; 失焦立即释放光标捕获并恢复光标（防止切窗口后鼠标被锁在本窗口内）
    push 0
    call _ClipCursor@4
    mov dword [_capture_on], 0
    mov eax, [_cursor_hidden]
    test eax, eax
    jz  .kf_done
    push 1
    call _ShowCursor@4                ; ShowCursor(TRUE)：恢复系统光标
    mov dword [_cursor_hidden], 0
.kf_done:
    xor eax, eax
    leave
    ret 16
.mousemove:
    movsx eax, word [ebp+20]          ; x = (short)LOWORD(lParam)
    mov ecx, [_mouse_last_x]
    cmp ecx, 0x7FFFFFFF               ; 首次移动哨兵（无上一帧坐标）
    je  .first
    mov edx, eax
    sub edx, ecx                      ; dx = x - last_x
    add [_mouse_accum_dx], edx        ; 累加本帧内全部移动消息
.first:
    mov [_mouse_last_x], eax
    xor eax, eax
    leave
    ret 16

; ----------------------------------------------------------------
; _toggle_debug(vk, bit, prev_ptr) — cdecl 内部辅助
; 在按键"按下沿"翻转 _g_debug_flags 的指定位（§6：F1/F2/F3 边沿）
; ----------------------------------------------------------------
_toggle_debug:
    push ebp
    mov ebp, esp
    push ebx
    push dword [ebp+8]                ; vk
    call _GetAsyncKeyState@4
    and eax, 0x8000
    xor ecx, ecx
    test eax, eax
    setnz cl
    movzx ecx, cl                     ; ecx = 本帧是否按下
    mov ebx, [ebp+16]                 ; prev 状态指针
    mov edx, [ebx]                    ; edx = 上一帧状态
    mov [ebx], ecx
    test ecx, ecx
    jz  .done                         ; 本帧未按下
    test edx, edx
    jnz .done                         ; 上一帧已按下 → 非边沿
    mov eax, [ebp+12]                 ; bit
    xor [_g_debug_flags], eax
.done:
    pop ebx
    leave
    ret

; ----------------------------------------------------------------
; _set_capture(on) — cdecl 内部辅助
; on=1：ClipCursor 锁定光标于全屏矩形并隐藏光标（游戏进行中）
; on=0：释放捕获并恢复光标（标题/结算界面或失焦）
; 仅在状态翻转时调用 Win32 API，避免每帧系统调用
; ----------------------------------------------------------------
_set_capture:
    push ebp
    mov ebp, esp
    mov eax, [ebp+8]
    cmp eax, [_capture_on]
    je  .sc_done                      ; 状态未变 → 不动
    mov [_capture_on], eax
    test eax, eax
    jz  .sc_release
    push _clip_rect
    call _ClipCursor@4
    push 0                            ; ShowCursor(FALSE)：隐藏光标
    call _ShowCursor@4
    mov dword [_cursor_hidden], 1
    jmp .sc_done
.sc_release:
    push 0
    call _ClipCursor@4
    mov eax, [_cursor_hidden]
    test eax, eax
    jz  .sc_done
    push 1                            ; ShowCursor(TRUE)：恢复光标
    call _ShowCursor@4
    mov dword [_cursor_hidden], 0
.sc_done:
    leave
    ret

; ----------------------------------------------------------------
; _fill_gradient — 阶段 1 测试图（§8 节点 1）
; R 沿 X 线性增强、G 沿 Y 线性增强、B 固定，0x00RRGGBB（§1 像素格式）
; 仅启动时填充一次；阶段 2 起 raycast 每帧整幅覆盖帧缓冲
; ----------------------------------------------------------------
_fill_gradient:
    push ebx
    push esi
    push edi
    cld
    mov edi, _g_framebuffer
    xor esi, esi                      ; g 累加器：每行 +273（239*273>>8 = 254）
    mov ecx, SCREEN_H
.yloop:
    push ecx
    mov ecx, SCREEN_W
    mov eax, esi
    shr eax, 8                        ; g = (y*273)>>8
    shl eax, 8
    mov edx, eax                      ; edx = g<<8（本行常量）
    xor ebx, ebx                      ; r 累加器：每列 +205（319*205>>8 = 255）
.xloop:
    mov eax, ebx
    shr eax, 8                        ; r = (x*205)>>8
    shl eax, 16
    or  eax, edx
    or  eax, 0x40                     ; B 固定 0x40
    stosd
    add ebx, 205
    loop .xloop
    add esi, 273
    pop ecx
    loop .yloop
    pop edi
    pop esi
    pop ebx
    ret

; ----------------------------------------------------------------
; _WinMain@16(hInst, hPrev, lpCmdLine, nShow) — stdcall（CRT 调用）
; 初始化顺序：texture_init -> audio_init -> game_init（§6）
; 每帧循环：消息泵 -> 输入采样 -> dt(QPC 钳位 0.001~0.05) -> game_update
;           -> 渲染分发 -> StretchDIBits 上屏（§6）
; ----------------------------------------------------------------
_WinMain@16:
    push ebx                          ; CRT ABI：WinMain 必须保存 EBX/ESI/EDI/EBP
    push esi
    push edi
    push ebp
    mov ebp, esp

    ; hInstance = GetModuleHandleA(NULL)
    push 0
    call _GetModuleHandleA@4
    mov [hInst], eax

    ; 填充 WNDCLASSA（40 字节）
    mov dword [wc+0], CS_HVREDRAW_
    mov dword [wc+4], _WndProc@16
    mov dword [wc+8], 0               ; cbClsExtra
    mov dword [wc+12], 0              ; cbWndExtra
    mov eax, [hInst]
    mov [wc+16], eax
    push IDI_APP_                     ; IDI_APPLICATION
    push 0
    call _LoadIconA@8
    mov [wc+20], eax
    push IDI_APP_                     ; IDC_ARROW（同值 32512）
    push 0
    call _LoadCursorA@8
    mov [wc+24], eax
    mov dword [wc+28], 0              ; hbrBackground = NULL（每帧整幅重绘）
    mov dword [wc+32], 0              ; lpszMenuName
    mov dword [wc+36], _cls_name      ; lpszClassName
    push wc
    call _RegisterClassA@4
    test eax, eax
    jz  .fail

    ; 全屏尺寸 = 桌面分辨率（WS_POPUP 客户区即窗口尺寸）
    push SM_CXSCREEN_
    call _GetSystemMetrics@4
    mov [scr_w], eax
    push SM_CYSCREEN_
    call _GetSystemMetrics@4
    mov [scr_h], eax

    ; letterbox 目标矩形：320×240 按 4:3 等比缩放，屏幕内居中
    mov eax, [scr_w]
    lea edx, [eax + eax*2]            ; scr_w*3
    mov ecx, [scr_h]
    shl ecx, 2                        ; scr_h*4
    cmp edx, ecx                      ; scr_w*3 < scr_h*4 ⇔ 屏幕比 4:3 更窄
    jl  .lb_narrow
    mov eax, [scr_h]
    shl eax, 2
    xor edx, edx
    mov ecx, 3
    div ecx                           ; dst_w = scr_h*4/3
    mov [dst_w], eax
    mov eax, [scr_h]
    mov [dst_h], eax
    jmp .lb_center
.lb_narrow:
    mov eax, [scr_w]
    mov [dst_w], eax
    lea eax, [eax + eax*2]            ; scr_w*3
    shr eax, 2                        ; dst_h = scr_w*3/4
    mov [dst_h], eax
.lb_center:
    mov eax, [scr_w]
    sub eax, [dst_w]
    shr eax, 1
    mov [dst_x], eax
    mov eax, [scr_h]
    sub eax, [dst_h]
    shr eax, 1
    mov [dst_y], eax
    ; 光标捕获矩形 RECT{0,0,scr_w,scr_h}（left/top 由 .bss 零初始化）
    mov eax, [scr_w]
    mov [_clip_rect+8], eax           ; right
    mov eax, [scr_h]
    mov [_clip_rect+12], eax          ; bottom

    ; CreateWindowExA（12 参数，从右向左压栈）
    push 0                            ; lpParam
    push dword [hInst]                ; hInstance
    push 0                            ; hMenu
    push 0                            ; hWndParent
    push dword [scr_h]                ; nHeight
    push dword [scr_w]                ; nWidth
    push 0                            ; Y（左上角贴屏）
    push 0                            ; X
    push WS_POPUP_                    ; dwStyle：无边框全屏
    push _win_title                   ; lpWindowName
    push _cls_name                    ; lpClassName
    push 0                            ; dwExStyle
    call _CreateWindowExA@48
    test eax, eax
    jz  .fail
    mov [hwnd], eax

    push dword [hwnd]
    call _GetDC@4                     ; 常驻屏幕 DC，每帧 BitBlt 上屏用
    mov [hdc], eax
    ; 内存 DC 双缓冲：PatBlt/StretchDIBits 先画进内存位图，再一次 BitBlt
    ; 原子上屏——屏幕上不会出现"全黑中间帧"，消除闪屏
    push dword [hdc]
    call _CreateCompatibleDC@4
    test eax, eax
    jz  .fail
    mov [_mem_dc], eax
    push dword [scr_h]
    push dword [scr_w]
    push dword [hdc]
    call _CreateCompatibleBitmap@12   ; 必须用屏幕 DC 创建（色深才匹配）
    mov [_mem_bm], eax
    push eax
    push dword [_mem_dc]
    call _SelectObject@8
    mov [_old_bm], eax                ; 记住默认位图，退出前还原
    push COLORONCOLOR_                ; 非整数倍缩放时逐点采样
    push dword [_mem_dc]
    call _SetStretchBltMode@8

    push SW_SHOW_
    push dword [hwnd]
    call _ShowWindow@8
    push dword [hwnd]
    call _UpdateWindow@4

    ; 调试开关初始值（§5：SSE2 开 + FPS 显示开）
    mov dword [_g_debug_flags], DBG_USE_SSE2 | DBG_SHOW_FPS

    ; QPC 频率
    push _qpc_freq
    call _QueryPerformanceFrequency@4
    mov eax, [_qpc_freq]              ; 频率低 32 位（实测 ≤10MHz，int32 足够）
    mov [_qpc_freq32], eax

    ; FPU 控制字：舍入模式改为截断（RC=11b）—— 各模块 FISTP 从此语义为"取地板"，
    ; DDA 格子坐标、碰撞格坐标、纹理坐标均依赖此约定（平台层统一设置，§3 规则 5）
    fnstcw [fpu_cw]
    mov eax, [fpu_cw]
    or  eax, 0x0C00
    mov [fpu_cw2], eax
    fldcw [fpu_cw2]

    ; 初始化链（§6 顺序）
    call _texture_init
    call _audio_init
    call _game_init

    ; 阶段 1：静态渐变测试图（阶段 2 起被 raycast 每帧覆盖）
    call _fill_gradient

    ; QPC 基准
    push _qpc_last
    call _QueryPerformanceCounter@4

.mainloop:
.msgpump:
    push PM_REMOVE_
    push 0                            ; wMsgFilterMax
    push 0                            ; wMsgFilterMin
    push 0                            ; hWnd
    push _msg                         ; lpMsg
    call _PeekMessageA@20
    test eax, eax
    jz  .msgs_done
    cmp dword [_msg+4], WM_QUIT_
    je  .quit
    push _msg
    call _TranslateMessage@4
    push _msg
    call _DispatchMessageA@4
    jmp .msgpump
.msgs_done:

    ; Esc 按下沿 → 关闭窗口（§4 INP_QUIT；game_logic 不消费该键）
    push VK_ESCAPE_
    call _GetAsyncKeyState@4
    and eax, 0x8000
    xor ecx, ecx
    test eax, eax
    setnz cl
    movzx ecx, cl
    mov edx, [_esc_prev]
    mov [_esc_prev], ecx
    test ecx, ecx
    jz  .no_esc
    test edx, edx
    jnz .no_esc
    push dword [hwnd]
    call _DestroyWindow@4             ; → WM_DESTROY → PostQuitMessage
.no_esc:

    ; F1/F2/F3 边沿翻转调试开关（§6）
    push _f1_prev
    push DBG_USE_SSE2
    push VK_F1_
    call _toggle_debug
    add esp, 12                       ; cdecl：调用者清栈
    push _f2_prev
    push DBG_FULLBRIGHT
    push VK_F2_
    call _toggle_debug
    add esp, 12
    push _f3_prev
    push DBG_SHOW_FPS
    push VK_F3_
    call _toggle_debug
    add esp, 12

    ; 采样 _g_input_mask（§4 键位表；edi/esi/ebx 为被调用者保存，跨 API 调用安全）
    xor ebx, ebx                      ; 掩码累加器
    mov esi, _keytab
    mov edi, 9                        ; 键数
.keyloop:
    movzx eax, word [esi]             ; VK
    push eax
    call _GetAsyncKeyState@4
    and eax, 0x8000
    jz  .keynext
    movzx edx, word [esi+2]           ; INP_*
    or  ebx, edx
.keynext:
    add esi, 4
    dec edi
    jnz .keyloop
    mov [_g_input_mask], ebx

    ; 本帧鼠标水平增量 → _g_mouse_dx，并清零累加器（§5）
    mov eax, [_mouse_accum_dx]
    mov [_g_mouse_dx], eax
    mov dword [_mouse_accum_dx], 0

    ; 光标归中（支持 360° 连续旋转）：捕获状态下每帧拉回屏幕中心。
    ; 不归中时光标撞屏幕边缘后 WM_MOUSEMOVE 停止，视角最多转半屏即卡死。
    ; dx 按位置差累计：last_x 同步为中心后，SetCursorPos 的合成
    ; WM_MOUSEMOVE 贡献增量为 0，用户位移照常累计，不会重复计数。
    cmp dword [_capture_on], 0
    je  .no_recenter
    mov eax, [scr_w]
    shr eax, 1
    mov [_mouse_last_x], eax          ; last_x ← 中心（窗口全屏，客户区=屏幕坐标）
    mov ecx, [scr_h]
    shr ecx, 1
    push ecx                          ; Y = scr_h/2
    push eax                          ; X = scr_w/2
    call _SetCursorPos@8
.no_recenter:

    ; dt = (now - last) / freq，钳位 [0.001, 0.05]（§1）
    push _qpc_now
    call _QueryPerformanceCounter@4
    mov eax, [_qpc_now]
    mov edx, [_qpc_now+4]
    sub eax, [_qpc_last]
    sbb edx, [_qpc_last+4]            ; 64 位差值
    mov [_qpc_dt64], eax
    mov [_qpc_dt64+4], edx
    mov eax, [_qpc_now]
    mov [_qpc_last], eax
    mov eax, [_qpc_now+4]
    mov [_qpc_last+4], eax
    fild qword [_qpc_dt64]
    fidiv dword [_qpc_freq32]         ; dt（秒）；NASM 不支持 FIDIV m64，用 32 位整数频率
    fstp dword [_g_state+GS_dt]
    ; 上限钳位：dt > 0.05 → dt = 0.05
    fld dword [_g_state+GS_dt]
    fld dword [_dt_max]
    fcomip st1                        ; CF=1 ⇔ max < dt
    jnc .dt_hi_ok
    fstp st0
    fld dword [_dt_max]
.dt_hi_ok:
    ; 下限钳位：dt < 0.001 → dt = 0.001
    fld dword [_dt_min]
    fcomip st1                        ; CF=1 ⇔ min < dt（正常）
    jc  .dt_lo_ok
    fstp st0
    fld dword [_dt_min]
.dt_lo_ok:
    fstp dword [_g_state+GS_dt]

    ; FPS 统计（§5：GS_fps = 最近 1 秒平均帧数）
    inc dword [_fps_frames]
    fld dword [_fps_acc]
    fadd dword [_g_state+GS_dt]
    fstp dword [_fps_acc]
    fld dword [_fps_acc]
    fld1
    fcomip st1                         ; CF=1 ⇔ 1 < acc
    fstp st0                           ; 弹掉残留的 acc
    jc  .fps_tick                      ; acc ≥ 1s → 结算
    jmp .fps_done
.fps_tick:
    mov eax, [_fps_frames]
    mov [_g_state+GS_fps], eax
    mov dword [_fps_acc], 0
    mov dword [_fps_frames], 0
.fps_done:

    ; 游戏状态机（§6）
    call _game_update

    ; 全屏光标捕获：PLAYING 且有键盘焦点 → 捕获+隐藏；否则释放（§6 输入）
    call _GetFocus@0
    xor ecx, ecx
    cmp eax, [hwnd]
    jne .cap_judge
    mov ecx, 1                        ; focused
.cap_judge:
    cmp dword [_g_state+GS_mode], MODE_PLAYING
    jne .cap_off
    test ecx, ecx
    jz  .cap_off
    push 1
    call _set_capture
    add esp, 4                        ; cdecl：调用者清栈
    jmp .cap_done
.cap_off:
    push 0
    call _set_capture
    add esp, 4
.cap_done:

    ; 渲染分发（§6：PLAYING → raycast/sprite/simd/hud，否则 overlay）
    cmp dword [_g_state+GS_mode], MODE_PLAYING
    jne .overlay
    call _raycast_render
    call _sprite_render
    call _simd_post_process
    call _hud_render
    jmp .present
.overlay:
    call _hud_render_overlay
.present:
    ; PatBlt + StretchDIBits 全部画进内存 DC（双缓冲），最后一次 BitBlt 上屏；
    ; letterbox 黑边 + 320×240 帧缓冲居中（top-down DIB，§1）
    push BLACKNESS_
    push dword [scr_h]
    push dword [scr_w]
    push 0                            ; y
    push 0                            ; x
    push dword [_mem_dc]
    call _PatBlt@24
    push SRCCOPY_                     ; dwRop
    push 0                            ; iUsage = DIB_RGB_COLORS
    push _bmi                         ; lpBitsInfo
    push _g_framebuffer               ; lpBits
    push SCREEN_H                     ; SrcHeight
    push SCREEN_W                     ; SrcWidth
    push 0                            ; ySrc
    push 0                            ; xSrc
    push dword [dst_h]                ; DestHeight
    push dword [dst_w]                ; DestWidth
    push dword [dst_y]                ; yDest
    push dword [dst_x]                ; xDest
    push dword [_mem_dc]              ; hdcDest
    call _StretchDIBits@52
    ; 一次性上屏：BitBlt(hdc, 0,0, scr_w,scr_h, memDC, 0,0, SRCCOPY)
    push SRCCOPY_                     ; dwRop
    push 0                            ; ySrc
    push 0                            ; xSrc
    push dword [_mem_dc]              ; hdcSrc
    push dword [scr_h]                ; 高
    push dword [scr_w]                ; 宽
    push 0                            ; yDest
    push 0                            ; xDest
    push dword [hdc]                  ; hdcDest
    call _BitBlt@36

    jmp .mainloop

.quit:
    push 0
    call _ClipCursor@4                ; 保险：退出前释放捕获
    push 1
    call _ShowCursor@4                ; 恢复光标（若被隐藏）
    push dword [_old_bm]
    push dword [_mem_dc]
    call _SelectObject@8              ; 脱离自建位图后才能删除
    push dword [_mem_bm]
    call _DeleteObject@4
    push dword [_mem_dc]
    call _DeleteDC@4
    push dword [hdc]
    push dword [hwnd]
    call _ReleaseDC@8
    mov eax, dword [_msg+8]           ; WM_QUIT 的 wParam 作为退出码
    mov esp, ebp
    pop ebp
    pop edi
    pop esi
    pop ebx
    ret 16
.fail:
    xor eax, eax                      ; 返回 FALSE
    mov esp, ebp
    pop ebp
    pop edi
    pop esi
    pop ebx
    ret 16

section .data
_bmi:                                     ; BITMAPINFOHEADER（40 字节）
    dd 40                                 ; biSize
    dd SCREEN_W                           ; biWidth
    dd -(SCREEN_H)                        ; biHeight 负值 = top-down（§1）
    dw 1                                  ; biPlanes
    dw 32                                 ; biBitCount
    dd 0                                  ; biCompression = BI_RGB
    dd 0                                  ; biSizeImage
    dd 0                                  ; biXPelsPerMeter
    dd 0                                  ; biYPelsPerMeter
    dd 0                                  ; biClrUsed
    dd 0                                  ; biClrImportant
_cls_name db "EchoesWndClass", 0
_win_title db "Echoes in the Dark (Echoes3D)", 0
_keytab:                                  ; (VK, INP_*) 对，9 组（§4）
    dw VK_W_,    INP_W
    dw VK_S_,    INP_S
    dw VK_A_,    INP_A
    dw VK_D_,    INP_D
    dw VK_LEFT_,  INP_LEFT
    dw VK_RIGHT_, INP_RIGHT
    dw VK_SPACE_, INP_ECHO
    dw VK_SHIFT_, INP_SPRINT
    dw VK_RETURN_,INP_CONFIRM
_dt_min dd 0.001                          ; dt 钳位下限（§1）
_dt_max dd 0.05                           ; dt 钳位上限（§1）
_mouse_last_x dd 0x7FFFFFFF               ; 首次 WM_MOUSEMOVE 哨兵

section .bss align=16
alignb 16
_g_framebuffer: resd SCREEN_PIXELS        ; 307200 B，16 对齐（§3 规则 4）
_g_zbuffer:     resd SCREEN_W             ; 1280 B
_g_textures:    resd TEX_COUNT*TEX_PIXELS ; 65536 B
_g_sprites:     resd 2*32*32              ; 8192 B
alignb 16
_g_echos:       resb MAX_ECHOS*SIZEOF_Echo; 64 B（§5 要求 16 对齐）
alignb 4
_g_map:         resb MAP_SIZE             ; 256 B
_g_bfs_dist:    resb MAP_SIZE             ; 256 B
_g_player:      resb SIZEOF_Player        ; 36 B
_g_entities:    resb MAX_ENTITIES*SIZEOF_Entity  ; 384 B
_g_state:       resb SIZEOF_GameState     ; 32 B
_g_input_mask:  resd 1
_g_mouse_dx:    resd 1
_g_debug_flags: resd 1                    ; 值在 WinMain 初始化（§5）
wc:             resb 40                   ; WNDCLASSA
hwnd:           resd 1
hdc:            resd 1
_mem_dc:        resd 1                    ; 内存 DC（双缓冲后台画布）
_mem_bm:        resd 1                    ; 内存位图
_old_bm:        resd 1                    ; DC 原默认位图（退出还原用）
hInst:          resd 1
scr_w:          resd 1                    ; 屏幕分辨率（全屏窗口尺寸）
scr_h:          resd 1
dst_x:          resd 1                    ; letterbox 目标矩形（4:3 居中）
dst_y:          resd 1
dst_w:          resd 1
dst_h:          resd 1
_clip_rect:     resd 4                    ; RECT{0,0,scr_w,scr_h}（ClipCursor 用）
_capture_on:    resd 1                    ; 捕获状态跟踪（0/1）
_cursor_hidden: resd 1                    ; 光标是否已隐藏（0/1）
_mouse_accum_dx: resd 1                   ; 帧内 WM_MOUSEMOVE 增量累加器
_esc_prev:      resd 1
_f1_prev:       resd 1
_f2_prev:       resd 1
_f3_prev:       resd 1
_qpc_freq:      resq 1
_qpc_freq32:    resd 1                   ; 频率低 32 位（FIDIV m32 用）
fpu_cw:         resd 1                   ; FPU 控制字暂存（截断模式）
fpu_cw2:        resd 1
_qpc_last:      resq 1
_qpc_now:       resq 1
_qpc_dt64:      resq 1
_fps_frames:    resd 1                    ; FPS 统计（GS_fps，§5）
_fps_acc:       resd 1
_msg:           resb 28                   ; MSG（x86 尺寸）
