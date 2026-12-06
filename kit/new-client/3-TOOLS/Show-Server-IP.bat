@echo off
title RestoPOS - this PC's network address
echo Run this on the SERVER PC. Type one of these addresses as "Host" on each till:
echo.
powershell -NoProfile -Command "Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -notmatch '^(127\.|169\.254\.)' } | Sort-Object InterfaceMetric | Format-Table IPAddress, InterfaceAlias, PrefixOrigin -AutoSize"
echo PrefixOrigin "Dhcp" means the address can change - reserve it in the router or set a fixed IP.
pause
