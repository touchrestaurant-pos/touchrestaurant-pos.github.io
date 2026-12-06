@echo off
title RestoPOS - update the app
rem Updates RestoPOS on this PC. Your sales, settings and database are NOT touched.
rem The old app files are kept in C:\RestoPOS-old in case you ever need to go back.
set "SRC=%~dp0RestoPOS"
set "DEST=C:\RestoPOS"
if exist "%SRC%\restaurant_pos.exe" goto :check
echo Cannot find the RestoPOS folder next to this file.
echo Extract the whole ZIP first (right-click the ZIP ^> Extract All), then run this again.
pause
exit /b 1

:check
tasklist /fi "imagename eq restaurant_pos.exe" | find /i "restaurant_pos.exe" >nul
if errorlevel 1 goto :backup
echo RestoPOS is open. Close it completely (also the customer display window), then run this again.
pause
exit /b 1

:backup
if not exist "%DEST%\restaurant_pos.exe" goto :copy
for /f %%i in ('powershell -NoProfile -Command "Get-Date -Format yyyyMMdd-HHmm"') do set "STAMP=%%i"
echo Keeping the old app files in C:\RestoPOS-old\%STAMP% ...
robocopy "%DEST%" "C:\RestoPOS-old\%STAMP%" /E /R:1 /W:1 /NFL /NDL /NJH /NJS /NP >nul
if errorlevel 8 goto :copyfail

:copy
echo Installing the new RestoPOS into %DEST% ...
robocopy "%SRC%" "%DEST%" /E /R:1 /W:1 /NFL /NDL /NJH /NJS /NP >nul
if errorlevel 8 goto :copyfail
powershell -NoProfile -ExecutionPolicy Bypass -Command "Get-ChildItem -LiteralPath 'C:\RestoPOS' -Recurse -File | Unblock-File; $w = New-Object -ComObject WScript.Shell; $l = $w.CreateShortcut([Environment]::GetFolderPath('Desktop') + '\RestoPOS.lnk'); $l.TargetPath = 'C:\RestoPOS\restaurant_pos.exe'; $l.WorkingDirectory = 'C:\RestoPOS'; $l.IconLocation = 'C:\RestoPOS\restaurant_pos.exe,0'; $l.Save()"
echo    OK  RestoPOS is updated. The RestoPOS shortcut on the desktop is ready.

if not exist "%SystemRoot%\System32\vcruntime140_1.dll" goto :vcmissing
if not exist "%SystemRoot%\System32\msvcp140.dll" goto :vcmissing
echo.
echo Done. Open RestoPOS from the desktop. If it asks for a license key, paste the key you were given.
pause
exit /b 0

:vcmissing
echo.
echo  ** This PC is missing the Microsoft Visual C++ runtime. RestoPOS will not open without it. **
echo  Opening the official Microsoft download now. Run vc_redist.x64.exe, then open RestoPOS.
start "" "https://aka.ms/vs/17/release/vc_redist.x64.exe"
pause
exit /b 0

:copyfail
echo.
echo Copying failed. Close RestoPOS, then right-click Update-App.bat and choose "Run as administrator".
pause
exit /b 1
