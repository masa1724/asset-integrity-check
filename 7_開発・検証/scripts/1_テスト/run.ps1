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
function Write-TestConfig($cfg){[IO.File]::WriteAllText((Join-Path $configs ($cfg.Name+'.psd1')),(ConvertTo-EnvironmentConfigText $cfg),(New-Object Text.UTF8Encoding $true))}
$rejected=$false
try{[void](ConvertFrom-EnvironmentConfig @{Common_Server='fixture';Server='fixture'})}catch{$rejected=$true}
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
$local.FileSets=@(@{Id='app';SourcePath=(Join-Path $repo 'deploy/linux')});$local.S3Sets=@(@{Id='assets';SourcePath=(Join-Path $repo 'deploy/s3');Markers=@('empty/')})
Write-TestConfig $local
foreach($name in @('CICD','IT1','IT2')){$cfg=Import-EnvironmentConfigData (Join-Path $root ('1_設定/'+$name+'.example.psd1'));if($name -eq 'CICD'){$cfg.User='ci_reader';$cfg.Password='ci-secret'}else{$cfg.User='reader';$cfg.Password="test-quote'"+'$;\\end';$cfg.SshHost='test-linux'};Write-TestConfig $cfg}
$tableAssetName='table:[dbo].[CodeMaster]';$sequenceAssetName='sequence:[dbo].[CodeSequence]'
$tableDefinition='{"columns":[{"name":"Code","definition":"'+('x'*12000)+'"}],"foreign_keys":[{"name":"FK_CodeMaster_Parent","referenced_schema":"dbo","referenced_table":"ParentMaster","delete_referential_action_desc":"NO_ACTION","update_referential_action_desc":"NO_ACTION","is_disabled":false,"is_not_trusted":false,"is_not_for_replication":false,"columns":[{"parent_column":"Code","referenced_column":"Code"}]}]}'
$sequenceDefinition='{"type_schema":"sys","type_name":"bigint","precision":19,"scale":0,"start_value":"1","increment_value":"1","minimum_value":"1","maximum_value":"9223372036854775807","is_cycling":false,"is_cached":true,"cache_size":50}'
$global:testDdl=@(New-DbRecord D $tableAssetName $tableDefinition)+@(New-DbRecord D $sequenceAssetName $sequenceDefinition)
$global:testDdl+=@(New-InfoRecords 'table-dates:[dbo].[CodeMaster]' @{Type='DbTable';Table='[dbo].[CodeMaster]';CreatedDate='2026-12-01T10:00:00';ModifiedDate='2026-12-02T11:00:00';TimeBasis='SQL Server local time'})
$global:testData=@(New-DataFixture);$global:testCalls=@();$global:testDb=@{Table=$true;Rows=99;Rebuilds=0};$global:testFail=$false
function global:sqlcmd {
    $inputPath=$args[[Array]::IndexOf($args,'-i')+1];$query=[IO.File]::ReadAllText($inputPath)
    $global:testCalls+=@([pscustomobject]@{Query=$query;Password=$env:SQLCMDPASSWORD})
    if(-not ($args -contains '-o')){
        if($query.Contains('MATERIAL_CHECK_REBUILD')){$global:testDb.Table=$false;$global:testDb.Rows=0;$global:testDb.Rebuilds++}
        elseif($query.Contains('LOCAL_DDL')){if($global:testDb.Table){throw 'Duplicate CREATE'};$global:testDb.Table=$true}
        elseif($query.Contains('LOCAL_DML')){if($global:testDb.Rows){throw 'Duplicate INSERT'};$global:testDb.Rows=2}
        $global:LASTEXITCODE=if($global:testFail -and $query.Contains('LOCAL_DML')){1}else{0};return
    }
    $output=$args[[Array]::IndexOf($args,'-o')+1]
    Write-Utf8 $output $(if($query.Contains('sys.tables')){$global:testDdl}else{$global:testData})
    $global:LASTEXITCODE=0
}
$update=Join-Path $scripts '3_ローカルDB最新化/scripts/Update-LocalDb.ps1'
1..2|ForEach-Object{& $update -ConfigDirectory $configs;if($LASTEXITCODE){throw 'Local rebuild failed.'}}
if($global:testDb.Rebuilds -ne 2 -or $global:testDb.Rows -ne 2){throw 'Rebuild repeatability failed.'}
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
Write-Utf8 (Join-Path $repo 'deploy/linux/untracked.conf') 'UNTRACKED_SOURCE'
. (Join-Path $scripts '5_比較レポート作成/scripts/Collect-LocalInputs.ps1')
Set-LocalMetadata $configs 'GitSync' @([pscustomobject]@{Folder='fixture';Path=$repo;Branch='main';RequestedCommit='HEAD';ActualCommit=(& git -C $repo rev-parse HEAD);UpdatedUTC=[DateTime]::UtcNow.ToString('o')})
$comparison=Join-Path $testRoot 'reference';$meta=Collect-LocalInputs $configs $comparison
$localDdlQuery=$global:testCalls[-2].Query;$localDataQuery=$global:testCalls[-1].Query
$referenceLines=[IO.File]::ReadAllLines((Join-Path $comparison 'baseline.txt'));$referenceRecords=@($referenceLines|Select-Object -Skip 1)
$reference=Read-SnapshotRecords $referenceRecords
if(@($reference.Records|Where-Object{$_.Name -eq 'app/untracked.conf'}).Count -ne 1){throw 'Actual untracked files were not collected.'}
$assetMaps=Get-SnapshotAssets $reference
if(@($reference.Records|Where-Object{$_.Name -eq 'app/data.bin' -and $null -ne $_.Body}).Count){throw 'Binary body was collected.'}
Write-Host 'PASS: local collection at comparison time, raw modified/untracked/text/empty/long bytes and hash-only binary'
# Collect Windows directly: no package/inspection preparation or Git access at the target.
$cicdOut=Join-Path $testRoot 'CICD-output'
& (Join-Path $scripts '4_環境情報の収集/scripts/Collect.ps1') -Environment CICD -ConfigDirectory $configs -OutputDirectory $cicdOut
if($LASTEXITCODE){throw 'Windows DB collection failed.'}
if($global:testCalls[-2].Query -cne $localDdlQuery -or $global:testCalls[-1].Query -cne $localDataQuery){throw 'Local comparison and environment collection generated different SQL for the same plan.'}
Write-Host 'PASS: local comparison and target collection use identical shared DB snapshot SQL'
$cicdFile=@(Get-ChildItem $cicdOut -Filter '*.zip')[0].FullName
$cicdHeader=Read-ArchiveSnapshot $cicdFile
if($cicdHeader[2] -cne 'E|CICD' -or $cicdHeader[3] -cne 'C|ddl,data'){throw 'CICD environment identity or DB-only scope is wrong.'}
$planId=$cicdHeader[1].Substring(2)
$results=@($cicdFile)
# Fixture generation uses target metadata explicitly; comparison no longer imports it.
. (Join-Path $scripts '4_環境情報の収集/scripts/5_共通処理/CollectionCommon.ps1')
function Save-Result([string]$Name,[string[]]$Records,[string]$Scopes='ddl,data,files,s3'){
    $path=Join-Path $testRoot ($Name+'.zip');if(Test-Path $path){Remove-Item -LiteralPath $path}
    $context=Get-CollectionContext $Name $configs (Join-Path $testRoot ($Name+'-output'))
    $Records=@($Records|Where-Object{$_ -notmatch '^(I\||B\|I\|)'})+@($global:testDdl|Where-Object{$_ -match '^(I\||B\|I\|)'})+@(New-InfoRecords 'environment' (Get-InputMetadata $context.Config $context.Plan $Scopes.Split(',')))
    Write-SnapshotZip $path (@('V|2',('P|'+$planId),('E|'+$Name),('C|'+$Scopes),('U|'+[DateTime]::UtcNow.ToString('o')))+$Records);return $path
}
$results+=Save-Result IT1 $referenceRecords;$results+=Save-Result IT2 $referenceRecords
$engine=(Get-Process -Id $PID).Path;$reportDir=Join-Path $testRoot 'reports';$report=Join-Path $reportDir 'comparison.xlsx'
function Test-Compare([int]$Expected,[string[]]$Files=$results,[switch]$NoLocal){
    $driver=Join-Path $testRoot 'compare-driver.ps1'
    $quote={param($s) "'"+$s.Replace("'","''")+"'"}
    $code="& "+(& $quote (Join-Path $scripts '5_比較レポート作成/scripts/Compare-Results.ps1'))+' -ConfigDirectory '+(& $quote $configs)+' -Results @('+(@($Files|ForEach-Object{& $quote $_}) -join ',')+') -ReportDirectory '+(& $quote $reportDir)
    if(-not $NoLocal){$code+=' -ReferenceDirectory '+(& $quote $comparison)}
    [IO.File]::WriteAllText($driver,$code+"; exit `$LASTEXITCODE",(New-Object Text.UTF8Encoding $true))
    $old=$ErrorActionPreference;$ErrorActionPreference='Continue'; & $engine -NoProfile -File $driver *> (Join-Path $testRoot 'last-compare.log');$rc=$LASTEXITCODE;$ErrorActionPreference=$old
    if($rc -ne $Expected){throw "Compare expected $Expected, got $rc. See $testRoot/last-compare.log"}
}
Test-Compare 0
$firstReportHash=Get-Sha $report
$reportLock=[IO.FileStream]::new((Join-Path $reportDir '.comparison.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None,4096,[IO.FileOptions]::DeleteOnClose)
try{Test-Compare 2}finally{$reportLock.Dispose()}
if((Get-Sha $report) -cne $firstReportHash){throw 'A concurrent comparison replaced the published report.'}
if(Test-Path -LiteralPath (Join-Path $reportDir '.comparison.lock')){throw 'The comparison lock was not cleaned up.'}
$cicdSheet=Read-XlsxXml $report 'xl/worksheets/sheet1.xml'
if($cicdSheet.SelectSingleNode("//*[local-name()='c' and @r='D1']").InnerText -cne 'CICDのハッシュ' -or $cicdSheet.SelectSingleNode("//*[local-name()='c' and @r='D2']").InnerText -cne '（点検対象外）'){throw 'CICD report header or excluded FILE scope is wrong.'}
foreach($header in @(@{Cell='E1';Name='IT1'},@{Cell='F1';Name='IT2'})){
    if($cicdSheet.SelectSingleNode("//*[local-name()='c' and @r='$($header.Cell)']").InnerText -cne ($header.Name+'のハッシュ')){throw 'A report header did not use Common_Name.'}
}
$categories=@(Get-ReportRows $report|Where-Object{$_.Index -gt 1}|Select-Object -ExpandProperty A -Unique)
foreach($category in @('FILE','S3','DB(DDL)','DB(DML)')){if($category -cnotin $categories){throw 'A report category does not use the canonical physical name.'}}
if(@($categories|Where-Object{$_ -cnotin @('FILE','S3','DB(DDL)','DB(DML)')}).Count){throw 'An unexpected category was written to the report.'}
$book=Read-XlsxXml $report 'xl/workbook.xml'
if((@($book.SelectNodes("//*[local-name()='sheet']")|ForEach-Object{$_.GetAttribute('name')}) -join ',') -cne '比較結果,タイムスタンプ,インプット情報,差分詳細'){throw 'The four report sheets are wrong.'}
$equalDetails=Read-XlsxXml $report 'xl/worksheets/sheet4.xml'
if(-not $equalDetails.DocumentElement.InnerText.Contains('差分はありません')){throw 'Equal assets were included in the detail sheet.'}
$inputSheet=Read-XlsxXml $report 'xl/worksheets/sheet3.xml'
$stampSheet=Read-XlsxXml $report 'xl/worksheets/sheet2.xml'
foreach($name in @('CICD','IT1','IT2')){
    if(-not $stampSheet.SelectSingleNode("//*[local-name()='c' and starts-with(@r,'A') and .='$name 収集']") -or -not $inputSheet.SelectSingleNode("//*[local-name()='c' and starts-with(@r,'B') and .='$name']")){throw 'Timestamp or input information did not use Common_Name.'}
}
$actualTime=[DateTime]::FromOADate([double]$stampSheet.SelectSingleNode("//*[local-name()='c' and @r='B2']").InnerText)
$expectedTime=[DateTimeOffset]::Parse($meta.CollectedUTC,[Globalization.CultureInfo]::InvariantCulture).UtcDateTime.AddHours(9)
if([Math]::Abs(($actualTime-$expectedTime).TotalSeconds) -gt 1){throw 'The collection timestamp was not converted from UTC to JST.'}
foreach($expected in @('2026-12-01T10:00:00',(& git -C $repo rev-parse HEAD),'[dbo].[CodeMaster]')){if(-not $inputSheet.DocumentElement.InnerText.Contains($expected)){throw 'Input metadata is missing.'}}
if(-not $inputSheet.DocumentElement.InnerText.Contains('DB適用資材')){throw 'The DB source commit metadata is missing.'}
foreach($label in @('Git取得（直近成功）','DB最新化','比較判定','比較条件の識別ハッシュ','比較対象')){if(-not $inputSheet.DocumentElement.InnerText.Contains($label)){throw 'Management information was not included in the workbook.'}}
if(-not $stampSheet.DocumentElement.InnerText.Contains('Git取得 fixture')){throw 'The Git acquisition timestamp is missing.'}
if(Test-Path -LiteralPath (Join-Path $reportDir '2_ツール管理情報')){throw 'An unnecessary management folder was created.'}
$persisted=Read-LocalMetadata (Join-Path $comparison 'baseline.json')
if($persisted.DbUpdate.Status -ne 'Success' -or -not $persisted.GitSync){throw 'Collection replaced required update/acquisition records.'}
if(-not (Test-Path (Join-Path $testRoot '2_Git資材の取得/outputs/git-sync.json')) -or -not (Test-Path (Join-Path $testRoot '3_ローカルDB最新化/outputs/db-update.json'))){throw 'Function execution records were not written into their own outputs.'}
$zip=[IO.Compression.ZipFile]::OpenRead($report)
try{foreach($entry in $zip.Entries){if(-not $entry.FullName.EndsWith('.xml')){continue};$reader=New-Object IO.StreamReader ($entry.Open());try{$text=$reader.ReadToEnd();foreach($secret in @('local-secret','ci-secret','UNCOMMITTED_SOURCE','ORIGINAL_VALUE')){if($text.Contains($secret)){throw 'Credentials or body content leaked into the workbook.'}}}finally{$reader.Dispose()}}}finally{$zip.Dispose()}
Test-Compare 0 -Files @($results[1],$results[2]) -NoLocal
Test-Compare 2 -Files @($results[1]) -NoLocal
# Foreign key changes affect the owning table; sequences have their own DDL rows.
foreach($change in @(
    @{Name=$tableAssetName;Body=$tableDefinition.Replace('"delete_referential_action_desc":"NO_ACTION"','"delete_referential_action_desc":"CASCADE"')},
    @{Name=$sequenceAssetName;Body=$sequenceDefinition.Replace('"increment_value":"1"','"increment_value":"2"')}
)){
    $changed=Replace-FileRecord $referenceRecords D $change.Name ([Text.Encoding]::Unicode.GetBytes($change.Body))
    [void](Save-Result IT2 $changed);Test-Compare 1
    $ddlRow=@(Get-ReportRows $report|Where-Object{$_.A -ceq 'DB(DDL)' -and $_.B -ceq $change.Name})
    if($ddlRow.Count -ne 1 -or $ddlRow[0].C -cne $ddlRow[0].E -or $ddlRow[0].C -ceq $ddlRow[0].F -or $ddlRow[0].F -cnotmatch '^[0-9A-F]{64}$'){throw 'A foreign key or sequence definition change was not reported in its DDL row.'}
    $detailSheet=Read-XlsxXml $report 'xl/worksheets/sheet4.xml'
    if(-not $detailSheet.DocumentElement.InnerText.Contains($change.Name) -or $detailSheet.DocumentElement.InnerText.Contains('差分はありません')){throw 'DDL differences were missing from the detail sheet.'}
    foreach($detailRow in $detailSheet.SelectNodes("//*[local-name()='row' and @r!='1']")){
        if($detailRow.SelectSingleNode("*[local-name()='c' and starts-with(@r,'C')]").InnerText -cne 'Git正本' -or $detailRow.SelectSingleNode("*[local-name()='c' and starts-with(@r,'D')]").InnerText -cne 'IT2'){throw 'Difference details did not use Common_Name and the reference label.'}
    }
    $expected=if($change.Name -ceq $tableAssetName){'CASCADE'}else{'"increment_value": "2"'}
    if(-not $detailSheet.DocumentElement.InnerText.Contains($expected)){throw 'The changed DDL field was not shown in the detail sheet.'}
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
Write-Host 'PASS: four sheets, captured DB/Git input metadata, available-only comparison, differences, missing marker and corrupt body rejection'
# Collect using a direct copy of the config, collection and shared folders.
$carried=Join-Path $testRoot 'copied-collector'
$carriedConfigs=Join-Path $carried '1_設定';New-Item -ItemType Directory -Path $carriedConfigs -Force|Out-Null
foreach($name in @('LOCAL','CICD')){Copy-Item -LiteralPath (Join-Path $configs ($name+'.psd1')) -Destination $carriedConfigs}
Copy-Item -LiteralPath (Join-Path $configs 'outputs') -Destination (Join-Path $carriedConfigs 'outputs') -Recurse
foreach($name in @('4_環境情報の収集','6_共通処理')){
    $destination=Join-Path $carried $name;New-Item -ItemType Directory -Path $destination|Out-Null
    Get-ChildItem -LiteralPath (Join-Path $root $name)|Where-Object{$_.Name -ne 'outputs'}|Copy-Item -Destination $destination -Recurse
}
$launchers=@(Get-ChildItem -LiteralPath (Join-Path $carried '4_環境情報の収集') -File -Filter '*.cmd')
if($launchers.Count -ne 1 -or $launchers[0].Name -cne '実行.cmd' -or -not ([IO.File]::ReadAllText($launchers[0].FullName)).Contains('%~dp0scripts\Collect.ps1')){throw 'Collection does not have one config-driven command launcher.'}
& (Join-Path $carried '4_環境情報の収集/scripts/Collect.ps1')
if($LASTEXITCODE -ne 0 -or -not @(Get-ChildItem (Join-Path $carried '4_環境情報の収集/outputs/CICD') -Filter '*.zip').Count){throw 'The unchanged three-folder copy did not collect successfully.'}
if(@(Get-ChildItem -LiteralPath $carried -Directory).Count -ne 3){throw 'Collection created unrelated function folders.'}
Write-Host 'PASS: copying only config, collection and shared folders unchanged; local outputs and scripts launchers'
if(Test-Path -LiteralPath $Bash){
    Copy-Item -LiteralPath (Join-Path $configs 'IT1.psd1') -Destination $carriedConfigs
    . (Join-Path $carried '4_環境情報の収集/scripts/5_共通処理/CollectionCommon.ps1')
    . (Join-Path $carried '4_環境情報の収集/scripts/5_共通処理/LinuxBridge.ps1')
    $context=Get-CollectionContext IT1 $carriedConfigs (Join-Path $carried '4_環境情報の収集/outputs/IT1')
    $scopes=@(Get-TargetScopes $context.Config)
    $info=Get-InputMetadata $context.Config $context.Plan $scopes
    $payload=New-LinuxPayload $context (Get-CollectionSql $context.Plan) $scopes $info
    $bin=Join-Path $testRoot 'bin';New-Item -ItemType Directory -Path $bin|Out-Null
    Write-Utf8 (Join-Path $testRoot 'ddl.records') $global:testDdl;Write-Utf8 (Join-Path $testRoot 'data.records') $global:testData
    Write-Utf8 (Join-Path $bin 'sqlcmd') @('#!/usr/bin/env bash','set -e','while (($#)); do case "$1" in -o) output=$2; shift 2;; -i) input=$2; shift 2;; *) shift;; esac; done','case "$input" in */ddl.sql) cat "$TEST_DDL" > "$output";; *) cat "$TEST_DATA" > "$output";; esac')
    Write-Utf8 (Join-Path $bin 'hostname') @('#!/usr/bin/env bash','printf "hostname must not be called\n" >&2','exit 99')
    Write-Utf8 (Join-Path $bin 'aws') @('#!/usr/bin/env bash','set -e','[[ ${TEST_AWS_FAIL:-0} != 1 ]] || exit 23','args="$*"','if [[ $args == *length* ]]; then printf "0\n"; elif [[ $args == *list-objects-v2* ]]; then printf "assets/image.txt\t\"etag\"\t4\nassets/empty/\t\"marker\"\t0\n"; elif [[ $args == *assets/empty/* ]]; then : > "${!#}"; else printf blob > "${!#}"; fi')
    $unixBin=(& $Bash -c 'cygpath -u "$1"' -- $bin).Trim();$unixRepo=(& $Bash -c 'cygpath -u "$1"' -- $repo).Trim()
    $cfgFile=Join-Path $payload.Payload 'config/IT1.env';Write-Utf8 $cfgFile @([IO.File]::ReadAllText($cfgFile),('FILE_app='+(Quote-Sh ($unixRepo+'/deploy/linux'))));[void](Write-PackageChecksums $payload.Payload)
    $env:TEST_DDL=(& $Bash -c 'cygpath -u "$1"' -- (Join-Path $testRoot 'ddl.records')).Trim();$env:TEST_DATA=(& $Bash -c 'cygpath -u "$1"' -- (Join-Path $testRoot 'data.records')).Trim()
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
    $bootstrapChunks=@([regex]::Matches($generatedMacro,"(?m)^sendln '([A-Za-z0-9+/=]{1,160})'$")|ForEach-Object{$_.Groups[1].Value}) -join ''
    if([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($bootstrapChunks)) -cne [IO.File]::ReadAllText((Join-Path $carried '4_環境情報の収集/scripts/5_共通処理/linux-session.sh')).Replace("`r`n","`n")){throw 'In-memory Linux bootstrap differs from its source.'}
    $old=$ErrorActionPreference;$ErrorActionPreference='Continue'
    $wire=@(Invoke-TestLinuxSession $payload 'linux.stderr')
    $rc=$script:linuxExitCode;$ErrorActionPreference=$old
    if($rc -ne 0 -or $wire[-1] -cne 'MC_DONE: IT1'){throw "Linux collection failed. See $testRoot/linux.stderr"}
    $encoded=Join-Path $testRoot 'linux.b64.partial';[IO.File]::WriteAllText($encoded,(@($wire|Where-Object{$_.StartsWith('MC_PART:')}|ForEach-Object{$_.Substring(8)}) -join "`n"))
    $archive=Join-Path $testRoot 'IT1.tar.gz';$hash=@($wire|Where-Object{$_.StartsWith('MC_HASH:')})[0].Substring(8)
    & (Join-Path $scripts '4_環境情報の収集/scripts/5_共通処理/Finalize-Result.ps1') -EncodedPath $encoded -OutputPath $archive -ExpectedSHA256 $hash
    if($LASTEXITCODE){throw 'Tera Term archive decoding failed.'}
    $captured=Read-ArchiveSnapshot $archive;$actual=Get-SnapshotAssets (Read-SnapshotRecords @($captured|Select-Object -Skip 5))
    foreach($key in $assetMaps.Keys){if(-not $actual.ContainsKey($key) -or $actual[$key].Hash -cne $assetMaps[$key].Hash){throw 'Linux asset/hash/body differs.'}}
    if($captured[1] -cne ('P|'+$planId)){throw 'Linux collection plan identity differs from LOCAL.'}
    if($captured[3] -cne ('C|'+($scopes -join ','))){throw 'Linux collected scopes do not match the config.'}
    $twoHopContext=$context.Clone();$twoHopContext.Config=$context.Config.Clone();$twoHopContext.Config.SecondSshHost='final-linux.example.internal'
    $twoHopPayload=New-LinuxPayload $twoHopContext (Get-CollectionSql $context.Plan) $scopes $info
    $twoHopMacro=[IO.File]::ReadAllText($twoHopPayload.Macro)
    if($twoHopPayload.Transport -ne 'terminal' -or $twoHopMacro -match '(?m)^scpsend ' -or -not $twoHopMacro.Contains('MC_UPLOAD_END:'+$twoHopPayload.RunId)){throw 'Two-hop collection must send its payload to the final terminal instead of SCP hop one.'}
    $cfgFile=Join-Path $twoHopPayload.Payload 'config/IT1.env';Write-Utf8 $cfgFile @([IO.File]::ReadAllText($cfgFile),('FILE_app='+(Quote-Sh ($unixRepo+'/deploy/linux'))));[void](Write-PackageChecksums $twoHopPayload.Payload)
    $twoHopWire=@(Invoke-TestLinuxSession $twoHopPayload 'linux-two-hop.stderr')
    if($script:linuxExitCode -ne 0 -or $twoHopWire[-1] -cne 'MC_DONE: IT1'){throw "Two-hop terminal collection failed. See $testRoot/linux-two-hop.stderr"}
    $twoHopBody=Join-Path $testRoot 'linux-two-hop.b64.partial';[IO.File]::WriteAllText($twoHopBody,(@($twoHopWire|Where-Object{$_.StartsWith('MC_PART:')}|ForEach-Object{$_.Substring(8)}) -join "`n"))
    $twoHopArchive=Join-Path $testRoot 'IT1-two-hop.tar.gz';$twoHopHash=@($twoHopWire|Where-Object{$_.StartsWith('MC_HASH:')})[0].Substring(8)
    & (Join-Path $scripts '4_環境情報の収集/scripts/5_共通処理/Finalize-Result.ps1') -EncodedPath $twoHopBody -OutputPath $twoHopArchive -ExpectedSHA256 $twoHopHash
    if($LASTEXITCODE){throw 'Two-hop collection archive decoding failed.'}
    $twoHopRecords=Read-ArchiveSnapshot $twoHopArchive;$twoHopAssets=Get-SnapshotAssets (Read-SnapshotRecords @($twoHopRecords|Select-Object -Skip 5))
    foreach($key in $assetMaps.Keys){if(-not $twoHopAssets.ContainsKey($key) -or $twoHopAssets[$key].Hash -cne $assetMaps[$key].Hash){throw 'Two-hop upload changed the DB/FILE/S3 snapshot contents.'}}
    Write-Host 'PASS: two-hop terminal transfer reaches the final session; DB/FILE/S3 hashes and archive validation remain identical'
    foreach($combination in @(@{File=$true;S3=$false;Expected='ddl,data,files'},@{File=$false;S3=$true;Expected='ddl,data,s3'})){
        $cfg=$context.Config.Clone();$cfg.CollectFILE=$combination.File;$cfg.CollectS3=$combination.S3
        if((@(Get-TargetScopes $cfg) -join ',') -cne $combination.Expected){throw 'Independent FILE/S3 collection settings were not applied.'}
    }
    $dbContext=$context.Clone();$dbContext.Config=$context.Config.Clone()
    $dbContext.Config.CollectFILE=$false;$dbContext.Config.CollectS3=$false
    $dbContext.Config.FileRoots=@{};$dbContext.Config.S3Roots=@{}
    $dbScopes=@(Get-TargetScopes $dbContext.Config)
    if(($dbScopes -join ',') -cne 'ddl,data'){throw 'Disabled FILE/S3 settings did not select DB collection only.'}
    $dbInfo=Get-InputMetadata $dbContext.Config $dbContext.Plan $dbScopes
    $dbPayload=New-LinuxPayload $dbContext (Get-CollectionSql $dbContext.Plan) $dbScopes $dbInfo
    $env:TEST_AWS_FAIL='1';$old=$ErrorActionPreference;$ErrorActionPreference='Continue'
    $dbWire=@(Invoke-TestLinuxSession $dbPayload 'linux-db.stderr')
    $rc=$script:linuxExitCode;$ErrorActionPreference=$old;$env:TEST_AWS_FAIL=$null
    if($rc -ne 0 -or $dbWire[-1] -cne 'MC_DONE: IT1'){throw 'DB-only collection accessed FILE or S3.'}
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
if($dynamic.SelectSingleNode("//*[local-name()='c' and @r='E1']").InnerText -cne 'STGのハッシュ'){throw 'Copied environment config did not add the ordered report column.'}
if($dynamic.SelectSingleNode("//*[local-name()='c' and @r='E2']").InnerText -cne '（点検対象外）'){throw 'The copied config scope was not applied.'}
& (Join-Path $scripts '5_比較レポート作成/scripts/Run-Comparison.ps1') -ConfigDirectory $configs -Results ($results+@($stgResult)) -ReportDirectory (Join-Path $testRoot 'workflow-report')
if($LASTEXITCODE -ne 0 -or -not (Test-Path (Join-Path $testRoot 'workflow-report/1_ローカル資材の収集結果/baseline.txt'))){throw 'The full comparison entry point did not collect local inputs and create a report.'}
Write-Host 'PASS: config-only additional environment, Common_Name/order/scope and full comparison entry point'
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
if($rc -ne 0 -or -not (Test-Path (Join-Path $defaultRoot '5_比較レポート作成/outputs/comparison.xlsx'))){throw 'Default input/output paths failed in the copied tree.'}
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
& (Join-Path $defaultRoot '5_比較レポート作成/scripts/Run-Comparison.ps1')
if($LASTEXITCODE -ne 0 -or -not (Test-Path (Join-Path $defaultRoot '5_比較レポート作成/outputs/1_ローカル資材の収集結果/baseline.txt'))){throw 'Local comparison required collection scripts.'}
if(Test-Path -LiteralPath (Join-Path $defaultRoot '4_環境情報の収集/scripts')){throw 'Local comparison created collection scripts.'}
$isolatedInputSheet=Read-XlsxXml (Join-Path $defaultRoot '5_比較レポート作成/outputs/comparison.xlsx') 'xl/worksheets/sheet3.xml'
foreach($label in @('DB適用資材','Git取得（直近成功）','DB最新化',(& git -C $repo rev-parse HEAD))){if(-not $isolatedInputSheet.DocumentElement.InnerText.Contains($label)){throw 'Independent comparison lost DB/Git input metadata.'}}
Write-Host 'PASS: local DB, Git assets and execution records included without collection scripts'
Write-Host "All checks passed. Fixtures: $testRoot"
