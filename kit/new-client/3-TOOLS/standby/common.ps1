# Shared helpers for the standby server scripts.
$ErrorActionPreference = 'Continue'
function Say([string]$m, [string]$c = 'Gray') { Write-Host $m -ForegroundColor $c }
function Ok([string]$m) { Say "   OK  $m" 'Green' }
function Fail([string]$m) { Say ''; Say "STOPPED: $m" 'Red'; Read-Host 'Press Enter to close'; exit 1 }
function Plain([Security.SecureString]$s) {
    $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($s)
    try { [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
}
function Need-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    if (-not ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        Fail 'Start this from its .bat file and choose Yes when Windows asks for permission.'
    }
}
function Find-Pg {
    $pg = Get-ChildItem -Path (Join-Path $env:ProgramFiles 'PostgreSQL') -Directory -ErrorAction SilentlyContinue |
        Where-Object { Test-Path (Join-Path $_.FullName 'bin\psql.exe') } |
        Sort-Object { [int](($_.Name -split '\.')[0] -replace '\D', '0') } -Descending | Select-Object -First 1
    if (-not $pg) { Fail 'PostgreSQL is not installed on this PC. Install PostgreSQL 17 first (same version as the server).' }
    $pg
}
function Psql([string]$Bin, [string]$HostName, [string]$Sql) {
    $out = & (Join-Path $Bin 'psql.exe') -h $HostName -p 5432 -U postgres -d postgres -X -w -At -c $Sql 2>&1
    [pscustomobject]@{ Code = $LASTEXITCODE; Out = (($out | ForEach-Object { "$_" }) -join "`n").Trim() }
}
