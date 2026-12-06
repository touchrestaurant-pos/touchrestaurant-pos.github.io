# Run on the MAIN SERVER PC (via Enable-Standby-On-Server.bat). Lets one standby PC keep a live copy
# of the store database: makes a "replicator" login with its own password and allows it from the
# store network. Safe to run again (it only changes the replicator password).
. (Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) 'common.ps1')
Need-Admin
Clear-Host
Say 'RestoPOS - allow a standby server (run on the MAIN server PC)' 'White'
$pg = Find-Pg
$bin = Join-Path $pg.FullName 'bin'
$env:PGPASSWORD = Plain (Read-Host 'The postgres (database) password of this server' -AsSecureString)
if ((Psql $bin '127.0.0.1' 'select 1').Out -ne '1') { Fail 'That password is wrong, or PostgreSQL is not running.' }
Ok 'Connected'
do {
    $a = Plain (Read-Host 'Choose a password for the standby link (at least 10 characters, letters and digits only)' -AsSecureString)
    $b = Plain (Read-Host 'Type it again' -AsSecureString)
    $bad = $a.Length -lt 10 -or $a -notmatch '^[A-Za-z0-9]+$' -or $a -ne $b
    if ($bad) { Say '   Not the same, too short, or has other characters. Try again.' 'Yellow' }
} while ($bad)
$r = Psql $bin '127.0.0.1' "do `$`$ begin if exists (select 1 from pg_roles where rolname = 'replicator') then alter role replicator with replication login password '$a'; else create role replicator with replication login password '$a'; end if; end `$`$;"
if ($r.Code -ne 0) { Fail "Could not make the replicator login: $($r.Out)" }
Ok 'Login "replicator" ready'
$hba = (Psql $bin '127.0.0.1' 'show hba_file').Out
if (-not (Select-String -Path $hba -Pattern 'RestoPOS standby' -SimpleMatch -Quiet)) {
    Copy-Item $hba "$hba.before-standby" -Force
    Add-Content -Path $hba -Encoding Ascii -Value "`r`n# RestoPOS standby: a standby PC on the store network keeps a live copy`r`nhost    replication    replicator    samenet    scram-sha-256"
    Ok 'Standby PC allowed (pg_hba.conf)'
} else { Ok 'Standby rule already present' }
(Psql $bin '127.0.0.1' 'select pg_reload_conf()') | Out-Null
$ip = (Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -notmatch '^(127\.|169\.254\.)' } | Sort-Object InterfaceMetric | Select-Object -First 1).IPAddress
Say ''
Say "Done. Now on the STANDBY PC run RestoPOS-Setup.bat and choose 3. It asks for this server's address ($ip)" 'White'
Say 'and the standby link password you just chose.' 'White'
Read-Host 'Press Enter to close'
