@echo off
title RestoPOS - setup
rem One setup for every PC: the server PC, a till, or a standby server. It asks which.
rem It asks Windows for administrator rights (choose Yes).
net session >nul 2>&1
if %errorlevel% neq 0 (
  powershell -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  exit /b
)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup\RestoPOS-Setup.ps1"
