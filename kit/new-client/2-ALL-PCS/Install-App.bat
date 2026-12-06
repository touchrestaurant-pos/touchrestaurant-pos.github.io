@echo off
title RestoPOS - install the app
rem Copies RestoPOS to C:\RestoPOS and puts a RestoPOS shortcut on the desktop.
rem Run it on every PC that will use RestoPOS (the server PC too, if it is also a till).
set "SRC=%~dp0RestoPOS"
set "DEST=C:\RestoPOS"
if exist "%SRC%\restaurant_pos.exe" goto :running
echo Cannot find the RestoPOS folder next to this file.
echo Extract the whole ZIP first (right-click the ZIP ^> Extract All), then run this again.
pause
exit /b 1

:running
tasklist /fi "imagename eq restaurant_pos.exe" | find /i "restaurant_pos.exe" >nul
if errorlevel 1 goto :copy
echo RestoPOS is open. Close it completely, then run this again.
pause
exit /b 1

:copy
echo Copying RestoPOS to %DEST% ...
robocopy "%SRC%" "%DEST%" /E /R:1 /W:1 /NFL /NDL /NJH /NJS /NP >nul
if errorlevel 8 goto :copyfail
powershell -NoProfile -ExecutionPolicy Bypass -Command "Get-ChildItem -LiteralPath 'C:\RestoPOS' -Recurse -File | Unblock-File; $w = New-Object -ComObject WScript.Shell; $l = $w.CreateShortcut([Environment]::GetFolderPath('Desktop') + '\RestoPOS.lnk'); $l.TargetPath = 'C:\RestoPOS\restaurant_pos.exe'; $l.WorkingDirectory = 'C:\RestoPOS'; $l.IconLocation = 'C:\RestoPOS\restaurant_pos.exe,0'; $l.Save()"
echo    OK  Installed in %DEST%, shortcut "RestoPOS" added to the desktop.

rem Flutter apps need the Microsoft Visual C++ runtime. PostgreSQL installs it on the server PC;
rem till PCs without PostgreSQL may not have it.
if not exist "%SystemRoot%\System32\vcruntime140_1.dll" goto :vcmissing
if not exist "%SystemRoot%\System32\msvcp140.dll" goto :vcmissing
echo    OK  Microsoft Visual C++ runtime is present.
echo.
echo Done. Open RestoPOS from the desktop and connect it to the server (README.txt, step 4).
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
echo Copying failed. Right-click Install-App.bat and choose "Run as administrator".
pause
exit /b 1
