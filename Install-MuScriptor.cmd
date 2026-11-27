@echo off
setlocal
where powershell.exe >nul 2>nul
if errorlevel 1 (
    echo Windows PowerShell 5.1 is required.
    pause
    exit /b 1
)

powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0installer\install.ps1" %*
set "RC=%ERRORLEVEL%"

if not "%RC%"=="0" (
    echo.
    echo Installation failed with exit code %RC%.
    pause
    exit /b %RC%
)

if not defined MUSCRIPTOR_NO_PAUSE (
    echo.
    pause
)
exit /b 0
