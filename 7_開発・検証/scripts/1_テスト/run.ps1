param([string]$Bash='C:/Program Files/Git/bin/bash.exe')
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
$scripts=$root
. (Join-Path $scripts '6_共通処理/scripts/Common.ps1')
. (Join-Path $scripts '6_共通処理/scripts/Paths.ps1')
. (Join-Path $scripts '5_比較レポート作成/scripts/1_共通処理/SnapshotReader.ps1')
. (Join-Path $PSScriptRoot 'fixtures.ps1')
$testRoot=Join-Path $root ('7_開発・検証/outputs/selftest-'+[Guid]::NewGuid().ToString('N'))
$configs=Join-Path $testRoot '1_設定';$repo=Join-Path $testRoot 'repo'
foreach($dir in @('database/ddl','database/dml','deploy/linux','deploy/s3')){New-Item -ItemType Directory -Force -Path (Join-Path $repo $dir)|Out-Null}
New-Item -ItemType Directory -Path $configs|Out-Null
Write-Utf8 (Join-Path $repo 'database/ddl/refresh.sql') "PRINT 'LOCAL_DDL'; CREATE TABLE dbo.CodeMaster (Code int);"
Write-Utf8 (Join-Path $repo 'database/dml/refresh.sql') "PRINT 'LOCAL_DML';"
foreach($ext in @('sh','json','py','txt','conf','env')){Write-Utf8 (Join-Path $repo ('deploy/linux/app.'+$ext)) ('ORIGINAL_SECRET_'+$ext)}
[IO.File]::WriteAllText((Join-Path $repo 'deploy/linux/empty.txt'),'')
[IO.File]::WriteAllText((Join-Path $repo 'deploy/linux/long.txt'),('日本語とlong line'+"`n")*1600,(New-Object Text.UTF8Encoding $false))
[IO.File]::WriteAllBytes((Join-Path $repo 'deploy/linux/data.bin'),[byte[]]@(0,128,255))
[IO.File]::WriteAllText((Join-Path $repo 'deploy/s3/image.txt'),'blob')
& git -C $repo init --quiet
& git -C $repo config core.autocrlf false
& git -C $repo add .
& git -C $repo -c user.name=SelfTest -c user.email=selftest@example.invalid commit --quiet -m fixture
if($LASTEXITCODE){throw 'Git fixture failed.'}
& git -C $repo remote add origin 'https://example.invalid/team/%E8%B3%87%E6%9D%90.git'
function Write-TestConfig($cfg){[IO.File]::WriteAllText((Join-Path $configs ($cfg.Name+'.psd1')),(ConvertTo-EnvironmentConfigText $cfg),(New-Object Text.UTF8Encoding $true))}
$rejected=$false
try{[void](ConvertFrom-EnvironmentConfig @{Common_DBServer='fixture';Server='fixture'})}catch{$rejected=$true}
if(-not $rejected){throw 'Mixed old/new config keys were accepted.'}
$rejected=$false
try{[void](ConvertFrom-EnvironmentConfig @{Collect_FileEnabld=$true})}catch{$rejected=$true}
if(-not $rejected){throw 'An unknown prefixed config key was silently ignored.'}
$legacy=ConvertFrom-EnvironmentConfig @{Name='LEGACY';Server='localhost';Database='example';User='';Password=''}
if($legacy.Name -cne 'LEGACY'){throw 'Legacy config compatibility failed.'}
$legacyFile=ConvertFrom-EnvironmentConfig @{CollectFS=$true}
if(-not $legacyFile.CollectFILE){throw 'The legacy file-scope key was not normalized.'}
Write-Host 'PASS: prefixed config, ambiguous/unknown key rejection and legacy config compatibility'
$local=Import-EnvironmentConfigData (Join-Path $root '1_設定/LOCAL.example.psd1')
$local.GitRoot=$repo;$local.User='local_reader';$local.Password='local-secret'
$local.TrustServerCertificate=$true
$local.GitSources=@()
$local.FileSets=@(@{Id='app';SourcePath=(Join-Path $repo 'deploy/linux')});$local.S3Sets=@(@{Id='assets';SourcePath=(Join-Path $repo 'deploy/s3');Markers=@('empty/')})
Write-TestConfig $local
& (Join-Path $scripts '2_Git資材の取得/scripts/Sync-GitSources.ps1') -ConfigDirectory $configs *> (Join-Path $testRoot 'ddl-selection.log')
if($LASTEXITCODE){throw 'Could not prepare the DDL selection through Git retrieval.'}
foreach($name in @('CICD','IT1','IT2')){
    $cfg=Import-EnvironmentConfigData (Join-Path $root ('1_設定/'+$name+'.example.psd1'))
    if($name -eq 'CICD'){$cfg.User='ci_reader';$cfg.Password='ci-secret'}
    else{$cfg.User='reader';$cfg.Password="test-quote'"+'$;\\end';$cfg.SshHost='test-linux'}
    $cfg.TrustServerCertificate=$name -ceq 'IT1'
    Write-TestConfig $cfg
}
$tableAssetName='table:[dbo].[CodeMaster]';$sequenceAssetName='sequence:[dbo].[CodeSequence]'
$tableDefinition='{"columns":[{"name":"Code","definition":"'+('x'*12000)+'"}],"foreign_keys":[{"name":"FK_CodeMaster_Parent","referenced_schema":"dbo","referenced_table":"ParentMaster","delete_referential_action_desc":"NO_ACTION","update_referential_action_desc":"NO_ACTION","is_disabled":false,"is_not_trusted":false,"is_not_for_replication":false,"columns":[{"parent_column":"Code","referenced_column":"Code"}]}]}'
$sequenceDefinition='{"type_schema":"sys","type_name":"bigint","precision":19,"scale":0,"start_value":"1","increment_value":"1","minimum_value":"1","maximum_value":"9223372036854775807","is_cycling":false,"is_cached":true,"cache_size":50}'
$global:testDdl=@(New-DbRecord D $tableAssetName $tableDefinition)+@(New-DbRecord D $sequenceAssetName $sequenceDefinition)
$global:testDdl+=@(New-InfoRecords 'table-dates:[dbo].[CodeMaster]' @{Type='DbTable';Table='[dbo].[CodeMaster]';CreatedDate='2026-12-01T10:00:00';ModifiedDate='2026-12-02T11:00:00';TimeBasis='SQL Server local time'})
$global:testData=@(New-DataFixture);$global:testCalls=@();$global:testDb=@{Table=$true;Rows=99;Rebuilds=0};$global:testFail=$false
function global:sqlcmd {
    $inputPath=$args[[Array]::IndexOf($args,'-i')+1];$query=[IO.File]::ReadAllText($inputPath)
    $global:testCalls+=@([pscustomobject]@{Query=$query;Password=$env:SQLCMDPASSWORD;TrustServerCertificate=($args -ccontains '-C')})
    if(-not ($args -contains '-o')){
        if($query.Contains('MATERIAL_CHECK_REBUILD')){$global:testDb.Table=$false;$global:testDb.Rows=0;$global:testDb.Rebuilds++}
        elseif($query.Contains('LOCAL_DDL')){if($global:testDb.Table){throw 'Duplicate CREATE'};$global:testDb.Table=$true}
        elseif($query.Contains('LOCAL_DML')){if($global:testDb.Rows){throw 'Duplicate INSERT'};$global:testDb.Rows=2}
        $global:LASTEXITCODE=if($global:testFail -and $query.Contains('LOCAL_DML')){1}else{0};return
    }
    if($query -cnotmatch '\ASET QUOTED_IDENTIFIER ON;\r?\n'){
        throw 'DB collection SQL must enable QUOTED_IDENTIFIER before running queries.'
    }
    if($query.Contains('WITH NOWAIT')){throw 'Progress diagnostics must stay out of Windows DB collection SQL.'}
    $headers=[Array]::IndexOf($args,'-h')
    $width=[Array]::IndexOf($args,'-y')
    if($headers -lt 0 -or $args[$headers+1] -ne '-1' -or $width -lt 0 -or $args[$width+1] -ne '8000'){
        throw 'DB collection must suppress headers with a compatible output width for snapshot records.'
    }
    $output=$args[[Array]::IndexOf($args,'-o')+1]
    Write-Utf8 $output $(if($query.Contains('sys.tables')){$global:testDdl}else{$global:testData})
    $global:LASTEXITCODE=0
}
$update=Join-Path $scripts '3_ローカルDB最新化/scripts/Update-LocalDb.ps1'
1..2|ForEach-Object{& $update -ConfigDirectory $configs;if($LASTEXITCODE){throw 'Local rebuild failed.'}}
if($global:testDb.Rebuilds -ne 2 -or $global:testDb.Rows -ne 2){throw 'Rebuild repeatability failed.'}
if(@($global:testCalls | Where-Object {-not $_.TrustServerCertificate}).Count){throw 'The LOCAL update did not pass the configured sqlcmd -C.'}
$before=$global:testCalls.Count;$local.Server='remote';Write-TestConfig $local
& $update -ConfigDirectory $configs
if($LASTEXITCODE -ne 2 -or $global:testCalls.Count -ne $before){throw 'Remote DB update was allowed.'}
$local.Server='localhost';Write-TestConfig $local
& $update -ConfigDirectory $configs
. (Join-Path $scripts '5_比較レポート作成/scripts/Collect-LocalInputs.ps1')
$global:testFail=$true
& $update -ConfigDirectory $configs
if($LASTEXITCODE -ne 2){throw 'A failed DML update was reported as successful.'}
$failedMetadata=Read-LocalMetadata (Get-LocalMetadataPath $configs)
if($failedMetadata.DbUpdate.Status -eq 'Success'){throw 'A failed rebuild retained the previous success record.'}
$rejected=$false
try{[void](Collect-LocalInputs $configs (Join-Path $testRoot 'failed-reference'))}catch{$rejected=$true}
if(-not $rejected){throw 'Collection accepted an incomplete DB rebuild.'}
$global:testFail=$false
& $update -ConfigDirectory $configs
if($LASTEXITCODE){throw 'A clean rebuild after failure did not recover.'}
Write-Host 'PASS: dedicated local DB rebuild, repeated execution and remote DB rejection'
# Local folder contents are authoritative even when not committed.
Write-Utf8 (Join-Path $repo 'deploy/linux/app.txt') 'UNCOMMITTED_SOURCE'
$fixtureFileTime=[DateTimeOffset]'2026-12-02T03:04:05Z'
[IO.File]::SetLastWriteTimeUtc((Join-Path $repo 'deploy/linux/app.txt'),$fixtureFileTime.UtcDateTime)
Write-Utf8 (Join-Path $repo 'deploy/linux/untracked.conf') 'UNTRACKED_SOURCE'
. (Join-Path $scripts '5_比較レポート作成/scripts/Collect-LocalInputs.ps1')
Set-LocalMetadata $configs 'GitSync' @([pscustomobject]@{Folder='fixture';Path=$repo;Branch='main';RequestedCommit='HEAD';ActualCommit=(& git -C $repo rev-parse HEAD);UpdatedUTC=[DateTime]::UtcNow.ToString('o')})
$comparison=Join-Path $testRoot 'reference'
[void][IO.Directory]::CreateDirectory($comparison)
$oldMetadata=Join-Path $comparison 'baseline.json'
$oldChecksum=Join-Path $comparison 'baseline.sha256'
$oldSources=Join-Path $comparison 'sources.json'
Write-Utf8 $oldMetadata '{}'
Write-Utf8 $oldChecksum ('0'*64)
Write-Utf8 $oldSources '[]'
$meta=Collect-LocalInputs $configs $comparison
if(-not ($global:testCalls[-2].TrustServerCertificate -and $global:testCalls[-1].TrustServerCertificate)){
    throw 'The LOCAL comparison did not pass the configured sqlcmd -C.'
}
$localDdlQuery=$global:testCalls[-2].Query;$localDataQuery=$global:testCalls[-1].Query
$baselinePath=Join-Path $comparison 'LOCAL_snapshot.txt'
$referenceDocument=Read-SnapshotDocument ([IO.File]::ReadAllLines($baselinePath))
$referenceRecords=$referenceDocument.RecordLines
$reference=Read-SnapshotRecords $referenceRecords
if(Test-Path -LiteralPath $oldSources){throw 'The redundant sources file was left after local collection.'}
$sourceBranch=& git -C $repo symbolic-ref --short HEAD
$sourceCommit=& git -C $repo rev-parse HEAD
foreach($set in @(
    @{Scope='files';Id='app';Folder='deploy/linux'}
    @{Scope='s3';Id='assets';Folder='deploy/s3'}
)){
    $key=$set.Scope+':'+$set.Id
    $record=@($reference.Records|Where-Object{$_.Kind -ceq 'I' -and $_.Name -ceq $key})
    if($record.Count -ne 1){throw "The baseline is missing local source details for $key."}
    $source=[Text.Encoding]::Unicode.GetString($record[0].Body)|ConvertFrom-Json
    if($source.Type -cne 'LocalSource' -or $source.Scope -cne $set.Scope -or $source.Id -cne $set.Id -or
       $source.SourcePath -ne [IO.Path]::GetFullPath((Join-Path $repo $set.Folder)) -or $source.Repository -ne $repo -or
       $source.Branch -cne $sourceBranch -or $source.Commit -cne $sourceCommit -or $source.Recursive -ne $true){
        throw "The baseline is missing some local source details for $key."
    }
}
if(@($reference.Records|Where-Object{$_.Name -eq 'app/untracked.conf'}).Count -ne 1){throw 'Actual untracked files were not collected.'}
$assetMaps=Get-SnapshotAssets $reference
if(@($reference.Records|Where-Object{$_.Name -eq 'app/data.bin' -and $null -ne $_.Body}).Count){throw 'Binary body was collected.'}
Write-Host 'PASS: local collection at comparison time, raw modified/untracked/text/empty/long bytes and hash-only binary'
# Collect Windows directly: no package/inspection preparation or Git access at the target.
$cicdOut=Join-Path $testRoot 'CICD-output'
& (Join-Path $scripts '4_環境情報の収集/scripts/Collect.ps1') -Environment CICD -ConfigDirectory $configs -OutputDirectory $cicdOut
if($LASTEXITCODE){throw 'Windows DB collection failed.'}
if($global:testCalls[-2].TrustServerCertificate -or $global:testCalls[-1].TrustServerCertificate){
    throw 'Windows collection passed sqlcmd -C for an environment where it was disabled.'
}
if($global:testCalls[-2].Query -cne $localDdlQuery -or $global:testCalls[-1].Query -cne $localDataQuery){throw 'Local comparison and environment collection generated different SQL for the same plan.'}
Write-Host 'PASS: local comparison and target collection use identical shared DB snapshot SQL'
$cicdFile=@(Get-ChildItem $cicdOut -Filter '*.zip')[0].FullName
$cicdHeader=(Read-SnapshotDocument (Read-ArchiveSnapshot $cicdFile)).Metadata
if($cicdHeader.Environment -cne 'CICD' -or ($cicdHeader.Scopes -join ',') -cne 'ddl,data'){throw 'CICD environment identity or DB-only scope is wrong.'}
$planId=$cicdHeader.PlanId
$results=@($cicdFile)
# Fixture generation uses target metadata explicitly; comparison no longer imports it.
. (Join-Path $scripts '4_環境情報の収集/scripts/5_共通処理/CollectionCommon.ps1')
function Save-Result([string]$Name,[string[]]$Records,[string]$Scopes='ddl,data,files,s3',[string]$CreatedDate){
    $path=Join-Path $testRoot ($Name+'.zip');if(Test-Path $path){Remove-Item -LiteralPath $path}
    $context=Get-CollectionContext $Name $configs (Join-Path $testRoot ($Name+'-output'))
    $tableInfo=@($global:testDdl|Where-Object{$_ -match '^(I\||B\|I\|)'})
    if($CreatedDate){$tableInfo=@(New-InfoRecords 'table-dates:[dbo].[CodeMaster]' @{Type='DbTable';Table='[dbo].[CodeMaster]';CreatedDate=$CreatedDate;ModifiedDate='2026-12-03T11:00:00';TimeBasis='SQL Server local time'})}
    $Records=@($Records|Where-Object{$_ -notmatch '^(I\||B\|I\|)'})+$tableInfo+@(New-InfoRecords 'environment' (Get-InputMetadata $context.Config $context.Plan $Scopes.Split(',')))
    $header = New-SnapshotHeader ([ordered]@{Environment=$Name;PlanId=$planId;Scopes=$Scopes.Split(',');CollectedUTC=[DateTime]::UtcNow.ToString('o')})
    Write-SnapshotZip $path ($header + $Records)
    return $path
}
$results+=Save-Result IT1 $referenceRecords;$results+=Save-Result IT2 $referenceRecords
$engine=(Get-Process -Id $PID).Path;$reportDir=Join-Path $testRoot 'reports';$report=$null
[void][IO.Directory]::CreateDirectory($reportDir)
function Test-Compare([int]$Expected,[string[]]$Files=$results,[switch]$NoLocal){
    $driver=Join-Path $testRoot 'compare-driver.ps1'
    $quote={param($s) "'"+$s.Replace("'","''")+"'"}
    $code="& "+(& $quote (Join-Path $scripts '5_比較レポート作成/scripts/Compare-Results.ps1'))+' -ConfigDirectory '+(& $quote $configs)+' -Results @('+(@($Files|ForEach-Object{& $quote $_}) -join ',')+') -ReportDirectory '+(& $quote $reportDir)
    if(-not $NoLocal){$code+=' -ReferenceDirectory '+(& $quote $comparison)}
    $logPath=Join-Path $testRoot 'last-compare.log'
    # Capture messages before the parent shell can reformat and wrap native stderr.
    $code+=' *>&1 | ForEach-Object { $_.ToString() } | Set-Content -Encoding UTF8 -LiteralPath '+(& $quote $logPath)
    [IO.File]::WriteAllText($driver,$code+"; exit `$LASTEXITCODE",(New-Object Text.UTF8Encoding $true))
    $previousRuns=@(Get-ChildItem -LiteralPath $reportDir -Directory | Select-Object -ExpandProperty Name)
    & $engine -NoProfile -File $driver
    $rc=$LASTEXITCODE
    if($rc -ne $Expected){throw "Compare expected $Expected, got $rc. See $testRoot/last-compare.log"}
    $newRuns=@(Get-ChildItem -LiteralPath $reportDir -Directory | Where-Object {$_.Name -notin $previousRuns})
    if($Expected -eq 2){
        if($newRuns.Count){throw 'A failed comparison published or left an incomplete run.'}
        return
    }
    if($newRuns.Count -ne 1 -or $newRuns[0].Name -like '*.partial'){
        throw 'Comparison failed to create a separate completed run.'
    }
    $script:report=Join-Path $newRuns[0].FullName 'comparison.xlsm'
    if(-not (Test-Path -LiteralPath $script:report -PathType Leaf)){throw 'The completed run is missing Excel.'}
}
Test-Compare 0
$firstReport=$report
$firstReportHash=Get-Sha $report
$firstRun=Split-Path $firstReport -Parent
if((Split-Path $firstRun -Leaf) -cnotmatch '^[0-9]{8}-[0-9]{6}-[0-9]{3}$' -or (Split-Path $firstRun -Parent) -ne $reportDir -or
   (Get-Sha (Join-Path $firstRun 'snapshots/LOCAL_snapshot.txt')) -cne (Get-Sha $baselinePath)){
    throw 'The baseline and Excel were not saved together in a timestamped run.'
}
if((Test-Path -LiteralPath (Join-Path $firstRun 'diff')) -or @(Get-ReportDifferencePages $firstReport).Count){
    throw 'A matching comparison must produce an empty difference index in diff.html.'
}
foreach($archive in $results){
    $bytes=$null
    $document=Read-SnapshotDocument (Read-ArchiveSnapshot $archive -SnapshotBytes ([ref]$bytes))
    $saved=Join-Path $firstRun ('snapshots/'+$document.Metadata.Environment+'_snapshot.txt')
    if((Get-Sha $saved) -cne (Get-ContentHash $bytes)){throw 'The saved snapshot differs from the collection archive.'}
}
$reportLock=[IO.FileStream]::new((Join-Path $reportDir '.comparison.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None,4096,[IO.FileOptions]::DeleteOnClose)
try{
    Test-Compare 2
    $sqlCallsBefore=$global:testCalls.Count
    $lockedRunLog=Join-Path $testRoot 'locked-workflow.log'
    & (Join-Path $scripts '5_比較レポート作成/scripts/Run-Comparison.ps1') -ConfigDirectory $configs -Results $results -ReportDirectory $reportDir *> $lockedRunLog
    if($LASTEXITCODE -ne 2 -or -not [IO.File]::ReadAllText($lockedRunLog).Contains('A comparison is already running')){
        throw 'The comparison workflow did not reject a second run of the same output directory.'
    }
    if($global:testCalls.Count -ne $sqlCallsBefore -or @(Get-ChildItem -LiteralPath $reportDir -Directory).Count -ne 1){
        throw 'The comparison workflow collected local data before acquiring the lock.'
    }
}finally{$reportLock.Dispose()}
if((Get-Sha $report) -cne $firstReportHash){throw 'A concurrent comparison replaced the published report.'}
if(Test-Path -LiteralPath (Join-Path $reportDir '.comparison.lock')){throw 'The comparison lock was not cleaned up.'}
Write-Host 'PASS: the comparison lock prevents a second run from collecting local data or replacing the report'
$cicdSheet=Read-XlsxXml $report 'xl/worksheets/sheet1.xml'
if($cicdSheet.SelectSingleNode("//*[local-name()='c' and @r='G6']").InnerText -cne 'CICD' -or $cicdSheet.SelectSingleNode("//*[local-name()='c' and @r='G8']").InnerText -cne '対象外'){throw 'CICD report header or excluded FILE scope is wrong.'}
foreach($header in @(@{Cell='I6';Name='IT1'},@{Cell='K6';Name='IT2'})){
    if($cicdSheet.SelectSingleNode("//*[local-name()='c' and @r='$($header.Cell)']").InnerText -cne $header.Name){throw 'A report header did not use Common_EnvironmentId.'}
}
$filter=$cicdSheet.SelectSingleNode("//*[local-name()='autoFilter']")
$dataRows=@($cicdSheet.SelectNodes("//*[local-name()='row' and number(@r)>7]"))
if(-not $dataRows.Count -or -not $filter -or $filter.GetAttribute('ref') -cne ('A7:P'+$dataRows[-1].GetAttribute('r')) -or
    $filter.HasChildNodes -or @($dataRows|Where-Object{$_.GetAttribute('hidden') -in @('1','true')}).Count){
    throw 'The filter must sort the full hash columns together with the visible asset columns and initially show all rows.'
}
$headers=@($cicdSheet.SelectNodes("//*[local-name()='row' and @r='7']/*[local-name()='c']") | ForEach-Object {$_.InnerText})
if(($headers[0..3] -join '/') -cne '区分/資材名/判定/比較状況'){throw 'Category, asset name, decision and comparison details must be separate filterable columns.'}
$categoryColumn=$cicdSheet.SelectSingleNode("//*[local-name()='col' and @min='1' and @max='1']")
if(-not $categoryColumn -or $categoryColumn.GetAttribute('width') -cne '11'){throw 'The report category column has the wrong width.'}
$hiddenColumns=@($cicdSheet.SelectNodes("//*[local-name()='col' and @hidden='1' and @outlineLevel='1']") | ForEach-Object {$_.GetAttribute('min')})
$outline=$cicdSheet.SelectSingleNode("//*[local-name()='outlinePr' and @summaryRight='0']")
$toggle=$cicdSheet.SelectSingleNode("//*[local-name()='col' and @min='12' and @collapsed='1' and not(@hidden)]")
$hashHeaders=@($headers[12..15])
if(($hiddenColumns -join ',') -cne '13,14,15,16' -or -not $outline -or -not $toggle -or
    ($hashHeaders -join ',') -cne 'LOCAL,CICD,IT1,IT2'){
    throw 'The full hashes must start collapsed to the right of the comparison table, in environment order.'
}
$pane=$cicdSheet.SelectSingleNode("//*[local-name()='pane']")
if(-not $pane -or $pane.GetAttribute('state') -cne 'frozen' -or $pane.GetAttribute('xSplit') -cne '4' -or
    $pane.GetAttribute('ySplit') -cne '7' -or $pane.GetAttribute('topLeftCell') -cne 'E8'){
    throw 'The asset identity, decision, comparison details and headers must remain visible when scrolling.'
}
$categories=@(Get-ReportRows $report|Where-Object{$_.Index -gt 1}|Select-Object -ExpandProperty A -Unique)
foreach($category in @('FILE','S3','DB(DDL)','DB(DML)')){if($category -cnotin $categories){throw 'A report category does not use the canonical physical name.'}}
if(@($categories|Where-Object{$_ -cnotin @('FILE','S3','DB(DDL)','DB(DML)')}).Count){throw 'An unexpected category was written to the report.'}
$book=Read-XlsxXml $report 'xl/workbook.xml'
if((@($book.SelectNodes("//*[local-name()='sheet']")|ForEach-Object{$_.GetAttribute('name')}) -join ',') -cne '比較結果,比較に使ったデータ'){throw 'The report sheets are missing or out of order.'}
if(@(Get-ReportDifferencePages $report).Count){throw 'Equal assets have difference links.'}
$inputSheet=Read-XlsxXml $report 'xl/worksheets/sheet2.xml'
if($inputSheet.SelectSingleNode("//*[local-name()='outlinePr' or (local-name()='col' and @hidden='1')]")){
    throw 'The report data sheet unexpectedly contains hidden hash columns.'
}
foreach($name in @('CICD','IT1','IT2')){
    if(-not $inputSheet.SelectSingleNode("//*[local-name()='c' and starts-with(@r,'A') and .='$name']")){throw 'The collection table did not use Common_EnvironmentId.'}
}
$cicdTime=$inputSheet.SelectSingleNode("//*[local-name()='row'][*[local-name()='c' and starts-with(@r,'A') and .='CICD']]/*[local-name()='c' and starts-with(@r,'B')]")
$actualTime=[DateTime]::FromOADate([double]$cicdTime.InnerText)
$capture=Read-SnapshotDocument (Read-ArchiveSnapshot $results[0])
$rawTime=$capture.Metadata.CollectedUTC
$expectedUtc=if($rawTime -is [DateTime]){$rawTime.ToUniversalTime()}else{[DateTimeOffset]::Parse($rawTime,[Globalization.CultureInfo]::InvariantCulture).UtcDateTime}
$expectedTime=$expectedUtc.AddHours(9)
if([Math]::Abs(($actualTime-$expectedTime).TotalSeconds) -gt 1){throw 'The collection timestamp was not converted from UTC to JST.'}
foreach($label in @('Git資材','DB最新化日時','DDL・DML（ローカルDBに適用）','FILE・S3の起点の対応','team/資材','deploy/linux',(& git -C $repo rev-parse HEAD))){if(-not $inputSheet.DocumentElement.InnerText.Contains($label)){throw "Comparison input information is missing: $label"}}
if(Test-Path -LiteralPath (Join-Path $reportDir '2_ツール管理情報')){throw 'An unnecessary management folder was created.'}
$persisted=$referenceDocument.Metadata
if((Test-Path -LiteralPath $oldMetadata) -or (Test-Path -LiteralPath $oldChecksum) -or $persisted.Environment -cne 'LOCAL' -or $persisted.DbUpdate.Status -ne 'Success' -or
   ($persisted.DbUpdate.AppliedScripts -join ',') -cne 'database/ddl/refresh.sql,database/dml/refresh.sql' -or -not $persisted.GitSync -or
   -not $persisted.LocalUpdatedUTC){throw 'Snapshot front matter did not replace the sidecar with all update/acquisition records.'}
if(-not (Test-Path (Join-Path $testRoot '2_Git資材の取得/outputs/git-sync.json')) -or -not (Test-Path (Join-Path $testRoot '3_ローカルDB最新化/outputs/db-update.json'))){throw 'Function execution records were not written into their own outputs.'}
$zip=[IO.Compression.ZipFile]::OpenRead($report)
try{foreach($entry in $zip.Entries){
    if($entry.FullName -match '^xl/(comments|threadedComments)'){throw 'The Excel report must not contain cell notes.'}
    if(-not $entry.FullName.EndsWith('.xml')){continue}
    $reader=New-Object IO.StreamReader ($entry.Open())
    try{
        $text=$reader.ReadToEnd()
        foreach($secret in @('local-secret','ci-secret','UNCOMMITTED_SOURCE','ORIGINAL_VALUE')){
            if($text.Contains($secret)){throw 'Credentials or body content leaked into the workbook.'}
        }
    }finally{$reader.Dispose()}
}}finally{$zip.Dispose()}
Test-Compare 0 -Files @($results[1],$results[2]) -NoLocal
if((Test-Path -LiteralPath (Join-Path (Split-Path $report -Parent) 'snapshots/LOCAL_snapshot.txt')) -or (Get-Sha $firstReport) -cne $firstReportHash){
    throw 'An environment-only run included a baseline or modified an earlier report.'
}
$legacyLocalPath=Join-Path $comparison 'baseline.txt'
Move-Item -LiteralPath $baselinePath -Destination $legacyLocalPath
try{
    Test-Compare 0
    if((Get-Sha (Join-Path (Split-Path $report -Parent) 'snapshots/LOCAL_snapshot.txt')) -cne (Get-Sha $legacyLocalPath)){
        throw 'An existing local snapshot was not kept under the new output name.'
    }
}finally{Move-Item -LiteralPath $legacyLocalPath -Destination $baselinePath}
Test-Compare 2 -Files @($results[0]) -NoLocal
Test-Compare 0 -Files @($results[1]) -NoLocal
$legacyArchive=Join-Path $testRoot 'legacy.zip'
Write-SnapshotZip $legacyArchive (@('V|2',('P|'+$planId),'E|IT1','C|ddl,data,files,s3',('U|'+[DateTime]::UtcNow.ToString('o'))) + $referenceRecords)
Test-Compare 2 -Files @($legacyArchive,$results[2]) -NoLocal
if(-not [IO.File]::ReadAllText((Join-Path $testRoot 'last-compare.log')).Contains('Snapshot must begin with JSON front matter')){throw 'The old collection format was not rejected explicitly.'}
$baselineBytes=[IO.File]::ReadAllBytes($baselinePath)
try{
    $original=[Text.Encoding]::UTF8.GetString($baselineBytes)
    $altered=[regex]::Replace($original,'("Environment"\s*:\s*)"LOCAL"','$1"IT1"')
    if($altered -ceq $original){throw 'Could not substitute the environment in the local snapshot fixture.'}
    [IO.File]::WriteAllText($baselinePath,$altered,(New-Object Text.UTF8Encoding $false))
    Test-Compare 2
    if(-not [IO.File]::ReadAllText((Join-Path $testRoot 'last-compare.log')).Contains('The local snapshot must identify its environment as LOCAL.')){throw 'The comparison did not reject a baseline from the wrong environment.'}
}finally{[IO.File]::WriteAllBytes($baselinePath,$baselineBytes)}
# Foreign key changes affect the owning table; sequences have their own DDL rows.
foreach($change in @(
    @{Name=$tableAssetName;Body=$tableDefinition.Replace('"delete_referential_action_desc":"NO_ACTION"','"delete_referential_action_desc":"CASCADE"')},
    @{Name=$sequenceAssetName;Body=$sequenceDefinition.Replace('"increment_value":"1"','"increment_value":"2"')}
)){
    $changed=Replace-FileRecord $referenceRecords D $change.Name ([Text.Encoding]::Unicode.GetBytes($change.Body))
    [void](Save-Result IT2 $changed);Test-Compare 1
    $ddlRow=@(Get-ReportRows $report|Where-Object{$_.A -ceq 'DB(DDL)' -and $_.B -ceq $change.Name})
    if($ddlRow.Count -ne 1 -or $ddlRow[0].C -cne $ddlRow[0].E -or $ddlRow[0].C -ceq $ddlRow[0].F -or $ddlRow[0].F -cnotmatch '^[0-9A-F]{64}$'){throw 'A foreign key or sequence definition change was not reported in its DDL row.'}
    $detail=@(Get-ReportDifferencePages $report|Where-Object{$_.Name -ceq $change.Name -and $_.Environment -ceq 'IT2'})
    if(-not $detail.Count -or -not $detail[0].Text.Contains('Git正本 → IT2')){throw 'DDL differences were missing or linked from the wrong environment.'}
    if(@(Get-ReportDifferenceLinks $report|Where-Object{$_.Name -ceq $change.Name}).Count -ne 2){throw 'Both source documents must be reachable from the difference page.'}
    $expected=if($change.Name -ceq $tableAssetName){'CASCADE'}else{'"increment_value": "2"'}
    if(-not $detail[0].Text.Contains($expected)){throw 'The changed DDL field was not shown in the difference page.'}
}
$sequenceKey=Get-HexKey $sequenceAssetName
$withoutSequence=@($referenceRecords|Where-Object{-not $_.StartsWith('D|'+$sequenceKey+'|') -and -not $_.StartsWith('B|D|'+$sequenceKey+'|')})
[void](Save-Result IT2 $withoutSequence);Test-Compare 1
$sequenceRow=@(Get-ReportRows $report|Where-Object{$_.A -ceq 'DB(DDL)' -and $_.B -ceq $sequenceAssetName})
if($sequenceRow.Count -ne 1 -or $sequenceRow[0].F -cne '（なし）'){throw 'A missing sequence was not reported as a DDL difference.'}
[void](Save-Result IT2 $referenceRecords)
Write-Host 'PASS: foreign key definition changes, sequence definition changes and missing sequence detection'
$changed=Replace-FileRecord $referenceRecords F 'app/app.conf' ([Text.Encoding]::UTF8.GetBytes('DIFFERENT'))
[void](Save-Result IT2 $changed);Test-Compare 1 -Files @($results[1],$results[2]) -NoLocal
$withoutMarker=@($referenceRecords|Where-Object{-not $_.StartsWith('Z|')})
[void](Save-Result IT2 $withoutMarker);Test-Compare 1
if(-not @(Get-ReportRows $report|Where-Object{$_.B.EndsWith('（0byteマーカー）') -and $_.F -eq '（なし）'}).Count){throw 'Missing S3 marker was not detected.'}
[void](Save-Result IT2 ($referenceRecords|Where-Object{-not $_.StartsWith('B|D|')}));Test-Compare 2
[void](Save-Result IT2 $referenceRecords)
Write-Host 'PASS: captured DB/Git input metadata, available-only comparison, differences, missing marker and corrupt body rejection'
# Use two hash-only fixture records that agree in the displayed prefix.
$sharedPrefix='0123456789AB'
$it1Hash=$sharedPrefix+('0'*52)
$it2Hash=$sharedPrefix+('1'*52)
$assetName='app/same-prefix.bin'
$manifestKey='F|'+(Get-HexKey $assetName)+'|'
try{
    [void](Save-Result IT1 ($referenceRecords+@($manifestKey+$it1Hash)))
    [void](Save-Result IT2 ($referenceRecords+@($manifestKey+$it2Hash)))
    Test-Compare 1 -Files @($results[1],$results[2]) -NoLocal
    $hashRow=Get-ReportRows $report | Where-Object B -ceq $assetName
    if(-not $hashRow -or $hashRow.Decision -cne '不一致' -or $hashRow.E -cne $it1Hash -or $hashRow.F -cne $it2Hash){
        throw 'The two full hashes with the same visible prefix must produce a mismatch.'
    }
    $hashSheet=Read-XlsxXml $report 'xl/worksheets/sheet1.xml'
    $left=$hashSheet.SelectSingleNode("//*[local-name()='c' and @r='I$($hashRow.Index)']")
    $right=$hashSheet.SelectSingleNode("//*[local-name()='c' and @r='K$($hashRow.Index)']")
    if($left.InnerText -cne $sharedPrefix -or $right.InnerText -cne ($sharedPrefix+"`n差分を開く") -or
        $left.GetAttribute('s') -ceq $right.GetAttribute('s')){
        throw 'Matching visible prefixes must still retain mismatch styling and a difference link.'
    }
    $prefixPage=Get-ReportDifferencePages $report | Where-Object Name -ceq $assetName
    if(-not $prefixPage -or $prefixPage.Environment -cne 'IT2'){throw 'The same-prefix mismatch has no working difference link.'}
}finally{
    [void](Save-Result IT1 $referenceRecords)
    [void](Save-Result IT2 $referenceRecords)
}
Write-Host 'PASS: twelve displayed digits, full comparison and links for matching prefixes, and collapsed full hashes without cell notes'
# Collect using a direct copy of the config, collection and shared folders.
$carried=Join-Path $testRoot 'copied-collector'
$carriedConfigs=Join-Path $carried '1_設定';New-Item -ItemType Directory -Path $carriedConfigs -Force|Out-Null
foreach($name in @('LOCAL','CICD')){Copy-Item -LiteralPath (Join-Path $configs ($name+'.psd1')) -Destination $carriedConfigs}
$carriedCicd=Read-EnvironmentConfig $carriedConfigs 'CICD'
$carriedCicd.TrustServerCertificate=$true
[IO.File]::WriteAllText((Join-Path $carriedConfigs 'CICD.psd1'),(ConvertTo-EnvironmentConfigText $carriedCicd),[Text.UTF8Encoding]::new($true))
Copy-Item -LiteralPath (Join-Path $configs 'ddl-targets.json') -Destination $carriedConfigs
foreach($name in @('4_環境情報の収集','6_共通処理')){
    $destination=Join-Path $carried $name;New-Item -ItemType Directory -Path $destination|Out-Null
    Get-ChildItem -LiteralPath (Join-Path $root $name)|Where-Object{$_.Name -ne 'outputs'}|Copy-Item -Destination $destination -Recurse
}
$launchers=@(Get-ChildItem -LiteralPath (Join-Path $carried '4_環境情報の収集') -File -Filter '*.cmd')
if($launchers.Count -ne 1 -or $launchers[0].Name -cne '実行.cmd' -or -not ([IO.File]::ReadAllText($launchers[0].FullName)).Contains('%~dp0scripts\Collect.ps1')){throw 'Collection does not have one config-driven command launcher.'}
& (Join-Path $carried '4_環境情報の収集/scripts/Collect.ps1')
if($LASTEXITCODE -ne 0 -or -not @(Get-ChildItem (Join-Path $carried '4_環境情報の収集/outputs/CICD') -Filter '*.zip').Count){throw 'The unchanged three-folder copy did not collect successfully.'}
if(-not ($global:testCalls[-2].TrustServerCertificate -and $global:testCalls[-1].TrustServerCertificate)){
    throw 'Windows collection did not pass sqlcmd -C for an environment where it was enabled.'
}
if(@(Get-ChildItem -LiteralPath $carried -Directory).Count -ne 3){throw 'Collection created unrelated function folders.'}
Write-Host 'PASS: copying only config, collection and shared folders unchanged; local outputs and scripts launchers'
if(Test-Path -LiteralPath $Bash){
    Copy-Item -LiteralPath (Join-Path $configs 'IT1.psd1') -Destination $carriedConfigs
    . (Join-Path $carried '4_環境情報の収集/scripts/5_共通処理/CollectionCommon.ps1')
    . (Join-Path $carried '4_環境情報の収集/scripts/5_共通処理/LinuxBridge.ps1')
    $context=Get-CollectionContext IT1 $carriedConfigs (Join-Path $carried '4_環境情報の収集/outputs/IT1')
    $scopes=@(Get-TargetScopes $context.Config)
    $info=Get-InputMetadata $context.Config $context.Plan $scopes
    $payload=New-LinuxPayload $context (Get-CollectionSql $context.Plan -ShowDataProgress) $scopes $info
    $bin=Join-Path $testRoot 'bin';New-Item -ItemType Directory -Path $bin|Out-Null
    Write-Utf8 (Join-Path $testRoot 'ddl.records') $global:testDdl;Write-Utf8 (Join-Path $testRoot 'data.records') $global:testData
    Write-Utf8 (Join-Path $bin 'sqlcmd') @'
#!/usr/bin/env bash
set -euo pipefail
trust=0
while (($#)); do
    case "$1" in
        -o) exit 21;;
        -i) input=$2; shift 2;;
        -h) headers=$2; shift 2;;
        -y) width=$2; shift 2;;
        -r) errors=$2; shift 2;;
        -C) trust=1; shift;;
        *) shift;;
    esac
