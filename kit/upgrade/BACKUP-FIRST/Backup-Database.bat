@echo off
title RestoPOS - back up the database
rem Run this on the SERVER PC. Saves a full copy of the restopos database to Documents\RestoPOS Backups.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0backup\Backup-Database.ps1"
