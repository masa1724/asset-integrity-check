param([string]$Bash='C:/Program Files/Git/bin/bash.exe')
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
. (Join-Path $root '4_環境情報の収集/scripts/5_共通処理/CollectionCommon.ps1')
. (Join-Path $root '4_環境情報の収集/scripts/5_共通処理/LinuxBridge.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/Collect-LocalInputs.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/1_共通処理/SnapshotReader.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/1_共通処理/AssetPolicies.ps1')
. (Join-Path $PSScriptRoot 'fixtures.ps1')
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$output=Join-Path $root ('7_開発・検証/outputs/asset-selection-'+[Guid]::NewGuid().ToString('N'))
$configs=Join-Path $output '1_設定'
$bin=Join-Path $output 'bin'
$objects=Join-Path $output 'objects'
$reference=Join-Path $output 'reference'
foreach($path in @($configs,$bin,$objects)){[void][IO.Directory]::CreateDirectory($path)}
function Save-Config($Config){
    [IO.File]::WriteAllText((Join-Path $configs ($Config.Name+'.psd1')),(ConvertTo-EnvironmentConfigText $Config),[Text.UTF8Encoding]::new($true))
}
function Write-Asset([string]$Base,[string]$Relative,[string]$Content,[switch]$Archive){
    $path=Join-Path $Base $Relative
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    if(-not $Archive){Write-Utf8 $path $Content;return}
    $zip=[IO.Compression.ZipFile]::Open($path,[IO.Compression.ZipArchiveMode]::Create)
    try{
        foreach($name in @('settings.conf','settings.properties','skip.conf','other.conf')){
            $entry=$zip.CreateEntry($name)
            $writer=[IO.StreamWriter]::new($entry.Open(),[Text.UTF8Encoding]::new($false))
            try{$writer.Write($Content)}finally{$writer.Dispose()}
        }
    }finally{$zip.Dispose()}
}
function Get-UnixPath([string]$Path){
    $unix=(& $Bash -c 'cygpath -u "$1"' -- $Path)
    if($LASTEXITCODE){throw 'Cannot convert fixture path for Bash.'}
    return $unix.Trim()
}
$local=Import-EnvironmentConfigData (Join-Path $root '1_設定/LOCAL.example.psd1')
$local.Remove('UpdateScripts')
$local.GitRoot=$output
$localApp=Join-Path $output 'git/app'
$localJobs=Join-Path $output 'git/jobs'
$local.FileSets=@(
    @{Id='app';SourcePath=$localApp;PathAliases=@{'lib/source-*.jar'='lib/service.jar'}},
    @{Id='jobs';SourcePath=$localJobs}
)
$local.S3Sets=@(@{Id='assets';Markers=@('','required/')})
$local.ArchiveFiles=@(
    @{Type='FILE';Id='app';Path='lib/service.jar'},
    @{Type='S3';Id='assets';Path='packages/edge.zip';UseReference=$false}
)
Write-Asset $localApp 'lib/source-1.jar' 'mode=git' -Archive
Write-Asset $localApp 'draft.txt' 'draft'
Write-Asset $localApp 'lib/info.conf' 'value=stable'
Write-Asset $localJobs 'daily.sh' '# scheduled'
Save-Config $local
if(-not (Collect-LocalInputs $configs $reference)){throw 'The LOCAL fixture must capture its FILE roots.'}
$localSnapshot=Read-SnapshotDocument ([IO.File]::ReadAllLines((Join-Path $reference 'LOCAL_snapshot.txt')))
if($localSnapshot.Metadata.Scopes -ccontains 's3'){throw 'A marker-only set must not collect a LOCAL folder.'}

