# RestoPOS - loads about two months of back-dated TEST data into the restopos database.
# A full backup is made first, so Remove-Test-Data.bat can put the database back exactly as it was.
$ErrorActionPreference = 'Continue'
$pgRoot = Get-ChildItem -Path (Join-Path $env:ProgramFiles 'PostgreSQL') -Directory -ErrorAction SilentlyContinue |
    Where-Object { Test-Path (Join-Path $_.FullName 'bin\psql.exe') } |
    Sort-Object { [int](($_.Name -split '\.')[0] -replace '\D', '0') } -Descending | Select-Object -First 1
if (-not $pgRoot) { Write-Host 'PostgreSQL was not found on this PC. Run this on the server PC.' -ForegroundColor Red; Read-Host 'Press Enter'; exit 1 }
$bin = Join-Path $pgRoot.FullName 'bin'
$sql = Join-Path $PSScriptRoot 'test_data.sql'

Write-Host ''
Write-Host 'This adds TEST sales, accounts, suppliers, deliveries and expenses for the last 60 days.' -ForegroundColor Yellow
Write-Host 'Use it on a test or demo database only - never on a live shop.' -ForegroundColor Yellow
Write-Host ''
$sec = Read-Host 'Type the postgres password' -AsSecureString
$bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
$env:PGPASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
[Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)

$folder = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'RestoPOS Backups'
New-Item -ItemType Directory -Path $folder -Force | Out-Null
$file = Join-Path $folder ('restopos_before-test-data_{0:yyyy-MM-dd_HHmm}.backup' -f (Get-Date))
Write-Host 'Step 1 of 2: backing up the database first...'
& (Join-Path $bin 'pg_dump.exe') -h 127.0.0.1 -p 5432 -U postgres -w -F c -f $file restopos 2>&1 | ForEach-Object { "$_" } | Write-Host
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $file) -or (Get-Item $file).Length -eq 0) {
    Write-Host 'The backup FAILED (wrong password, or PostgreSQL not running). Nothing was changed.' -ForegroundColor Red
    Remove-Item $file -ErrorAction SilentlyContinue
    Read-Host 'Press Enter to close'; exit 1
}
Write-Host ("Backup saved: {0}" -f $file) -ForegroundColor Green

Write-Host 'Step 2 of 2: adding the test data (about 1-3 minutes)...'
& (Join-Path $bin 'psql.exe') -h 127.0.0.1 -p 5432 -U postgres -w -d restopos -X -q -v ON_ERROR_STOP=1 -f $sql 2>&1 |
    ForEach-Object { "$_" } | Where-Object { $_ -notmatch '^\s*(setval|-+|\(1 row\)|\d+)\s*$' } | Write-Host
if ($LASTEXITCODE -eq 0) {
    Write-Host 'DONE. Open RestoPOS (or press Refresh) to see the test data.' -ForegroundColor Green
    Write-Host 'To take it all out again, run Remove-Test-Data.bat.'
} else {
    Write-Host 'Loading FAILED - nothing was added (see the message above).' -ForegroundColor Red
}
Read-Host 'Press Enter to close'
