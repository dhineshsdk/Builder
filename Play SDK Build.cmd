@echo off
setlocal DisableDelayedExpansion
title SDK Build Launcher
if /i "%~1"=="--check" goto check
if /i "%~1"=="--bind" goto bind
if /i "%~1"=="--warm" goto warm
if /i "%~1"=="--setup" goto setup
if /i "%~1"=="--play" goto play
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0bin\launch.ps1"
set "LARP_EXIT=%errorlevel%"
if not "%LARP_EXIT%"=="0" pause
exit /b %LARP_EXIT%

:check
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0bin\launch.ps1" -Mode Check
exit /b %errorlevel%

:warm
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0bin\launch.ps1" -Mode Warm
exit /b %errorlevel%

:setup
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0bin\launch.ps1" -Mode Setup
exit /b %errorlevel%

:play
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0bin\launch.ps1" -Mode Play
exit /b %errorlevel%

:bind
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0bin\launch.ps1" -Mode Bind
exit /b %errorlevel%
