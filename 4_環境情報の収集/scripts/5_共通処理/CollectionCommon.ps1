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
    foreach($key in @('FileSetIds','S3SetIds')){$seen=@{};foreach($id in $plan[$key]){if($id -cnotmatch '^[a-z][a-z0-9_]*$' -or $seen.ContainsKey($id)){throw 'Invalid or duplicate asset ID.'};$seen[$id]=$true}}
    return @{Config=$cfg;Plan=$plan;PlanId=(Get-CollectionPlanId $plan);ConfigDirectory=$ConfigDirectory;OutputDirectory=$OutputDirectory}
}
function Get-InputMetadata($Config,$Plan,[string[]]$Scopes) {
    $roots=@{};$s3=@{};$fileRecursive=@{};$s3Recursive=@{}
    if('files' -in $Scopes){foreach($id in $Plan.FileSetIds){$setting=Get-RootCollectionSetting $Config.FileRoots[$id];$path=$setting.Path;if(-not $path.StartsWith('/') -or $path -eq '/'){throw "Missing or invalid FILE root: $id"};$roots[$id]=$path;$fileRecursive[$id]=$setting.Recursive}}
    if('s3' -in $Scopes){foreach($id in $Plan.S3SetIds){$setting=Get-RootCollectionSetting $Config.S3Roots[$id];$uri=$setting.Path;if($uri -notmatch '^s3://[^/]+/(.*/)?$'){throw "Missing or invalid S3 root: $id"};$s3[$id]=$uri;$s3Recursive[$id]=$setting.Recursive}}
    $info=[ordered]@{Type='Environment';Name=$Config.Name;Server=$Config.Server;Database=$Config.Database;Scopes=$Scopes;Schemas=@($Plan.Schemas);FileRoots=$roots;S3Roots=$s3;FileRecursive=$fileRecursive;S3Recursive=$s3Recursive}
    if($Plan.ContainsKey('DdlTables')){$info.DdlTables=@($Plan.DdlTables)}
    return $info
}
function Invoke-EnvironmentCollection([string]$Environment,[string]$ConfigDirectory,[string]$OutputDirectory) {
    $context=Get-CollectionContext $Environment $ConfigDirectory $OutputDirectory
    $cfg=$context.Config;$scopes=@(Get-TargetScopes $cfg)
    $info=Get-InputMetadata $cfg $context.Plan $scopes
    $sql=Get-CollectionSql $context.Plan
    if($cfg.Platform -eq 'Linux'){return Invoke-LinuxCollection $context $sql $scopes $info}
    $records=@(Invoke-CheckSql $sql.ddl $cfg.Server $cfg.Database $cfg.User $cfg.Password)+@(Invoke-CheckSql $sql.data $cfg.Server $cfg.Database $cfg.User $cfg.Password)
    $records+=@(New-InfoRecords ('input:'+$cfg.Name) $info)
    New-Item -ItemType Directory -Force -Path $context.OutputDirectory|Out-Null
    $output=Join-Path $context.OutputDirectory ($cfg.Name+'-'+(Get-Date -Format 'yyyyMMdd-HHmmss-fff')+'.zip')
    $header = @(New-SnapshotHeader ([ordered]@{
        Environment = $cfg.Name
        PlanId = $context.PlanId
        Scopes = $scopes
        CollectedUTC = [DateTime]::UtcNow.ToString('o')
    }))
    Write-SnapshotZip ($output+'.partial') ($header+$records)
    Move-Item -LiteralPath ($output+'.partial') -Destination $output
    Write-Host "SUCCESS: Return $output"
    return $output
}
