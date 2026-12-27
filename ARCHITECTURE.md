# 《回声地牢 3D》（Echoes in the Dark）— Windows IA32 架构规范与模块接口定义

本文件为 **AI Coding Agent** 与 **3 人开发小组** 共享的唯一权威工程规范。编写或修改任何 `.asm` / `.inc` / `build.bat` 文件前，必须严格遵守本文件中的 ABI 约定、内存布局和函数签名。

## 1. 项目概览与硬约束

* **目标平台**：Windows x86（32 位 IA32，平坦内存模型）
* **汇编器与格式**：`NASM`（`-f win32`，COFF 目标文件格式）
* **链接器与系统库**：MinGW-w64 `i686-w64-mingw32-gcc -m32`（推荐）或 MSVC `link.exe`；仅依赖 Windows 系统库：`kernel32`、`user32`、`gdi32`、`winmm`
* **禁止事项**：
  * 禁止引入 DirectX / OpenGL / SDL2 等第三方图形库（全部渲染由纯汇编软光栅写入内存帧缓冲完成）
  * 禁止在核心算法模块中调用 C 运行时数学库（`sin`/`cos`/`sqrt` 等一律使用 `x87 FPU` 指令）
  * 禁止写跨平台条件编译或 64 位指令（`RAX`/`R8` 等）
* **分辨率与像素格式**：
  * 逻辑帧缓冲：`320 × 240`，每像素 `DWORD`（`0x00RRGGBB`，B 在低字节，符合 Win32 `BI_RGB` 32bpp）
  * 窗口显示：无边框全屏（`WS_POPUP`，尺寸 = 桌面分辨率）；320×240 帧缓冲按 4:3 等比 letterbox 居中，经 `StretchDIBits` 缩放显示（top-down DIB 即 `biHeight = -240`）
  * 目标帧率：`60 FPS`（使用 `QueryPerformanceCounter` 计算 `dt`，并将 `dt` 钳位在 `0.001 ~ 0.05` 秒之间）

## 2. 目录结构与三人分工

```text
echoes-3d/
├── build.bat                 # 一键编译脚本
├── ARCHITECTURE.md           # 本规范文档
├── include/
│   ├── constants.inc         # 全局常量、地图格子枚举、键位掩码、颜色常量
│   ├── structs.inc           # 共享数据结构与精确字节偏移定义
│   └── externs.inc           # 跨模块 global/extern 符号声明汇总
└── src/
    ├── main.asm              # [成员A] Win32 窗口、消息循环、QPC 计时、输入采样、StretchDIBits 上屏
    ├── simd_fx.asm           # [成员A] SSE2 后处理（环境暗角衰减/声波青光混合）+ 标量对比版本
    ├── audio.asm             # [成员A] 程序化 PCM 音效生成（脚步、回声、信标、心跳）与 PlaySoundA 播放
    ├── raycast.asm           # [成员B] DDA 光线投射、纹理墙条绘制、距离雾化、Z-Buffer 写入、声波动态着色
    ├── texture.asm           # [成员B] 程序化 64×64 ARGB 纹理与 32×32 精灵图生成（零外部图片依赖）
    ├── sprite.asm            # [成员B] 公告板（Billboard）实体绘制与 Z-Buffer 深度遮挡裁剪
    ├── game_logic.asm        # [成员C] 主状态机、WASD/鼠标移动与墙面滑动碰撞、声波队列、信标与撤离门逻辑
    ├── ai.asm                # [成员C] 16×16 网格 BFS 最短路径寻路、怪物听觉巡逻/追击状态机
    └── hud.asm               # [成员C] 右上角小地图、声波雷达圈、5×7 位图字库、准星、标题/结束界面
└── tools/                    # 不参与游戏构建的验证/基准工具
    ├── bench/fx_bench.asm    # simd_fx 微基准：链接同一份 build\simd_fx.obj，含逐字节等价自检（构建命令见文件头）
    └── debug/                # Python 进程内诊断/回归脚本（附加运行中的游戏读写内存；符号地址用 nm 实时解析）
```

