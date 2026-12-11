[CmdletBinding()]
param(
    [string]$ConfigDirectory,
    [string[]]$Environment,
    [Parameter(Mandatory)][string[]]$Results,
    [string]$ReferenceDirectory,
    [string]$ReportDirectory,
    [switch]$CollectReference,
    [Nullable[bool]]$IncludeLocal
)
. (Join-Path $PSScriptRoot '../../6_共通処理/scripts/Common.ps1')
. (Join-Path $PSScriptRoot '../../6_共通処理/scripts/Paths.ps1')
. (Join-Path $PSScriptRoot '1_共通処理/SnapshotReader.ps1')
. (Join-Path $PSScriptRoot '1_共通処理/ArchiveAssets.ps1')
. (Join-Path $PSScriptRoot '1_共通処理/AssetReleaseRules.ps1')
. (Join-Path $PSScriptRoot '1_共通処理/InputInformation.ps1')
. (Join-Path $PSScriptRoot '1_共通処理/DifferenceDetails.ps1')
. (Join-Path $PSScriptRoot '1_共通処理/Write-HtmlReport.ps1')
. (Join-Path $PSScriptRoot '1_共通処理/EnvironmentSelection.ps1')
$stagingDirectory=$null;$reportLock=$null
try {
    Write-TaskProgress '比較レポート作成' '設定・比較条件・出力先を確認しています' 1 7
    $locations=Get-ToolLocations
    if(-not $ConfigDirectory){$ConfigDirectory=$locations.Config};if(-not $ReportDirectory){$ReportDirectory=$locations.Report}
    $ReportDirectory=[IO.Path]::GetFullPath($ReportDirectory)
    Assert-DifferenceDirectory $ReportDirectory
    $ReportDirectory=(New-Item -ItemType Directory -Force -Path $ReportDirectory).FullName
    $lockPath=Join-Path $ReportDirectory '.comparison.lock'
    try{$reportLock=[IO.FileStream]::new($lockPath,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None,4096,[IO.FileOptions]::DeleteOnClose)}
    catch [IO.IOException]{if(($_.Exception.HResult -band 65535) -in @(32,33)){throw 'この出力先で別の比較処理が実行中です。'};throw}
    $profiles=@(Get-TargetConfigs $ConfigDirectory);$known=@($profiles|ForEach-Object{$_.Name})
    $Environment=@(Select-ComparisonEnvironments $known $Environment)
    $profiles=@($profiles | Where-Object {$_.Name -cin $Environment})
    $selectedResults=@(Select-LatestEnvironmentResults $Results $Environment $known)
    if(-not $selectedResults.Count){throw '選択した環境の収集結果ファイルがありません。'}
    $archiveSpecs=@();$archiveOwners=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    $localConfigPath=Join-Path $ConfigDirectory 'LOCAL.psd1';$localConfig=$null;$expectedArchivePlan='';$textExtensions=@()
    if(Test-Path -LiteralPath $localConfigPath){
        $localConfig=Import-EnvironmentConfigData $localConfigPath;$archiveSpecs=@(Get-ArchiveFileSpecs $localConfig)
        $inspectionPlan=Get-InspectionPlan $localConfig $ConfigDirectory
        $expectedArchivePlan=Get-CollectionPlanId $inspectionPlan
        if($inspectionPlan.ContainsKey('TextExtensions')){$textExtensions=$inspectionPlan.TextExtensions}
        foreach($spec in $archiveSpecs){$archiveOwners.Add(($spec.Kind+'|'+(Get-HexKey $spec.Name)),$spec)}
    }
    $allowedDifferences=Get-AllowedDifferenceRules $localConfig $known $archiveSpecs
    $profilePolicies=@{};foreach($profile in $profiles){$profilePolicies[$profile.Name]=Get-EnvironmentAssetPolicies $profile.Config}
    $releasePlan=Get-AssetReleasePlan $localConfig $archiveSpecs $textExtensions
    $localAliases=Get-ReferenceAssetAliases $localConfig
    $expectedMarkers=Get-ExpectedS3Markers $localConfig
    foreach($mapping in $releasePlan.Mappings){
        if($mapping.Environment -cnotin $known){
            $setting=if($mapping.Kind -ceq 'F'){'Compare_FileSets'}else{'Compare_S3Sets'}
            throw "$setting.$($mapping.Id).PathMapping の環境 '$($mapping.Environment)' に対応する設定がありません。'$ConfigDirectory' の環境IDと設定を確認してください。"
        }
        if($mapping.Environment -cin $Environment -and -not (Test-AssetInCollectionScope $profilePolicies[$mapping.Environment] $mapping.Scope $mapping.TargetName -Logical)){
            throw "PathMapping の配置先が収集範囲外です: $($mapping.Environment) / $($mapping.TargetName)"
        }
    }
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
    Write-TaskProgress '比較レポート作成' 'ローカルの比較元を準備しています' 2 7
    if($CollectReference){
        if($ReferenceDirectory){throw 'ローカル収集と既存の比較元フォルダはどちらか一方を選んでください。'}
        . (Join-Path $PSScriptRoot 'Collect-LocalInputs.ps1')
        if(Collect-LocalInputs $ConfigDirectory $snapshotDirectory -IncludeLocal $IncludeLocal){$ReferenceDirectory=$snapshotDirectory}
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
        if($refMeta.Environment -cne 'LOCAL'){throw 'ローカルの収集結果の環境IDには LOCAL を指定してください。'}
        $capturedReleaseRules=if($refMeta.PSObject.Properties['ReleaseRulesSHA256']){$refMeta.ReleaseRulesSHA256}else{''}
        if(($capturedReleaseRules -or $releasePlan.HasAliases -or $releasePlan.SelectionRoots.Count) -and $capturedReleaseRules -cne $releasePlan.Signature){throw 'LOCALを収集した後に Exclude、PathMapping、PathAliases の設定が変更されています（Includeによる選択も含む）。LOCALを再収集してください。'}
        $bodySources=$releasePlan.BodySources
        if(-not $refMeta.PSObject.Properties['TextExtensions'] -and $releasePlan.Mappings.Count){
            $bodySources=(Get-AssetReleasePlan $localConfig $archiveSpecs @(Get-SnapshotTextExtensions $refMeta)).BodySources
        }
        $refSnapshot=Read-SnapshotRecords $document.RecordLines $bodySources $localAliases -Metadata $refMeta
        $refPolicies=Get-SnapshotAssetPolicies $refSnapshot
        foreach($record in $refSnapshot.Records.Where({$_.Kind -ceq 'R'})){
            $key='R|'+$record.Key
            if(-not $releasePlan.Included.Contains($key) -or $releasePlan.Excluded.Contains($key) -or -not (Test-FileDirectoryReference $refPolicies $record.Name)){
                throw 'ローカルの収集結果に設定範囲外のフォルダレコードが含まれています。'
            }
        }
        foreach($key in $localAliases.Keys){
            if($refPolicies.ContainsKey($key)){$refPolicies[$key].Aliases=$localAliases[$key].Aliases}
        }
        Convert-SnapshotAssetAliases $refSnapshot $localAliases 'LOCAL'
        if($localConfig){Set-ExpectedS3Markers $refSnapshot $expectedMarkers}
        $refSnapshot=Expand-SnapshotArchives $refSnapshot $releasePlan.ReferenceArchives $true -TextExtensions $textExtensions
        $rawReference=Get-SnapshotAssets $refSnapshot
        foreach($key in $rawReference.Keys){
            $asset=$rawReference[$key];$owner=Get-ReleaseAssetOwner $key $asset
            if($releasePlan.Excluded.Contains($owner)){continue}
            if(-not (Test-ReleasePlanInclusion $releasePlan $key $asset)){continue}
            if($owner -cne $key -and (-not $archiveOwners.ContainsKey($owner) -or -not $archiveOwners[$owner].UseReference)){continue}
            $reference.Add($key,$asset)
        }
        foreach($mapping in $releasePlan.Mappings){
            if($mapping.Environment -cin $Environment -and $mapping.Scope -in $refMeta.Scopes -and -not $rawReference.ContainsKey($mapping.SourceKey)){
                throw "LOCALの収集結果に PathMapping の元ファイルがありません: $($mapping.Id)/$($mapping.From)。LOCALを再収集してください。"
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
    Write-TaskProgress '比較レポート作成' '各環境の収集結果を読み込んでいます' 3 7
    $snapshots=@{};$assets=@{};$scopeFor=@{D='ddl';M='data';T='data';L='data';F='files';R='files';S='s3';Z='s3';G='glue'}
    $resultNumber=0
    foreach($selected in $selectedResults){
        $path=$selected.Path
        $resultNumber++
        Write-TaskProgress '収集結果の読込' ([IO.Path]::GetFileName($path)) $resultNumber $selectedResults.Count
        $archiveBytes=$null
        $document=Read-SnapshotDocument (Read-ArchiveSnapshot $path -SnapshotBytes ([ref]$archiveBytes))
        $name=$document.Metadata.Environment
        if($name -cne $selected.Environment -or (Get-SnapshotCollectionTime $document.Metadata) -ne $selected.Time){
            throw "選択後に収集結果ファイルが変更されました: $path"
        }
        $currentPlan=$document.Metadata.PlanId
        if($expectedArchivePlan -and $expectedArchivePlan -cne $currentPlan){throw '収集設定が変更されています。現在のスキーマ・テーブル・比較ID・Compare_ArchiveFiles・Collect_TextExtensions の設定で再収集してください。'}
        if($planId -and $planId -cne $currentPlan){throw '収集条件が一致しません。同じスキーマ・テーブル・比較IDの設定で再収集してください。'};$planId=$currentPlan
        $timestamp=$document.Metadata.CollectedUTC
        $scopes=$document.Metadata.Scopes;$profile=@($profiles|Where-Object{$_.Name -ceq $name})[0]
        $fileDirectoriesCollected=$document.Metadata.PSObject.Properties['FileDirectoriesCollected'] -and $document.Metadata.FileDirectoriesCollected
        foreach($scope in $scopes){if($scope -notin $profile.Scopes){throw "収集結果の範囲が現行設定の対象外です: $name/$scope"}}
        [IO.File]::WriteAllBytes((Join-Path $snapshotDirectory ($name+'_snapshot.txt')),$archiveBytes)
        $archiveBytes=$null
        $configuredPolicies=$profilePolicies[$name]
        $snapshot=Read-SnapshotRecords $document.RecordLines -AssetPolicies $configuredPolicies -Metadata $document.Metadata
        $policies=Get-SnapshotAssetPolicies $snapshot
        Assert-SnapshotAssetPolicies $policies $configuredPolicies $name
        foreach($record in $snapshot.Records){
            if($record.Kind -eq 'I'){continue}
            if($scopeFor[$record.Kind] -notin $scopes){throw "収集結果に想定外の範囲の資材があります: $name"}
            if($record.Kind -ceq 'R' -and -not $fileDirectoriesCollected){throw "フォルダ収集の情報がないのにフォルダレコードが含まれています: $name"}
            if(-not (Test-AssetInCollectionScope $configuredPolicies $scopeFor[$record.Kind] $record.Name)){throw "収集結果の資材が起点または対象範囲の外にあります: $name / $($record.Name)"}
        }
        Convert-SnapshotAssetAliases $snapshot $configuredPolicies $name
        $modifiedTimes=$snapshot.ModifiedTimes
        Write-TaskProgress '収集結果の読込' ("{0}: JAR・ZIPの内部ファイルを確認しています" -f $name) $resultNumber $selectedResults.Count
        $snapshot=Expand-SnapshotArchives $snapshot $archiveSpecs -TextExtensions $textExtensions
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
        $hasCollectionFailure=@(
            foreach($map in $assets.Values){
                $map.Values | Where-Object {$_.PSObject.Properties['CollectionError'] -and $_.CollectionError} | Select-Object -First 1
            }
        ).Count -gt 0
        if(-not ($canCheckMarker -or $hasCollectionFailure)){throw '比較には収集済みの対象が2件以上必要です。S3マーカーを照合する場合は、そのマーカーを収集範囲に含む環境1件で比較できます。'}
    }
    Write-TaskProgress '比較レポート作成' '資材ごとの一致・不一致を判定しています' 4 7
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
    $rows=@();$uncomparedArchives=0
    $itemNumber=0;$comparisonProgress=@{}
    foreach($item in $items){
        $itemNumber++
        Write-TaskProgress '資材比較' $item.Asset.Name $itemNumber $items.Count -Throttle $comparisonProgress
        $key=$item.TargetKey;$asset=$item.Asset
        $directoryRow=$key.StartsWith('R|',[StringComparison]::Ordinal)
        $archiveBody=$archiveOwners.ContainsKey($key)
        $ownerKey=Get-ReleaseAssetOwner $key $asset
        $useReference=$true;$archiveRow=$false
        if($archiveBody){$useReference=$archiveOwners[$key].UseReference;$archiveRow=$true}
        elseif($asset.PSObject.Properties['ArchiveOwner']){$useReference=$asset.UseReference;$archiveRow=$true}
        $archiveErrors=@{};$collectionErrors=@{}
        $sourceName=if($asset.PSObject.Properties['SourceName']){$asset.SourceName}else{$asset.Name}
        $expectedMarker=$expectedMarkers.ContainsKey($key)
        if($asset.Scope -ceq 'glue'){
            $refApplicable=$false
            $hash='（点検対象外）'
        }elseif($expectedMarker){
            $refApplicable=$true
            $hash=$expectedMarkers[$key].Hash
        }elseif($directoryRow){
            $hash=$item.DirectoryReference
            $refApplicable=$hash -cne '（点検対象外）'
        }else{
            $physicalSource=if($item.ReferenceKey -and $rawReference.ContainsKey($item.ReferenceKey)){Get-AssetPhysicalName $rawReference[$item.ReferenceKey]}
            $inLocalScope=if($physicalSource){Test-AssetInCollectionScope $refPolicies $asset.Scope $physicalSource}
                          else{Test-AssetInCollectionScope $refPolicies $asset.Scope $sourceName -Logical}
            if(-not $inLocalScope -and $releasePlan.Excluded.Contains($ownerKey)){
                $id=$sourceName.Substring(0,$sourceName.IndexOf('/'))
                $inLocalScope=$refPolicies.ContainsKey($asset.Scope+'|'+$id)
            }
            $refApplicable=$refMeta -and $asset.Scope -in $refMeta.Scopes -and $useReference -and ($item.Environment -or $inLocalScope)
            $hash=if(-not $useReference){'（比較元なし）'}elseif(-not $refMeta -or ($item.Mapping -and $asset.Scope -notin $refMeta.Scopes)){'未収集'}elseif(-not $refApplicable){'（点検対象外）'}elseif($item.ReferenceKey){$rawReference[$item.ReferenceKey].Hash}else{'（なし）'}
        }
        if($archiveRow -and $refApplicable){
            $referenceOwner=if($item.Mapping){$item.Mapping.SourceKey}else{$ownerKey}
            $readError=$refSnapshot.ArchiveErrors[$referenceOwner]
            if($readError){
                $archiveErrors['LOCAL']=$readError
                if(-not $archiveBody){$hash='比較不可';$refApplicable=$false}
            }
        }
        $values=New-Object 'Collections.Generic.List[string]'
        $participants=New-Object 'Collections.Generic.List[string]'
        if($refApplicable){$values.Add($(if($archiveBody -and $item.ReferenceKey){'（あり）'}else{$hash}));$participants.Add('LOCAL')}
        $present=if($refApplicable -and ($item.ReferenceKey -or ($directoryRow -and $hash -ceq '（あり）'))){1}else{0}
        $displayName=$asset.Name+$(if($item.Environment){'（'+$item.Environment+'）'})
        $row=[ordered]@{Category=$asset.Category;Name=$displayName;AssetName=$asset.Name;SourceName=$sourceName;Key=$item.Key;TargetKey=$key;OwnerKey=$ownerKey;ReferenceKey=$item.ReferenceKey;Scope=$asset.Scope;Reference=$hash;EnvironmentHashes=@{};UseReference=$useReference}
        if($archiveBody){$row.ArchiveBody=$true}
        if($expectedMarker){$row.ExpectedMarker=$true}
        $directoryEnvironments=if($directoryRow -and $item.DirectoryEnvironments){,$item.DirectoryEnvironments}
        foreach($profile in $profiles){
            $name=$profile.Name;$scopes=if($snapshots.ContainsKey($name)){$snapshots[$name].Scopes}else{$profile.Scopes}
            if($item.Environment -and $name -cne $item.Environment){$row.EnvironmentHashes[$name]='（点検対象外）';continue}
            if($directoryEnvironments -and -not $directoryEnvironments.Contains($name)){$row.EnvironmentHashes[$name]='（点検対象外）';continue}
            $physicalTarget=if($assets.ContainsKey($name) -and $assets[$name].ContainsKey($key)){Get-AssetPhysicalName $assets[$name][$key]}
            $inScope=if($physicalTarget){Test-AssetInCollectionScope $profilePolicies[$name] $asset.Scope $physicalTarget}
                     else{Test-AssetInCollectionScope $profilePolicies[$name] $asset.Scope $sourceName -Logical}
            if($asset.Scope -ceq 'glue' -and 'glue' -cin $profile.Scopes -and 'glue' -cnotin $scopes){
                $row.EnvironmentHashes[$name]='未収集'
                continue
            }
            if($asset.Scope -notin $scopes -or -not $inScope){$row.EnvironmentHashes[$name]='（点検対象外）';continue}
            if(-not $snapshots.ContainsKey($name) -or ($directoryRow -and -not $snapshots[$name].FileDirectoriesCollected)){$row.EnvironmentHashes[$name]='未収集';continue}
            $currentAsset=$assets[$name][$key]
            if($currentAsset -and $currentAsset.PSObject.Properties['CollectionError'] -and $currentAsset.CollectionError){
                $collectionErrors[$name]=$currentAsset.CollectionError
                $row.EnvironmentHashes[$name]='取得失敗'
                continue
            }
            if($archiveRow){
                $readError=$snapshots[$name].Snapshot.ArchiveErrors[$ownerKey]
                if($readError){
                    $archiveErrors[$name]=$readError
                    if(-not $archiveBody){$row.EnvironmentHashes[$name]='比較不可';continue}
                }
            }
            $value=if(-not $currentAsset){'（なし）'}elseif($directoryRow){'（あり）'}else{$currentAsset.Hash}
            if($currentAsset){$present++}
            $row.EnvironmentHashes[$name]=$value
            $values.Add($(if($archiveBody -and $currentAsset){'（あり）'}else{$value}));$participants.Add($name)
        }
        if($archiveBody -and $archiveErrors.Count){$row.ArchiveErrors=$archiveErrors}
        $row.Status='一致';$row.Reason='';$row.Basis='';$row.BasisHash=''
        if($values.Count -ge 2 -and ($present -gt 0 -or $archiveBody)){
            $row.Basis=$participants[0];$row.BasisHash=$values[0]
            foreach($value in $values){if($value -cne $values[0]){$row.Status='不一致';break}}
            if($participants.Count -eq 2){$row.Reason=($participants -join '・')+'で比較'}
            elseif($row.Status -eq '不一致'){$row.Reason='基準は'+$row.Basis}
            if($archiveBody){
                if(-not $present){$row.Status='不一致';$row.Reason='比較対象のJAR・ZIPがいずれの収集元にもありません。'}
                elseif($row.Status -eq '一致' -and $archiveErrors.Count){$row.Status='比較不可';$row.Reason='内部ファイルを読み取れないJAR・ZIPがあります。'}
                else{$row.Reason='本体の有無を比較。内部ファイルは別行で表示。'}
            }
        }else{
            $row.Status='比較不可'
            $row.Reason=if($archiveErrors.Count){'内部ファイルを読み取れないJAR・ZIPがあります。'}elseif($item.Environment -and $hash -eq '未収集'){'環境別のGit資材が未収集'}elseif($values.Count -eq 1){'比較対象が'+$participants[0]+'のみ'}elseif($values.Count -eq 0){'比較対象が未収集'}elseif($archiveRow){'比較対象のJAR／ZIPが未配置'}else{'比較対象の資材が未配置'}
        }
        if($collectionErrors.Count){
            $row.Status='不一致'
            $row.Reason=if($asset.Scope -ceq 'glue'){'ジョブ定義の取得に失敗しました。'}else{'ファイルの取得に失敗しました。'}
            $row.CollectionErrors=$collectionErrors
            if(-not $row.Basis -and $participants.Count){
                $row.Basis=$participants[0];$row.BasisHash=$values[0]
            }
        }
        if($archiveRow -and ($row.Status -ceq '比較不可' -or $archiveErrors.Count)){$uncomparedArchives++}
        $row.Participants=$participants.ToArray()
        $rows+=[pscustomobject]$row
    }
    $order=@{FILE=1;S3=2;'DB(DDL)'=3;'DB(DML)'=4;Glue=5};$rows=@($rows|Sort-Object @{Expression={$order[$_.Category]}},Name)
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
    Write-TaskProgress '比較レポート作成' '変更箇所の詳細を作成しています' 5 7
    $details=New-DifferenceReport $rows $detailSources $stagingDirectory -EclipseFolder $eclipseFolder -ConfigDirectory $ConfigDirectory -AllowedDifferences $allowedDifferences -TextExtensions $textExtensions
    $different=$rows.Where({$_.Status -ceq '不一致'},'First').Count -gt 0
    $reportInputs=Get-ComparisonInputs $inputs $profiles $snapshots $profilePolicies $refMeta $localConfig
    $reportInputs.PathMappingRows=@(foreach($mapping in ($releasePlan.Mappings|Where-Object{$_.Environment -cin $Environment}|Sort-Object Kind,Id,Environment,To)){
        ,@($(if($mapping.Kind -eq 'F'){'FILE'}else{'S3'}),$mapping.Id,$mapping.Environment,$mapping.From,$mapping.To)
    })
    $reportInputs.AliasRows=@(Get-ComparisonAliasRows $detailSources)
    $reportInputs.GlueJobAliasRows=@(Get-GlueJobAliasRows $detailSources)
    $reportEnvironments=$profiles
    if($refMeta -or $expectedMarkers.Count){$reportEnvironments=@([pscustomobject]@{Name='LOCAL'})+$profiles}
    $assetTimestamps=Get-AssetTimestamps $rows $snapshots $inputs $reportEnvironments $assets
    $createdJst=[DateTime]::UtcNow.AddHours(9)
    Write-TaskProgress '比較レポート作成' 'HTMLレポートを書き出しています' 6 7
    Write-HtmlReport $details $rows $reportEnvironments $reportInputs $assetTimestamps $createdJst
    Write-TaskProgress '比較レポート作成' '出力ファイルを確定しています' 7 7
    [IO.Directory]::Move($stagingDirectory,$runDirectory)
    $stagingDirectory=$null
    Write-TaskProgress '比較レポート作成' ("完了しました: {0} 件" -f $rows.Count) 7 7
    Write-Host "HTMLレポート: $(Join-Path $runDirectory 'diff.html')"
    if($different){Write-Host '不一致';exit 1};if($uncomparedArchives){Write-Host '比較不可: JAR・ZIPの収集状況や内部ファイルの読込結果をHTMLレポートで確認してください。';exit 2};Write-Host '一致';exit 0
}catch{
    $failure=$_
    if($stagingDirectory){
        try{
            Assert-DifferenceDirectory $ReportDirectory
            Assert-DifferenceDirectory $stagingDirectory
            $stage=Get-Item -LiteralPath $stagingDirectory -Force
            if($stage.Parent.FullName -ne $ReportDirectory -or $stage.Name -cnotmatch '^[0-9]{8}-[0-9]{6}-[0-9]{3}(-[0-9]+)?\.partial$'){
                throw '比較の一時出力先が無効です。'
            }
            if(Get-ChildItem -LiteralPath $stage.FullName -Force -Recurse | Where-Object {$_.Attributes -band [IO.FileAttributes]::ReparsePoint} | Select-Object -First 1){
                throw 'リンクを含む比較出力のため削除を中止しました。'
            }
            Remove-Item -LiteralPath $stage.FullName -Force -Recurse
        }catch{Write-Warning ("未完了の比較結果を削除できません: $stagingDirectory。詳細: "+$_.Exception.Message)}
    }
    Write-Error ('エラー: '+$failure.Exception.Message) -ErrorAction Continue
    exit 2
}
finally{if($reportLock){$reportLock.Dispose()}}
