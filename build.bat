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
