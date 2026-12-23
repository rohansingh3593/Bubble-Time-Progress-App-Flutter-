@echo off
setlocal
title Momentum - Android emulator
powershell.exe -NoLogo -NoProfile -File "%~dp0script\activate.ps1" -AndroidEmulator -RunInCurrentTerminal
if errorlevel 1 (
    echo Momentum did not start. See the message above.
    pause
    exit /b 1
)
