[CmdletBinding()]
param([string]$ConfigDirectory,[string[]]$Environment,[Parameter(Mandatory)][string[]]$Results,[string]$ReferenceDirectory,[string]$ReportDirectory)
. (Join-Path $PSScriptRoot '../../6_共通処理/scripts/Common.ps1')
. (Join-Path $PSScriptRoot '../../6_共通処理/scripts/Paths.ps1')
. (Join-Path $PSScriptRoot '1_共通処理/SnapshotReader.ps1')
. (Join-Path $PSScriptRoot '1_共通処理/Write-ExcelReport.ps1')
. (Join-Path $PSScriptRoot '1_共通処理/InputInformation.ps1')
. (Join-Path $PSScriptRoot '1_共通処理/DifferenceDetails.ps1')
$details=$null;$published=$false;$reportLock=$null
try {
    $locations=Get-ToolLocations
    if(-not $ConfigDirectory){$ConfigDirectory=$locations.Config};if(-not $ReportDirectory){$ReportDirectory=$locations.Report}
    New-Item -ItemType Directory -Force -Path $ReportDirectory|Out-Null
    $lockPath=Join-Path ([IO.Path]::GetFullPath($ReportDirectory)) '.comparison.lock'
    try{$reportLock=[IO.FileStream]::new($lockPath,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None,4096,[IO.FileOptions]::DeleteOnClose)}
    catch [IO.IOException]{if(($_.Exception.HResult -band 65535) -in @(32,33)){throw 'A comparison is already running for this output directory.'};throw}
    $profiles=@(Get-TargetConfigs $ConfigDirectory);$known=@($profiles|ForEach-Object{$_.Name})
    if(-not $profiles.Count){throw 'No target environment configs found.'}
    if(-not $Environment){$Environment=$known}
    foreach($name in $Environment){if($name -cnotin $known){throw "Unknown report environment: $name"}}
    $reference=@{};$refMeta=$null;$refSnapshot=$null;$inputs=@();$planId=''
    if($ReferenceDirectory){
        $path=Join-Path $ReferenceDirectory 'baseline.txt'
        if((Get-Sha $path) -cne ([IO.File]::ReadAllText((Join-Path $ReferenceDirectory 'baseline.sha256')).Trim())){throw 'Local baseline checksum mismatch.'}
        $lines=[IO.File]::ReadAllLines($path);if($lines[0] -cne 'V|2'){throw 'Unsupported local snapshot version.'}
        $refSnapshot=Read-SnapshotRecords @($lines|Select-Object -Skip 1);$reference=Get-SnapshotAssets $refSnapshot
        $refMeta=[IO.File]::ReadAllText((Join-Path $ReferenceDirectory 'baseline.json'))|ConvertFrom-Json
        $planId=[string]$refMeta.PlanId
        $inputs+=@(Get-InputInformation $refSnapshot 'LOCAL' $path)
    }
    $snapshots=@{};$assets=@{};$scopeFor=@{D='ddl';M='data';T='data';L='data';F='files';S='s3';Z='s3'}
    foreach($path in $Results){
        $lines=Read-ArchiveSnapshot $path
        if($lines.Count -lt 5 -or $lines[0] -cne 'V|2' -or $lines[1] -cnotmatch '^P\|[0-9A-F]{64}$' -or $lines[2] -cnotmatch '^E\|[A-Za-z][A-Za-z0-9_-]*$' -or $lines[3] -cnotmatch '^C\|ddl,data(,files)?(,s3)?$' -or -not $lines[4].StartsWith('U|')){throw 'Invalid collection header.'}
        $name=$lines[2].Substring(2)
        if($name -cnotin $Environment -or $snapshots.ContainsKey($name)){throw "Unselected or duplicate environment result: $name"}
        $currentPlan=$lines[1].Substring(2)
        if($planId -and $planId -cne $currentPlan){throw 'Collection plans differ. Recollect using the same schema/table/ID plan.'};$planId=$currentPlan
        $timestamp=$lines[4].Substring(2);[void][DateTimeOffset]::Parse($timestamp,[Globalization.CultureInfo]::InvariantCulture)
        $scopes=$lines[3].Substring(2).Split(',');$profile=@($profiles|Where-Object{$_.Name -ceq $name})[0]
        foreach($scope in $scopes){if($scope -notin $profile.Scopes){throw "Collected scope is excluded by current config: $name/$scope"}}
        $snapshot=Read-SnapshotRecords @($lines|Select-Object -Skip 5)
        foreach($record in $snapshot.Records){if($record.Kind -eq 'I'){continue};if($scopeFor[$record.Kind] -notin $scopes){throw "Unexpected scope in result: $name"}}
        $snapshots[$name]=[pscustomobject]@{Timestamp=$timestamp;Scopes=$scopes;Snapshot=$snapshot};$assets[$name]=Get-SnapshotAssets $snapshot
        $inputRows=@(Get-InputInformation $snapshot $name $path);foreach($row in $inputRows){$row.Environment=$profile.DisplayName};$inputs+=$inputRows
    }
    if($snapshots.Count+[int]($null -ne $refMeta) -lt 2){throw 'At least two collected sources are required. A local reference counts as one.'}
    $keys=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach($key in $reference.Keys){[void]$keys.Add($key)};foreach($map in $assets.Values){foreach($key in $map.Keys){[void]$keys.Add($key)}}
    $rows=@();$different=$false
    foreach($key in $keys){
        $asset=if($reference.ContainsKey($key)){$reference[$key]}else{@($assets.Values|Where-Object{$_.ContainsKey($key)})[0][$key]}
        $refApplicable=$refMeta -and $asset.Scope -in $refMeta.Scopes
        $hash=if(-not $refMeta){'未収集'}elseif(-not $refApplicable){'（点検対象外）'}elseif($reference.ContainsKey($key)){$reference[$key].Hash}else{'（なし）'}
        $values=New-Object 'Collections.Generic.List[string]';if($refApplicable){$values.Add($hash)}
        $row=[ordered]@{Category=$asset.Category;Name=$asset.Name;Key=$key;Scope=$asset.Scope;Reference=$hash;EnvironmentHashes=@{}}
        foreach($profile in $profiles){
            $name=$profile.Name;$scopes=if($snapshots.ContainsKey($name)){$snapshots[$name].Scopes}else{$profile.Scopes}
            if($asset.Scope -notin $scopes){$row.EnvironmentHashes[$name]='（点検対象外）';continue}
            if(-not $snapshots.ContainsKey($name)){$row.EnvironmentHashes[$name]='未収集';continue}
            $value=if($assets[$name].ContainsKey($key)){$assets[$name][$key].Hash}else{'（なし）'}
            $row.EnvironmentHashes[$name]=$value;$values.Add($value)
        }
        if($values.Count -ge 2){foreach($value in $values){if($value -cne $values[0]){$different=$true}}}
        $rows+=[pscustomobject]$row
    }
    $order=@{FILE=1;S3=2;'DB(DDL)'=3;'DB(DML)'=4};$rows=@($rows|Sort-Object @{Expression={$order[$_.Category]}},Name)
    $stamps=@([pscustomobject]@{Label='ローカル資材収集';Value=$(if($refMeta){$refMeta.CollectedUTC}else{''})},[pscustomobject]@{Label='LOCAL DB最新化';Value=$(if($refMeta){$refMeta.LocalUpdatedUTC}else{''})})
    if($refMeta -and $refMeta.PSObject.Properties['GitSync']){foreach($item in $refMeta.GitSync){$stamps+=[pscustomobject]@{Label=('Git取得 '+$item.Folder);Value=$item.UpdatedUTC}}}
    foreach($profile in $profiles){$stamps+=[pscustomobject]@{Label=($profile.DisplayName+' 収集');Value=$(if($snapshots.ContainsKey($profile.Name)){$snapshots[$profile.Name].Timestamp}else{''})}}
    $stamps+=[pscustomobject]@{Label='レポート生成';Value=[DateTime]::UtcNow.ToString('o')}
    New-Item -ItemType Directory -Force -Path $ReportDirectory|Out-Null
    $output=Join-Path $ReportDirectory 'comparison.xlsx'
    $maxLines=200;$localConfigPath=Join-Path $ConfigDirectory 'LOCAL.psd1'
    if(Test-Path -LiteralPath $localConfigPath){$localConfig=Import-EnvironmentConfigData $localConfigPath;if($localConfig.ContainsKey('DiffMaxLines')){if($localConfig.DiffMaxLines -isnot [int]){throw 'Compare_DiffMaxLines must be an integer.'};$maxLines=$localConfig.DiffMaxLines}}
    $detailSources=@()
    if($refMeta){$detailSources+=New-DifferenceSource 'LOCAL' 'Git正本' $refSnapshot $reference $refMeta.Scopes}
    foreach($profile in $profiles){if($snapshots.ContainsKey($profile.Name)){$detailSources+=New-DifferenceSource $profile.Name $profile.DisplayName $snapshots[$profile.Name].Snapshot $assets[$profile.Name] $snapshots[$profile.Name].Scopes}}
    $details=New-DifferenceReport $rows $detailSources $ReportDirectory $maxLines
    $summary=@(@{Name='比較判定';Value=$(if($different){'差分あり'}else{'一致（比較可能な行）'})},@{Name='比較条件の識別ハッシュ';Value=$planId},@{Name='比較対象';Value=(@($(if($refMeta){'Git正本'});foreach($profile in $profiles){if($snapshots.ContainsKey($profile.Name)){$profile.DisplayName}}) -join ', ')})
    foreach($item in $summary){$inputs+=[pscustomobject]@{Category='比較処理';Environment='共通';Name=$item.Name;Source='';Branch='';Commit='';Created='';Modified='';Note=$item.Value}}
    $inputs+=[pscustomobject]@{Category='比較処理';Environment='共通';Name='差分詳細の表示上限';Source='';Branch='';Commit='';Created='';Modified='';Note=([string]$maxLines+'行（1資材・比較先あたり、削除行＋追加行）。超過時は参照ファイルを案内')}
    Write-ExcelReport $output $rows $stamps -Environments $profiles -Inputs $inputs -Details $details.Rows.ToArray()
    $published=$true;Complete-DifferenceReport $details
    Write-Host "Excel report: $output"
    if($different){Write-Host 'DIFFERENT';exit 1};Write-Host 'MATCH';exit 0
}catch{$failure=$_;if($details -and -not $published){try{Remove-DifferenceRun $details.Root $details.Run}catch{Write-Warning $_.Exception.Message}};Write-Error $failure -ErrorAction Continue;exit 2}
finally{if($reportLock){$reportLock.Dispose()}}
