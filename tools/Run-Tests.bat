@echo off
title RestoPOS - automated tests
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Run-Tests.ps1"
