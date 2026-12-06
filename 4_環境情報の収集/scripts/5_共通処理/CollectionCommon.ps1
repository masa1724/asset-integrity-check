$collectionRoot=Split-Path $PSScriptRoot -Parent
. (Join-Path $collectionRoot '../../6_共通処理/scripts/Common.ps1')
. (Join-Path $collectionRoot '../../6_共通処理/scripts/Paths.ps1')
. (Join-Path $collectionRoot '../../6_共通処理/scripts/DB/DbSnapshot.ps1')
function Get-CollectionContext([string]$Environment,[string]$ConfigDirectory,[string]$OutputDirectory) {
    if(-not $ConfigDirectory){$ConfigDirectory=(Get-ToolLocations).Config}
    if(-not $Environment){$targets=@(Get-TargetConfigs $ConfigDirectory);if($targets.Count -eq 1){$Environment=$targets[0].Name}else{$Environment=Read-Host 'Environment ID'}}
    $cfg=Read-EnvironmentConfig $ConfigDirectory $Environment
    if($cfg.Role -ne 'Target' -or $cfg.Platform -notin @('Windows','Linux')){throw 'Choose a Target environment.'}
    if(-not $OutputDirectory){$OutputDirectory=Join-Path (Get-ToolLocations).Returned $cfg.Name}
    $local=Import-EnvironmentConfigData (Join-Path $ConfigDirectory 'LOCAL.psd1')
    $plan=Get-InspectionPlan $local $ConfigDirectory
    if(-not @($plan.Schemas).Count){throw 'Configure at least one schema.'}
    return @{Config=$cfg;Plan=$plan;PlanId=(Get-CollectionPlanId $plan);ConfigDirectory=$ConfigDirectory;OutputDirectory=$OutputDirectory}
}
function Get-InputMetadata($Config,$Plan,[string[]]$Scopes) {
    $roots=@{};$s3=@{};$fileRecursive=@{};$s3Recursive=@{};$fileRules=@{};$s3Rules=@{}
    if('files' -in $Scopes){
        foreach($id in $Config.FileRoots.Keys){
            $setting=Get-RootCollectionSetting $Config.FileRoots[$id] FILE
            if(-not $setting.Path.StartsWith('/') -or $setting.Path -eq '/'){throw "Invalid FILE root: $id"}
            $roots[$id]=$setting.Path
            $fileRecursive[$id]=$setting.Recursive
            if($setting.RulesHash){$fileRules[$id]=$setting.RulesHash}
        }
    }
    if('s3' -in $Scopes){
        foreach($id in $Config.S3Roots.Keys){
            $setting=Get-RootCollectionSetting $Config.S3Roots[$id] S3
            if($setting.Path -notmatch '^s3://[^/]+/(.*/)?$'){throw "Invalid S3 root: $id"}
            $s3[$id]=$setting.Path
            $s3Recursive[$id]=$setting.Recursive
            if($setting.RulesHash){$s3Rules[$id]=$setting.RulesHash}
        }
    }
    $info=[ordered]@{Type='Environment';Name=$Config.Name;Server=$Config.Server;Database=$Config.Database;Scopes=$Scopes;Schemas=@($Plan.Schemas);FileRoots=$roots;S3Roots=$s3;FileRecursive=$fileRecursive;S3Recursive=$s3Recursive}
    if($fileRules.Count){$info.FileRulesSHA256=$fileRules}
    if($s3Rules.Count){$info.S3RulesSHA256=$s3Rules}
    if($Plan.ContainsKey('DdlTables')){$info.DdlTables=@($Plan.DdlTables)}
    return $info
}
function Invoke-EnvironmentCollection([string]$Environment,[string]$ConfigDirectory,[string]$OutputDirectory) {
    Write-TaskProgress '環境情報の収集' '設定と収集対象を確認しています'
    $context=Get-CollectionContext $Environment $ConfigDirectory $OutputDirectory
    $cfg=$context.Config;$scopes=@(Get-TargetScopes $cfg)
    $info=Get-InputMetadata $cfg $context.Plan $scopes
    Write-TaskProgress ('環境収集: '+$cfg.Name) 'DDL・DML収集用のSQLを準備しています'
    # Linux uses sqlcmd stderr for progress; Windows writes sqlcmd output directly to a file.
    $sql=Get-CollectionSql $context.Plan -ShowDataProgress:($cfg.Platform -eq 'Linux')
    if($cfg.Platform -eq 'Linux'){return Invoke-LinuxCollection $context $sql $scopes $info}
    $records=@(
        Write-TaskProgress ('環境収集: '+$cfg.Name) 'DB定義を収集しています' 1 3
        Invoke-CheckSql $sql.ddl $cfg.Server $cfg.Database $cfg.User $cfg.Password -TrustServerCertificate $cfg.TrustServerCertificate
        Write-TaskProgress ('環境収集: '+$cfg.Name) 'DB登録済みデータを収集しています' 2 3
        Invoke-CheckSql $sql.data $cfg.Server $cfg.Database $cfg.User $cfg.Password -TrustServerCertificate $cfg.TrustServerCertificate
    )
    $records+=@(New-InfoRecords ('input:'+$cfg.Name) $info)
    New-Item -ItemType Directory -Force -Path $context.OutputDirectory|Out-Null
    $output=Join-Path $context.OutputDirectory ($cfg.Name+'-'+(Get-Date -Format 'yyyyMMdd-HHmmss-fff')+'.zip')
    $header = @(New-SnapshotHeader ([ordered]@{
        Environment = $cfg.Name
        PlanId = $context.PlanId
        Scopes = $scopes
        CollectedUTC = [DateTime]::UtcNow.ToString('o')
    }))
    Write-TaskProgress ('環境収集: '+$cfg.Name) '収集結果をZIPに保存しています' 3 3
    Write-SnapshotZip ($output+'.partial') ($header+$records)
    Move-Item -LiteralPath ($output+'.partial') -Destination $output
    Write-TaskProgress ('環境収集: '+$cfg.Name) '完了しました' 3 3
    Write-Host "SUCCESS: Return $output"
    return $output
}
