# Run on the STANDBY PC (RestoPOS-Setup.bat, option 3). Makes this PC's PostgreSQL a live, read-only
# copy of the main server's store database. If the main server PC ever dies, Promote-Standby.bat
# switches this PC on as the server and the tills move to it by themselves.
# WARNING: any database already on this PC's PostgreSQL is replaced (it is kept as data-old-<date>).
. (Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) 'common.ps1')
Need-Admin
Clear-Host
Say 'RestoPOS - set up this PC as the STANDBY server' 'White'
$pg = Find-Pg
$bin = Join-Path $pg.FullName 'bin'
$svc = Get-Service -Name 'postgresql*' | Sort-Object Name -Descending | Select-Object -First 1
if (-not $svc) { Fail 'The PostgreSQL service was not found.' }
$main = Read-Host 'The MAIN server PC''s address (e.g. 192.168.1.10)'
$env:PGPASSWORD = Plain (Read-Host 'The standby link password (chosen with Enable-Standby-On-Server on the main server)' -AsSecureString)
$test = & (Join-Path $bin 'psql.exe') "host=$main port=5432 user=replicator dbname=postgres replication=database" -X -w -At -c 'IDENTIFY_SYSTEM' 2>&1
if ($LASTEXITCODE -ne 0) { Fail "Cannot reach the main server as replicator: $test" }
Ok 'The main server answers'
$data = Join-Path $pg.FullName 'data'
Say "   This PC's PostgreSQL data folder ($data) will be replaced by a copy of the main server." 'Yellow'
if ((Read-Host '   Type YES to continue') -ne 'YES') { Fail 'Cancelled. Nothing was changed.' }
Stop-Service -Name $svc.Name -Force
$old = "$data-old-$(Get-Date -Format yyyyMMdd-HHmm)"
if (Test-Path $data) { Rename-Item -Path $data -NewName (Split-Path -Leaf $old) }
Say '   Copying the store database from the main server (a few minutes)...'
& (Join-Path $bin 'pg_basebackup.exe') -h $main -p 5432 -U replicator -D $data -R -X stream -P -w
if ($LASTEXITCODE -ne 0) {
    if (Test-Path $data) { Remove-Item $data -Recurse -Force }
    Rename-Item -Path $old -NewName 'data'
    Start-Service -Name $svc.Name
    Fail 'The copy failed; this PC''s database was put back as it was.'
}
& icacls $data /grant 'NT AUTHORITY\NetworkService:(OI)(CI)F' /T /Q | Out-Null
Start-Service -Name $svc.Name
Start-Sleep -Seconds 4
Ok 'Standby running'
Say ''
Say 'Done. This PC now keeps a live copy of the store database (read-only).' 'White'
Say 'On every till: Database (sign-in screen) > pencil > Standby server address = this PC''s address.' 'White'
Say 'If the main server dies: run 3-TOOLS\standby\Promote-Standby.bat on THIS PC.' 'White'