Write-Utf8 (Join-Path $bin 'sqlcmd') @('#!/usr/bin/env bash','exit 0')
Write-Utf8 (Join-Path $bin 'aws') @'
#!/usr/bin/env bash
set -euo pipefail
if [[ $1 == s3 ]]; then
    [[ $2 == cp && $5 == --recursive ]]
    source=${3#s3://}; bucket=${source%%/*}; prefix=${source#*/}; output=$4
    shift 5
    excludes=()
    while (($#)); do
        case $1 in
            --only-show-errors) shift ;;
            --exclude) excludes+=("$2"); shift 2 ;;
            --exclude=*) excludes+=("${1#*=}"); shift ;;
            *) exit 2 ;;
        esac
    done
    root=$TEST_OBJECT_ROOT/$bucket
    while IFS= read -r -d '' file; do
        relative=${file#"$root"/}
        for pattern in "${excludes[@]}"; do [[ $relative != $pattern ]] || continue 2; done
        mkdir -p -- "$(dirname -- "$output/$relative")"
        cp -- "$file" "$output/$relative"
        printf '%s/%s%s\n' "$bucket" "$prefix" "$relative" >> "$TEST_AWS_TRACE"
    done < <(find "$root" -type f -print0)
    exit
fi
[[ $1 == s3api ]]; operation=$2; shift 2
bucket=''; prefix=''; key=''; query=''; output=''
while (($#)); do
    case $1 in
        --bucket) bucket=$2; shift 2;;
        --prefix) prefix=$2; shift 2;;
        --key) key=$2; shift 2;;
        --query) query=$2; shift 2;;
        --output|--if-match) shift 2;;
        *) output=$1; shift;;
    esac
done
root=$TEST_OBJECT_ROOT/$bucket
if [[ $operation == list-objects-v2 ]]; then
    [[ ${TEST_EXACT_ONLY-0} == 0 || $bucket != fixture-it1 ]]
    if [[ $query == length* ]]; then printf '0\n'; exit; fi
    while IFS= read -r -d '' file; do
        printf '%s%s\t"etag"\t%s\t2026-12-01T07:00:00Z\n' "$prefix" "${file#"$root"/}" "$(stat -c %s "$file")"
    done < <(find "$root" -type f -print0)