## 3. IA32 ABI 与汇编编码规范（Agent 必读）

1. **内部调用约定（统一 `cdecl`）**：
   * 本项目所有跨 `.asm` 模块的自研函数均使用 **`cdecl`**：参数从右向左压栈，由\*\*调用者（caller）\*\*清理栈（`add esp, 4*N`）。
   * Win32 COFF 符号命名：所有外部可见的函数与全局变量均带前导下划线（例如 `_raycast_render`、`_framebuffer`）。
2. **Win32 API 调用约定（`stdcall`）**：
   * 调用 Windows API（如 `_StretchDIBits@52`、`_GetAsyncKeyState@4`）时，参数从右向左压栈，由\*\*被调用者（callee）\*\*清理栈。
3. **寄存器保护规则**：
   * 被调用者必须保存与恢复：`EBX`、`ESI`、`EDI`、`EBP`。
   * 调用者视为易失（可随意破坏）：`EAX`、`ECX`、`EDX`、`XMM0~XMM7`。
   * **x87 FPU 平衡规则**：除返回值通过 `ST0` 返回外，函数返回前必须保证 FPU 寄存器栈已弹出恢复，严禁泄漏导致栈溢出（NaN）。
4. **SSE2 内存对齐规则**：
   * 所有被 SSE2 访问的全局数组（`_framebuffer`、`_textures`）必须使用 `align 16`。
   * 对栈上局部变量或不确定对齐的指针，优先使用 `movdqu` / `movups`，避免 `movdqa` / `movaps` 引发 `#GP` 异常崩溃。
5. **浮点数传递与存储**：
   * 结构体与全局变量中的浮点字段统一使用 IEEE 754 单精度 `float`（`dd`，4 字节）。
   * `cdecl` 返回浮点数使用 `ST0`；尽量避免通过栈传大量 `float` 参数，高频内部函数直接读写共享全局结构体。

## 4. 共享常量（`include/constants.inc`）

```nasm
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
```

## 5. 共享内存布局与偏移（`include/structs.inc`）

所有模块通过精确偏移访问以下结构体，**严禁私自调整字段顺序**。

```nasm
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
```

### 全局缓冲区（在 `src/main.asm` 的 `.bss` 段定义并导出 `global`）

| 符号名 | 类型与大小 | 对齐 | 归属写入模块 | 说明 |
| :--- | :--- | :--- | :--- | :--- |
| `_g_framebuffer` | `DWORD[320*240]` (307200 B) | 16 B | `raycast`, `sprite`, `simd_fx`, `hud` | 主画面 ARGB 像素缓冲 |
| `_g_zbuffer` | `float[320]` (1280 B) | 16 B | `raycast` 写，`sprite` 读 | 每列垂直墙壁的修正距离 |
| `_g_textures` | `DWORD[4*64*64]` (65536 B) | 16 B | `texture` 写，`raycast` 读 | 4 张 64×64 墙面纹理 |
| `_g_sprites` | `DWORD[2*32*32]` (8192 B) | 16 B | `texture` 写，`sprite` 读 | 0: 巡逻怪, 1: 信号信标（`0x00FF00FF` 为透明色） |
| `_g_map` | `BYTE[256]` | 4 B | `game_logic` | 16×16 关卡网格（行主序 `y*16 + x`） |
| `_g_bfs_dist` | `BYTE[256]` | 4 B | `ai` | BFS 最短步数场（255 表示不可达） |
| `_g_player` | `Player` (36 B) | 4 B | `game_logic` | 玩家状态 |
| `_g_echos` | `EchoWave[4]` (64 B) | 16 B | `game_logic` | 活跃声波队列 |
| `_g_entities` | `Entity[16]` (384 B) | 4 B | `game_logic`, `ai` | 怪物与信标池 |
| `_g_state` | `GameState` (32 B) | 4 B | `main`, `game_logic` | 全局状态 |
| `_g_input_mask` | `DWORD` | 4 B | `main` | 当前帧按键位掩码 |
| `_g_mouse_dx` | `int32` | 4 B | `main` 写并清零 | 本帧鼠标水平增量 |
| `_g_debug_flags` | `DWORD` | 4 B | `main`（初始化为 `DBG_USE_SSE2 \| DBG_SHOW_FPS`） | 调试与性能对比开关 |

