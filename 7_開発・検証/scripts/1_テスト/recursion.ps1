param([string]$Bash='C:/Program Files/Git/bin/bash.exe')
$ErrorActionPreference='Stop'
$originalAwsProfile=$env:AWS_PROFILE;$originalExpectedProfile=$env:TEST_EXPECTED_AWS_PROFILE
$env:AWS_PROFILE='fixture-standard-profile';$env:TEST_EXPECTED_AWS_PROFILE=$env:AWS_PROFILE
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
. (Join-Path $root '4_環境情報の収集/scripts/5_共通処理/CollectionCommon.ps1')
. (Join-Path $root '4_環境情報の収集/scripts/5_共通処理/LinuxBridge.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/Collect-LocalInputs.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/1_共通処理/SnapshotReader.ps1')
. (Join-Path $PSScriptRoot 'fixtures.ps1')
$output=Join-Path $root ('7_開発・検証/outputs/recursion-test-'+[Guid]::NewGuid().ToString('N'))
$configs=Join-Path $output '1_設定';$files=Join-Path $output 'local/files';$s3=Join-Path $output 'local/s3'
foreach($folder in @($configs,$files,$s3)){[void][IO.Directory]::CreateDirectory($folder)}
foreach($folder in @($files,$s3)){
    foreach($relative in @('root.txt','.hidden.env','dir/deep.txt','dir/nested/value.conf','virtual/deep.txt')){
        $path=Join-Path $folder $relative;[void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path));[IO.File]::WriteAllText($path,('content:'+ $relative),(New-Object Text.UTF8Encoding $false))
    }
}
function Save-Config($Config){[IO.File]::WriteAllText((Join-Path $configs ($Config.Name+'.psd1')),(ConvertTo-EnvironmentConfigText $Config),(New-Object Text.UTF8Encoding $true))}
foreach($bad in @(@{Path='/srv';Recursive='false'},@{Path='/srv';recvcrive=$false},@{Recursive=$false})){
    $rejected=$false;try{[void](Get-RootCollectionSetting $bad)}catch{$rejected=$true};if(-not $rejected){throw 'Malformed per-environment root settings were accepted.'}
}
if(-not (Get-RootCollectionSetting '/srv').Recursive -or -not (Get-RootCollectionSetting @{Path='/srv'}).Recursive){throw 'Legacy/default recursion changed.'}
if(@(Get-FolderAssets $files @() $false).Count -ne 2 -or @(Get-FolderAssets $files).Count -ne 5){throw 'Local shallow traversal does not match the root files.'}
$local=Import-EnvironmentConfigData (Join-Path $root '1_設定/LOCAL.example.psd1')
$local.Remove('UpdateScripts')
$local.GitRoot=$output;$local.ArchiveFiles=@()
$local.FileSets=@(@{Id='app';SourcePath=$files},@{Id='deep';SourcePath=$files})
$local.S3Sets=@(@{Id='assets';SourcePath=$s3;Markers=@('','dir/','dir/nested/')},@{Id='deep_assets';SourcePath=$s3;Markers=@('','dir/','dir/nested/')})
Save-Config $local
$reference=Join-Path $output 'reference';[void](Collect-LocalInputs $configs $reference)
$engine=(Get-Process -Id $PID).Path
foreach($name in @('CICD','IT1','IT2')){$cfg=Import-EnvironmentConfigData (Join-Path $root ('1_設定/'+$name+'.example.psd1'));Save-Config $cfg}
if(-not (Test-Path -LiteralPath $Bash)){throw 'This integration check needs Git Bash or Bash.'}
$bin=Join-Path $output 'bin';[void][IO.Directory]::CreateDirectory($bin)
Write-Utf8 (Join-Path $bin 'hostname') @('#!/usr/bin/env bash','printf "hostname must not be called\n" >&2','exit 99')
Write-Utf8 (Join-Path $bin 'sqlcmd') @('#!/usr/bin/env bash','exit 0')
Write-Utf8 (Join-Path $bin 'find') @('#!/usr/bin/env bash','printf "%s\n" "$*" >> "$TEST_FIND_TRACE"','exec /usr/bin/find "$@"')
Write-Utf8 (Join-Path $bin 'aws') ([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'mock-s3-recursion.sh')).Replace("`r`n","`n"))
$unixBin=(& $Bash -c 'cygpath -u "$1"' -- $bin).Trim()
$unixFiles=(& $Bash -c 'cygpath -u "$1"' -- $files).Trim()
$env:TEST_S3_ROOT=(& $Bash -c 'cygpath -u "$1"' -- $s3).Trim()
$results=@();$snapshots=@{}
function Collect-TestResult([string]$Name,[switch]$HeadFailure,[switch]$ListingChanged){
    $context=Get-CollectionContext $Name $configs (Join-Path $output ('payload-'+$Name))
    $info=Get-InputMetadata $context.Config $context.Plan @('ddl','data','files','s3')
    $payload=New-LinuxPayload $context (Get-CollectionSql $context.Plan) @('ddl','data','files','s3') $info
    $env:TEST_HEAD_ERROR=if($HeadFailure){'403'}else{$null}
    $env:TEST_S3_LIST_CHANGED=if($ListingChanged){'1'}else{$null}
    $env:TEST_AWS_TRACE=(& $Bash -c 'cygpath -u "$1"' -- (Join-Path $output ($Name+'-aws.trace'))).Trim()
    [IO.File]::WriteAllText((Join-Path $output ($Name+'-aws.trace')),'')
    $env:TEST_FIND_TRACE=(& $Bash -c 'cygpath -u "$1"' -- (Join-Path $output ($Name+'-find.trace'))).Trim()
    try{
        $driver=Join-Path $PSScriptRoot 'linux-cleanup.sh';$session=Join-Path $root '4_環境情報の収集/scripts/5_共通処理/linux-session.sh'
        $fixture=Join-Path $output ($Name+'-session-'+[Guid]::NewGuid().ToString('N'))
        $old=$ErrorActionPreference;$ErrorActionPreference='Continue'
        $wire=@(& $Bash -c 'export PATH="$1:$PATH"; bash "$2" "$3" "$4" collect "$5" "$6"' -- $unixBin $driver.Replace('\','/') $session.Replace('\','/') $fixture.Replace('\','/') $payload.Archive.Replace('\','/') $Name 2> (Join-Path $output ($Name+'-linux.stderr')))
        $code=$LASTEXITCODE;$ErrorActionPreference=$old
        if($HeadFailure){if($code -eq 0 -or @($wire|Where-Object{$_.StartsWith('MC_DONE:')}).Count){throw 'An S3 HEAD permission error was ignored.'};if(Test-Path -LiteralPath (Join-Path $fixture 'asset-integrity-check')){throw 'A failed collection left temporary files.'};return}
        if($ListingChanged){
            if($code -eq 0 -or ($wire -cmatch '^MC_(HASH|DONE):') -or
                'MC_ERROR: S3 [assets] object list changed or could not be compared' -cnotin $wire -or
                (Test-Path -LiteralPath (Join-Path $fixture 'asset-integrity-check'))){throw 'An S3 change during bulk collection was not rejected and cleaned up.'}
            return
        }
        if($code -ne 0 -or $wire[-1] -cne ('MC_DONE: '+$Name)){throw "Collection failed: $Name. See $output"}
        if('S3 [empty_s3]: 0 object(s) to collect.' -cnotin $wire -or 'S3 [empty_s3]: collection complete (0 objects).' -cnotin $wire){
            throw 'A blank S3 listing was counted as an object.'
        }
        $markerProgress='S3 [assets]: checking immediate folder markers...'
        if(($markerProgress -cin $wire) -ne ($Name -ceq 'IT1')){throw 'S3 folder marker progress did not match recursion settings.'}
        $encoded=Join-Path $output ($Name+'.b64.partial');[IO.File]::WriteAllText($encoded,(@($wire|Where-Object{$_.StartsWith('MC_PART:')}|ForEach-Object{$_.Substring(8)}) -join "`n"))
        $archive=Join-Path $output ($Name+'.tar.gz');$hash=@($wire|Where-Object{$_.StartsWith('MC_HASH:')})[0].Substring(8)
        & (Join-Path $root '4_環境情報の収集/scripts/5_共通処理/Finalize-Result.ps1') -EncodedPath $encoded -OutputPath $archive -ExpectedSHA256 $hash
        if($LASTEXITCODE){throw 'Archive decoding failed.'}
        $document=Read-SnapshotDocument (Read-ArchiveSnapshot $archive)
        $snapshots[$Name]=Read-SnapshotRecords $document.RecordLines
        return $archive
    }finally{Remove-LinuxRuntime $payload.Runtime $context.OutputDirectory;$env:TEST_HEAD_ERROR=$null;$env:TEST_S3_LIST_CHANGED=$null}
}
foreach($name in @('IT1','IT2')){
    $cfg=Read-EnvironmentConfig $configs $name;$cfg.SshHost='recursion-linux'
    $cfg.FileRoots=@{app=@{Path=$unixFiles;Recursive=($name -eq 'IT2')};deep=$unixFiles;both_files=$unixFiles}
    $cfg.S3Roots=@{assets=@{Path='s3://test-bucket/release/static/';Recursive=($name -eq 'IT2')};deep_assets='s3://test-bucket/deep/';both_s3='s3://test-bucket/deep/';empty_s3='s3://test-bucket/empty/'}
    $folderRoot=Join-Path $output ('folders-'+$name)
    [void][IO.Directory]::CreateDirectory((Join-Path $folderRoot 'shared'))
    $cfg.FileRoots.folders=(& $Bash -c 'cygpath -u "$1"' -- $folderRoot).Trim()
    if($name -eq 'IT1'){
        [void][IO.Directory]::CreateDirectory((Join-Path $folderRoot 'cache'))
        $cfg.FileRoots.only_it1_files=@{Path=$unixFiles;Recursive=$false}
        $cfg.S3Roots.only_it1_s3=@{Path='s3://test-bucket/deep/';Recursive=$false}
        $cfg.S3Roots.special_s3='s3://test-bucket/special/'
    }
    Save-Config $cfg;$results+=Collect-TestResult $name
}
$names=@($snapshots.IT1.Records|Where-Object{$_.Kind -in @('F','S','Z')}|ForEach-Object{$_.Name})
$directories=@($snapshots.IT1.Records|Where-Object{$_.Kind -ceq 'R'}|ForEach-Object{$_.Name})
if('folders/cache/' -cnotin $directories -or 'app/dir/' -cnotin $directories -or 'app/dir/nested/' -cin $directories -or 'app/' -cin $directories){throw 'Directory collection did not include the empty or immediate child directories in scope.'}
foreach($expected in @('app/root.txt','app/.hidden.env','deep/dir/deep.txt','assets/','assets/dir/','deep_assets/dir/nested/','special_s3/same','special_s3/same/child.txt')){if($expected -cnotin $names){throw "Missing in-scope asset: $expected"}}
foreach($excluded in @('app/dir/deep.txt','assets/dir/deep.txt','assets/dir/nested/','assets/virtual/')){if($excluded -cin $names){throw "Excluded/virtual asset collected: $excluded"}}
$trace=[IO.File]::ReadAllText((Join-Path $output 'IT1-aws.trace'))
$recursiveTrace=[IO.File]::ReadAllText((Join-Path $output 'IT2-aws.trace'))
if(-not $trace.Contains('list-objects-v2|release/static/|/|') -or
    ([regex]::Matches($trace,'(?m)^cp\|release/static/\|shallow\|$').Count -ne 1) -or
    $trace.Contains('downloaded|release/static/|shallow|dir/') -or $trace.Contains('list-objects-v2|release/static/dir/') -or
    ([regex]::Matches($recursiveTrace,'(?m)^cp\|release/static/\|recursive\|$').Count -ne 1) -or
    -not $recursiveTrace.Contains('downloaded|release/static/|recursive|dir/deep.txt')){throw 'S3 bulk copy did not honor recursion settings.'}
if($trace.Contains('cp|special/') -or -not $trace.Contains('get-object|||special/same/child.txt') -or
    $trace.Contains('get-object|||release/static/dir/')){throw 'S3 file conflicts or zero-byte marks were downloaded with the wrong method.'}
$compare=Join-Path $root '5_比較レポート作成/scripts/Compare-Results.ps1'
function Test-Report([string]$Case,[int]$Code){
    $report=Join-Path $output ('reports/'+$Case);[void][IO.Directory]::CreateDirectory($report)
    & $compare -ConfigDirectory $configs -Results $results -ReferenceDirectory $reference -ReportDirectory $report *> (Join-Path $report 'test.log')
    if($LASTEXITCODE -ne $Code){throw "Comparison $Case returned $LASTEXITCODE, expected $Code. See $report/test.log"}
    return (Get-TestComparisonReport $report)
}
$report=Test-Report 'per-environment' 1
foreach($name in @('app/dir/deep.txt','assets/dir/deep.txt')){
    $row=@(Get-ReportRows $report|Where-Object{$_.B -ceq $name})[0]
    if($row.E -cne '（点検対象外）' -or $row.C -cne $row.F){throw 'Per-environment depth was reported as a missing file or applied to another environment.'}
}
$nestedMarker=@(Get-ReportRows $report|Where-Object{$_.B -ceq 'assets/dir/nested/（0byteマーカー）'})[0]
if($nestedMarker.C -cne 'あり（設定）' -or $nestedMarker.E -cne '（点検対象外）' -or $nestedMarker.F -cnotmatch '^[A-F0-9]{64}$' -or $nestedMarker.Decision -cne '一致'){
    throw 'Per-environment depth was applied incorrectly to the configured S3 marker.'
}
foreach($name in @('only_it1_files/root.txt','only_it1_s3/root.txt')){
    $row=@(Get-ReportRows $report|Where-Object{$_.B -ceq $name})[0]
    if($row.C -cne '（点検対象外）' -or $row.E -cnotmatch '^[A-F0-9]{64}$' -or $row.F -cne '（点検対象外）' -or
        $row.Decision -cne '比較不可' -or $row.ComparisonDetail -cne '比較対象がIT1のみ'){
        throw "An asset with a root only in IT1 was omitted or reported as missing: $name"
    }
}
foreach($name in @('both_files/root.txt','both_s3/root.txt')){
    $row=@(Get-ReportRows $report|Where-Object{$_.B -ceq $name})[0]
    if($row.C -cne '（点検対象外）' -or $row.E -cnotmatch '^[A-F0-9]{64}$' -or $row.F -cne $row.E -or
        $row.Decision -cne '一致' -or $row.ComparisonDetail -cne 'IT1・IT2で比較'){
        throw "An asset shared by IT1 and IT2 could not be compared without a LOCAL root: $name"
    }
}
$inputs=Read-XlsxXml $report 'xl/worksheets/sheet2.xml'
if(-not $inputs.DocumentElement.InnerText.Contains('直下のみ') -or -not $inputs.DocumentElement.InnerText.Contains('設定なし')){throw 'The root mapping omitted a captured depth policy or an unconfigured root.'}
$reportRows=@(Get-ReportRows $report)
$missingFolder=@($reportRows|Where-Object{$_.B -ceq 'folders/cache/'})[0]
if($missingFolder.A -cne 'FILE' -or $missingFolder.C -cne '（点検対象外）' -or $missingFolder.D -cne '（点検対象外）' -or $missingFolder.E -cne '（あり）' -or $missingFolder.F -cne '（なし）'){throw 'The empty directory difference did not appear in the comparison sheet.'}
$sharedFolder=@($reportRows|Where-Object{$_.B -ceq 'folders/shared/'})[0]
$nestedFolder=@($reportRows|Where-Object{$_.B -ceq 'app/dir/nested/'})[0]
if($sharedFolder.E -cne '（あり）' -or $sharedFolder.F -cne '（あり）' -or $nestedFolder.E -cne '（点検対象外）' -or $nestedFolder.F -cne '（あり）'){throw 'Directory presence or directory depth was reported incorrectly.'}
$details=@(Get-ReportDifferencePages $report|Where-Object{$_.Name -ceq 'folders/cache/'})
if(-not $details.Count -or -not $details[0].Text.Contains('フォルダが存在します。')){throw 'The directory difference did not appear in its difference page.'}

$currentResults=$results
$olderArchive=Join-Path $output 'IT2-before-directory-collection.zip'
$currentDocument=Read-SnapshotDocument (Read-ArchiveSnapshot $results[1])
$currentDocument.Metadata.PSObject.Properties.Remove('FileDirectoriesCollected')
$olderHeader=New-SnapshotHeader $currentDocument.Metadata
Write-SnapshotZip $olderArchive ($olderHeader+@($currentDocument.RecordLines|Where-Object{$_ -cnotlike 'R|*'}))
$results=@($results[0],$olderArchive)
$olderReport=Test-Report 'before-directory-collection' 0
$results=$currentResults
$olderRow=@(Get-ReportRows $olderReport|Where-Object{$_.B -ceq 'folders/cache/'})[0]
if($olderRow.F -cne '未収集'){throw 'An older result without directory collection was treated as a missing directory.'}
$cfg=Read-EnvironmentConfig $configs IT1;$cfg.FileRoots.app.Recursive=$true;Save-Config $cfg
[void](Test-Report 'changed-config' 2)
$cfg.FileRoots.app.Recursive=$false;Save-Config $cfg
$cfg.FileRoots.added=$unixFiles;Save-Config $cfg
[void](Test-Report 'added-root-config' 2)
$cfg.FileRoots.Remove('added');Save-Config $cfg
Collect-TestResult IT1 -HeadFailure
Collect-TestResult IT1 -ListingChanged
$local.FileSets[0].Recursive=$false;Save-Config $local;[void](Collect-LocalInputs $configs $reference)
$localReport=Test-Report 'local-independent' 1
$row=@(Get-ReportRows $localReport|Where-Object{$_.B -ceq 'app/dir/deep.txt'})[0]
if($row.C -cne '（点検対象外）' -or $row.E -cne '（点検対象外）' -or $row.F -notmatch '^[A-F0-9]{64}$'){throw 'LOCAL recursion settings were not independent.'}
$env:TEST_S3_ROOT=$null;$env:TEST_AWS_TRACE=$null;$env:TEST_FIND_TRACE=$null
$env:AWS_PROFILE=$originalAwsProfile;$env:TEST_EXPECTED_AWS_PROFILE=$originalExpectedProfile
Write-Host "All recursion checks passed. Report: $report"
