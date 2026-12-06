# RestoPOS - server PC setup
# Run via Setup-Server.bat (it asks for administrator rights). PostgreSQL must already be installed.
#  1. creates the "restopos" database (never touches an existing one)
#  2. loads the RestoPOS tables, functions and default settings
#  3. clears the sample data so the client starts with a blank database
#  4. lets the tills on this local network connect (PostgreSQL settings + Windows Firewall)
#  5. shows the IP address to type into each till

param([string]$PgPassword = '', [switch]$NoPause)
$ErrorActionPreference = 'Continue'
$Here    = Split-Path -Parent $MyInvocation.MyCommand.Path
$SqlDir  = Join-Path (Split-Path -Parent $Here) 'sql'
$LogFile = Join-Path $env:TEMP ('RestoPOS-setup-{0:yyyyMMdd-HHmmss}.log' -f (Get-Date))
$DbName  = 'restopos'
$Port    = 5432

function Say([string]$m, [string]$c = 'Gray') { Write-Host $m -ForegroundColor $c; Add-Content -Path $LogFile -Value $m }
function Step([string]$m) { Say ''; Say "== $m" 'Cyan' }
function Ok([string]$m)   { Say "   OK  $m" 'Green' }
function Stop-Setup([string]$m) {
    Say ''; Say "STOPPED: $m" 'Red'
    Say "Details were written to: $LogFile" 'Yellow'
    if (-not $NoPause) { Read-Host 'Press Enter to close' }
    exit 1
}

# Runs psql.exe. Arguments without double quotes only (Windows PowerShell 5.1 does not escape them).
function Invoke-Psql([string]$Db, [string[]]$More) {
    $a = @('-h', '127.0.0.1', '-p', "$Port", '-U', 'postgres', '-d', $Db, '-X', '-w', '-q', '-v', 'ON_ERROR_STOP=1') + $More
    $errFile = Join-Path $env:TEMP ('restopos-psql-{0}.err' -f [guid]::NewGuid())
    $out = & $script:Psql @a 2> $errFile
    $code = $LASTEXITCODE
    $err = ''
    if (Test-Path $errFile) {
        $err = (Get-Content -Path $errFile -ErrorAction SilentlyContinue |
                ForEach-Object { "$_" } | Where-Object { $_ -and $_ -notmatch '^\s*(At line|\+ |CategoryInfo|FullyQualifiedErrorId)' }) -join "`n"
        Remove-Item $errFile -ErrorAction SilentlyContinue
    }
    $text = (($out | ForEach-Object { "$_" }) -join "`n").Trim()
    Add-Content -Path $LogFile -Value "psql $Db $($More -join ' ') -> exit $code`n$text`n$err"
    [pscustomobject]@{ Code = $code; Out = $text; Err = $err.Trim() }
}

Clear-Host
Say 'RestoPOS - server PC setup' 'White'
Say "Log: $LogFile"

# ---- 0. checks ---------------------------------------------------------------
$id = [Security.Principal.WindowsIdentity]::GetCurrent()
if (-not ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Stop-Setup 'Start this by double-clicking Setup-Server.bat and choose Yes when Windows asks for permission.'
}
foreach ($f in 'local_setup.sql', 'clean_defaults.sql') {
    if (-not (Test-Path (Join-Path $SqlDir $f))) {
        Stop-Setup "Cannot find sql\$f. Extract the whole ZIP first (right-click the ZIP > Extract All), then run Setup-Server.bat from the extracted folder."
    }
}

Step 'Finding PostgreSQL'
$pgRoot = Get-ChildItem -Path (Join-Path $env:ProgramFiles 'PostgreSQL') -Directory -ErrorAction SilentlyContinue |
    Where-Object { Test-Path (Join-Path $_.FullName 'bin\psql.exe') } |
    Sort-Object { [int](($_.Name -split '\.')[0] -replace '\D', '0') } -Descending |
    Select-Object -First 1
if (-not $pgRoot) { Stop-Setup 'PostgreSQL is not installed on this PC. Install PostgreSQL 17 first (README.txt, step 1).' }
$script:Psql = Join-Path $pgRoot.FullName 'bin\psql.exe'
Ok "PostgreSQL $($pgRoot.Name) at $($pgRoot.FullName)"

