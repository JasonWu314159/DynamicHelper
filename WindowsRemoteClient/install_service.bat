@echo off
setlocal
cd /d "%~dp0"

net session >nul 2>&1
if errorlevel 1 (
    echo [ERROR] Administrator privileges are required to install the Windows Service.
    echo Right-click install_service.bat and choose "Run as administrator".
    pause
    exit /b 1
)

set "EXE=%~dp0build\DynamicHelperRemote.exe"
if not exist "%EXE%" (
    if exist "%~dp0DynamicHelperRemote.exe" (
        set "EXE=%~dp0DynamicHelperRemote.exe"
    ) else (
        echo [ERROR] DynamicHelperRemote.exe not found next to install_service.bat or in build\.
        echo Current folder: %~dp0
        dir /b "%~dp0"
        pause
        exit /b 1
    )
)

set "BASE_PF=%ProgramW6432%"
if "%BASE_PF%"=="" set "BASE_PF=%ProgramFiles%"
set "INSTALL_DIR=%BASE_PF%\DynamicHelperRemote"
if not exist "%INSTALL_DIR%" mkdir "%INSTALL_DIR%"

echo Source EXE: "%EXE%"
echo Install Dir: "%INSTALL_DIR%"
echo.

echo Stopping existing service if running...
sc stop DynamicHelperRemoteService >nul 2>&1
timeout /t 2 /nobreak >nul

echo Copying binary to "%INSTALL_DIR%"...
copy /Y "%EXE%" "%INSTALL_DIR%\DynamicHelperRemote.exe"
if errorlevel 1 (
    echo [ERROR] Failed to copy DynamicHelperRemote.exe!
    echo Check if Windows Defender quarantined the file or another process is locking it.
    pause
    exit /b 1
)

if exist "%~dp0config.json" (
    copy /Y "%~dp0config.json" "%INSTALL_DIR%\config.json"
)

echo.
"%INSTALL_DIR%\DynamicHelperRemote.exe" --install
echo.
"%INSTALL_DIR%\DynamicHelperRemote.exe" --status
echo.
echo Launching System Tray UI...
start "" "%INSTALL_DIR%\DynamicHelperRemote.exe" --tray
echo.
pause
