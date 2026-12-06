# Run on the STANDBY PC only when the main server PC is broken. Switches this PC on as the server:
# it stops copying and starts taking sales. The tills move to it by themselves within a minute.
# Do NOT switch the old main server back on as a server afterwards: set it up again as the standby.
. (Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) 'common.ps1')
Need-Admin
Clear-Host
Say 'RestoPOS - switch this STANDBY PC on as the MAIN server' 'White'
Say 'Only do this when the main server PC is broken or gone.' 'Yellow'
if ((Read-Host 'Type YES to switch this PC on as the server') -ne 'YES') { Fail 'Cancelled. Nothing was changed.' }
$pg = Find-Pg
$bin = Join-Path $pg.FullName 'bin'
$env:PGPASSWORD = Plain (Read-Host 'The postgres (database) password (the same as on the main server)' -AsSecureString)
$r = Psql $bin '127.0.0.1' 'select pg_is_in_recovery()'
if ($r.Code -ne 0) { Fail "Cannot connect: $($r.Out)" }
if ($r.Out -eq 'f') { Ok 'This PC is already the main server.' }
else {
    $p = Psql $bin '127.0.0.1' 'select pg_promote(true, 60)'
    if ($p.Out -ne 't') { Fail "Switching over failed: $($p.Out)" }
    Ok 'This PC is now the main server'
}
Say ''
Say 'The tills move to this PC by themselves (their database profile has this PC as the standby address).' 'White'
Say 'Tell your RestoPOS supplier, so a new standby can be set up.' 'White'
Read-Host 'Press Enter to close'
