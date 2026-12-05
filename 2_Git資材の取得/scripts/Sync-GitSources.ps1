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
    $syncGit = $null -ne $config['GitSources'] -and @($config['GitSources']).Count -gt 0
    if ($syncGit) {
        $results=@(Sync-ManagedGitSources $config $workspace)
        Set-LocalMetadata $ConfigDirectory 'GitSync' $results
    } elseif (-not (Test-DdlTableSelectionEnabled $config)) {
        throw 'Configure Git_Sources, or set LocalDb_SqlGitRoot and LocalDb_SqlFiles.DDL to prepare the DDL table selection from an existing repository.'
    }
    Update-DdlTableSelection $ConfigDirectory $config
    if ($syncGit) {
        Write-Host 'SUCCESS: Git sources synchronized. Run UpdateLocal if DB SQL changed, then run comparison.'
    } else {
        Write-Host 'SUCCESS: ddl-targets.json generated from the existing Git repository.'
    }
    exit 0
} catch { Write-Error $_ -ErrorAction Continue; exit 2 }
finally { [Console]::OutputEncoding=$previousEncoding }
