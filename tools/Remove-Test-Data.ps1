# RestoPOS - puts the restopos database back exactly as it was before Load-Test-Data.bat ran.
$ErrorActionPreference = 'Continue'
$pgRoot = Get-ChildItem -Path (Join-Path $env:ProgramFiles 'PostgreSQL') -Directory -ErrorAction SilentlyContinue |
    Where-Object { Test-Path (Join-Path $_.FullName 'bin\pg_restore.exe') } |
    Sort-Object { [int](($_.Name -split '\.')[0] -replace '\D', '0') } -Descending | Select-Object -First 1
if (-not $pgRoot) { Write-Host 'PostgreSQL was not found on this PC.' -ForegroundColor Red; Read-Host 'Press Enter'; exit 1 }
$folder = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'RestoPOS Backups'
$file = Get-ChildItem -Path $folder -Filter 'restopos_before-test-data_*.backup' -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $file) { Write-Host 'No "before test data" backup was found in Documents\RestoPOS Backups.' -ForegroundColor Red; Read-Host 'Press Enter'; exit 1 }

Write-Host ''
Write-Host ("This puts the database back to: {0}" -f $file.Name) -ForegroundColor Yellow
Write-Host 'EVERYTHING done since then is removed (test data AND any real sales made after it).' -ForegroundColor Yellow
Write-Host 'Close RestoPOS on every PC first.' -ForegroundColor Yellow
if ((Read-Host 'Type YES to continue') -ne 'YES') { Write-Host 'Nothing was changed.'; Read-Host 'Press Enter'; exit 0 }
$sec = Read-Host 'Type the postgres password' -AsSecureString
$bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
$env:PGPASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
[Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)

Write-Host 'Restoring...'
& (Join-Path $pgRoot.FullName 'bin\pg_restore.exe') -h 127.0.0.1 -p 5432 -U postgres -w -d restopos --clean --if-exists --single-transaction $file.FullName 2>&1 |
    ForEach-Object { "$_" } | Write-Host
if ($LASTEXITCODE -eq 0) {
    Write-Host 'DONE. The database is back as it was. Open RestoPOS again.' -ForegroundColor Green
} else {
    Write-Host 'The restore FAILED - the database was left as it was (see the message above). Is RestoPOS still open somewhere?' -ForegroundColor Red
}
Read-Host 'Press Enter to close'