done
[[ $headers == -1 && $width == 8000 && $errors == 1 && $trust == "$TEST_EXPECT_SQLCMD_TRUST" ]]
query=$(iconv -f UTF-16 -t UTF-8 "$input")
[[ ${query%%$'\n'*} == 'SET QUOTED_IDENTIFIER ON;' ]] || {
    printf 'DB collection SQL did not enable QUOTED_IDENTIFIER before running queries.\n' >&2
    exit 22
}
case "$input" in
    */ddl.sql) fixture=$TEST_DDL;;
    *)
        progress=$(sed -n "s/^RAISERROR(N'\(Collecting data table [^']*\)'.*/\1/p" <<< "$query")
        [[ -n $progress ]] || exit 24
        printf '%s\n' "$progress" >&2
        if [[ ${TEST_SQLCMD_FAIL:-0} == 1 ]]; then
            printf 'PARTIAL_DB_RESULT\n'
            printf 'Msg 51000, Level 16: mock SQL error\n' >&2
            exit 17
        fi
        grep -Fq "RAISERROR(N'Data tables read; writing SQL result...'" <<< "$query"
        printf 'Data tables read; writing SQL result...\n' >&2
        fixture=$TEST_DATA;;
esac
while IFS= read -r record; do printf '%-8000s\n' "$record"; done < "$fixture"
'@
    Write-Utf8 (Join-Path $bin 'hostname') @('#!/usr/bin/env bash','printf "hostname must not be called\n" >&2','exit 99')
    Write-Utf8 (Join-Path $bin 'aws') @'
