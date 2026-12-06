@echo off
title RestoPOS - go back to the previous version
rem Puts the app files kept by Update-App.bat back. Data is not touched.
tasklist /fi "imagename eq restaurant_pos.exe" | find /i "restaurant_pos.exe" >nul
if not errorlevel 1 (
  echo RestoPOS is open. Close it completely, then run this again.
  pause
  exit /b 1
)
if not exist "C:\RestoPOS-old" (
  echo There is no old version saved on this PC.
  pause
  exit /b 1
)
for /f "delims=" %%d in ('dir /b /ad /o-n "C:\RestoPOS-old"') do (
  set "LAST=%%d"
  goto :found
)
:found
if not defined LAST (
  echo There is no old version saved on this PC.
  pause
  exit /b 1
)
echo Putting back the version saved in C:\RestoPOS-old\%LAST% ...
robocopy "C:\RestoPOS-old\%LAST%" "C:\RestoPOS" /E /R:1 /W:1 /NFL /NDL /NJH /NJS /NP >nul
if errorlevel 8 (
  echo Copying failed. Right-click this file and choose "Run as administrator".
  pause
  exit /b 1
)
echo Done. Open RestoPOS from the desktop.
pause