## 6. 各模块核心接口定义（`cdecl`）

### `src/main.asm`（主程序与平台层）

* 入口 `_WinMain@16`（或 MinGW 下 `_main`），负责：
  1. 注册窗口类、创建无边框全屏窗口（`WS_POPUP`，尺寸取 `GetSystemMetrics` 桌面分辨率）。游戏进行中用 `ClipCursor` 锁定光标于屏幕并隐藏光标，失焦（`WM_KILLFOCUS`）立即释放。
  2. 初始化调用顺序：`_texture_init` -> `_audio_init` -> `_game_init`。
  3. 每帧循环：处理消息队列 -> 采样 `_g_input_mask` 与 `_g_mouse_dx`（捕获状态下每帧将光标 `SetCursorPos` 归中，使鼠标可 360° 连续旋转）-> 计算 `_g_state + GS_dt` -> 调用 `_game_update` -> 若在 `MODE_PLAYING` 则依次调用 `_raycast_render`、`_sprite_render`、`_simd_post_process`、`_hud_render`，否则调用 `_hud_render_overlay` -> `StretchDIBits` 上屏。
  4. 监听 `F1`/`F2`/`F3` 边沿翻转 `_g_debug_flags`。

### `src/texture.asm`（程序化纹理与精灵生成）

* `void texture_init(void)`
  * 填充 `_g_textures`（4 张 64×64：灰暗砖墙、铆钉金属墙、锁定红光门、解锁青光门）与 `_g_sprites`（2 张 32×32：暗影追踪者眼睛发光精灵、青色脉冲信标）。透明抠图色统一为品红 `0x00FF00FF`。

### `src/game_logic.asm`（玩法状态机与声波队列）

* `void game_init(void)`
  * 重置 `_g_state` 为 `MODE_TITLE`，加载第 0 关硬编码 16×16 地图到 `_g_map`，初始化 `_g_player`、清空 `_g_echos`、放置 3 个 `ENT_BEACON` 与 2 个 `ENT_ENEMY`。
* `void game_reset_level(void)`
  * 重新开始当前关卡并置 `GS_mode = MODE_PLAYING`。
* `void game_update(void)`
  * 根据 `GS_mode` 分发：标题/胜负界面检测 `INP_CONFIRM` 切换状态；进行中执行玩家移动（带圆角/独立 X-Y 轴墙面滑动碰撞）、视角旋转（支持 `_g_mouse_dx` 与方向键）、声波发散与衰减、信标拾取检测（集齐 3 个后将地图中的 `TILE_EXIT_LOCK` 改为 `TILE_EXIT_OPEN`）、通关判定与调用 `_ai_update`。
* `void game_emit_echo(float x, float y, float intensity)`
  * 向 `_g_echos` 写入一条新声波（若已满则覆盖 `intensity` 最小的一条），同时更新 `_g_state` 的 `GS_target_x`/`GS_target_y` 并触发 `_ai_on_sound`。

### `src/raycast.asm`（3D 软光栅核心）