#!/usr/bin/env bash
set -e
[[ ${TEST_AWS_FAIL:-0} != 1 ]] || exit 23
if [[ $1 == s3 && $2 == cp && $5 == --recursive ]]; then
    printf blob > "$4/image.txt"
elif [[ $* == *length* ]]; then
    printf '0\n'
elif [[ $2 == list-objects-v2 ]]; then
    printf 'assets/image.txt\t"etag"\t4\t2026-12-03T04:05:06Z\nassets/empty/\t"marker"\t0\t2026-12-03T07:08:09Z\n'
else
    exit 24
fi
'@
    $unixBin=(& $Bash -c 'cygpath -u "$1"' -- $bin).Trim();$unixRepo=(& $Bash -c 'cygpath -u "$1"' -- $repo).Trim()
    $cfgFile=Join-Path $payload.Payload 'config/IT1.env';Write-Utf8 $cfgFile @([IO.File]::ReadAllText($cfgFile),('FILE_app='+(Quote-Sh ($unixRepo+'/deploy/linux'))));[void](Write-PackageChecksums $payload.Payload)
    $env:TEST_DDL=(& $Bash -c 'cygpath -u "$1"' -- (Join-Path $testRoot 'ddl.records')).Trim();$env:TEST_DATA=(& $Bash -c 'cygpath -u "$1"' -- (Join-Path $testRoot 'data.records')).Trim()
    $env:TEST_EXPECT_SQLCMD_TRUST='1'
    function Invoke-TestLinuxSession($Payload,[string]$LogName){
        # The production root is fixed; tests substitute an isolated output folder.
        & tar.exe -czf $Payload.Archive -C $Payload.Payload .
        if($LASTEXITCODE){throw 'Test payload tar creation failed.'}
        $fixture=Join-Path $testRoot ('linux-session-'+[Guid]::NewGuid().ToString('N'))
        $supervisor=Join-Path $carried '4_環境情報の収集/scripts/5_共通処理/linux-session.sh'
        $driver=Join-Path $PSScriptRoot 'linux-cleanup.sh'
        $old=$ErrorActionPreference;$ErrorActionPreference='Continue'
        $driverAction=if($Payload.Transport -eq 'terminal'){'collect-terminal'}else{'collect'}
        $lines=@(& $Bash -c 'export PATH="$1:$PATH"; bash "$2" "$3" "$4" "$6" "$5"' -- $unixBin $driver.Replace('\','/') $supervisor.Replace('\','/') $fixture.Replace('\','/') $Payload.Archive.Replace('\','/') $driverAction 2> (Join-Path $testRoot $LogName))
        $script:linuxExitCode=$LASTEXITCODE;$ErrorActionPreference=$old
        return $lines
    }
    $generatedMacro=[IO.File]::ReadAllText($payload.Macro)
    if($generatedMacro -match '__[A-Z_]+__' -or -not $generatedMacro.Contains('MC_CLEANED:'+$payload.RunId) -or -not $generatedMacro.Contains('/tmp/asset-integrity-check/payload.tar.gz')){throw 'Linux macro does not require the session cleanup acknowledgement.'}
    $macroLines=$generatedMacro -split '\r?\n'
    $runId=$payload.RunId
    $supervisorStart=[Array]::IndexOf($macroLines,"waitln 'MC_BOOT_READY:$runId' 'MC_BOOT_ABORT:$runId' 'MC_LAUNCH_ABORT:v1'")
    $supervisorEnd=[Array]::IndexOf($macroLines,"sendln 'MC_BOOT_END:$runId'")
    if($supervisorStart -lt 0 -or $supervisorEnd -le $supervisorStart){throw 'The Linux macro does not identify the supervisor transfer.'}
    $bootstrapChunks=@($macroLines[($supervisorStart+1)..($supervisorEnd-1)] | ForEach-Object {
        if($_ -cmatch "^sendln '([A-Za-z0-9+/=]{1,160})'$"){$Matches[1]}
    }) -join ''
    if([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($bootstrapChunks)) -cne [IO.File]::ReadAllText((Join-Path $carried '4_環境情報の収集/scripts/5_共通処理/linux-session.sh')).Replace("`r`n","`n")){throw 'In-memory Linux bootstrap differs from its source.'}
    $old=$ErrorActionPreference;$ErrorActionPreference='Continue'
    $wire=@(Invoke-TestLinuxSession $payload 'linux.stderr')
    $rc=$script:linuxExitCode;$ErrorActionPreference=$old
    if($rc -ne 0 -or $wire[-1] -cne 'MC_DONE: IT1'){throw "Linux collection failed. See $testRoot/linux.stderr"}
    $steps=@('Collecting data...')
    $tableCount=@($context.Plan.DmlTables).Count
    $steps+=@(1..$tableCount | ForEach-Object {"Collecting data table $_/$tableCount..."})
    $steps+=@(
        'Data tables read; writing SQL result...','DML collection complete.','Collecting FILE...','Collecting S3...',
        'S3 [assets]: listing objects...','S3 [assets]: 2 object(s) to collect.',
        'S3 [assets]: downloading 1 file(s) in one operation...',
        'S3 [assets]: processing object 1/2 (0 bytes)...','S3 [assets]: processing object 2/2 (4 bytes)...',
        'S3 [assets]: checking the object list again...','S3 [assets]: collection complete (2 objects).',
        'Packaging collection result...','Sending collection result to Windows...'
    )
    $lastStep=-1
    foreach($step in $steps){
        $stepIndex=[Array]::IndexOf($wire,$step)
        if($stepIndex -le $lastStep){throw "Linux collection did not report the expected progress: $step"}
        $lastStep=$stepIndex
    }
    $encoded=Join-Path $testRoot 'linux.receive.log.partial';[IO.File]::WriteAllText($encoded,($wire -join "`r`n"))
    $archive=Join-Path $testRoot 'IT1.tar.gz';$hash=@($wire|Where-Object{$_.StartsWith('MC_HASH:')})[0].Substring(8)
    & (Join-Path $scripts '4_環境情報の収集/scripts/5_共通処理/Finalize-Result.ps1') -TranscriptPath $encoded -OutputPath $archive -ExpectedSHA256 $hash -ExpectedRunId '1234567890abcdef1234567890abcdef' -ExpectedEnvironment IT1
    if($LASTEXITCODE){throw 'Tera Term archive decoding failed.'}
    $linuxBytes=$null
    $captured=Read-SnapshotDocument (Read-ArchiveSnapshot $archive -SnapshotBytes ([ref]$linuxBytes))
    $collectedSnapshot=Read-SnapshotRecords $captured.RecordLines
    $actual=Get-SnapshotAssets $collectedSnapshot
    foreach($key in $assetMaps.Keys){if(-not $actual.ContainsKey($key) -or $actual[$key].Hash -cne $assetMaps[$key].Hash){throw 'Linux asset/hash/body differs.'}}
    if($captured.Metadata.PlanId -cne $planId -or $captured.Metadata.Environment -cne 'IT1'){throw 'Linux collection plan or environment identity is incorrect.'}
    if(($captured.Metadata.Scopes -join ',') -cne ($scopes -join ',')){throw 'Linux collected scopes do not match the config.'}
    $fileKey=Get-HexKey 'app/app.txt'
    $s3Key=Get-HexKey 'assets/image.txt'
    $markerKey=Get-HexKey 'assets/empty/'
    $fixtureS3Time=[DateTimeOffset]'2026-12-03T04:05:06Z'
    $fixtureMarkerTime=[DateTimeOffset]'2026-12-03T07:08:09Z'
    foreach($timestamp in @(
        @{Key="F|$fileKey";Value=$fixtureFileTime}
        @{Key="S|$s3Key";Value=$fixtureS3Time}
        @{Key="Z|$markerKey";Value=$fixtureMarkerTime}
    )){
        if($collectedSnapshot.ModifiedTimes[$timestamp.Key] -ne $timestamp.Value.ToUnixTimeSeconds()){throw 'Linux or S3 source time was not captured.'}
    }
    $it2FileTime=$fixtureFileTime.AddDays(1)
    $it2S3Time=$fixtureS3Time.AddDays(1)
    $datedIt2=Save-Result IT2 ($referenceRecords+@("U|F|$fileKey|$($it2FileTime.ToUnixTimeSeconds())","U|S|$s3Key|$($it2S3Time.ToUnixTimeSeconds())")) -CreatedDate '2026-12-02T11:00:00'
    Test-Compare 0 -Files @($results[0],$archive,$datedIt2) -NoLocal
    if((Get-Sha (Join-Path (Split-Path $report -Parent) 'snapshots/IT1_snapshot.txt')) -cne (Get-ContentHash $linuxBytes)){
        throw 'The saved Linux snapshot differs from the TAR member.'
    }
    $comparisonSheet=Read-XlsxXml $report 'xl/worksheets/sheet1.xml'
    $headers=@($comparisonSheet.SelectNodes("//*[local-name()='row' and @r='6']/*[local-name()='c']")|ForEach-Object{$_.InnerText}|Where-Object{$_ -and $_ -cne 'SHA-256（全64桁）'})
    if(($headers -join ',') -cne 'LOCAL,CICD,IT1,IT2' -or $comparisonSheet.SelectSingleNode("//*[local-name()='c' and @r='J7']").InnerText -cne '資材日時'){
        throw 'Asset times are not appended in the configured environment order.'
    }
    foreach($check in @(
        @{Name='table:[dbo].[CodeMaster]';Column='J';Expected=[datetime]'2026-12-01T10:00:00'}
        @{Name='table:[dbo].[CodeMaster]';Column='L';Expected=[datetime]'2026-12-02T11:00:00'}
        @{Name='app/app.txt';Column='H';Expected='—'}
        @{Name='app/app.txt';Column='J';Expected=$fixtureFileTime.UtcDateTime.AddHours(9)}
        @{Name='app/app.txt';Column='L';Expected=$it2FileTime.UtcDateTime.AddHours(9)}
        @{Name='assets/image.txt';Column='J';Expected=$fixtureS3Time.UtcDateTime.AddHours(9)}
        @{Name='assets/image.txt';Column='L';Expected=$it2S3Time.UtcDateTime.AddHours(9)}
        @{Name='assets/empty/（0byteマーカー）';Column='F';Expected='—'}
        @{Name='assets/empty/（0byteマーカー）';Column='J';Expected=$fixtureMarkerTime.UtcDateTime.AddHours(9)}
        @{Name='assets/empty/（0byteマーカー）';Column='L';Expected='未取得'}
    )){
        $assetRow=@(Get-ReportRows $report|Where-Object{$_.B -ceq $check.Name})[0]
        $cell=$comparisonSheet.SelectSingleNode("//*[local-name()='c' and @r='$($check.Column)$($assetRow.Index)']")
        if($check.Expected -is [DateTime]){
            if($cell.GetAttribute('t') -eq 'inlineStr' -or [Math]::Abs(([DateTime]::FromOADate([double]$cell.InnerText)-$check.Expected).TotalSeconds) -gt 0.001){throw "Incorrect Excel timestamp for $($check.Name) / $($check.Column)."}
        }elseif($cell.InnerText -cne $check.Expected){throw "Incorrect timestamp status for $($check.Name) / $($check.Column)."}
    }
    Write-Host "PASS: per-environment DB creation, FILE modified and S3 LastModified dates in Excel. Report: $report"
    $twoHopContext=$context.Clone();$twoHopContext.Config=$context.Config.Clone();$twoHopContext.Config.SecondSshHost='final-linux.example.internal'
    $twoHopPayload=New-LinuxPayload $twoHopContext (Get-CollectionSql $context.Plan -ShowDataProgress) $scopes $info
    $twoHopMacro=[IO.File]::ReadAllText($twoHopPayload.Macro)
    if($twoHopPayload.Transport -ne 'terminal' -or $twoHopMacro -match '(?m)^scpsend ' -or -not $twoHopMacro.Contains('MC_UPLOAD_END:'+$twoHopPayload.RunId)){throw 'Two-hop collection must send its payload to the final terminal instead of SCP hop one.'}
    $cfgFile=Join-Path $twoHopPayload.Payload 'config/IT1.env';Write-Utf8 $cfgFile @([IO.File]::ReadAllText($cfgFile),('FILE_app='+(Quote-Sh ($unixRepo+'/deploy/linux'))));[void](Write-PackageChecksums $twoHopPayload.Payload)
    $twoHopWire=@(Invoke-TestLinuxSession $twoHopPayload 'linux-two-hop.stderr')
    if($script:linuxExitCode -ne 0 -or $twoHopWire[-1] -cne 'MC_DONE: IT1'){throw "Two-hop terminal collection failed. See $testRoot/linux-two-hop.stderr"}
    $twoHopBody=Join-Path $testRoot 'linux-two-hop.receive.log.partial';[IO.File]::WriteAllText($twoHopBody,($twoHopWire -join "`r`n"))
    $twoHopArchive=Join-Path $testRoot 'IT1-two-hop.tar.gz';$twoHopHash=@($twoHopWire|Where-Object{$_.StartsWith('MC_HASH:')})[0].Substring(8)
    & (Join-Path $scripts '4_環境情報の収集/scripts/5_共通処理/Finalize-Result.ps1') -TranscriptPath $twoHopBody -OutputPath $twoHopArchive -ExpectedSHA256 $twoHopHash -ExpectedRunId '1234567890abcdef1234567890abcdef' -ExpectedEnvironment IT1
    if($LASTEXITCODE){throw 'Two-hop collection archive decoding failed.'}
    $twoHopDocument=Read-SnapshotDocument (Read-ArchiveSnapshot $twoHopArchive)
    $twoHopAssets=Get-SnapshotAssets (Read-SnapshotRecords $twoHopDocument.RecordLines)
    foreach($key in $assetMaps.Keys){if(-not $twoHopAssets.ContainsKey($key) -or $twoHopAssets[$key].Hash -cne $assetMaps[$key].Hash){throw 'Two-hop upload changed the DB/FILE/S3 snapshot contents.'}}
    Write-Host 'PASS: two-hop terminal transfer reaches the final session; DB/FILE/S3 hashes and archive validation remain identical'
    foreach($combination in @(@{File=$true;S3=$false;Expected='ddl,data,files'},@{File=$false;S3=$true;Expected='ddl,data,s3'})){
        $cfg=$context.Config.Clone();$cfg.CollectFILE=$combination.File;$cfg.CollectS3=$combination.S3
        if((@(Get-TargetScopes $cfg) -join ',') -cne $combination.Expected){throw 'Independent FILE/S3 collection settings were not applied.'}
    }
    $dbContext=$context.Clone();$dbContext.Config=$context.Config.Clone()
    $dbContext.Config.CollectFILE=$false;$dbContext.Config.CollectS3=$false
    $dbContext.Config.FileRoots=@{};$dbContext.Config.S3Roots=@{}
    $dbContext.Config.TrustServerCertificate=$false
    $dbScopes=@(Get-TargetScopes $dbContext.Config)
    if(($dbScopes -join ',') -cne 'ddl,data'){throw 'Disabled FILE/S3 settings did not select DB collection only.'}
    $dbInfo=Get-InputMetadata $dbContext.Config $dbContext.Plan $dbScopes
    $dbPayload=New-LinuxPayload $dbContext (Get-CollectionSql $dbContext.Plan -ShowDataProgress) $dbScopes $dbInfo
    $env:TEST_AWS_FAIL='1';$env:TEST_EXPECT_SQLCMD_TRUST='0';$old=$ErrorActionPreference;$ErrorActionPreference='Continue'
    $dbWire=@(Invoke-TestLinuxSession $dbPayload 'linux-db.stderr')
    $rc=$script:linuxExitCode;$ErrorActionPreference=$old;$env:TEST_AWS_FAIL=$null;$env:TEST_EXPECT_SQLCMD_TRUST=$null
    if($rc -ne 0 -or $dbWire[-1] -cne 'MC_DONE: IT1' -or ($dbWire -cmatch '^Collecting (FILE|S3)\.\.\.$')){throw 'DB-only collection accessed FILE or S3.'}
    $env:TEST_EXPECT_SQLCMD_TRUST='0';$env:TEST_SQLCMD_FAIL='1'
    try{
        $failureWire=@(Invoke-TestLinuxSession $dbPayload 'linux-db-error.stderr')
        if($script:linuxExitCode -ne 17 -or 'Msg 51000, Level 16: mock SQL error' -cnotin $failureWire -or
            'MC_ERROR: sqlcmd failed while collecting data (exit 17)' -cnotin $failureWire -or
            -not ($failureWire -cmatch '^MC_CLEANED:') -or ($failureWire -cmatch '^MC_HASH:|PARTIAL_DB_RESULT')){
            throw 'Linux SQL failure did not preserve the diagnostic and stop collection safely.'
        }
    }finally{$env:TEST_SQLCMD_FAIL=$null;$env:TEST_EXPECT_SQLCMD_TRUST=$null}
    Write-Host 'PASS: Linux reports DML and transfer progress, trims padded SQL records, and preserves SQL diagnostics on failure'
    Test-Compare 0 -Files @($results[0],$archive,$results[2])
    Write-Host 'PASS: Linux config-driven scopes, FILE/S3 independent settings, disabled-scope exclusion, metadata and tar/base64 return'
}
Test-Compare 0
$stg=Import-EnvironmentConfigData (Join-Path $root '1_設定/IT1.example.psd1')
$stg.Name='STG';$stg.ReportOrder=15;$stg.CollectFILE=$false;$stg.FileRoots=@{}
Write-TestConfig $stg
$stgRecords=@($referenceRecords|Where-Object{$_ -notmatch '^(F\||B\|F\|)'})
$stgResult=Save-Result STG $stgRecords 'ddl,data,s3'
Test-Compare 0 -Files ($results+@($stgResult))
$dynamic=Read-XlsxXml $report 'xl/worksheets/sheet1.xml'
if($dynamic.SelectSingleNode("//*[local-name()='c' and @r='I6']").InnerText -cne 'STG'){throw 'Copied environment config did not add the ordered report column.'}
if($dynamic.SelectSingleNode("//*[local-name()='c' and @r='I8']").InnerText -cne '対象外'){throw 'The copied config scope was not applied.'}
if($dynamic.SelectSingleNode("//*[local-name()='c' and @r='J7']").InnerText -cne '資材日時'){throw 'The added environment has no asset timestamp column.'}
$workflowLog=Join-Path $testRoot 'workflow-report.log'
& (Join-Path $scripts '5_比較レポート作成/scripts/Run-Comparison.ps1') -ConfigDirectory $configs -Results ($results+@($stgResult)) -ReportDirectory (Join-Path $testRoot 'workflow-report') *> $workflowLog
if($LASTEXITCODE -ne 0){throw "The full comparison entry point failed. See $workflowLog"}
$workflowProgress=[IO.File]::ReadAllText($workflowLog);$previousStage=-1
foreach($stageNumber in 1..8){
    $stagePattern='(?m)^\[[0-9]{2}:[0-9]{2}:[0-9]{2}\] \[比較レポート作成\] .+ \('+$stageNumber+'/8\)\r?$'
    $stageMatch=[regex]::Match($workflowProgress,$stagePattern)
    if(-not $stageMatch.Success -or $stageMatch.Index -le $previousStage){throw "Missing or out-of-order comparison progress stage: $stageNumber"}
    $previousStage=$stageMatch.Index
}
if($workflowProgress -notmatch '\[資材比較\] .+ \([0-9]+/[0-9]+\)' -or $workflowProgress -notmatch '\[Excel出力\]'){
    throw 'The full comparison entry point did not report item counts and Excel output progress.'
}
Write-Host 'PASS: ordered comparison stages and item counts are visible without affecting generated snapshots and reports'
$workflowRun=Split-Path (Get-TestComparisonReport (Join-Path $testRoot 'workflow-report')) -Parent
if(-not (Test-Path -LiteralPath (Join-Path $workflowRun 'snapshots/LOCAL_snapshot.txt')) -or -not (Test-Path -LiteralPath (Join-Path $workflowRun 'snapshots/STG_snapshot.txt'))){throw 'The full comparison entry point did not save the inputs alongside the report.'}
Write-Host 'PASS: config-only additional environment, Common_EnvironmentId/order/scope and full comparison entry point'
# Compare returned archives using only config, comparison and shared scripts.
$defaultRoot=Join-Path $testRoot 'default-paths'
New-Item -ItemType Directory -Path $defaultRoot|Out-Null
Copy-Item -LiteralPath $configs -Destination (Join-Path $defaultRoot '1_設定') -Recurse
$defaultLocal=$local.Clone();$defaultLocal.CollectLocal=$false
[IO.File]::WriteAllText((Join-Path $defaultRoot '1_設定/LOCAL.psd1'),(ConvertTo-EnvironmentConfigText $defaultLocal),(New-Object Text.UTF8Encoding $true))
foreach($name in @('5_比較レポート作成','6_共通処理')){
    $destination=Join-Path $defaultRoot $name;New-Item -ItemType Directory -Path $destination|Out-Null
    Get-ChildItem -LiteralPath (Join-Path $root $name)|Where-Object{$_.Name -notin @('outputs','inputs')}|Copy-Item -Destination $destination -Recurse
}
foreach($name in @('IT1','IT2')){
    $destination=Join-Path $defaultRoot ('4_環境情報の収集/outputs/'+$name)
    New-Item -ItemType Directory -Path $destination -Force|Out-Null
    Copy-Item -LiteralPath (Join-Path $testRoot ($name+'.zip')) -Destination $destination
}
$old=$ErrorActionPreference;$ErrorActionPreference='Continue'
& $engine -NoProfile -File (Join-Path $defaultRoot '5_比較レポート作成/scripts/Run-Comparison.ps1') *> (Join-Path $testRoot 'default-paths.log')
$rc=$LASTEXITCODE;$ErrorActionPreference=$old
if($rc -ne 0){throw 'Default input/output paths failed in the copied tree.'}
$defaultOutputs=Join-Path $defaultRoot '5_比較レポート作成/outputs'
$defaultReport=Get-TestComparisonReport $defaultOutputs
if(-not (Test-Path -LiteralPath $defaultReport -PathType Leaf) -or
   (Split-Path (Split-Path $defaultReport -Parent) -Parent) -ne $defaultOutputs){
    throw 'The report was not written under the default outputs directory.'
}
if(Test-Path -LiteralPath (Join-Path $defaultRoot '4_環境情報の収集/scripts')){throw 'Environment-only comparison required collection scripts.'}
if(Test-Path -LiteralPath (Join-Path $defaultRoot '5_比較レポート作成/inputs')){throw 'An unwanted comparison inputs folder was created.'}
Write-Host 'PASS: discovery from collection outputs without collection scripts or a new inputs folder'
# Local DB/FILE/S3 comparison also runs without collection scripts.
foreach($name in @('DbUpdate','GitSync')){
    $source=Get-LocalMetadataPath $configs $name
    $target=Get-LocalMetadataPath (Join-Path $defaultRoot '1_設定') $name
    New-Item -ItemType Directory -Force -Path (Split-Path $target -Parent)|Out-Null
    Copy-Item -LiteralPath $source -Destination $target
}
$defaultLocal.CollectLocal=$true
[IO.File]::WriteAllText((Join-Path $defaultRoot '1_設定/LOCAL.psd1'),(ConvertTo-EnvironmentConfigText $defaultLocal),(New-Object Text.UTF8Encoding $true))
$isolatedLog=Join-Path $testRoot 'isolated-local.log'
& (Join-Path $defaultRoot '5_比較レポート作成/scripts/Run-Comparison.ps1') *> $isolatedLog
if($LASTEXITCODE -ne 0){throw "Local comparison failed. See $isolatedLog"}
$isolatedReport=Get-TestComparisonReport $defaultOutputs
if(-not (Test-Path -LiteralPath (Join-Path (Split-Path $isolatedReport -Parent) 'snapshots/LOCAL_snapshot.txt'))){throw 'Local comparison did not save the collected snapshot.'}
if(Test-Path -LiteralPath (Join-Path $defaultRoot '4_環境情報の収集/scripts')){throw 'Local comparison created collection scripts.'}
$isolatedInputSheet=Read-XlsxXml $isolatedReport 'xl/worksheets/sheet2.xml'
foreach($label in @('DDL・DML（ローカルDBに適用）','Git資材','DB最新化',(& git -C $repo rev-parse HEAD))){if(-not $isolatedInputSheet.DocumentElement.InnerText.Contains($label)){throw 'Independent comparison lost DB/Git input metadata.'}}
Write-Host 'PASS: local DB, Git assets and execution records included without collection scripts'
Write-Host "All checks passed. Fixtures: $testRoot"
