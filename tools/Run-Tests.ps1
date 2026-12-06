# RestoPOS - runs the automated tests on this PC.
#  1. App tests (flutter test): module rules, offline sync, licence. No database or internet needed.
#  2. Database tests: makes a separate, empty test database (restopos_test), checks the module
#     rules in the database, then deletes it again. The shop's restopos database is not touched.
# Everything is also written to test_log.txt in the restaurant-pos folder.
$ErrorActionPreference = 'Continue'
$repo = Split-Path $PSScriptRoot -Parent
$log = Join-Path $repo 'test_log.txt'
"RestoPOS tests {0:yyyy-MM-dd HH:mm}" -f (Get-Date) | Set-Content $log
function Say($text, $colour = 'White') { Write-Host $text -ForegroundColor $colour; Add-Content $log $text }

# ---- 1. App tests ---------------------------------------------------------------
$flutter = (Get-Command flutter -ErrorAction SilentlyContinue).Source
if (-not $flutter) { $flutter = 'C:\src\flutter\bin\flutter.bat' }
Say ''
Say 'Part 1 of 2: app tests (about 1 minute)...' 'Cyan'
Push-Location $repo
& $flutter test --reporter expanded 2>&1 | ForEach-Object { "$_" } | ForEach-Object { Add-Content -Path $log -Value $_; Write-Host $_ }
$appOk = ($LASTEXITCODE -eq 0)
Pop-Location
if ($appOk) { Say 'APP TESTS PASSED' 'Green' } else { Say 'APP TESTS FAILED (see above)' 'Red' }

# ---- 2. Database tests ----------------------------------------------------------
Say ''
Say 'Part 2 of 2: database tests' 'Cyan'
$pgRoot = Get-ChildItem -Path (Join-Path $env:ProgramFiles 'PostgreSQL') -Directory -ErrorAction SilentlyContinue |
    Where-Object { Test-Path (Join-Path $_.FullName 'bin\psql.exe') } |
    Sort-Object { [int](($_.Name -split '\.')[0] -replace '\D', '0') } -Descending | Select-Object -First 1
$dbOk = $false
$dbSkipped = $false
if (-not $pgRoot) {
    Say 'PostgreSQL was not found on this PC, so the database tests were skipped (run this on the server PC).' 'Yellow'
} else {
    $psql = Join-Path $pgRoot.FullName 'bin\psql.exe'
    $sec = Read-Host 'Type the postgres password (or just press Enter to skip the database tests)' -AsSecureString
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
    $env:PGPASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
    [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    if (-not $env:PGPASSWORD) { $dbSkipped = $true }
}
if ($pgRoot -and -not $dbSkipped) {
    $common = @('-h', '127.0.0.1', '-p', '5432', '-U', 'postgres', '-w', '-X', '-q')
    & $psql @common -d postgres -c 'drop database if exists restopos_test' -c 'create database restopos_test' 2>&1 | ForEach-Object { "$_" } | ForEach-Object { Add-Content -Path $log -Value $_; Write-Host $_ }
    if ($LASTEXITCODE -ne 0) {
        Say 'Could not make the test database (wrong password, or PostgreSQL not running).' 'Red'
    } else {
        Say 'Setting up the empty test database (about 30 seconds)...'
        & $psql @common -d restopos_test -v ON_ERROR_STOP=1 -f (Join-Path $repo 'tools\local_setup.sql') 2>&1 | Out-Null
        $setupOk = ($LASTEXITCODE -eq 0)
        & $psql @common -d restopos_test -f (Join-Path $repo 'tools\local_disable_rls.sql') 2>&1 | Out-Null
        if (-not $setupOk) {
            Say 'Setting up the test database FAILED.' 'Red'
        } else {
            $dbOk = $true
            foreach ($t in 'modules_db_test.sql', 'floor_plan_db_test.sql', 'sales_extras_db_test.sql') {
                & $psql @common -d restopos_test -f (Join-Path $repo "tools\tests\$t") 2>&1 |
                    ForEach-Object { "$_" } | Where-Object { $_ -match 'ok \d|FAILED|ERROR|PASSED' } |
                    ForEach-Object { $_ -replace '^.*(WARNING|ERROR):\s*', '' } | ForEach-Object { Add-Content -Path $log -Value $_; Write-Host $_ }
                if ($LASTEXITCODE -ne 0) { $dbOk = $false }
            }
        }
        & $psql @common -d postgres -c 'drop database if exists restopos_test' 2>&1 | Out-Null
    }
    $env:PGPASSWORD = $null
    if ($dbOk) { Say 'DATABASE TESTS PASSED' 'Green' } else { Say 'DATABASE TESTS FAILED (see above)' 'Red' }
}
if ($dbSkipped) { Say 'Database tests skipped.' 'Yellow' }

Say ''
if ($appOk -and ($dbOk -or $dbSkipped)) { Say ($(if ($dbSkipped) { 'APP TESTS PASSED (database tests skipped)' } else { 'ALL TESTS PASSED' })) 'Green' } else { Say 'SOME TESTS FAILED - see test_log.txt in the restaurant-pos folder.' 'Red' }
Read-Host 'Press Enter to close'
