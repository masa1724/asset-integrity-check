param([string]$Bash='C:/Program Files/Git/bin/bash.exe')
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
. (Join-Path $root '4_環境情報の収集/scripts/5_共通処理/CollectionCommon.ps1')
. (Join-Path $root '4_環境情報の収集/scripts/5_共通処理/LinuxBridge.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/1_共通処理/SnapshotReader.ps1')
. (Join-Path $PSScriptRoot 'fixtures.ps1')

$output=Join-Path $root ('7_開発・検証/outputs/glue-test-'+[Guid]::NewGuid().ToString('N'))
$configs=Join-Path $output '1_設定'
$bin=Join-Path $output 'bin'
foreach($path in @($configs,$bin)){[void][IO.Directory]::CreateDirectory($path)}
function Save-Config($Config){
    [IO.File]::WriteAllText((Join-Path $configs ($Config.Name+'.psd1')),(ConvertTo-EnvironmentConfigText $Config),[Text.UTF8Encoding]::new($true))
}
$local=@{Name='LOCAL';Platform='Windows';Schemas=@('dbo');DmlTables=@(@{Table='CodeMaster'});CollectLocal=$false}
Save-Config $local
$base=@{Platform='Linux';Server='fixture';Database='fixture';User='';Password='';SshHost='fixture'}
foreach($name in @('IT1','IT2','IT3','CICD')){
    $config=$base.Clone()
    $config.Name=$name
    if($name -ceq 'CICD'){$config.Platform='Windows'}
    else{$config.Glue=@{JobNamesCommand="printf '%s\n' $name-daily-job,daily-job $name-equal-job,equal-job only-$name"}}
    Save-Config $config
}
foreach($name in @('CICD','LOCAL')){
    $invalid=@{Name=$name;Platform='Windows';Glue=@{JobNamesCommand='aws glue list-jobs'}}
    $caught=$false
    try{[void](Normalize-EnvironmentConfig $invalid)}catch{$caught=$_.Exception.Message -like '*Collect_Glue*Linux*'}
    if(-not $caught){throw "Glue was accepted on $name"}
}
Write-Utf8 (Join-Path $bin 'sqlcmd') @('#!/usr/bin/env bash','exit 0')
Write-Utf8 (Join-Path $bin 'aws') @'
#!/usr/bin/env bash
set -eu
[[ $1 == glue && $2 == get-job && $3 == --job-name=* && $4 == --output && $5 == json ]]
job=${3#--job-name=}
if [[ $job == both-failed-job || $job == IT2-failed-job ]]; then exit 42; fi
if [[ $job == empty-job ]]; then exit 0; fi
if [[ $job == malformed-job ]]; then printf '%s\n' 'not JSON'; exit 0; fi
if [[ $TEST_GLUE_ENV == IT1 ]]; then
    printf '{"Job":{"Name":"%s","CreatedOn":"2026-01-01T00:00:00Z","LastModifiedOn":1767225600,"NumberOfWorkers":2,"DefaultArguments":{"--key":"x","--Key":"y"}}}\n' "$job"
elif [[ $job == "$TEST_GLUE_ENV-equal-job" || $job == zz-later-job ]]; then
    printf '{"Job":{"DefaultArguments":{"--Key":"y","--key":"x"},"LastModifiedOn":"2026-02-02T00:00:00Z","NumberOfWorkers":2,"Name":"%s"}}\n' "$job"
else
    printf '{"Job":{"Name":"%s","NumberOfWorkers":5}}\n' "$job"
fi
'@
$unixBin=(& $Bash -c 'cygpath -u "$1"' -- $bin).Trim()
$driver=Join-Path $output 'collect-fixture.sh'
Write-Utf8 $driver @'
#!/usr/bin/env bash
set -e
export PATH="$1:$PATH" ASSET_CHECK_RUN_ROOT="$(cygpath -u "$2")" ASSET_CHECK_RUN_ID="$3" TEST_GLUE_ENV="$4"
exec bash "$(cygpath -u "$5")" "$4"
'@

function Invoke-GlueFixture([string]$Name,[string]$Case,[string]$Failure) {
    $collection=Join-Path $output $Case
    $context=Get-CollectionContext $Name $configs $collection
    $scopes=@(Get-TargetScopes $context.Config)
    $payload=New-LinuxPayload $context (Get-CollectionSql $context.Plan) $scopes (Get-InputMetadata $context.Config $context.Plan $scopes)
    $run=Join-Path $collection 'remote'
    [void][IO.Directory]::CreateDirectory($run)
    Write-Utf8 (Join-Path $run '.session') $payload.RunId
    $log=Join-Path $collection 'mock-linux.log'
    try{
        $oldPreference=$ErrorActionPreference
        try{
            $ErrorActionPreference='Continue'
            & $Bash $driver.Replace('\','/') $unixBin $run $payload.RunId $Name (Join-Path $payload.Payload 'scripts/linux/collect-linux.sh') *> $log
            $code=$LASTEXITCODE
        }finally{$ErrorActionPreference=$oldPreference}
        $result=Join-Path $run 'work/result.tar.gz'
        if($Failure){
            if(-not $code -or (Test-Path -LiteralPath $result) -or -not (Get-Content -LiteralPath $log -Raw).Contains($Failure)){throw "Expected Glue failure in $log"}
        }else{
            if($code){throw "Glue collection failed. See $log"}
            return $result
        }
    }finally{Remove-LinuxRuntime $payload.Runtime $context.OutputDirectory}
}

$it1=Invoke-GlueFixture IT1 'it1'
$it2=Invoke-GlueFixture IT2 'it2'
$capture=Read-SnapshotDocument (Read-ArchiveSnapshot $it2)
if('glue' -cnotin $capture.Metadata.Scopes -or @(($capture.RecordLines) -cmatch '^G\|').Count -ne 3){throw 'Glue scope or report records were not collected.'}
$snapshot=Read-SnapshotRecords $capture.RecordLines -Metadata $capture.Metadata
$aliased=$snapshot.Records | Where-Object Name -CEQ 'equal-job'
if($aliased.PhysicalName -cne 'IT2-equal-job' -or
   -not [Text.Encoding]::UTF8.GetString($aliased.Body).Contains('"Name":"IT2-equal-job"') -or
   -not $aliased.GlueDefinition.Json.Contains('"Name":"equal-job"')){
    throw 'The capture did not preserve the actual name and normalize Job.Name for comparison.'
}
$legacyFile=Join-Path $output 'old-it3.zip'
Write-SnapshotZip $legacyFile (New-SnapshotHeader ([ordered]@{
    Environment='IT3';PlanId=(Get-CollectionContext IT3 $configs).PlanId;Scopes=@('ddl','data');CollectedUTC=[DateTime]::UtcNow.ToString('o')
}))
$reports=Join-Path $output 'reports'
& (Join-Path $root '5_比較レポート作成/scripts/Compare-Results.ps1') -ConfigDirectory $configs -Results $it1,$it2,$legacyFile -ReportDirectory $reports
if($LASTEXITCODE -ne 1){throw 'Expected a Glue comparison with differences.'}
$report=Get-TestComparisonReport $reports
$rows=@(Get-ReportRows $report)
$daily=$rows | Where-Object B -CEQ 'daily-job'
$equal=$rows | Where-Object B -CEQ 'equal-job'
if($daily.Decision -cne '不一致' -or $equal.Decision -cne '一致' -or
   $daily.Element.SelectSingleNode('./td[@data-environment="IT3"]/span[@class="asset-state"]').InnerText -cne '未収集' -or
   $daily.Element.SelectSingleNode('./td[@data-environment="CICD"]/span[@class="asset-state"]').InnerText -cne '対象外'){
    throw 'The comparison did not separate definition changes, old results, and out-of-scope environments.'
}
$html=Read-TestHtmlReport $report
foreach($text in @('定義変更','ジョブ欠落','ジョブ追加','NumberOfWorkers','作成 2026-01-01 09:00:00')){
    if(-not $html.DocumentElement.InnerText.Contains($text)){throw "Glue report is missing $text"}
}
if(-not $html.SelectSingleNode('//nav//a[@class="index-file-link" and .="daily-job"]') -or
   $html.SelectSingleNode('//article[contains(.,"LastModifiedOn")]')){
    throw 'The report used a filename or included timestamps in the JSON comparison.'
}
foreach($envName in @('IT1','IT2')){
    $actual=$envName+'-equal-job'
    if(-not $html.SelectSingleNode("//section[@id='inputs-view']//tr[td[1]='equal-job' and td[2]='$envName' and td[3]='$actual']")){
        throw "The report omitted the actual name of a matched Glue job in $envName."
    }
    if(-not @($rows | Where-Object B -CEQ "only-$envName").Count){
        throw "The original one-column format was not compared for $envName."
    }
}

$it2Config=Read-EnvironmentConfig $configs 'IT2'
$it2Config.Glue.JobNamesCommand='true';Save-Config $it2Config
$empty=Read-SnapshotDocument (Read-ArchiveSnapshot (Invoke-GlueFixture IT2 'empty'))
if('glue' -cnotin $empty.Metadata.Scopes -or ($empty.RecordLines -cmatch '^G\|').Count -or
   -not (Get-Content -LiteralPath (Join-Path $output 'empty/mock-linux.log') -Raw).Contains('0件')){
    throw 'The empty job list did not produce a collected, empty Glue scope with a warning.'
}
$it2Config.Glue.JobNamesCommand='false | cat';Save-Config $it2Config
Invoke-GlueFixture IT2 'list-failure' 'Collect_Glue.JobNamesCommand'
$it2Config.Glue.JobNamesCommand="printf '%s\n' first,same-name second,same-name";Save-Config $it2Config
Invoke-GlueFixture IT2 'duplicate-alias' 'Glueの比較用名称が重複しています: same-name'
$it2Config.Glue.JobNamesCommand="printf '%s\n' 'missing-alias,'";Save-Config $it2Config
Invoke-GlueFixture IT2 'invalid-alias' '実ジョブ名,比較用名称を出力してください'
$it1Config=Read-EnvironmentConfig $configs 'IT1'
$it1Config.Glue.JobNamesCommand="printf '%s\n' IT1-failed-job,failed-job both-failed-job zz-later-job";Save-Config $it1Config
$it2Config.Glue.JobNamesCommand="printf '%s\n' IT2-failed-job,failed-job both-failed-job empty-job malformed-job zz-later-job";Save-Config $it2Config
$withFailures1=Invoke-GlueFixture IT1 'failures-it1'
$withFailures2=Invoke-GlueFixture IT2 'failures-it2'
$failedSnapshot=Read-SnapshotRecords (Read-SnapshotDocument (Read-ArchiveSnapshot $withFailures2)).RecordLines
$jobs=@($failedSnapshot.Records | Where-Object Kind -CEQ 'G')
if($jobs.Count -ne 5 -or @($jobs | Where-Object {$_.GlueDefinition.Error}).Count -ne 4 -or
   ($jobs | Where-Object Name -CEQ 'zz-later-job').GlueDefinition.Error -or
   ($jobs | Where-Object Name -CEQ 'failed-job').PhysicalName -cne 'IT2-failed-job' -or
   (Get-Content -LiteralPath (Join-Path $output 'failures-it2/mock-linux.log') -Raw) -notmatch '取得できませんでした: IT2-failed-job'){
    throw 'A failed Glue definition was not recorded or prevented collection of a later job.'
}

foreach($case in @(
    @{Name='compare-failures';Environments=@('IT1','IT2');Returns=@($withFailures1,$withFailures2);LaterVerdict='一致'}
    @{Name='single-with-failures';Environments=@('IT2');Returns=@($withFailures2);LaterVerdict='比較不可'}
)){
    $failureReports=Join-Path $output $case.Name
    & (Join-Path $root '5_比較レポート作成/scripts/Compare-Results.ps1') -ConfigDirectory $configs -Environment $case.Environments -Results $case.Returns -ReportDirectory $failureReports
    if($LASTEXITCODE -ne 1){throw "Collection failures must generate a report with exit code 1: $($case.Name)"}
    $failureReport=Get-TestComparisonReport $failureReports
    $failureRows=@(Get-ReportRows $failureReport)
    foreach($name in @('failed-job','both-failed-job','empty-job','malformed-job')){
        $row=$failureRows | Where-Object B -CEQ $name
        if($row.Decision -cne '不一致' -or
           -not $row.Element.SelectSingleNode('./td[@data-environment="IT2"]/span[@class="asset-state" and .="取得失敗"]') -or
           -not $row.Element.SelectSingleNode('./td[@class="comparison-summary"]/ul/li[@data-env="IT2" and @data-type="collection-error"]') -or
           $row.Element.SelectSingleNode('./td[@class="comparison-summary"]/ul/li[@data-type="presence"]')){
            throw "The report treated a Glue failure as missing or equal: $name"
        }
    }
    $afterFailure=$failureRows | Where-Object B -CEQ 'zz-later-job'
    if($afterFailure.Decision -cne $case.LaterVerdict){throw 'The report did not process a subsequently collected job normally.'}
    if($case.Environments.Count -eq 2){
        $both=$failureRows | Where-Object B -CEQ 'both-failed-job'
        if($both.Element.SelectNodes('./td[@class="comparison-summary"]/ul/li[@data-type="collection-error"]').Count -ne 2){
            throw 'The report did not show failures for both environments.'
        }
    }
}
Write-Host 'PASS: Glue definition failures and invalid output keep collection running and publish mismatches'
Write-Host "PASS: Glue Linux collection, comparison names, old result compatibility and job definition comparison. Report: $report"
