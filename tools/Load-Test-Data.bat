@echo off
title RestoPOS - load test data
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Load-Test-Data.ps1"
