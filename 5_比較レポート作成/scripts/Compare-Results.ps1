[CmdletBinding()]
param(
    [string]$ConfigDirectory,
    [string[]]$Environment,
    [Parameter(Mandatory)][string[]]$Results,
    [string]$ReferenceDirectory,
    [string]$ReportDirectory,
    [switch]$CollectReference
)
. (Join-Path $PSScriptRoot '../../6_共通処理/scripts/Common.ps1')
. (Join-Path $PSScriptRoot '../../6_共通処理/scripts/Paths.ps1')
. (Join-Path $PSScriptRoot '1_共通処理/SnapshotReader.ps1')
. (Join-Path $PSScriptRoot '1_共通処理/ArchiveAssets.ps1')
. (Join-Path $PSScriptRoot '1_共通処理/Write-ExcelReport.ps1')
. (Join-Path $PSScriptRoot '1_共通処理/InputInformation.ps1')
. (Join-Path $PSScriptRoot '1_共通処理/DifferenceDetails.ps1')
$stagingDirectory=$null;$reportLock=$null
try {
    $locations=Get-ToolLocations
    if(-not $ConfigDirectory){$ConfigDirectory=$locations.Config};if(-not $ReportDirectory){$ReportDirectory=$locations.Report}
    $ReportDirectory=[IO.Path]::GetFullPath($ReportDirectory)
    Assert-DifferenceDirectory $ReportDirectory
    $ReportDirectory=(New-Item -ItemType Directory -Force -Path $ReportDirectory).FullName
    $lockPath=Join-Path $ReportDirectory '.comparison.lock'
    try{$reportLock=[IO.FileStream]::new($lockPath,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None,4096,[IO.FileOptions]::DeleteOnClose)}
    catch [IO.IOException]{if(($_.Exception.HResult -band 65535) -in @(32,33)){throw 'A comparison is already running for this output directory.'};throw}
    $profiles=@(Get-TargetConfigs $ConfigDirectory);$known=@($profiles|ForEach-Object{$_.Name})
    if(-not $profiles.Count){throw 'No target environment configs found.'}
    if(-not $Environment){$Environment=$known}
    foreach($name in $Environment){if($name -cnotin $known){throw "Unknown report environment: $name"}}
    $runStamp=[DateTime]::Now.ToString('yyyyMMdd-HHmmss-fff',[Globalization.CultureInfo]::InvariantCulture)
    $runDirectory=Join-Path $ReportDirectory $runStamp
    $runNumber=2
    while((Test-Path -LiteralPath $runDirectory) -or (Test-Path -LiteralPath ($runDirectory+'.partial'))){
        $runDirectory=Join-Path $ReportDirectory ($runStamp+'-'+$runNumber)
        $runNumber++
    }
    $stagingDirectory=(New-Item -ItemType Directory -Path ($runDirectory+'.partial')).FullName
    $snapshotDirectory=Join-Path $stagingDirectory 'snapshots'
    [void][IO.Directory]::CreateDirectory($snapshotDirectory)
    $localSnapshotName='LOCAL_snapshot.txt'
    if($CollectReference){
        if($ReferenceDirectory){throw 'Choose either local collection or an existing reference directory.'}
        . (Join-Path $PSScriptRoot 'Collect-LocalInputs.ps1')
        if(Collect-LocalInputs $ConfigDirectory $snapshotDirectory){$ReferenceDirectory=$snapshotDirectory}
    }
    $archiveSpecs=@();$archiveOwners=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    $localConfigPath=Join-Path $ConfigDirectory 'LOCAL.psd1';$localConfig=$null;$expectedArchivePlan=''
    if(Test-Path -LiteralPath $localConfigPath){
        $localConfig=Import-EnvironmentConfigData $localConfigPath;$archiveSpecs=@(Get-ArchiveFileSpecs $localConfig)
        $expectedArchivePlan=Get-CollectionPlanId (Get-InspectionPlan $localConfig $ConfigDirectory)
        foreach($spec in $archiveSpecs){$archiveOwners.Add(($spec.Kind+'|'+(Get-HexKey $spec.Name)),$spec)}
    }
    $profilePolicies=@{};foreach($profile in $profiles){$profilePolicies[$profile.Name]=Get-EnvironmentAssetPolicies $profile.Config}
    $reference=@{};$refMeta=$null;$refSnapshot=$null;$inputs=@();$planId='';$refPolicies=@{}
    if($ReferenceDirectory){
        $path=Join-Path $snapshotDirectory $localSnapshotName
        if(-not $CollectReference){
            $sourcePath=Join-Path $ReferenceDirectory $localSnapshotName
            if(-not (Test-Path -LiteralPath $sourcePath -PathType Leaf)){$sourcePath=Join-Path $ReferenceDirectory 'baseline.txt'}
            Copy-Item -LiteralPath $sourcePath -Destination $path
        }
        $document=Read-SnapshotDocument ([IO.File]::ReadAllLines($path))
        $refMeta=$document.Metadata
        if($refMeta.Environment -cne 'LOCAL'){throw 'The local snapshot must identify its environment as LOCAL.'}
        $refSnapshot=Read-SnapshotRecords $document.RecordLines
        if($refSnapshot.Records.Where({$_.Kind -ceq 'R'},'First').Count){throw 'Unexpected Linux directory record in local snapshot.'}
        $refPolicies=Get-SnapshotAssetPolicies $refSnapshot
        $refSnapshot=Expand-SnapshotArchives $refSnapshot $archiveSpecs $true;$reference=Get-SnapshotAssets $refSnapshot
        $planId=[string]$refMeta.PlanId
        $inputs+=@(Get-InputInformation $refSnapshot 'LOCAL' (Join-Path $runDirectory ('snapshots/'+$localSnapshotName)))
    }
    $snapshots=@{};$assets=@{};$scopeFor=@{D='ddl';M='data';T='data';L='data';F='files';R='files';S='s3';Z='s3'}
    foreach($path in $Results){
        $archiveBytes=$null
        $document=Read-SnapshotDocument (Read-ArchiveSnapshot $path -SnapshotBytes ([ref]$archiveBytes))
        $name=$document.Metadata.Environment
        if($name -cnotin $Environment -or $snapshots.ContainsKey($name)){throw "Unselected or duplicate environment result: $name"}
        $currentPlan=$document.Metadata.PlanId
        if($expectedArchivePlan -and $expectedArchivePlan -cne $currentPlan){throw 'Collection settings changed. Recollect with the current schema/table/ID and Compare_ArchiveFiles settings.'}
        if($planId -and $planId -cne $currentPlan){throw 'Collection plans differ. Recollect using the same schema/table/ID plan.'};$planId=$currentPlan
        $timestamp=$document.Metadata.CollectedUTC
        $scopes=$document.Metadata.Scopes;$profile=@($profiles|Where-Object{$_.Name -ceq $name})[0]
        $fileDirectoriesCollected=$document.Metadata.PSObject.Properties['FileDirectoriesCollected'] -and $document.Metadata.FileDirectoriesCollected
        foreach($scope in $scopes){if($scope -notin $profile.Scopes){throw "Collected scope is excluded by current config: $name/$scope"}}
        [IO.File]::WriteAllBytes((Join-Path $snapshotDirectory ($name+'_snapshot.txt')),$archiveBytes)
        $archiveBytes=$null
        $snapshot=Read-SnapshotRecords $document.RecordLines
        $policies=Get-SnapshotAssetPolicies $snapshot
        Assert-SnapshotAssetPolicies $policies $profilePolicies[$name]
        foreach($record in $snapshot.Records){
            if($record.Kind -eq 'I'){continue}
            if($scopeFor[$record.Kind] -notin $scopes){throw "Unexpected scope in result: $name"}
            if($record.Kind -ceq 'R' -and -not $fileDirectoriesCollected){throw "Directory records without directory collection metadata: $name"}
            if(-not (Test-AssetInCollectionScope $policies $scopeFor[$record.Kind] $record.Name)){throw "Collected asset is outside its captured root or Recursive scope: $name / $($record.Name)"}
        }
        $modifiedTimes=$snapshot.ModifiedTimes
        $snapshot=Expand-SnapshotArchives $snapshot $archiveSpecs
        $snapshots[$name]=[pscustomobject]@{Timestamp=$timestamp;Scopes=$scopes;Snapshot=$snapshot;Policies=$policies;ModifiedTimes=$modifiedTimes;FileDirectoriesCollected=$fileDirectoriesCollected};$assets[$name]=Get-SnapshotAssets $snapshot
        $inputRows=@(Get-InputInformation $snapshot $name $path -FileDirectoriesCollected $fileDirectoriesCollected);foreach($row in $inputRows){$row.Environment=$profile.Name};$inputs+=$inputRows
    }
    if($snapshots.Count+[int]($null -ne $refMeta) -lt 2){throw 'At least two collected sources are required. A local reference counts as one.'}
    $keys=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach($key in $reference.Keys){[void]$keys.Add($key)};foreach($map in $assets.Values){foreach($key in $map.Keys){[void]$keys.Add($key)}}
    $configuredAssets=@{}
    foreach($owner in $archiveOwners.Keys){
        $spec=$archiveOwners[$owner];$scope=if($spec.Kind -eq 'F'){'files'}else{'s3'}
        $configuredAssets[$owner]=[pscustomobject]@{Category=$spec.Type;Name=$spec.Name;SourceName=$spec.Name;Scope=$scope}
        $applicable=@($snapshots.Values|Where-Object{$scope -in $_.Scopes -and (Test-AssetInCollectionScope $_.Policies $scope $spec.Name)}).Count -gt 0 -or ($refMeta -and $spec.UseReference -and $scope -in $refMeta.Scopes -and (Test-AssetInCollectionScope $refPolicies $scope $spec.Name))
        if($applicable){[void]$keys.Add($owner)}
    }
    $rows=@();$different=$false;$uncomparedArchives=0
    foreach($key in $keys){
        $directoryRow=$key.StartsWith('R|',[StringComparison]::Ordinal)
        $maps=@($assets.Values|Where-Object{$_.ContainsKey($key)})
        $asset=if($reference.ContainsKey($key)){$reference[$key]}elseif($maps.Count){$maps[0][$key]}else{$configuredAssets[$key]}
        $useReference=$true;$archiveRow=$false
        if($archiveOwners.ContainsKey($key)){$useReference=$archiveOwners[$key].UseReference;$archiveRow=$true}
        elseif($asset.PSObject.Properties['ArchiveOwner']){$useReference=$asset.UseReference;$archiveRow=$true}
        $sourceName=if($asset.PSObject.Properties['SourceName']){$asset.SourceName}else{$asset.Name}
        $refApplicable=-not $directoryRow -and $refMeta -and $asset.Scope -in $refMeta.Scopes -and $useReference -and (Test-AssetInCollectionScope $refPolicies $asset.Scope $sourceName)
        $hash=if($directoryRow){'（点検対象外）'}elseif(-not $useReference){'（比較元なし）'}elseif(-not $refMeta){'未収集'}elseif(-not $refApplicable){'（点検対象外）'}elseif($reference.ContainsKey($key)){$reference[$key].Hash}else{'（なし）'}
        $values=New-Object 'Collections.Generic.List[string]';if($refApplicable){$values.Add($hash)}
        $present=if($refApplicable -and $reference.ContainsKey($key)){1}else{0}
        $row=[ordered]@{Category=$asset.Category;Name=$asset.Name;SourceName=$sourceName;Key=$key;Scope=$asset.Scope;Reference=$hash;EnvironmentHashes=@{};UseReference=$useReference}
        foreach($profile in $profiles){
            $name=$profile.Name;$scopes=if($snapshots.ContainsKey($name)){$snapshots[$name].Scopes}else{$profile.Scopes}
            if($asset.Scope -notin $scopes -or -not (Test-AssetInCollectionScope $profilePolicies[$name] $asset.Scope $sourceName)){$row.EnvironmentHashes[$name]='（点検対象外）';continue}
            if(-not $snapshots.ContainsKey($name) -or ($directoryRow -and -not $snapshots[$name].FileDirectoriesCollected)){$row.EnvironmentHashes[$name]='未収集';continue}
            $value=if(-not $assets[$name].ContainsKey($key)){'（なし）'}elseif($directoryRow){'（あり）'}else{$assets[$name][$key].Hash}
            if($assets[$name].ContainsKey($key)){$present++}
            $row.EnvironmentHashes[$name]=$value;$values.Add($value)
        }
        if($values.Count -ge 2){foreach($value in $values){if($value -cne $values[0]){$different=$true}}}
        if($archiveRow -and ($values.Count -lt 2 -or $present -eq 0)){$uncomparedArchives++}
        $rows+=[pscustomobject]$row
    }
    $order=@{FILE=1;S3=2;'DB(DDL)'=3;'DB(DML)'=4};$rows=@($rows|Sort-Object @{Expression={$order[$_.Category]}},Name)
    $stamps=@([pscustomobject]@{Label='ローカル資材収集';Value=$(if($refMeta){$refMeta.CollectedUTC}else{''})},[pscustomobject]@{Label='LOCAL DB最新化';Value=$(if($refMeta){$refMeta.LocalUpdatedUTC}else{''})})
    if($refMeta -and $refMeta.PSObject.Properties['GitSync']){foreach($item in $refMeta.GitSync){$stamps+=[pscustomobject]@{Label=('Git取得 '+$item.Folder);Value=$item.UpdatedUTC}}}
    foreach($profile in $profiles){$stamps+=[pscustomobject]@{Label=($profile.Name+' 収集');Value=$(if($snapshots.ContainsKey($profile.Name)){$snapshots[$profile.Name].Timestamp}else{''})}}
    $stamps+=[pscustomobject]@{Label='レポート生成';Value=[DateTime]::UtcNow.ToString('o')}
    $output=Join-Path $stagingDirectory 'comparison.xlsx'
    $maxLines=200
    if($localConfig -and $localConfig.ContainsKey('DiffMaxLines')){if($localConfig.DiffMaxLines -isnot [int]){throw 'Compare_DiffMaxLines must be an integer.'};$maxLines=$localConfig.DiffMaxLines}
    $detailSources=@()
    if($refMeta){$detailSources+=New-DifferenceSource 'LOCAL' 'Git正本' $refSnapshot $reference $refMeta.Scopes}
    foreach($profile in $profiles){
        if(-not $snapshots.ContainsKey($profile.Name)){continue}
        $captured=$snapshots[$profile.Name]
        $detailSources+=New-DifferenceSource $profile.Name $profile.Name $captured.Snapshot $assets[$profile.Name] $captured.Scopes -FileDirectoriesCollected $captured.FileDirectoriesCollected
    }
    $eclipseFolder=if($localConfig){$localConfig['EclipseFolder']}
    $details=New-DifferenceReport $rows $detailSources $stagingDirectory $maxLines -EclipseFolder $eclipseFolder -ConfigDirectory $ConfigDirectory
    $summary=@(@{Name='比較判定';Value=$(if($different){'差分あり'}elseif($uncomparedArchives){'比較不可のアーカイブあり（収集数不足または全収集元で未配置）'}else{'一致（比較可能な行）'})},@{Name='比較条件の識別ハッシュ';Value=$planId},@{Name='比較対象';Value=(@($(if($refMeta){'Git正本'});foreach($profile in $profiles){if($snapshots.ContainsKey($profile.Name)){$profile.Name}}) -join ', ')})
    foreach($spec in $archiveSpecs){$inputs+=[pscustomobject]@{Category='アーカイブ比較';Environment='共通';Name=$spec.Name;Source='';Branch='';Commit='';Created='';Modified='';Note=($spec.Type+' / '+$(if($spec.UseReference){'Git正本と環境を比較'}else{'環境間で比較（Git正本なし）'}))}}
    if($archiveSpecs.Count){$inputs+=[pscustomobject]@{Category='比較処理';Environment='共通';Name='比較できないアーカイブ行数';Source='';Branch='';Commit='';Created='';Modified='';Note=([string]$uncomparedArchives+'行（比較対象が2つ未満、または対象アーカイブが全収集元に存在しない）')}}
    foreach($item in $summary){$inputs+=[pscustomobject]@{Category='比較処理';Environment='共通';Name=$item.Name;Source='';Branch='';Commit='';Created='';Modified='';Note=$item.Value}}
    $inputs+=[pscustomobject]@{Category='比較処理';Environment='共通';Name='差分詳細の表示上限';Source='';Branch='';Commit='';Created='';Modified='';Note=([string]$maxLines+'行（1資材・比較先あたり、削除行＋追加行）。超過時は参照ファイルを案内')}
    $assetTimestamps=Get-AssetTimestamps $rows $snapshots $inputs $profiles
    Write-ExcelReport $output $rows $stamps -Environments $profiles -Inputs $inputs -Details $details.Rows.ToArray() -AssetTimestamps $assetTimestamps
    [IO.Directory]::Move($stagingDirectory,$runDirectory)
    $stagingDirectory=$null
    Write-Host "Excel report: $(Join-Path $runDirectory 'comparison.xlsx')"
    if($different){Write-Host 'DIFFERENT';exit 1};if($uncomparedArchives){Write-Host 'UNCOMPARABLE: archive comparison requires two applicable sources and an existing archive.';exit 2};Write-Host 'MATCH';exit 0
}catch{
    $failure=$_
    if($stagingDirectory){
        try{
            Assert-DifferenceDirectory $ReportDirectory
            Assert-DifferenceDirectory $stagingDirectory
            $stage=Get-Item -LiteralPath $stagingDirectory -Force
            if($stage.Parent.FullName -ne $ReportDirectory -or $stage.Name -cnotmatch '^[0-9]{8}-[0-9]{6}-[0-9]{3}(-[0-9]+)?\.partial$'){
                throw 'Invalid comparison cleanup path.'
            }
            if(Get-ChildItem -LiteralPath $stage.FullName -Force -Recurse | Where-Object {$_.Attributes -band [IO.FileAttributes]::ReparsePoint} | Select-Object -First 1){
                throw 'Refusing to clean linked comparison output.'
            }
            Remove-Item -LiteralPath $stage.FullName -Force -Recurse
        }catch{Write-Warning ("Could not remove incomplete comparison output: $stagingDirectory. "+$_.Exception.Message)}
    }
    Write-Error $failure -ErrorAction Continue
    exit 2
}
finally{if($reportLock){$reportLock.Dispose()}}
