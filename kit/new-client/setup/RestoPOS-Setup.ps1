# RestoPOS - one setup for every PC (started by RestoPOS-Setup.bat as administrator).
#   1  Server PC   - installs PostgreSQL if needed, creates the store database, lets the tills
#                    connect, installs the app and connects it. The server PC can also be a till.
#   2  Till PC     - installs the app, finds the server on the network and connects to it.
#   3  Standby PC  - a second PC with a live copy of the store database (see 3-TOOLS\standby).
# Nothing here needs the internet, except downloading PostgreSQL if its installer is not in the kit.
$ErrorActionPreference = 'Continue'
$Kit = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$AppSrc = Join-Path $Kit '2-ALL-PCS\RestoPOS'
$AppDir = 'C:\RestoPOS'

function Say([string]$m, [string]$c = 'Gray') { Write-Host $m -ForegroundColor $c }
function Step([string]$m) { Say ''; Say "== $m" 'Cyan' }
function Ok([string]$m) { Say "   OK  $m" 'Green' }
function Fail([string]$m) { Say ''; Say "STOPPED: $m" 'Red'; Read-Host 'Press Enter to close'; exit 1 }
function Plain([Security.SecureString]$s) {
    $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)
    try { [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
}

function Install-App {
    Step 'Installing the RestoPOS app'
    if (-not (Test-Path (Join-Path $AppSrc 'restaurant_pos.exe'))) { Fail 'The RestoPOS app folder is missing from the kit. Extract the whole ZIP first.' }
    if (Get-Process -Name 'restaurant_pos' -ErrorAction SilentlyContinue) { Fail 'RestoPOS is open on this PC. Close it completely, then run the setup again.' }
    & robocopy $AppSrc $AppDir /E /R:1 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { Fail 'Copying the app failed.' }
    Get-ChildItem -LiteralPath $AppDir -Recurse -File | Unblock-File
    $w = New-Object -ComObject WScript.Shell
    $l = $w.CreateShortcut([Environment]::GetFolderPath('CommonDesktopDirectory') + '\RestoPOS.lnk')
    $l.TargetPath = "$AppDir\restaurant_pos.exe"; $l.WorkingDirectory = $AppDir; $l.IconLocation = "$AppDir\restaurant_pos.exe,0"; $l.Save()
    Ok "Installed in $AppDir, RestoPOS shortcut on the desktop"
    if (-not (Test-Path "$env:SystemRoot\System32\vcruntime140_1.dll") -or -not (Test-Path "$env:SystemRoot\System32\msvcp140.dll")) {
        $vc = Get-ChildItem -Path (Join-Path $Kit 'installers') -Filter 'vc_redist*.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($vc) {
            Say '   Installing the Microsoft Visual C++ runtime...'
            Start-Process -FilePath $vc.FullName -ArgumentList '/install', '/quiet', '/norestart' -Wait
            Ok 'Visual C++ runtime installed'
        } else {
            Say '   This PC needs the Microsoft Visual C++ runtime. The download opens now: run it, then open RestoPOS.' 'Yellow'
            Start-Process 'https://aka.ms/vs/17/release/vc_redist.x64.exe'
        }
    }
}

function Write-Connect([string]$HostName, [string]$Password, [string]$Standby = '') {
    $o = [ordered]@{ name = 'Main store'; host = $HostName; port = 5432; database = 'restopos'; username = 'postgres'; password = $Password; standby = $Standby }
    $json = $o | ConvertTo-Json
    Set-Content -Path "$AppDir\connect.json" -Value $json -Encoding UTF8
    # Only this PC's administrators and the user who runs RestoPOS can read it; the app deletes it after reading it.
    Ok 'Connection saved for the first start (RestoPOS reads it once and deletes it)'
}

function Find-Servers {
    $nets = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -notmatch '^(127\.|169\.254\.)' } | ForEach-Object { ($_.IPAddress -split '\.')[0..2] -join '.' } | Sort-Object -Unique)
    $found = @()
    foreach ($n in $nets) {
        $tasks = @{}
        foreach ($h in 1..254) {
            $c = New-Object Net.Sockets.TcpClient
            $tasks["$n.$h"] = @($c, $c.ConnectAsync("$n.$h", 5432))
        }
        Start-Sleep -Milliseconds 1500
        foreach ($k in $tasks.Keys) {
            $c, $t = $tasks[$k]
            if ($t.IsCompleted -and -not $t.IsFaulted -and $c.Connected) { $found += $k }
            $c.Dispose()
        }
    }
    $found | Sort-Object { [version]$_ }
}

function Startup-Shortcut {
    $ans = Read-Host 'Open RestoPOS by itself when Windows starts on this PC? Recommended for the server PC (nightly backup, owner summary). (Y/N)'
    if ($ans -match '^[Yy]') {
        $w = New-Object -ComObject WScript.Shell
        $l = $w.CreateShortcut([Environment]::GetFolderPath('CommonStartup') + '\RestoPOS.lnk')
        $l.TargetPath = "$AppDir\restaurant_pos.exe"; $l.WorkingDirectory = $AppDir; $l.Save()
        Ok 'RestoPOS opens when Windows starts'
    }
}

