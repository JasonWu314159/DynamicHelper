@echo off
setlocal
cd /d "%~dp0"

net session >nul 2>&1
if errorlevel 1 (
    echo [ERROR] Administrator privileges are required to uninstall the Windows Service.
    echo Right-click uninstall_service.bat and choose "Run as administrator".
    pause
    exit /b 1
)

set "BASE_PF=%ProgramW6432%"
if "%BASE_PF%"=="" set "BASE_PF=%ProgramFiles%"
set "INSTALL_DIR=%BASE_PF%\DynamicHelperRemote"
if exist "%INSTALL_DIR%\DynamicHelperRemote.exe" (
    "%INSTALL_DIR%\DynamicHelperRemote.exe" --uninstall
    timeout /t 1 /nobreak >nul
    rmdir /S /Q "%INSTALL_DIR%"
) else (
    sc stop DynamicHelperRemoteService >nul 2>&1
    sc delete DynamicHelperRemoteService >nul 2>&1
    netsh advfirewall firewall delete rule name="DynamicHelper Remote UDP Discovery" >nul 2>&1
    netsh advfirewall firewall delete rule name="DynamicHelper Remote UDP Fast Input" >nul 2>&1
    netsh advfirewall firewall delete rule name="DynamicHelper Remote TCP Control" >nul 2>&1
)

echo Done.
pause
