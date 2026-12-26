@echo off
setlocal
title Momentum - Local Web
powershell.exe -NoLogo -NoProfile -File "%~dp0script\local_web_emulator.ps1" -Watch
if errorlevel 1 (
    echo Check the message above and make sure one Android emulator is running.
    pause
    exit /b 1
)
