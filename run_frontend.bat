@echo off
setlocal
title Flutter App
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\run_frontend.ps1"
set "frontendExit=%errorlevel%"
if not "%frontendExit%"=="0" pause
exit /b %frontendExit%
