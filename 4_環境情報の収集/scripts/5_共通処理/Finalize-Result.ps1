param(
    [Parameter(Mandatory)][string]$EncodedPath,
    [Parameter(Mandatory)][string]$OutputPath,
    [Parameter(Mandatory)][string]$ExpectedSHA256
)
$ErrorActionPreference='Stop'
try {
    if ($ExpectedSHA256 -cnotmatch '^[0-9A-F]{64}$' -or -not $OutputPath.EndsWith('.tar.gz',[StringComparison]::OrdinalIgnoreCase)) { throw 'Invalid result identity or extension.' }
    $output=[IO.Path]::GetFullPath($OutputPath)
    if (Test-Path -LiteralPath $output) { throw 'Result already exists.' }
    $bytes=[Convert]::FromBase64String([IO.File]::ReadAllText((Resolve-Path -LiteralPath $EncodedPath)))
    $sha=[Security.Cryptography.SHA256]::Create()
    try { $actual=[BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','') } finally { $sha.Dispose() }
    if ($actual -cne $ExpectedSHA256) { throw 'Returned archive checksum mismatch.' }
    [IO.File]::WriteAllBytes(($output+'.partial'),$bytes)
    Move-Item -LiteralPath ($output+'.partial') -Destination $output
    Remove-Item -LiteralPath $EncodedPath
    exit 0
} catch { Write-Error $_ -ErrorAction Continue; exit 2 }
