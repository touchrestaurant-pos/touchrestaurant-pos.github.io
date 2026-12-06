@echo off
title RestoPOS - server PC setup
rem Double-click this on the PC that will hold the database (after PostgreSQL is installed).
net session >nul 2>&1
if not errorlevel 1 goto :run
echo Asking Windows for administrator permission...
powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
exit /b
:run
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup\Setup-Server.ps1"
