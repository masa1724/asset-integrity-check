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
. (Join-Path $PSScriptRoot '1_共通処理/AssetReleaseRules.ps1')
. (Join-Path $PSScriptRoot '1_共通処理/Write-ExcelReport.ps1')
. (Join-Path $PSScriptRoot '1_共通処理/InputInformation.ps1')
. (Join-Path $PSScriptRoot '1_共通処理/DifferenceDetails.ps1')
. (Join-Path $PSScriptRoot '1_共通処理/Write-HtmlReport.ps1')
$stagingDirectory=$null;$reportLock=$null
try {
    Write-TaskProgress '比較レポート作成' '設定・比較条件・出力先を確認しています' 1 8
    $locations=Get-ToolLocations
    if(-not $ConfigDirectory){$ConfigDirectory=$locations.Config};if(-not $ReportDirectory){$ReportDirectory=$locations.Report}
    $ReportDirectory=[IO.Path]::GetFullPath($ReportDirectory)
    Assert-DifferenceDirectory $ReportDirectory
    $ReportDirectory=(New-Item -ItemType Directory -Force -Path $ReportDirectory).FullName
    $lockPath=Join-Path $ReportDirectory '.comparison.lock'
    try{$reportLock=[IO.FileStream]::new($lockPath,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None,4096,[IO.FileOptions]::DeleteOnClose)}
    catch [IO.IOException]{if(($_.Exception.HResult -band 65535) -in @(32,33)){throw 'A comparison is already running for this output directory.'};throw}
    $profiles=@(Get-TargetConfigs $ConfigDirectory);$known=@($profiles|ForEach-Object{$_.Name})
    if(-not $Environment){$Environment=$known}
    foreach($name in $Environment){if($name -cnotin $known){throw "Unknown report environment: $name"}}
    $archiveSpecs=@();$archiveOwners=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    $localConfigPath=Join-Path $ConfigDirectory 'LOCAL.psd1';$localConfig=$null;$expectedArchivePlan=''
    if(Test-Path -LiteralPath $localConfigPath){
        $localConfig=Import-EnvironmentConfigData $localConfigPath;$archiveSpecs=@(Get-ArchiveFileSpecs $localConfig)
        $expectedArchivePlan=Get-CollectionPlanId (Get-InspectionPlan $localConfig $ConfigDirectory)
        foreach($spec in $archiveSpecs){$archiveOwners.Add(($spec.Kind+'|'+(Get-HexKey $spec.Name)),$spec)}
    }
    $profilePolicies=@{};foreach($profile in $profiles){$profilePolicies[$profile.Name]=Get-EnvironmentAssetPolicies $profile.Config}
    $releasePlan=Get-AssetReleasePlan $localConfig $archiveSpecs
    $localAliases=Get-ReferenceAssetAliases $localConfig
    $expectedMarkers=Get-ExpectedS3Markers $localConfig
    foreach($mapping in $releasePlan.Mappings){
        if($mapping.Environment -cnotin $known){
            $setting=if($mapping.Kind -ceq 'F'){'Compare_FileSets'}else{'Compare_S3Sets'}
            throw "No environment config matches '$($mapping.Environment)' in $setting.$($mapping.Id).PathMapping. Check the environment ID and its config in '$ConfigDirectory'."
        }
        if($mapping.Environment -cin $Environment -and -not (Test-AssetInCollectionScope $profilePolicies[$mapping.Environment] $mapping.Scope $mapping.TargetName -Logical)){
            throw "PathMapping destination is outside the collection scope: $($mapping.Environment) / $($mapping.TargetName)"
        }
    }
    if(-not $profiles.Count){throw 'No target environment configs found.'}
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
    Write-TaskProgress '比較レポート作成' 'ローカルの比較元を準備しています' 2 8
    if($CollectReference){
        if($ReferenceDirectory){throw 'Choose either local collection or an existing reference directory.'}
        . (Join-Path $PSScriptRoot 'Collect-LocalInputs.ps1')
        if(Collect-LocalInputs $ConfigDirectory $snapshotDirectory){$ReferenceDirectory=$snapshotDirectory}
    }
    $reference=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    $rawReference=@{};$refMeta=$null;$refSnapshot=$null;$inputs=@();$planId='';$refPolicies=@{}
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
        $capturedReleaseRules=if($refMeta.PSObject.Properties['ReleaseRulesSHA256']){$refMeta.ReleaseRulesSHA256}else{''}
        if(($capturedReleaseRules -or $releasePlan.HasAliases) -and $capturedReleaseRules -cne $releasePlan.Signature){throw 'Exclude or PathMapping settings changed, or PathAliases changed since this LOCAL snapshot. Collect LOCAL again.'}
        $refSnapshot=Read-SnapshotRecords $document.RecordLines $releasePlan.BodySources $localAliases
        if($refSnapshot.Records.Where({$_.Kind -ceq 'R'},'First').Count){throw 'Unexpected Linux directory record in local snapshot.'}
        $refPolicies=Get-SnapshotAssetPolicies $refSnapshot
        foreach($key in $localAliases.Keys){
            if($refPolicies.ContainsKey($key)){$refPolicies[$key].Aliases=$localAliases[$key].Aliases}
        }
        Convert-SnapshotAssetAliases $refSnapshot $localAliases 'LOCAL'
        if($localConfig){Set-ExpectedS3Markers $refSnapshot $expectedMarkers}
        $refSnapshot=Expand-SnapshotArchives $refSnapshot $releasePlan.ReferenceArchives $true
        $rawReference=Get-SnapshotAssets $refSnapshot
        foreach($key in $rawReference.Keys){
            $asset=$rawReference[$key];$owner=Get-ReleaseAssetOwner $key $asset
            if($releasePlan.Excluded.Contains($owner)){continue}
            if($owner -cne $key -and (-not $archiveOwners.ContainsKey($owner) -or -not $archiveOwners[$owner].UseReference)){continue}
            $reference.Add($key,$asset)
        }
        foreach($mapping in $releasePlan.Mappings){
            if($mapping.Environment -cin $Environment -and $mapping.Scope -in $refMeta.Scopes -and -not $rawReference.ContainsKey($mapping.SourceKey)){
                throw "PathMapping source is missing from the LOCAL snapshot: $($mapping.Id)/$($mapping.From). Collect LOCAL again."
            }
        }
        $planId=[string]$refMeta.PlanId
        $inputs+=@(Get-InputInformation $refSnapshot 'LOCAL')
    }elseif($expectedMarkers.Count){
        $refSnapshot=Read-SnapshotRecords @()
        Set-ExpectedS3Markers $refSnapshot $expectedMarkers
        $rawReference=Get-SnapshotAssets $refSnapshot
        foreach($key in $rawReference.Keys){$reference.Add($key,$rawReference[$key])}
    }
    Write-TaskProgress '比較レポート作成' '各環境の収集結果を読み込んでいます' 3 8
    $snapshots=@{};$assets=@{};$scopeFor=@{D='ddl';M='data';T='data';L='data';F='files';R='files';S='s3';Z='s3'}
    $resultNumber=0
    foreach($path in $Results){
        $resultNumber++
        Write-TaskProgress '収集結果の読込' ([IO.Path]::GetFileName($path)) $resultNumber $Results.Count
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
        $configuredPolicies=$profilePolicies[$name]
        $snapshot=Read-SnapshotRecords $document.RecordLines -AssetPolicies $configuredPolicies
        $policies=Get-SnapshotAssetPolicies $snapshot
        Assert-SnapshotAssetPolicies $policies $configuredPolicies $name
        foreach($record in $snapshot.Records){
            if($record.Kind -eq 'I'){continue}
            if($scopeFor[$record.Kind] -notin $scopes){throw "Unexpected scope in result: $name"}
            if($record.Kind -ceq 'R' -and -not $fileDirectoriesCollected){throw "Directory records without directory collection metadata: $name"}
            if(-not (Test-AssetInCollectionScope $configuredPolicies $scopeFor[$record.Kind] $record.Name)){throw "Collected asset is outside its captured root or collection scope: $name / $($record.Name)"}
        }
        Convert-SnapshotAssetAliases $snapshot $configuredPolicies $name
        $modifiedTimes=$snapshot.ModifiedTimes
        Write-TaskProgress '収集結果の読込' ("{0}: JAR・ZIPの内部ファイルを確認しています" -f $name) $resultNumber $Results.Count
        $snapshot=Expand-SnapshotArchives $snapshot $archiveSpecs
        $snapshots[$name]=[pscustomobject]@{Timestamp=$timestamp;Scopes=$scopes;Snapshot=$snapshot;Policies=$configuredPolicies;ModifiedTimes=$modifiedTimes;FileDirectoriesCollected=$fileDirectoriesCollected};$assets[$name]=Get-SnapshotAssets $snapshot
        $inputs+=@(Get-InputInformation $snapshot $profile.Name)
        Write-CollectionDestinationWarnings $snapshot $profile.Config
    }
    if($snapshots.Count+[int]($null -ne $refMeta) -lt 2){
        $canCheckMarker=$false
        if($snapshots.Count -eq 1 -and $expectedMarkers.Count){
            $capture=@($snapshots.Values)[0]
            $canCheckMarker='s3' -in $capture.Scopes -and @($expectedMarkers.Values | Where-Object {
                Test-AssetInCollectionScope $capture.Policies 's3' $_.Name
            } | Select-Object -First 1).Count -gt 0
        }
        if(-not $canCheckMarker){throw 'At least two collected sources are required, or one collected environment in scope of a configured S3 marker.'}
    }
    Write-TaskProgress '比較レポート作成' '資材ごとの一致・不一致を判定しています' 4 8
    $keys=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach($key in $reference.Keys){[void]$keys.Add($key)};foreach($map in $assets.Values){foreach($key in $map.Keys){[void]$keys.Add($key)}}
    $mappedAssets=Get-PathMappedComparisonAssets $releasePlan $rawReference $archiveOwners
    foreach($key in $mappedAssets.Keys){[void]$keys.Add($key)}
    $configuredAssets=@{}
    foreach($owner in $archiveOwners.Keys){
        $spec=$archiveOwners[$owner];$scope=if($spec.Kind -eq 'F'){'files'}else{'s3'}
        $configuredAssets[$owner]=[pscustomobject]@{Category=$spec.Type;Name=$spec.Name;SourceName=$spec.Name;Scope=$scope}
        if($releasePlan.Sources.Contains($owner)){continue}
        $applicable=@($snapshots.Values|Where-Object{$scope -in $_.Scopes -and (Test-AssetInCollectionScope $_.Policies $scope $spec.Name -Logical)}).Count -gt 0 -or ($refMeta -and $spec.UseReference -and $scope -in $refMeta.Scopes -and (Test-AssetInCollectionScope $refPolicies $scope $spec.Name -Logical))
        if($applicable){[void]$keys.Add($owner)}
    }
    $directoryPlan=Get-PlannedFileDirectories $reference $releasePlan
    $directoryCaptures=@($snapshots.Values|Where-Object{$_.FileDirectoriesCollected})
    foreach($key in $directoryPlan.Keys){
        $name=$directoryPlan[$key].Name
        if($releasePlan.Excluded.Contains($key) -or -not (Test-FileDirectoryReference $refPolicies $name)){continue}
        if($directoryCaptures.Where({Test-AssetInCollectionScope $_.Policies 'files' $name},'First').Count){[void]$keys.Add($key)}
    }
    $items=@(
        Get-AssetComparisonItems ($keys.Where({-not $_.StartsWith('R|',[StringComparison]::Ordinal)})) $reference $rawReference $assets $profiles $releasePlan $mappedAssets $configuredAssets
        Get-DirectoryComparisonItems ($keys.Where({$_.StartsWith('R|',[StringComparison]::Ordinal)})) $assets $directoryPlan $releasePlan $refPolicies
    )
    $rows=@();$different=$false;$uncomparedArchives=0
    $itemNumber=0;$comparisonProgress=@{}
    foreach($item in $items){
        $itemNumber++
        Write-TaskProgress '資材比較' $item.Asset.Name $itemNumber $items.Count -Throttle $comparisonProgress
        $key=$item.TargetKey;$asset=$item.Asset
        $directoryRow=$key.StartsWith('R|',[StringComparison]::Ordinal)
        $useReference=$true;$archiveRow=$false
        if($archiveOwners.ContainsKey($key)){$useReference=$archiveOwners[$key].UseReference;$archiveRow=$true}
        elseif($asset.PSObject.Properties['ArchiveOwner']){$useReference=$asset.UseReference;$archiveRow=$true}
        $sourceName=if($asset.PSObject.Properties['SourceName']){$asset.SourceName}else{$asset.Name}
        $expectedMarker=$expectedMarkers.ContainsKey($key)
        if($expectedMarker){
            $refApplicable=$true
            $hash=$expectedMarkers[$key].Hash
        }elseif($directoryRow){
            $hash=$item.DirectoryReference
            $refApplicable=$hash -cne '（点検対象外）'
        }else{
            $physicalSource=if($item.ReferenceKey -and $rawReference.ContainsKey($item.ReferenceKey)){Get-AssetPhysicalName $rawReference[$item.ReferenceKey]}
            $inLocalScope=if($physicalSource){Test-AssetInCollectionScope $refPolicies $asset.Scope $physicalSource}
                          else{Test-AssetInCollectionScope $refPolicies $asset.Scope $sourceName -Logical}
            if(-not $inLocalScope -and $releasePlan.Excluded.Contains((Get-ReleaseAssetOwner $key $asset))){
                $id=$sourceName.Substring(0,$sourceName.IndexOf('/'))
                $inLocalScope=$refPolicies.ContainsKey($asset.Scope+'|'+$id)
            }
            $refApplicable=$refMeta -and $asset.Scope -in $refMeta.Scopes -and $useReference -and ($item.Environment -or $inLocalScope)
            $hash=if(-not $useReference){'（比較元なし）'}elseif(-not $refMeta -or ($item.Mapping -and $asset.Scope -notin $refMeta.Scopes)){'未収集'}elseif(-not $refApplicable){'（点検対象外）'}elseif($item.ReferenceKey){$rawReference[$item.ReferenceKey].Hash}else{'（なし）'}
        }
        $values=New-Object 'Collections.Generic.List[string]'
        $participants=New-Object 'Collections.Generic.List[string]'
        if($refApplicable){$values.Add($hash);$participants.Add('LOCAL')}
        $present=if($refApplicable -and ($item.ReferenceKey -or ($directoryRow -and $hash -ceq '（あり）'))){1}else{0}
        $displayName=$asset.Name+$(if($item.Environment){'（'+$item.Environment+'）'})
        $row=[ordered]@{Category=$asset.Category;Name=$displayName;AssetName=$asset.Name;SourceName=$sourceName;Key=$item.Key;TargetKey=$key;OwnerKey=(Get-ReleaseAssetOwner $key $asset);ReferenceKey=$item.ReferenceKey;Scope=$asset.Scope;Reference=$hash;EnvironmentHashes=@{};UseReference=$useReference}
        if($expectedMarker){$row.ExpectedMarker=$true}
        $directoryEnvironments=if($directoryRow -and $item.DirectoryEnvironments){,$item.DirectoryEnvironments}
        foreach($profile in $profiles){
            $name=$profile.Name;$scopes=if($snapshots.ContainsKey($name)){$snapshots[$name].Scopes}else{$profile.Scopes}
            if($item.Environment -and $name -cne $item.Environment){$row.EnvironmentHashes[$name]='（点検対象外）';continue}
            if($directoryEnvironments -and -not $directoryEnvironments.Contains($name)){$row.EnvironmentHashes[$name]='（点検対象外）';continue}
            $physicalTarget=if($assets.ContainsKey($name) -and $assets[$name].ContainsKey($key)){Get-AssetPhysicalName $assets[$name][$key]}
            $inScope=if($physicalTarget){Test-AssetInCollectionScope $profilePolicies[$name] $asset.Scope $physicalTarget}
                     else{Test-AssetInCollectionScope $profilePolicies[$name] $asset.Scope $sourceName -Logical}
            if($asset.Scope -notin $scopes -or -not $inScope){$row.EnvironmentHashes[$name]='（点検対象外）';continue}
            if(-not $snapshots.ContainsKey($name) -or ($directoryRow -and -not $snapshots[$name].FileDirectoriesCollected)){$row.EnvironmentHashes[$name]='未収集';continue}
            $value=if(-not $assets[$name].ContainsKey($key)){'（なし）'}elseif($directoryRow){'（あり）'}else{$assets[$name][$key].Hash}
            if($assets[$name].ContainsKey($key)){$present++}
            $row.EnvironmentHashes[$name]=$value;$values.Add($value);$participants.Add($name)
        }
        $row.Status='一致';$row.Reason='';$row.Basis='';$row.BasisHash=''
        if($values.Count -ge 2 -and $present -gt 0){
            $row.Basis=$participants[0];$row.BasisHash=$values[0]
            foreach($value in $values){if($value -cne $values[0]){$row.Status='不一致';$different=$true;break}}
            if($participants.Count -eq 2){$row.Reason=($participants -join '・')+'で比較'}
            elseif($row.Status -eq '不一致'){$row.Reason='基準は'+$row.Basis}
        }else{
            $row.Status='比較不可'
            $row.Reason=if($item.Environment -and $hash -eq '未収集'){'環境別のGit資材が未収集'}elseif($values.Count -eq 1){'比較対象が'+$participants[0]+'のみ'}elseif($values.Count -eq 0){'比較対象が未収集'}elseif($archiveRow){'比較対象のJAR／ZIPが未配置'}else{'比較対象の資材が未配置'}
            if($archiveRow){$uncomparedArchives++}
        }
        $row.Participants=$participants.ToArray()
        $rows+=[pscustomobject]$row
    }
    $order=@{FILE=1;S3=2;'DB(DDL)'=3;'DB(DML)'=4};$rows=@($rows|Sort-Object @{Expression={$order[$_.Category]}},Name)
    $output=Join-Path $stagingDirectory 'comparison.xlsm'
    $maxLines=200
    if($localConfig -and $localConfig.ContainsKey('DiffMaxLines')){if($localConfig.DiffMaxLines -isnot [int]){throw 'Compare_DiffMaxLines must be an integer.'};$maxLines=$localConfig.DiffMaxLines}
    $detailSources=@()
    if($refSnapshot){
        $localScopes=if($refMeta){$refMeta.Scopes}else{@('s3')}
        $localLabel=if($refMeta){'Git正本'}else{'LOCAL設定'}
        $detailSources+=New-DifferenceSource 'LOCAL' $localLabel $refSnapshot $rawReference $localScopes
    }
    foreach($profile in $profiles){
        if(-not $snapshots.ContainsKey($profile.Name)){continue}
        $captured=$snapshots[$profile.Name]
        $detailSources+=New-DifferenceSource $profile.Name $profile.Name $captured.Snapshot $assets[$profile.Name] $captured.Scopes -FileDirectoriesCollected $captured.FileDirectoriesCollected
    }
    $eclipseFolder=if($localConfig){$localConfig['EclipseFolder']}
    Write-TaskProgress '比較レポート作成' '変更箇所の詳細を作成しています' 5 8
    $details=New-DifferenceReport $rows $detailSources $stagingDirectory $maxLines -EclipseFolder $eclipseFolder -ConfigDirectory $ConfigDirectory
    $reportInputs=Get-ComparisonInputs $inputs $profiles $snapshots $profilePolicies $refMeta $localConfig
    $reportInputs.PathMappingRows=@(foreach($mapping in ($releasePlan.Mappings|Where-Object{$_.Environment -cin $known}|Sort-Object Kind,Id,Environment,To)){
        ,@($(if($mapping.Kind -eq 'F'){'FILE'}else{'S3'}),$mapping.Id,$mapping.Environment,$mapping.From,$mapping.To)
    })
    $reportInputs.AliasRows=@(Get-ComparisonAliasRows $detailSources)
    $reportEnvironments=$profiles
    if($refMeta -or $expectedMarkers.Count){$reportEnvironments=@([pscustomobject]@{Name='LOCAL'})+$profiles}
    $assetTimestamps=Get-AssetTimestamps $rows $snapshots $inputs $reportEnvironments
    $createdJst=[DateTime]::UtcNow.AddHours(9)
    Write-TaskProgress '比較レポート作成' 'HTMLレポートを書き出しています' 6 8
    $links=Write-HtmlReport $details $rows $reportEnvironments $reportInputs $assetTimestamps $createdJst
    Write-TaskProgress '比較レポート作成' 'Excelレポートを書き出しています' 7 8
    Write-ExcelReport $output $rows $reportEnvironments $reportInputs $links $assetTimestamps $createdJst
    Write-TaskProgress '比較レポート作成' '出力ファイルを確定しています' 8 8
    [IO.Directory]::Move($stagingDirectory,$runDirectory)
    $stagingDirectory=$null
    Write-TaskProgress '比較レポート作成' ("完了しました: {0} 件" -f $rows.Count) 8 8
    Write-Host "HTML report: $(Join-Path $runDirectory 'diff.html')"
    Write-Host "Excel report: $(Join-Path $runDirectory 'comparison.xlsm')"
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
