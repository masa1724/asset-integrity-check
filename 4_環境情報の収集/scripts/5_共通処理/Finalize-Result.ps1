[CmdletBinding(DefaultParameterSetName='Encoded')]
param(
    [Parameter(Mandatory,ParameterSetName='Encoded')][string]$EncodedPath,
    [Parameter(Mandatory,ParameterSetName='Transcript')][string]$TranscriptPath,
    [Parameter(Mandatory)][string]$OutputPath,
    [Parameter(Mandatory)][string]$ExpectedSHA256,
    [Parameter(Mandatory,ParameterSetName='Transcript')][string]$ExpectedRunId,
    [Parameter(Mandatory,ParameterSetName='Transcript')][string]$ExpectedEnvironment
)
$ErrorActionPreference='Stop'
try {
    if ($ExpectedSHA256 -cnotmatch '^[0-9A-F]{64}$' -or -not $OutputPath.EndsWith('.tar.gz',[StringComparison]::OrdinalIgnoreCase)) { throw 'Invalid result identity or extension.' }
    $output=[IO.Path]::GetFullPath($OutputPath)
    if (Test-Path -LiteralPath $output) { throw 'Result already exists.' }
    $transcript=$PSCmdlet.ParameterSetName -eq 'Transcript'
    if($transcript -and ($ExpectedRunId -cnotmatch '^[a-f0-9]{32}$' -or $ExpectedEnvironment -cnotmatch '^[A-Za-z][A-Za-z0-9_-]*$')){throw 'Invalid collection run or environment identity.'}
    $inputPath=(Resolve-Path -LiteralPath $(if($transcript){$TranscriptPath}else{$EncodedPath})).ProviderPath
    if(-not ('AssetIntegrityTransfer.ResultDecoder' -as [type])){Add-Type -Path (Join-Path $PSScriptRoot 'ResultDecoder.cs')}
    [void][AssetIntegrityTransfer.ResultDecoder]::Restore($inputPath,$output,$ExpectedSHA256,$transcript,$ExpectedRunId,$ExpectedEnvironment)
    Remove-Item -LiteralPath $inputPath
    exit 0
} catch { Write-Error $_ -ErrorAction Continue; exit 2 }