* `void raycast_render(void)`
  * 先填充深暗天花板/地板渐变底色到 `_g_framebuffer`。
  * 对屏幕列 `x = 0..319` 执行 DDA 光线投射，计算无鱼眼效应的修正距离 `perpWallDist`，写入 `_g_zbuffer[x]`。
  * 从 `_g_textures` 采样对应纹理列。
  * **声波动态光照公式**：
    * 基础环境亮度 `base_light = 0.08`（若 `DBG_FULLBRIGHT` 开启则为 `1.0`）。
    * 遍历 4 个活跃 `_g_echos`，设命中点世界坐标到声源距离为 `d`，波前差 `delta = |d - echo.radius|`。若 `delta < 1.2`，则贡献青蓝色高亮 `wave = (1.0 - delta / 1.2) * echo.intensity`，叠加到该列 RGB 通道（侧重 G/B 形成冷色回声波纹）。
    * 乘以距离衰减 `fog = 1.0 / (1.0 + perpWallDist * 0.18)`。

### `src/sprite.asm`（公告板精灵）

* `void sprite_render(void)`
  * 按到玩家距离**从远到近**排序 `_g_entities`（最多 16 个，简单冒泡排序即可）。
  * 通过相机矩阵逆变换将实体 `(x, y)` 投射到屏幕水平位置 `screenX` 与垂直高度 `spriteHeight`。
  * 逐列检测 `transformY < _g_zbuffer[stripe]`，跳过 `0x00FF00FF` 透明像素写入 `_g_framebuffer`；怪物眼睛像素（高亮度红/琥珀色）在黑暗中保留最小自发光，增强恐怖压迫感。

### `src/ai.asm`（BFS 寻路与怪物行为）

* `void ai_on_sound(int32 tile_x, int32 tile_y)`
  * 以 `(tile_x, tile_y)` 为起点在 `_g_map` 上执行 **BFS**，更新 `_g_bfs_dist[0..255]`。
  * 将距离声源 10 步以内的 `ENT_ENEMY` 切换为 `AI_CHASE` 或 `AI_INVESTIGATE`。
* `void ai_update(void)`
  * 驱动所有 `ENT_ENEMY`：在 `AI_CHASE`/`AI_INVESTIGATE` 状态下沿 `_g_bfs_dist` 梯度最小的相邻格子中心平滑移动；到达声源格（dist=0）后进入滞留期并继续逼近目标点（CHASE 朝玩家实时位置、INVESTIGATE 朝声源格中心，滞留上限 2.5s/1.5s），超时或场失效（所在格 dist=255）转回 `AI_PATROL`（确定性方向轮换，速度 ×0.55）；接近玩家小于 `0.45` 格且无敌计时归零时扣血（`Player_hp--`，无敌 1.0s）并播放受伤音效，`Player_hp <= 0` 时置 `MODE_LOSE`。

### `src/simd_fx.asm`（SSE2 性能亮点与对比模块）

* `void simd_post_process(void)`
  * 首次调用时用 x87 一次性生成查表系数 `fx[x]`（320 B）/`fy[y]`（240 B）；此后每帧先计算一次帧内常量 `glow`，再读取 `_g_debug_flags & DBG_USE_SSE2` 分发：
    * 置位时调用 `_simd_fx_sse2`：使用 `movdqu`、`punpcklbw`/`punpckhbw`、`pmullw`、`psrlw`、`packuswb`、`paddusb` 一次处理 4 个像素（16 字节），像素主循环为纯整数运算、不触碰 FPU。
    * 清零时调用 `_simd_fx_scalar`：等价的纯标量逐像素循环（朴素通道拆分，参考实现），供实验报告实测 FPS 对比。
  * **两条路径输出逐位一致**，每像素公式（四个字节通道 B/G/R/A 同样处理）：
    * `out = ((c × mul) >> 8) + glow`，加法按字节饱和。
    * `mul(x,y) = fx[x]·fy[y] >> 8`：可分离椭圆暗角（`255·(1 − A·n²)`，n 为到屏幕中心的归一化偏移）× 扫描线系数（奇数行 ×230/255），实现环境暗角压暗与轻微扫描线质感。
    * `glow = FX_GLOW_MAX · (0.5 + 0.5·sin(2π·GS_time/FX_BREATH_PERIOD)) · min(1, Σ 活跃声波强度)`，仅加到 B/G 通道：声波活跃时的全屏微弱青色呼吸辉光。
  * 可调常量位于本文件 `.data`：`FX_VIGNETTE_A`（暗角强度，0 关闭）、`FX_SCAN_ODD`（奇数行系数）、`FX_GLOW_MAX`（辉光峰值，0 关闭）、`FX_BREATH_PERIOD`（呼吸周期秒数）。
  * 配套验证/基准工具：`tools/debug/test_simd_equiv.py`（进程内逐位等价测试，含独立参考实现与越界哨兵）、`tools/bench/fx_bench.asm`（链接同一份 `simd_fx.obj` 的隔离微基准，自带等价自检）、`tools/debug/bench_simd.py`（整帧 OFF/SSE2/SCALAR 对比）、`tools/debug/shot_fx.py`（报告截图）。

