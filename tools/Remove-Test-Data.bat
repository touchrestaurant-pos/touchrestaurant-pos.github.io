@echo off
title RestoPOS - remove test data
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Remove-Test-Data.ps1"