$svc = Get-Service -Name 'postgresql*' -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1
if (-not $svc) { Stop-Setup 'The PostgreSQL Windows service was not found. Re-run the PostgreSQL installer and let it finish.' }
if ($svc.Status -ne 'Running') {
    Say "   Starting service $($svc.Name)..."
    Start-Service -Name $svc.Name -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 3
    $svc.Refresh()
    if ($svc.Status -ne 'Running') { Stop-Setup "Service $($svc.Name) will not start. Check Windows Services." }
}
Ok "Service $($svc.Name) is running"

# ---- 1. password --------------------------------------------------------------
Step 'Connecting'
$env:PGOPTIONS = '-c client_min_messages=warning'
$env:PGCLIENTENCODING = 'UTF8'
$connected = $false
for ($try = 1; $try -le 3 -and -not $connected; $try++) {
    if ($try -eq 1 -and $PgPassword) {
        $env:PGPASSWORD = $PgPassword
    } else {
        $sec = Read-Host 'Type the postgres password you chose while installing PostgreSQL' -AsSecureString
        $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
        $env:PGPASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
    $r = Invoke-Psql 'postgres' @('-At', '-c', 'select 1')
    if ($r.Code -eq 0 -and $r.Out -eq '1') { $connected = $true }
    elseif ($r.Err -match 'password authentication failed') { Say '   That password is wrong, try again.' 'Yellow' }
    else { Stop-Setup "Could not connect to PostgreSQL on port $Port. $($r.Err)" }
}
if (-not $connected) { Stop-Setup 'Wrong password three times.' }
Ok 'Connected as postgres'

$cfgFile = (Invoke-Psql 'postgres' @('-At', '-c', 'show config_file')).Out
$hbaFile = (Invoke-Psql 'postgres' @('-At', '-c', 'show hba_file')).Out
if (-not (Test-Path $cfgFile) -or -not (Test-Path $hbaFile)) { Stop-Setup 'Could not find postgresql.conf / pg_hba.conf.' }

# ---- 2. database --------------------------------------------------------------
Step "Database '$DbName'"
$exists = (Invoke-Psql 'postgres' @('-At', '-c', "select 1 from pg_database where datname = '$DbName'")).Out -eq '1'
$created = $false
if ($exists) {
    Say "   A '$DbName' database already exists on this PC. It will NOT be changed." 'Yellow'
    $ans = Read-Host '   Continue and only set up network access for the tills? (Y/N)'
    if ($ans -notmatch '^[Yy]') { Stop-Setup 'Cancelled. Nothing was changed.' }
} else {
    $r = Invoke-Psql 'postgres' @('-c', "create database $DbName")
    if ($r.Code -ne 0) { Stop-Setup "Could not create the database. $($r.Err)" }
    $created = $true
    Ok 'Database created'

    Say '   Loading tables, functions and settings (about 30 seconds)...'
    $r = Invoke-Psql $DbName @('--single-transaction', '-f', (Join-Path $SqlDir 'local_setup.sql'))
    if ($r.Code -ne 0) {
        Invoke-Psql 'postgres' @('-c', "drop database $DbName") | Out-Null
        Stop-Setup "Loading the database failed, so it was removed again. Run Setup-Server.bat again. Error: $($r.Err)"
    }
    Ok 'Tables and functions loaded'

    # The schema scripts add sample data; clear it so the client starts blank.
    $r = Invoke-Psql $DbName @('-f', (Join-Path $SqlDir 'clean_defaults.sql'))
    if ($r.Code -ne 0) {
        Invoke-Psql 'postgres' @('-c', "drop database $DbName") | Out-Null
        Stop-Setup "Preparing the blank database failed, so it was removed again. Run Setup-Server.bat again. Error: $($r.Err)"
    }
    Ok 'Blank database ready: empty menu, blank company details, VAT 15%, currency ZAR, login admin / 1234'
}

$check = (Invoke-Psql $DbName @('-At', '-F', '|', '-c',
    "select (select count(*) from pg_tables where schemaname = 'public'), (select count(*) from public.staff_profiles where role = 'admin'), (select vat_rate from public.company_settings)")).Out
$parts = $check -split '\|'
if ($parts.Count -lt 3 -or [int]$parts[0] -lt 25 -or [int]$parts[1] -lt 1) { Stop-Setup "The database check failed ($check)." }
Ok "Checked: $($parts[0]) tables, $($parts[1]) admin login(s), VAT $($parts[2])%"

# ---- 3. network access for the tills -----------------------------------------
Step 'Letting the tills connect over the network'
$cfg = Get-Content -Path $cfgFile
if (-not ($cfg | Where-Object { $_ -match "^\s*listen_addresses\s*=\s*'\*'" })) {
    Copy-Item $cfgFile "$cfgFile.before-restopos" -Force
    Add-Content -Path $cfgFile -Value "`r`nlisten_addresses = '*'`t`t# added by RestoPOS setup" -Encoding Ascii
    Ok 'PostgreSQL now listens on the network'
} else { Ok 'PostgreSQL already listens on the network' }

if (-not (Select-String -Path $hbaFile -Pattern 'RestoPOS' -SimpleMatch -Quiet)) {
    Copy-Item $hbaFile "$hbaFile.before-restopos" -Force
    Add-Content -Path $hbaFile -Encoding Ascii -Value ("`r`n# RestoPOS: tills on the same local network may open the restopos database`r`n" +
        "host    $DbName    postgres    samenet    scram-sha-256")
    Ok 'Tills on this local network are allowed (pg_hba.conf)'
} else { Ok 'Till access rule already present (pg_hba.conf)' }

$ruleName = 'RestoPOS PostgreSQL (TCP 5432)'
if (-not (Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue)) {
    try {
        New-NetFirewallRule -DisplayName $ruleName -Direction Inbound -Action Allow -Protocol TCP -LocalPort $Port `
            -RemoteAddress LocalSubnet -Profile Any -ErrorAction Stop | Out-Null
    } catch { Stop-Setup "Could not add the Windows Firewall rule. $($_.Exception.Message)" }
    Ok 'Windows Firewall rule added (local network only)'
} else { Ok 'Windows Firewall rule already present' }

Say "   Restarting $($svc.Name)..."
Restart-Service -Name $svc.Name -Force -ErrorAction SilentlyContinue
for ($i = 0; $i -lt 15; $i++) { Start-Sleep -Seconds 1; $svc.Refresh(); if ($svc.Status -eq 'Running') { break } }
if ($svc.Status -ne 'Running') { Stop-Setup "The service did not come back after restart. The previous settings are saved next to the files as *.before-restopos." }
Start-Sleep -Seconds 2
Ok 'Service restarted'

# ---- 4. IP address --------------------------------------------------------------
Step 'This PC''s address for the tills'
$ips = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
    Where-Object { $_.IPAddress -notmatch '^(127\.|169\.254\.)' -and $_.PrefixOrigin -in 'Dhcp', 'Manual' } |
    Sort-Object InterfaceMetric)
if ($ips.Count -eq 0) { Say '   No network address found. Connect this PC to the store network, then run Show-Server-IP.bat.' 'Yellow' }
foreach ($ip in $ips) {
    $alias = $ip.InterfaceAlias
    $r = Invoke-Psql $DbName @('-h', $ip.IPAddress, '-At', '-c', 'select 1')
    if ($r.Code -eq 0) { Ok "$($ip.IPAddress)   ($alias) - tested, tills can use this" }
    else { Say "   $($ip.IPAddress)   ($alias) - test failed: $($r.Err)" 'Yellow' }
}
$main = if ($ips.Count -gt 0) { $ips[0].IPAddress } else { '<server IP>' }
$dhcp = @($ips | Where-Object { $_.PrefixOrigin -eq 'Dhcp' }).Count -gt 0

$details = @"
RestoPOS - till connection details   (created $(Get-Date -Format 'yyyy-MM-dd HH:mm') on $env:COMPUTERNAME)

On each till: open RestoPOS > on the sign-in screen click "Database: ..." > Add local database

  Name           Main store
  Host           $main
  Port           $Port
  Database name  $DbName
  Username       postgres
  Password       (the postgres password chosen when PostgreSQL was installed)

Then tap the new entry so it is selected, press Done, close RestoPOS completely and open it again.
First sign-in:  Username admin   Password 1234   (change it straight away: account menu > Change my password)
"@
$detailsFile = Join-Path ([Environment]::GetFolderPath('Desktop')) 'RestoPOS - Till connection details.txt'
Set-Content -Path $detailsFile -Value $details -Encoding UTF8

Step 'Done'
Say $details 'White'
Say "These details were also saved to your Desktop: $detailsFile" 'Green'
if ($dhcp) {
    Say ''
    Say 'IMPORTANT: this PC gets its address automatically (DHCP), so it can change after a router restart' 'Yellow'
    Say "and the tills would stop connecting. Reserve $main for this PC in the router (DHCP reservation)" 'Yellow'
    Say 'or give it a fixed IP address.' 'Yellow'
}
Say ''
$script:ServerIp = $main
if (-not $NoPause) { Read-Host 'Press Enter to close' }
