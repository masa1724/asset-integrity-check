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
    Write-TaskProgress 'Git資材の取得' '設定を確認しています' 1 3
    if ($Environment -cne 'LOCAL') { throw 'Git資材の取得は LOCAL 環境で実行してください。' }
    $config=Read-EnvironmentConfig $ConfigDirectory $Environment
    if ($config.Role -ne 'Reference' -or $config.Platform -ne 'Windows') { throw 'LOCAL はWindowsの比較元として設定してください。' }
    $syncGit = $null -ne $config['GitSources'] -and @($config['GitSources']).Count -gt 0
    if ($syncGit) {
        Write-TaskProgress 'Git資材の取得' 'リポジトリを同期しています' 2 3
        $results=@(Sync-ManagedGitSources $config $workspace)
        Set-LocalMetadata $ConfigDirectory 'GitSync' $results
    } elseif (-not (Test-DdlTableSelectionEnabled $config)) {
        throw 'Git_Sources を設定してください。既存のGitからDDL対象表を作成する場合は LocalDb_SqlGitRoot と LocalDb_SqlFiles.DDL を設定してください。'
    }
    Write-TaskProgress 'Git資材の取得' 'DDL比較対象テーブル一覧を確認・作成しています' 3 3
    Update-DdlTableSelection $ConfigDirectory $config
    Write-TaskProgress 'Git資材の取得' '完了しました' 3 3
    if ($syncGit) {
        Write-Host 'SUCCESS: Git sources synchronized. Run UpdateLocal if DB SQL changed, then run comparison.'
    } else {
        Write-Host 'SUCCESS: ddl-targets.json generated from the existing Git repository.'
    }
    exit 0
} catch { Write-Error $_ -ErrorAction Continue; exit 2 }
finally { [Console]::OutputEncoding=$previousEncoding }
