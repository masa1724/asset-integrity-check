[CmdletBinding()]
param([string]$Environment='LOCAL',[string]$ConfigDirectory)
if (-not $ConfigDirectory) { $ConfigDirectory=Join-Path $PSScriptRoot '../../1_設定' }
. (Join-Path $PSScriptRoot '../../6_共通処理/scripts/Common.ps1')
. (Join-Path $PSScriptRoot '../../6_共通処理/scripts/Paths.ps1')
. (Join-Path $PSScriptRoot 'GitSync.ps1')
$workspace=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
$previousEncoding=[Console]::OutputEncoding
[Console]::OutputEncoding=New-Object Text.UTF8Encoding $false
try {
    if ($Environment -cne 'LOCAL') { throw 'Git source synchronization runs only on LOCAL.' }
    $config=Read-EnvironmentConfig $ConfigDirectory $Environment
    if ($config.Role -ne 'Reference' -or $config.Platform -ne 'Windows') { throw 'LOCAL must be a Windows reference config.' }
    $results=@(Sync-ManagedGitSources $config $workspace)
    Set-LocalMetadata $ConfigDirectory 'GitSync' $results
    Update-DdlTableSelection $ConfigDirectory $config -RequireGit
    Write-Host 'SUCCESS: Git sources synchronized. Run UpdateLocal if DB SQL changed, then run comparison.'
    exit 0
} catch { Write-Error $_ -ErrorAction Continue; exit 2 }
finally { [Console]::OutputEncoding=$previousEncoding }
