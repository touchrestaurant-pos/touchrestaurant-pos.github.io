@echo off
title RestoPOS - test the connection to the server
rem Run this on a TILL when it says "Database not connected".
set /p "SERVERIP=Server PC IP address (for example 192.168.1.10): "
echo.
powershell -NoProfile -Command "$r = Test-NetConnection -ComputerName '%SERVERIP%' -Port 5432 -WarningAction SilentlyContinue; if ($r.TcpTestSucceeded) { Write-Host 'OK - the server answers on port 5432. If RestoPOS still cannot connect, check the database name, username and password.' -ForegroundColor Green } elseif ($r.PingSucceeded) { Write-Host 'The server PC answers, but port 5432 is closed. On the server PC: run Setup-Server.bat again and check that the PostgreSQL service is running.' -ForegroundColor Yellow } else { Write-Host 'The server PC does not answer at all. Check that it is switched on, on the same network, and that the IP address is right (Show-Server-IP.bat on the server).' -ForegroundColor Red }"
echo.
pause
