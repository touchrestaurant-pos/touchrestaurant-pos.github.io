# Shows whether the standby copy is up to date. Run on the main server or on the standby PC.
. (Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) 'common.ps1')
Clear-Host
$pg = Find-Pg
$bin = Join-Path $pg.FullName 'bin'
$env:PGPASSWORD = Plain (Read-Host 'The postgres (database) password' -AsSecureString)
$rec = (Psql $bin '127.0.0.1' 'select pg_is_in_recovery()').Out
if ($rec -eq 't') {
    $lag = (Psql $bin '127.0.0.1' "select coalesce(to_char(now() - pg_last_xact_replay_timestamp(), 'HH24:MI:SS'), 'no sales copied yet')").Out
    Say "This PC is the STANDBY. Last change copied: $lag ago." 'White'
} else {
    $s = (Psql $bin '127.0.0.1' "select string_agg(client_addr::text || ' ' || state || ' (behind ' || coalesce(to_char(replay_lag, 'HH24:MI:SS'), '0') || ')', ', ') from pg_stat_replication").Out
    if ($s) { Say "This PC is the MAIN server. Standby: $s" 'White' } else { Say 'This PC is the MAIN server. No standby is connected.' 'Yellow' }
}
Read-Host 'Press Enter to close'
