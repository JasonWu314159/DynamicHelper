@echo off
setlocal
cd /d "%~dp0"

where cl >nul 2>nul
if errorlevel 1 (
    echo [ERROR] cl.exe not found.
    echo Please open "x64 Native Tools Command Prompt for VS 2022" (or VS Build Tools) and re-run this script.
    pause
    exit /b 1
)

if not exist build mkdir build

echo Building DynamicHelperRemote.exe (static CRT, zero external DLL dependencies)...
cl /nologo /std:c++20 /O2 /W4 /EHsc /MT /utf-8 ^
   /DUNICODE /D_UNICODE /DNOMINMAX /DWIN32_LEAN_AND_MEAN /D_CRT_SECURE_NO_WARNINGS ^
   /Isrc src\main.cpp ^
   /Fe:build\DynamicHelperRemote.exe ^
   /Fo:build\ ^
   ws2_32.lib iphlpapi.lib advapi32.lib user32.lib gdi32.lib gdiplus.lib shell32.lib ole32.lib uuid.lib wtsapi32.lib

if errorlevel 1 (
    echo [ERROR] Build failed.
    pause
    exit /b 1
)

echo.
echo [OK] Built: %~dp0build\DynamicHelperRemote.exe
echo Run install_service.bat as Administrator to install and start the login-screen-capable service.
pause
