@echo off
title Container Setup
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0ContainerSetup.ps1" -Action Gui
pause