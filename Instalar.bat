@echo off
chcp 65001 >nul
title Instalador de mods de Evelyn - Baldur's Gate 3
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Install-EvelynMods.ps1" %*
set RC=%ERRORLEVEL%
echo.
pause
exit /b %RC%
