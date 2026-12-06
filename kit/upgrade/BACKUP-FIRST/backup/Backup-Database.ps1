# RestoPOS - full backup of the restopos database (PostgreSQL custom format, restorable with pgAdmin or pg_restore).
$ErrorActionPreference = 'Continue'
$pgRoot = Get-ChildItem -Path (Join-Path $env:ProgramFiles 'PostgreSQL') -Directory -ErrorAction SilentlyContinue |
    Where-Object { Test-Path (Join-Path $_.FullName 'bin\pg_dump.exe') } |
    Sort-Object { [int](($_.Name -split '\.')[0] -replace '\D', '0') } -Descending | Select-Object -First 1
if (-not $pgRoot) { Write-Host 'PostgreSQL was not found on this PC. Run this on the server PC.' -ForegroundColor Red; Read-Host 'Press Enter'; exit 1 }
$dump = Join-Path $pgRoot.FullName 'bin\pg_dump.exe'

$folder = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'RestoPOS Backups'
New-Item -ItemType Directory -Path $folder -Force | Out-Null
$file = Join-Path $folder ('restopos_{0:yyyy-MM-dd_HHmm}.backup' -f (Get-Date))

$sec = Read-Host 'Type the postgres password' -AsSecureString
$bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
$env:PGPASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
[Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)

Write-Host 'Backing up...'
& $dump -h 127.0.0.1 -p 5432 -U postgres -w -F c -f $file restopos 2>&1 | ForEach-Object { "$_" } | Write-Host
if ($LASTEXITCODE -eq 0 -and (Test-Path $file) -and (Get-Item $file).Length -gt 0) {
    Write-Host ("OK - saved {0} ({1:N1} MB)" -f $file, ((Get-Item $file).Length / 1MB)) -ForegroundColor Green
    Write-Host 'Copy this file to a USB stick or cloud drive so it survives if the PC fails.'
} else {
    Write-Host 'The backup FAILED (wrong password, or PostgreSQL not running).' -ForegroundColor Red
    Remove-Item $file -ErrorAction SilentlyContinue
}
Read-Host 'Press Enter to close'