Clear-Host
Say 'RestoPOS setup' 'White'
Say ''
Say '  1  This is the SERVER PC (it keeps the store database; it can also be a till)'
Say '  2  This is a TILL (it connects to the server PC)'
Say '  3  This is a STANDBY server (a second PC with a live copy of the database)'
$kind = Read-Host 'Type 1, 2 or 3 and press Enter'

if ($kind -eq '1') {
    Step 'PostgreSQL (the database program)'
    $pg = Get-ChildItem -Path (Join-Path $env:ProgramFiles 'PostgreSQL') -Directory -ErrorAction SilentlyContinue |
        Where-Object { Test-Path (Join-Path $_.FullName 'bin\psql.exe') } | Select-Object -First 1
    $pw = ''
    if (-not $pg) {
        $inst = Get-ChildItem -Path (Join-Path $Kit 'installers') -Filter 'postgresql-*-windows-x64.exe' -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1
        if (-not $inst) {
            Say '   PostgreSQL is not installed and its installer is not in the kit (installers folder).' 'Yellow'
            Say '   The download page opens now. Install PostgreSQL 17 with the defaults, WRITE DOWN the password,' 'Yellow'
            Say '   untick "Stack Builder" at the end, then come back here.' 'Yellow'
            Start-Process 'https://www.postgresql.org/download/windows/'
            Read-Host 'Press Enter when PostgreSQL is installed'
        } else {
            Say '   Choose the database password. Write it down and keep it safe: setup, backups and every till need it.'
            do {
                $a = Plain (Read-Host '   Database password (at least 8 characters, no double quote)' -AsSecureString)
                $b = Plain (Read-Host '   Type it again' -AsSecureString)
                $bad = $a.Length -lt 8 -or $a.Contains('"') -or $a -ne $b
                if ($bad) { Say '   They do not match, or the password is too short. Try again.' 'Yellow' }
            } while ($bad)
            Say "   Installing $($inst.Name) (a few minutes)..."
            $pgArgs = "--mode unattended --unattendedmodeui minimal --superpassword `"$a`" --serverport 5432 --disable-components stackbuilder"
            $p = Start-Process -FilePath $inst.FullName -ArgumentList $pgArgs -Wait -PassThru
            if ($p.ExitCode -ne 0) { Fail "The PostgreSQL installer stopped (code $($p.ExitCode)). Run it by hand, then run this setup again." }
            Ok 'PostgreSQL installed'
            $pw = $a
        }
    } else { Ok "PostgreSQL is installed ($($pg.Name))" }

    Step 'Store database'
    & (Join-Path $Kit '1-SERVER-PC\setup\Setup-Server.ps1') -PgPassword $pw -NoPause
    if ($LASTEXITCODE -eq 1) { Fail 'The database setup stopped (see the message above).' }
    if (-not $pw) { $pw = $env:PGPASSWORD }
    Install-App
    Write-Connect '127.0.0.1' $pw
    Startup-Shortcut
    Step 'Done'
    Say 'Open RestoPOS from the desktop. It connects by itself and asks for the licence key the first time.' 'White'
    Say 'Sign in as admin / 1234: the setup wizard asks for the business details and a new admin password.' 'White'
    Say 'Then run RestoPOS-Setup.bat on each till and choose 2.' 'White'
}
elseif ($kind -eq '2') {
    Install-App
    Step 'Finding the server PC on this network'
    $servers = @(Find-Servers)
    $hostName = ''
    if ($servers.Count -eq 1) { Ok "Found the server at $($servers[0])"; $hostName = $servers[0] }
    elseif ($servers.Count -gt 1) { Say "   Found: $($servers -join ', ')"; $hostName = Read-Host '   Type the server PC''s address from the list' }
    else { Say '   No server answered on port 5432 (is it on, and on the same network?).' 'Yellow'; $hostName = Read-Host '   Type the server PC''s address (on the server: 3-TOOLS\Show-Server-IP.bat)' }
    if (-not $hostName) { Fail 'No server address.' }
    $pw = Plain (Read-Host '   The database password (chosen when PostgreSQL was installed on the server)' -AsSecureString)
    $standby = Read-Host '   Standby server address, if the store has one (Enter if not)'
    Write-Connect $hostName.Trim() $pw $standby.Trim()
    Step 'Done'
    Say 'Open RestoPOS from the desktop. It connects to the server by itself; the licence key saved on the server' 'White'
    Say 'is picked up automatically.' 'White'
}
elseif ($kind -eq '3') {
    & (Join-Path $Kit '3-TOOLS\standby\Setup-Standby.ps1')
}
else { Fail 'Type 1, 2 or 3.' }
Say ''
Read-Host 'Press Enter to close'
