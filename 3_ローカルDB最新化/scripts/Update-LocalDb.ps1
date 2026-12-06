[CmdletBinding()]
param(
    [string]$Environment='LOCAL',
    [string]$ConfigDirectory
)
if (-not $ConfigDirectory) { $ConfigDirectory=Join-Path $PSScriptRoot '../../1_設定' }
. (Join-Path $PSScriptRoot '../../6_共通処理/scripts/Common.ps1')
. (Join-Path $PSScriptRoot '../../6_共通処理/scripts/Paths.ps1')
. (Join-Path $PSScriptRoot '../../6_共通処理/scripts/Git.ps1')
. (Join-Path $PSScriptRoot 'New-RebuildSql.ps1')
. (Join-Path $PSScriptRoot '../../6_共通処理/scripts/SqlFiles.ps1')
$oldEncoding = [Console]::OutputEncoding
[Console]::OutputEncoding = New-Object Text.UTF8Encoding $false
$temp = $null
try {
    Write-TaskProgress 'ローカルDB最新化' '設定とGitコミットを確認しています' 1 5
    if ($Environment -cne 'LOCAL') { throw 'DB updates are allowed only for -Environment LOCAL.' }
    $cfg = Read-EnvironmentConfig $ConfigDirectory $Environment
    if ($cfg.Platform -ne 'Windows' -or $cfg.Role -ne 'Reference') { throw 'LOCAL must be a Windows reference database.' }
    $hostName = ($cfg.Server -replace '^(tcp:|lpc:)', '').Split('\')[0].Split(',')[0]
    $allowed = @('.', '(local)', '(localdb)', 'localhost', '127.0.0.1', '::1', '[::1]', [Environment]::MachineName)
    if ($hostName -notin $allowed) { throw 'LOCAL Server must refer to this Windows machine.' }
    $rebuildSql = New-RebuildSql $cfg
    $git = Get-GitContext (Resolve-ConfigPath $ConfigDirectory $cfg.GitRoot)
    $scripts = @(Resolve-LocalDbUpdateScripts $git.Root $git.Commit $cfg.UpdateScripts)
    Write-TaskProgress 'ローカルDB最新化' '適用するSQLファイルを検証しています' 2 5
    # Validate all scripts before the first DB write. Execute committed bytes only.
    $prepared = @();$scriptNumber=0;$validationProgress=@{}
    foreach ($script in $scripts) {
        $scriptNumber++
        Write-TaskProgress 'SQL検証' $script.Path $scriptNumber $scripts.Count -Throttle $validationProgress
        $path=$script.Path
        $bytes = Get-GitBlobBytes $git.Root $git.Commit $path
        $reader = New-Object IO.StreamReader (New-Object IO.MemoryStream (,$bytes)), ([Text.Encoding]::UTF8), $true
        try { $text = $reader.ReadToEnd() } finally { $reader.Dispose() }
        # Scripts are trusted application SQL; switching connections / databases is unsupported.
        if ($text -match '(?im)^\s*(?::|!!|USE\b)') { throw "SQLCMD directives and USE are unsupported in local updates: $path" }
        $prepared += [pscustomobject]@{ Path=$path; Bytes=$bytes }
    }
    Set-LocalMetadata $ConfigDirectory 'DbUpdate' @{Status='Updating';GitCommit=$git.Commit;ResolvedScripts=@($prepared|ForEach-Object{$_.Path})}
    $temp = [IO.Path]::GetTempFileName()
    Write-TaskProgress 'ローカルDB最新化' ("比較専用DBを再作成しています: {0}" -f $cfg.Database) 3 5
    [IO.File]::WriteAllText($temp, $rebuildSql, [Text.Encoding]::Unicode)
    $rebuildArgs = @('-S',$cfg.Server,'-d','master','-b','-r','1','-x','-f','65001','-l','30','-t','600','-i',$temp)
    if ($cfg.User) { $rebuildArgs += @('-U',$cfg.User) } else { $rebuildArgs += '-E' }
    Invoke-SqlCommand $rebuildArgs $cfg.User $cfg.Password -TrustServerCertificate $cfg.TrustServerCertificate
    Write-TaskProgress 'ローカルDB最新化' 'DDL・DMLを適用しています' 4 5
    $scriptNumber=0
    foreach ($script in $prepared) {
        $scriptNumber++
        Write-TaskProgress 'SQL適用' $script.Path $scriptNumber $prepared.Count
        [IO.File]::WriteAllBytes($temp, $script.Bytes)
        $sqlArgs = @('-S',$cfg.Server,'-d',$cfg.Database,'-b','-r','1','-x','-f','65001','-l','30','-t','600','-i',$temp)
        if ($cfg.User) { $sqlArgs += @('-U',$cfg.User) } else { $sqlArgs += '-E' }
        Invoke-SqlCommand $sqlArgs $cfg.User $cfg.Password -TrustServerCertificate $cfg.TrustServerCertificate
    }
    Write-TaskProgress 'ローカルDB最新化' '適用結果を確認・記録しています' 5 5
    $endGit = Get-GitContext $git.Root
    if ($endGit.Commit -cne $git.Commit) { throw 'Git commit changed during update.' }
    $state = @{Status='Success';GitCommit=$git.Commit;PlanSHA256=(Get-LocalPlanId $cfg);UpdatedUTC=[DateTime]::UtcNow.ToString('o');AppliedScripts=@($prepared|ForEach-Object{$_.Path})}
    Set-LocalMetadata $ConfigDirectory 'DbUpdate' $state
    Write-TaskProgress 'ローカルDB最新化' '完了しました' 5 5
    Write-Host 'SUCCESS: LOCAL database recreated and Git DDL/DML applied. No collection or packaging was performed.'
    exit 0
} catch { Write-Error $_ -ErrorAction Continue; exit 2 }
finally {
    [Console]::OutputEncoding = $oldEncoding
    if ($temp) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
}