### `src/hud.asm`（UI 与小地图）

* `void hud_render(void)`
  * 绘制屏幕中央微弱准星。
  * 右上角绘制 `64×64` 半透明小地图（每格 `4×4` 像素）：显示墙壁、玩家方向点、已触发的声波圆环、已探测信标。
  * 左上角使用内置 5×7 点阵字库绘制：`BEACON x/3`、`HP`、以及（当 `DBG_SHOW_FPS` 开启时）`FPS` 与 `SSE2`/`SCALAR` 标签。
* `void hud_render_overlay(void)`
  * 标题界面（`MODE_TITLE`）、通关界面（`MODE_WIN`）、失败界面（`MODE_LOSE`）居中渲染标题与 `PRESS ENTER` 提示。

### `src/audio.asm`（程序化音效）

* `void audio_init(void)`
  * 在 `.bss` 中用汇编生成 4 段 8-bit 11025Hz 单声道内存 WAV（含 44 字节 RIFF 头）：脚步低频脉冲、声波扫频 Ping、信标双音和弦、受伤/警报噪声。
* `void audio_play(int32 sound_id)`
  * 调用 `PlaySoundA(ptr, 0, SND_MEMORY | SND_ASYNC)` 异步播放。`sound_id`: `0=脚步`, `1=声波`, `2=信标`, `3=警报/受伤`。

## 7. 构建命令模板（`build.bat`）

```bat
@echo off
setlocal
set ASM=nasm
set CC=i686-w64-mingw32-gcc
if not exist build mkdir build

for %%f in (main simd_fx audio raycast texture sprite game_logic ai hud) do (
    %ASM% -f win32 -I include/ src\%%f.asm -o build\%%f.obj || exit /b 1
)

%CC% -m32 -mwindows build\*.obj -o build\echoes3d.exe -lkernel32 -luser32 -lgdi32 -lwinmm || exit /b 1
echo Build OK: build\echoes3d.exe
```

## 8. Agent 增量开发验收节点

请严格按以下 4 个阶段推进，**每阶段编译通过并目测运行后再进入下一阶段**：

1. **阶段 1（骨架闭环）**：`build.bat` + `constants.inc`/`structs.inc`/`externs.inc` + `main.asm` 弹出窗口并显示渐变像素缓冲；其余模块先放空 stub（`ret`）。
2. **阶段 2（3D 漫游）**：完成 `texture.asm`、`raycast.asm`、`game_logic.asm` 的移动与碰撞。打开 `F2`（全亮模式）验证无鱼眼畸变、无穿墙、帧率流畅。
3. **阶段 3（灵魂机制与 AI）**：关闭 `F2`，接入 `game_emit_echo`、声波动态光照着色、`ai.asm` BFS 追击、`sprite.asm` 公告板遮挡、`audio.asm` 音效。
4. **阶段 4（SIMD 亮点与打磨）**：完成 `simd_fx.asm`（SSE2 vs 标量）、`hud.asm` 小地图与界面。用 `F1`+`F3` 记录帧率对比数据与截图，直接用于实验报告。