elif [[ $operation == head-object || $operation == get-object ]]; then
    file=$root/${key#release/}
    if [[ ! -f $file ]]; then
        printf 'An error occurred (404) when calling the HeadObject operation: Not Found\n' >&2
        exit 254
    fi
    if [[ $operation == head-object ]]; then
        printf '"etag"\t%s\t2026-12-01T07:00:00Z\n' "$(stat -c %s "$file")"
    else
        cp -- "$file" "$output"
        printf '%s/%s\n' "$bucket" "$key" >> "$TEST_AWS_TRACE"
    fi
else
    exit 2
fi
'@
$driver=Join-Path $PSScriptRoot 'linux-cleanup.sh'
$session=Join-Path $root '4_環境情報の収集/scripts/5_共通処理/linux-session.sh'
$compare=Join-Path $root '5_比較レポート作成/scripts/Compare-Results.ps1'
$unixBin=Get-UnixPath $bin
$captured=@{}
function Collect-TestArchive([string]$Name,[string]$Case) {
    $context=Get-CollectionContext $Name $configs (Join-Path $output ('payload-'+$Case))
    $scopes=@(Get-TargetScopes $context.Config)
    $payload=New-LinuxPayload $context (Get-CollectionSql $context.Plan) $scopes (Get-InputMetadata $context.Config $context.Plan $scopes)
    try{
        $fixture=Join-Path $output ('linux-'+$Case)
        $old=$ErrorActionPreference;$ErrorActionPreference='Continue'
        try{
            $wire=@(& $Bash -c 'export PATH="$1:$PATH"; bash "$2" "$3" "$4" collect "$5" "$6"' -- $unixBin $driver.Replace('\','/') $session.Replace('\','/') $fixture.Replace('\','/') $payload.Archive.Replace('\','/') $Name 2> (Join-Path $output ($Case+'.stderr')))
            $code=$LASTEXITCODE
        }finally{$ErrorActionPreference=$old}
        if($code -ne 0 -or $wire[-1] -cne ('MC_DONE: '+$Name)){throw "Linux collection failed: $Case. See $output."}
        $archive=Join-Path $output ($Case+'.tar.gz')
        [IO.File]::Move((Join-Path $fixture 'result.tar.gz'), $archive)
        $document=Read-SnapshotDocument (Read-ArchiveSnapshot $archive)
        $captured[$Case]=Read-SnapshotRecords $document.RecordLines -AssetPolicies (Get-EnvironmentAssetPolicies $context.Config) -Metadata $document.Metadata
        return $archive
    }finally{Remove-LinuxRuntime $payload.Runtime $context.OutputDirectory}
}

function Compare-Selection([string]$Case,[string[]]$Results,[int]$Code,[switch]$WithReference,[string[]]$ExpectedError) {
    $reportDir=Join-Path $output ('reports/'+$Case)
    [void][IO.Directory]::CreateDirectory($reportDir)
    $params=@{ConfigDirectory=$configs;Environment=@('IT1','IT2');Results=$Results;ReportDirectory=$reportDir}
    if($WithReference){$params.ReferenceDirectory=$reference}
    $log=Join-Path $reportDir 'comparison.log'
    & $compare @params *>&1 | Out-File -LiteralPath $log -Width 4096
    if($LASTEXITCODE -ne $Code){throw "Unexpected comparison exit code for $Case. See $log."}
    if($Code -eq 2){
        $reportLog=[IO.File]::ReadAllText($log)
        foreach($message in $ExpectedError){
            if(-not $reportLog.Contains($message)){throw "Expected error text was missing: $message. See $log."}
        }
    }else{return (Get-TestComparisonReport $reportDir)}
}

$oldObjectRoot=$env:TEST_OBJECT_ROOT;$oldAwsTrace=$env:TEST_AWS_TRACE
$env:TEST_OBJECT_ROOT=Get-UnixPath $objects
$tracePath=Join-Path $output 'aws.trace'
$env:TEST_AWS_TRACE=Get-UnixPath $tracePath
try{
    $results=@(foreach($name in @('IT1','IT2')){
        $base=Join-Path $output $name
        $jobs=if($name -ceq 'IT1'){'jobs'}else{'batch-jobs'}
        $prefix=if($name -ceq 'IT1'){'service-[stable]-'}else{'worker-'}
        $bucket='fixture-'+$name.ToLowerInvariant()
        Write-Asset $base ('lib/'+$prefix+'2.jar') ("mode=$name") -Archive
        Write-Asset $base 'lib/info-v2.cfg' 'value=stable'
        Write-Asset $base 'draft.txt' 'draft'
        Write-Asset $base ($jobs+'/daily.sh') '# scheduled'
        Write-Asset $base 'ignore[1]/child.txt' 'excluded'
        Write-Asset $base 'ignore1/child.txt' 'collected'
        Write-Asset (Join-Path $objects $bucket) ('packages/remote-'+$name+'.zip') ("edge=$name") -Archive
        Write-Asset (Join-Path $objects $bucket) 'skip.txt' 'excluded object'
        Write-Asset (Join-Path $objects $bucket) 'skip[1].txt' 'excluded literal key'
        Write-Asset (Join-Path $objects $bucket) 'skip1.txt' 'included similar key'
        Write-Asset (Join-Path $objects $bucket) 'tmp/sub/note.txt' 'excluded subtree'
        $cfg=Import-EnvironmentConfigData (Join-Path $root ('1_設定/'+$name+'.example.psd1'))
        $cfg.SshHost='selection-fixture'
        $cfg.FileRoots=@{
            app=@{Path=(Get-UnixPath $base);ExcludeFiles=@('draft.txt');ExcludeFolders=@($jobs,'ignore[1]')
                PathAliases=@{('lib/'+$prefix+'*.jar')='lib/service.jar';'lib/info-*.cfg'='lib/info.conf'}}
            jobs=(Get-UnixPath (Join-Path $base $jobs))
        }
        $cfg.S3Roots=@{assets=@{Path=('s3://'+$bucket+'/release/');PathAliases=@{'packages/remote-*.zip'='packages/edge.zip'}}}
        if($name -ceq 'IT1'){$cfg.S3Roots.assets.ExcludeObjects=@('skip.txt','skip[1].txt');$cfg.S3Roots.assets.ExcludePrefixes=@('tmp')}
        Save-Config $cfg
        Collect-TestArchive $name $name
    })
    foreach($name in @('IT1','IT2')){
        $names=@($captured[$name].Records|ForEach-Object Name)
        if('jobs/daily.sh' -cnotin $names -or 'app/draft.txt' -cin $names -or @($names|Where-Object{$_ -cmatch '^app/(jobs|batch-jobs)/'}).Count){
            throw "FILE exclusions did not capture the jobs directory only once in $name."
        }
        if('app/ignore1/child.txt' -cnotin $names -or 'app/ignore[1]/child.txt' -cin $names){throw "FILE exclusion did not treat folder names literally in $name."}
    }
    $trace=[IO.File]::ReadAllText($tracePath)
    if($trace.Contains('fixture-it1/release/skip.txt') -or $trace.Contains('fixture-it1/release/tmp/') -or
        $trace.Contains('fixture-it1/release/skip[1].txt') -or -not $trace.Contains('fixture-it1/release/skip1.txt') -or
        -not $trace.Contains('fixture-it2/release/skip.txt') -or -not $trace.Contains('fixture-it2/release/tmp/sub/note.txt')){
        throw 'S3 exclusions did not suppress downloads only in the configured environment.'
    }
    $report=Compare-Selection 'all-rules' $results 1 -WithReference
    $hashOnly=$captured.IT2.Records | Where-Object Name -CEQ 'app/lib/info-v2.cfg'
    if($hashOnly.Hash -cnotmatch '^[0-9A-F]{64}$' -or $null -ne $hashOnly.Body){throw 'The default should capture only the file hash.'}
    $rows=@(Get-ReportRows $report)
    foreach($name in @('app/lib/service.jar!/settings.conf','assets/packages/edge.zip!/settings.conf')){
        $row=@($rows|Where-Object B -CEQ $name)[0]
        if($row.Decision -cne '不一致' -or $row.E -cnotmatch '^[0-9A-F]{64}$' -or $row.F -cnotmatch '^[0-9A-F]{64}$'){throw "Archive contents did not use the same comparison name: $name"}
    }
    foreach($name in @('jobs/daily.sh','app/lib/info.conf')){
        if(@($rows|Where-Object B -CEQ $name)[0].Decision -cne '一致'){throw "Logical FILE was not matched: $name"}
    }
    foreach($name in @('app/draft.txt','assets/skip.txt','assets/tmp/sub/note.txt')){
        if(@($rows|Where-Object B -CEQ $name)[0].E -cne '（点検対象外）'){throw "An excluded asset was treated as missing: $name"}
    }
    [xml]$html=[IO.File]::ReadAllText((Join-Path (Split-Path $report -Parent) 'diff.html'))
    foreach($label in @('lib/source-1.jar','lib/service-[stable]-2.jar','lib/worker-2.jar','packages/remote-IT1.zip')){
        if(-not $html.SelectSingleNode('//section[@id="inputs-view"]').InnerText.Contains($label)){
            throw "The reports lost the actual filename: $label"
        }
    }
    $local.S3Sets[0].Markers=@('','required/','added-after-collection/')
    $local.CollectLocal=$false
    Save-Config $local
    $markerReport=Compare-Selection 'markers-without-local' $results 1
    $markerRows=@(Get-ReportRows $markerReport)
    foreach($marker in @('assets/','assets/required/','assets/added-after-collection/')){
        $row=@($markerRows|Where-Object B -CEQ ($marker+'（0byteマーカー）'))[0]
        if($row.C -cne 'あり（設定）' -or $row.E -cne '（なし）' -or $row.F -cne '（なし）' -or $row.Decision -cne '不一致'){
            throw "The settings-only marker was not checked: $marker"
        }
    }
    $markerPages=@(Get-ReportDifferencePages $markerReport|Where-Object Name -CEQ 'assets/required/（0byteマーカー）')
    if($markerPages.Count -ne 2 -or -not $markerPages[0].Text.Contains('LOCALの設定')){throw 'Expected markers need links for each missing environment.'}
    $singleReport=Compare-Selection 'markers-with-one-environment' @($results[0]) 1
    $singleRoot=@(Get-ReportRows $singleReport|Where-Object B -CEQ 'assets/（0byteマーカー）')[0]
    if($singleRoot.Decision -cne '不一致' -or $singleRoot.ComparisonDetail -cne 'LOCAL・IT1で比較'){throw 'One S3 capture should be enough to check an expected marker.'}

    $before=Join-Path $output 'IT1/lib/service-[stable]-2.jar'
    $after=Join-Path $output 'IT1/lib/service.jar'
    [IO.File]::Move($before,$after)
    try {
        $aliased=Collect-TestArchive IT1 'already-aliased'
        $aliasedReport=Compare-Selection 'alias-destination-present' @($aliased,$results[1]) 1
        $aliasedLog=[IO.File]::ReadAllText((Join-Path $output 'reports/alias-destination-present/comparison.log'))
        if(-not $aliasedReport -or -not $aliasedLog.Contains("後の名前 'app/lib/service.jar' が存在します")){
            throw 'An existing PathAliases destination did not produce a report and a warning.'
        }
    } finally { [IO.File]::Move($after,$before) }

    $cfg=Read-EnvironmentConfig $configs IT1
    $cfg.FileRoots.app.ExcludeFiles=@('draft.txt','another.txt')
    Save-Config $cfg
    Compare-Selection 'stale-exclusion' $results 2 -ExpectedError @('PathAliases または除外設定が変更されています','IT1 を現在の設定で再収集')
    $cfg.FileRoots.app.ExcludeFiles=@('draft.txt')
    Save-Config $cfg
    Write-Asset (Join-Path $output 'IT1') 'lib/service-[stable]-3.jar' 'another version' -Archive
    $conflict=Collect-TestArchive IT1 'conflict'
    Compare-Selection 'alias-collision' @($conflict,$results[1]) 2 -ExpectedError @(
        "IT1 の PathAliases で照合名 'app/lib/service.jar' が重複",'app/lib/service-[stable]-2.jar','app/lib/service-[stable]-3.jar'
    )

    $local.CollectLocal=$true
    $local.TextExtensions=@('.PrOpErTiEs')
    $local.FileSets[0].Include=@('lib/service.jar','lib/info.conf','lib/app.properties','draft.txt','empty/')
    $local.FileSets[0].Exclude=@('draft.txt')
    Write-Asset $localApp 'lib/app.properties' 'property=LOCAL'
    [void][IO.Directory]::CreateDirectory((Join-Path $localApp 'empty'))
    $localAssets=Join-Path $output 'git/assets'
    Write-Asset $localAssets 'skip1.txt' 'excluded from comparison'
    Write-Asset $localAssets 'flags.properties' 's3-property=LOCAL'
    $local.S3Sets=@(@{Id='assets';SourcePath=$localAssets;Include=@('packages/edge.zip','skip1.txt','flags.properties');Exclude=@('skip1.txt')})
    foreach($spec in $local.ArchiveFiles){
        $spec.Include=@('settings.conf','settings.properties','skip.conf')
        $spec.Exclude=@('skip.conf')
    }
    Save-Config $local
    if(-not (Collect-LocalInputs $configs $reference)){throw 'The selected LOCAL files were not captured.'}
    [IO.File]::WriteAllText($tracePath,'')
    $env:TEST_EXACT_ONLY='1'
    $filtered=@(foreach($name in @('IT1','IT2')){
        $cfg=Read-EnvironmentConfig $configs $name
        $app=$cfg.FileRoots.app
        $jar=if($name -ceq 'IT1'){'lib/service-[stable]-2.jar'}else{'lib/worker-2.jar'}
        Write-Asset (Join-Path $output $name) 'lib/app-v2.PROPERTIES' "property=$name"
        $app.PathAliases['lib/app-v2.PROPERTIES']='lib/app.properties'
        $app.IncludeFiles=@($jar,'draft.txt','lib/app-v2.PROPERTIES')
        $app.IncludeFolders=@('empty')
        if($name -ceq 'IT2'){$app.IncludeFiles+=@('lib/info-v2.cfg')}
        [void][IO.Directory]::CreateDirectory((Join-Path $output ($name+'/empty')))
        $s3=$cfg.S3Roots.assets
        $path=if($name -ceq 'IT1'){'packages/remote-IT1.zip'}else{'other-release/deeper/artifact.zip'}
        $propertyPath=if($name -ceq 'IT1'){'latest/flags.PROPERTIES'}else{'other-release/flags.properties'}
        Write-Asset (Join-Path $objects ('fixture-'+$name.ToLowerInvariant())) $propertyPath "s3-property=$name"
        $s3.PathAliases=@{$path='packages/edge.zip'}
        $s3.PathAliases[$propertyPath]='flags.properties'
        if($name -ceq 'IT1'){
            $s3.IncludeObjects=@($path,$propertyPath,'missing.zip','skip.txt')
        }else{
            Write-Asset (Join-Path $objects 'fixture-it2') $path 'edge=IT2' -Archive
            Write-Asset (Join-Path $objects 'fixture-it2') 'other-release/skip.txt' 'excluded prefix'
            Write-Asset (Join-Path $objects 'fixture-it2') 'other-release/skipped/child.txt' 'excluded subtree'
            $s3.IncludePrefixes=@('other-release')
            $s3.IncludeObjects=@('skip1.txt')
            $s3.ExcludePrefixes=@('other-release/skipped')
            $s3.ExcludeObjects=@('other-release/skip.txt')
        }
        Save-Config $cfg
        Collect-TestArchive $name ('included-'+$name)
    })
    Remove-Item Env:TEST_EXACT_ONLY
    $trace=[IO.File]::ReadAllLines($tracePath)
    $expectedDownloads=@(
        'fixture-it1/release/packages/remote-IT1.zip',
        'fixture-it1/release/latest/flags.PROPERTIES',
        'fixture-it2/release/other-release/deeper/artifact.zip',
        'fixture-it2/release/other-release/flags.properties',
        'fixture-it2/release/skip1.txt'
    )
    if(Compare-Object $expectedDownloads $trace){throw 'S3 downloaded an unselected object or skipped a selected one.'}
    $filteredReport=Compare-Selection 'include-and-exclude' $filtered 1 -WithReference
    $rows=@(Get-ReportRows $filteredReport)
    foreach($key in @('app/lib/service.jar!/settings.conf','assets/packages/edge.zip!/settings.conf')){
        $row=$rows | Where-Object B -CEQ $key
        if($row.Decision -cne '不一致' -or $row.E -cnotmatch '^[0-9A-F]{64}$' -or $row.F -cnotmatch '^[0-9A-F]{64}$'){
            throw "Included archive entry was not compared for both environments: $key"
        }
    }
    if(@($rows | Where-Object {$_.B -cmatch '(?:other|skip)\.conf|draft\.txt|skip1\.txt|ignore1|service-\[stable\]-3\.jar'}).Count){
        throw 'Excluded or unselected entries leaked into the comparison.'
    }
    $info=$rows | Where-Object B -CEQ 'app/lib/info.conf'
    if($info.E -cne '（点検対象外）' -or $info.F -cnotmatch '^[0-9A-F]{64}$'){throw 'An unselected FILE was reported as missing.'}
    if(($rows | Where-Object B -CEQ 'app/empty/').Decision -cne '一致'){throw 'An explicitly selected empty directory was not matched.'}
    $pages=@(Get-ReportDifferencePages $filteredReport)
    foreach($key in @('app/lib/app.properties','assets/flags.properties','app/lib/service.jar!/settings.properties','assets/packages/edge.zip!/settings.properties')){
        if(-not @($pages | Where-Object {$_.Name -ceq $key -and $_.Text.Contains('=IT2')}).Count){throw "The properties diff did not display the selected text: $key"}
    }
    $hashOnlyPages=@($pages | Where-Object {$_.Name.EndsWith('!/settings.conf')})
    if(-not $hashOnlyPages.Count -or @($hashOnlyPages | Where-Object {-not $_.Text.Contains('ハッシュのみ')}).Count){
        throw 'An archive entry without a selected extension should use only its hash.'
    }
}finally{
    $env:TEST_OBJECT_ROOT=$oldObjectRoot
    $env:TEST_AWS_TRACE=$oldAwsTrace
    Remove-Item Env:TEST_EXACT_ONLY -ErrorAction SilentlyContinue
}
Write-Host "PASS: FILE/S3 selection and aliases, archive entries, collisions, stale settings, and LOCAL-independent markers. Fixtures: $output"
