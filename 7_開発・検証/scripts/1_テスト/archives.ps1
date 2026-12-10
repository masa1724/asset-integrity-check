param([string]$Bash='C:/Program Files/Git/bin/bash.exe',[string]$EclipseFolder)
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
. (Join-Path $root '4_環境情報の収集/scripts/5_共通処理/CollectionCommon.ps1')
. (Join-Path $root '4_環境情報の収集/scripts/5_共通処理/LinuxBridge.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/Collect-LocalInputs.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/1_共通処理/SnapshotReader.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/1_共通処理/ArchiveAssets.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/1_共通処理/JavaClassDetails.ps1')
. (Join-Path $PSScriptRoot 'fixtures.ps1')
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$output=Join-Path $root ('7_開発・検証/outputs/archive-test-'+[Guid]::NewGuid().ToString('N'))
$configs=Join-Path $output '1_設定';$localFiles=Join-Path $output 'local/files';$localS3=Join-Path $output 'local/s3'
foreach($folder in @($configs,$localFiles,$localS3)){[void][IO.Directory]::CreateDirectory($folder)}
function Write-TestArchive([string]$Path,[object[]]$Entries,[int]$Revision=0){
    if(Test-Path -LiteralPath $Path){Remove-Item -LiteralPath $Path}
    $archive=[IO.Compression.ZipFile]::Open($Path,[IO.Compression.ZipArchiveMode]::Create)
    try{foreach($item in $Entries){
        $entry=$archive.CreateEntry($item.Name,[IO.Compression.CompressionLevel]::Optimal)
        $entry.LastWriteTime=[DateTimeOffset]::new(2026,1,1+$Revision,0,0,0,[TimeSpan]::Zero)
        if($item.ContainsKey('Attributes')){$entry.ExternalAttributes=$item.Attributes}
        [byte[]]$bytes=if($item.Value -is [byte[]]){,$item.Value}else{,([Text.Encoding]::UTF8.GetBytes([string]$item.Value))}
        $stream=$entry.Open();try{$stream.Write($bytes,0,$bytes.Length)}finally{$stream.Dispose()}
    }}finally{$archive.Dispose()}
}
function Save-TestConfig($Config){[IO.File]::WriteAllText((Join-Path $configs ($Config.Name+'.psd1')),(ConvertTo-EnvironmentConfigText $Config),(New-Object Text.UTF8Encoding $true))}
$local=Import-EnvironmentConfigData (Join-Path $root '1_設定/LOCAL.example.psd1')
$local.Remove('UpdateScripts')
$local.GitRoot=$output;$local.FileSets=@(@{Id='app';SourcePath=$localFiles});$local.S3Sets=@(@{Id='assets';SourcePath=$localS3;Markers=@()})
$local.ArchiveFiles=@(@{Type='FILE';Id='app';Path='service.jar';UseReference=$false},@{Type='FILE';Id='app';Path='release.zip';UseReference=$true},@{Type='S3';Id='assets';Path='remote.zip';UseReference=$true})
foreach($bad in @(@{Type='FILE';Id='app';Path='../escape.zip'},@{Type='FILE';Id='app';Path='*.jar'},@{Type='FILE';Id='unknown';Path='a.zip'},@{Type='FILE';Id='app';Path='a.zip';UseReference='false'})){
    $cfg=$local.Clone();$cfg.ArchiveFiles=@($bad);$rejected=$false
    try{[void](Get-ArchiveFileSpecs $cfg)}catch{$rejected=$true}
    if(-not $rejected){throw 'Invalid archive config was accepted.'}
}
$noArchives=$local.Clone();$noArchives.ArchiveFiles=@()
$targetArchive=$local.Clone();$targetArchive.ArchiveFiles=@(@{Type='FILE';Id='it_only';Path='service.jar';UseReference=$false})
if((Get-ArchiveFileSpecs $targetArchive).Name -cne 'it_only/service.jar'){throw 'An archive ID with roots only in the target environments was rejected.'}
$legacyPlan=@{Schemas=@($local.Schemas);DmlTables=@($local.DmlTables);FileSetIds=@('app');S3SetIds=@('assets')}
if((Get-CollectionPlanId (Get-InspectionPlan $noArchives)) -cne (Get-CollectionPlanId $legacyPlan)){throw 'Archive-free configurations changed the existing collection plan identity.'}
$toggled=$local.Clone();$toggled.ArchiveFiles=@(foreach($spec in $local.ArchiveFiles){$copy=$spec.Clone();$copy.UseReference=-not $copy.UseReference;$copy})
if((Get-CollectionPlanId (Get-InspectionPlan $toggled)) -cne (Get-CollectionPlanId (Get-InspectionPlan $local))){throw 'Comparison-only UseReference settings require unnecessary target recollection.'}
$local.TextExtensions=@('sh','json','py','txt','conf','env')
$javac=Get-Command 'javac.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
$testCfr=$false
try{
    $testEclipse=Get-ComparisonEclipseFolder $EclipseFolder $configs
    $bundle=Get-EclipseCfrBundle $testEclipse
    if(-not (Test-Path -LiteralPath $bundle -PathType Leaf)){throw 'The CFR plugin bundle is missing.'}
    [void](Get-EclipseJavaCommand $testEclipse)
    $local.EclipseFolder=$testEclipse
    $testCfr=[bool]$javac
}catch{
    if($EclipseFolder){throw}
    Write-Host 'SKIP: CFR output assertions require Eclipse with its CFR plugin and javac.'
}
Save-TestConfig $local
foreach($name in @('CICD','IT1','IT2')){$cfg=Import-EnvironmentConfigData (Join-Path $root ('1_設定/'+$name+'.example.psd1'));if($name -ne 'CICD'){$cfg.SshHost='archive-linux'};Save-TestConfig $cfg}
$classes=@{1=[byte[]]@(202,254,186,190,0,1);2=[byte[]]@(202,254,186,190,0,2)}
if($javac){
    foreach($version in 1,2,3){
        $destination=Join-Path $output ('class-'+$version)
        [void][IO.Directory]::CreateDirectory($destination)
        $sourceFile=Join-Path $destination 'Main.java'
        $value=if($version -eq 3){1}else{$version}
        $debug=if($version -eq 3){'-g'}else{'-g:none'}
        Write-Utf8 $sourceFile "package pkg; public final class Main { private static int 読み取り() { return $value; } }"
        & $javac.Source -encoding UTF-8 $debug -d $destination $sourceFile
        if($LASTEXITCODE){throw 'The Java test fixture could not be compiled.'}
        $classes[$version]=[IO.File]::ReadAllBytes((Join-Path $destination 'pkg/Main.class'))
    }
}
$entries=@(@{Name='conf/app.json';Value="{`"mode`":`"old`"}`n"},@{Name='pkg/Main.class';Value=$classes[1]},@{Name='empty.txt';Value=''})
Write-TestArchive (Join-Path $localFiles 'release.zip') $entries
Write-TestArchive (Join-Path $localS3 'remote.zip') $entries
$targets=@{}
foreach($name in @('IT1','IT2')){
    $files=Join-Path $output ($name+'/files');$s3=Join-Path $output ($name+'/s3')
    foreach($folder in @($files,$s3)){[void][IO.Directory]::CreateDirectory($folder)}
    Copy-Item (Join-Path $localFiles 'release.zip') $files;Copy-Item (Join-Path $localS3 'remote.zip') $s3
    Write-TestArchive (Join-Path $files 'service.jar') $entries
    $targets[$name]=@{Files=$files;S3=$s3}
}
$reference=Join-Path $output 'reference';[void](Collect-LocalInputs $configs $reference)
$specs=@(Get-ArchiveFileSpecs $local);$plan=Get-InspectionPlan $local;$planId=Get-CollectionPlanId $plan
function Save-TestResult([string]$Name,[switch]$OmitBodies){
    $records=New-Object 'Collections.Generic.List[string]'
    foreach($kind in @('F','S')){
        $folder=if($kind -eq 'F'){$targets[$Name].Files}else{$targets[$Name].S3}
        $id=if($kind -eq 'F'){'app'}else{'assets'}
        $paths=@($specs|Where-Object{$_.Kind -ceq $kind}|ForEach-Object{$_.Path})
        foreach($file in @(Get-FolderAssets $folder $paths -TextExtensions $local.TextExtensions)){
            $key=Get-HexKey ($id+'/'+$file.Within);$records.Add($kind+'|'+$key+'|'+$file.SHA256)
            if(-not $OmitBodies -and $null -ne $file.Body){$records.AddRange([string[]]@(Get-BodyRecords $kind $key $file.SHA256 $file.Body))}
        }
    }
    $cfg=Read-EnvironmentConfig $configs $Name
    $records.AddRange([string[]]@(New-InfoRecords 'environment' (Get-InputMetadata $cfg $plan @('ddl','data','files','s3'))))
    $path=Join-Path $output ($Name+'.zip');if(Test-Path -LiteralPath $path){Remove-Item -LiteralPath $path}
    $header = New-SnapshotHeader ([ordered]@{Environment=$Name;PlanId=$planId;Scopes=@('ddl','data','files','s3');CollectedUTC=[DateTime]::UtcNow.ToString('o')})
    Write-SnapshotZip $path ($header + $records.ToArray())
    return $path
}
$it1=Save-TestResult IT1;$it2=Save-TestResult IT2
$compare=Join-Path $root '5_比較レポート作成/scripts/Compare-Results.ps1'
function Test-ArchiveComparison([string]$Case,[int]$Code,[string[]]$Files=@($it1,$it2),[switch]$NoLocal){
    $report=Join-Path $output ('reports/'+$Case);[void][IO.Directory]::CreateDirectory($report)
    $arguments=@{ConfigDirectory=$configs;Results=$Files;ReportDirectory=$report}
    if(-not $NoLocal){$arguments.ReferenceDirectory=$reference}
    & $compare @arguments *> (Join-Path $report 'test.log')
    if($LASTEXITCODE -ne $Code){throw "Archive case $Case returned $LASTEXITCODE, expected $Code. See $report/test.log"}
    return (Get-TestComparisonReport $report)
}
$report=Test-ArchiveComparison 'matching' 0
$rows=@(Get-ReportRows $report)
$jar=@($rows|Where-Object{$_.B -eq 'app/service.jar!/conf/app.json'})
if($jar.Count -ne 1 -or $jar[0].C -cne '（比較元なし）' -or $jar[0].E -cne $jar[0].F){throw 'A JAR without Git reference was not compared between target environments.'}
if(-not @($rows|Where-Object{$_.B -eq 'assets/remote.zip!/pkg/Main.class' -and $_.C -ceq $_.E -and $_.E -ceq $_.F}).Count){throw 'S3 archive entries did not match the Git reference.'}
if((Test-Path -LiteralPath (Join-Path (Split-Path $report -Parent) 'diff')) -or @(Get-ReportDifferencePages $report).Count){
    throw 'A matching archive comparison must produce an empty difference index in diff.html.'
}
[xml]$emptyHtml=[IO.File]::ReadAllText((Join-Path (Split-Path $report -Parent) 'diff.html'))
if(-not $emptyHtml.SelectSingleNode('//section[@id="difference-view" and @data-differences="empty"]') -or
    -not $emptyHtml.SelectSingleNode('//section[@id="comparison-view"]//table[@id="results"]/tbody/tr')){
    throw 'A matching report must keep its comparison results and offer an empty difference tab.'
}
Write-Host 'PASS: Git ZIP contents and reference-free JAR contents use their own comparison bases'

$changed=@(@{Name='conf/app.json';Value="{`"mode`":`"new`"}`n"},@{Name='pkg/Main.class';Value=$classes[2]},@{Name='new.txt';Value='added'})
Write-TestArchive (Join-Path $targets.IT2.Files 'service.jar') $changed
$it2=Save-TestResult IT2
$report=Test-ArchiveComparison 'changed' 1
$rows=@(Get-ReportRows $report)
foreach($name in @('app/service.jar!/conf/app.json','app/service.jar!/pkg/Main.class')){if(-not @($rows|Where-Object{$_.B -ceq $name -and $_.E -cne $_.F}).Count){throw 'Archive entry change was missed.'}}
if(-not @($rows|Where-Object{$_.B -eq 'app/service.jar!/empty.txt' -and $_.F -eq '（なし）'}).Count -or -not @($rows|Where-Object{$_.B -eq 'app/service.jar!/new.txt' -and $_.E -eq '（なし）'}).Count){throw 'Archive entry addition/deletion was missed.'}
$details=@(Get-ReportDifferencePages $report)
$textDifference=@($details|Where-Object{$_.Name -ceq 'app/service.jar!/conf/app.json' -and $_.Environment -ceq 'IT2'})
if(-not $textDifference.Count -or -not $textDifference[0].Text.Contains('mode') -or -not $textDifference[0].Text.Contains('IT1 → IT2')){throw 'Archive text differences were not included in the difference page.'}
$archiveIndex=$textDifference[0].Html.OwnerDocument.SelectSingleNode("//nav//li[@class='index-folder']/details[summary/@title='app/service.jar!/']")
if(-not $archiveIndex -or $archiveIndex.SelectSingleNode("./ul/li[a[@class='index-file-link' and .='本体']]/ul/li/a") -or
    -not $archiveIndex.SelectSingleNode(".//li[a[@class='index-file-link' and .='app.json']]/ul/li/a[@href='#$($textDifference[0].Anchor)']")){
    throw 'The sidebar must link the changed JAR entries without a duplicate body-hash difference.'
}
$className='app/service.jar!/pkg/Main.class'
$classRow=@($rows|Where-Object B -ceq $className)[0]
if($classRow.E -cne (Get-BytesSha $classes[1]) -or $classRow.F -cne (Get-BytesSha $classes[2])){
    throw 'The class result did not keep the original bytecode hashes.'
}
$run=Split-Path $report -Parent
$classFiles=@(Get-ReportDifferenceLinks $report | Where-Object Name -ceq $className)
if($classFiles.Count -ne 2 -or (@($classFiles.Environment | Sort-Object -Unique) -join ',') -cne 'IT1,IT2'){
    throw 'A changed JAR class needs an HTML reference link for each environment.'
}
if(@(Get-ChildItem -LiteralPath $run -Recurse -Force | Where-Object Name -in @('.cfr.jar','.cfr.class')).Count){
    throw 'The report kept a temporary CFR file.'
}
if($testCfr){
    foreach($file in $classFiles){
        $returnLine=if($file.Environment -ceq 'IT1'){'return 1;'}else{'return 2;'}
        $listing=[Text.Encoding]::UTF8.GetString($file.Bytes)
        if(-not $listing.Contains('Decompiled with CFR') -or -not $listing.Contains('読み取り()') -or -not $listing.Contains($returnLine)){
            throw 'An HTML link did not open the expected CFR output.'
        }
    }
    $codeDifference=($details|Where-Object{$_.Name -ceq $className}).Text
    if(-not $codeDifference.Contains('return 1;') -or -not $codeDifference.Contains('return 2;')){
        throw 'The changed Java code was not shown in the difference page.'
    }
}
$originalEclipseFolder=$local['EclipseFolder']
try{
    $local.EclipseFolder=Join-Path $output 'missing-eclipse'
    Save-TestConfig $local
    $withoutCfr=Test-ArchiveComparison 'without-cfr' 1
}finally{
    if($originalEclipseFolder){$local.EclipseFolder=$originalEclipseFolder}else{$local.Remove('EclipseFolder')}
    Save-TestConfig $local
}
$noCfrDetail=(Get-ReportDifferencePages $withoutCfr|Where-Object{$_.Name -ceq $className}).Text
if(-not $noCfrDetail.Contains('Compare_EclipseFolder に eclipse.exe があるフォルダを指定してください')){
    throw 'The comparison did not explain the unavailable Eclipse location.'
}
if($testCfr){
    $sameCodeEntries=@($changed|Where-Object Name -cne 'pkg/Main.class')+@{Name='pkg/Main.class';Value=$classes[3]}
    Write-TestArchive (Join-Path $targets.IT2.Files 'service.jar') $sameCodeEntries
    $it2=Save-TestResult IT2
    $sameCodeReport=Test-ArchiveComparison 'class-metadata-change' 1
    $sameCodeRow=@(Get-ReportRows $sameCodeReport | Where-Object B -ceq $className)[0]
    $sameCodeDetails=(Get-ReportDifferencePages $sameCodeReport|Where-Object{$_.Name -ceq $className}).Text
    if($sameCodeRow.E -ceq $sameCodeRow.F -or -not $sameCodeDetails.Contains('CFRの逆コンパイル結果は一致しています。')){
        throw 'An identical CFR listing must still report differing class hashes.'
    }
    $invalidClassEntries=@($changed|Where-Object Name -cne 'pkg/Main.class')+@{Name='pkg/Main.class';Value=[byte[]]@(202,254,186,190,0,2)}
    Write-TestArchive (Join-Path $targets.IT2.Files 'service.jar') $invalidClassEntries
    $it2=Save-TestResult IT2
    $failedDecompilation=Test-ArchiveComparison 'invalid-class' 1
    $failedRun=Split-Path $failedDecompilation -Parent
    $failedClass=@(Get-ReportDifferenceLinks $failedDecompilation | Where-Object{$_.Name -ceq $className -and $_.Environment -ceq 'IT2'})
    if($failedClass.Count -ne 1 -or -not [Text.Encoding]::UTF8.GetString($failedClass[0].Bytes).Contains('CFR がクラスを逆コンパイルできませんでした') -or
       @(Get-ChildItem -LiteralPath $failedRun -Recurse -Force | Where-Object Name -in @('.cfr.jar','.cfr.class')).Count){
        throw 'A failed CFR call did not produce an explanation or left temporary files.'
    }
    Write-Host 'PASS: changed JAR class decompilation, HTML links and unchanged hash decisions'
}
Write-Host 'PASS: archive text, binary, added and removed entries appear in the comparison report'

Remove-Item -LiteralPath (Join-Path $targets.IT2.Files 'service.jar');$it2=Save-TestResult IT2
$report=Test-ArchiveComparison 'missing-jar' 1
if(-not @(Get-ReportRows $report|Where-Object{$_.B -eq 'app/service.jar' -and $_.F -eq '（なし）' -and $_.Decision -ceq '不一致'}).Count -or
    -not @(Get-ReportDifferencePages $report|Where-Object{$_.Name -ceq 'app/service.jar' -and $_.Text.Contains('片側のみ')}).Count){
    throw 'Missing archive was not reported as a presence difference.'
}
Write-TestArchive (Join-Path $targets.IT2.Files 'service.jar') $entries;$it2=Save-TestResult IT2
[void](Test-ArchiveComparison 'one-environment' 2 -Files @($it1))
[void](Test-ArchiveComparison 'environment-only' 0 -NoLocal)
Remove-Item -LiteralPath (Join-Path $targets.IT1.Files 'service.jar'),(Join-Path $targets.IT2.Files 'service.jar')
$it1=Save-TestResult IT1;$it2=Save-TestResult IT2
$missingReport=Test-ArchiveComparison 'missing-everywhere' 1
if(-not @(Get-ReportRows $missingReport|Where-Object{$_.B -eq 'app/service.jar' -and $_.E -eq '（なし）' -and $_.F -eq '（なし）' -and $_.Decision -ceq '不一致'}).Count){throw 'A configured archive missing everywhere must be reported as a mismatch.'}
foreach($name in @('IT1','IT2')){Write-TestArchive (Join-Path $targets[$name].Files 'service.jar') $entries}
$it1=Save-TestResult IT1;$it2=Save-TestResult IT2
Write-Host 'PASS: missing target assets differ; a single applicable environment cannot claim a match'

Write-TestArchive (Join-Path $targets.IT2.Files 'release.zip') $entries 1
Write-TestArchive (Join-Path $targets.IT2.Files 'service.jar') ($entries+@{Name='empty-dir/';Value=''}) 1
Write-TestArchive (Join-Path $targets.IT2.S3 'remote.zip') $entries 1
$it2=Save-TestResult IT2
$report=Test-ArchiveComparison 'packaging-only' 0
$rows=@(Get-ReportRows $report)
foreach($name in @('app/release.zip','app/service.jar','assets/remote.zip')){
    $body=$rows | Where-Object B -CEQ $name
    if(-not $body -or $body.Decision -cne '一致' -or $body.E -ceq $body.F -or
        -not $body.Element.SelectSingleNode('./td[@data-environment="IT2"]/small[@class="hash-reference"]') -or
        $body.Element.SelectSingleNode('./td[contains(@class,"changed-cell")]')){
        throw 'Repackaged archives must match and show both original hashes as reference values.'
    }
}
if(@(Get-ReportDifferencePages $report).Count){throw 'Packaging-only archive differences appeared in the difference navigation.'}
Copy-Item -LiteralPath (Join-Path $localFiles 'release.zip') -Destination $targets.IT2.Files -Force
Copy-Item -LiteralPath (Join-Path $localS3 'remote.zip') -Destination $targets.IT2.S3 -Force
Write-TestArchive (Join-Path $targets.IT2.Files 'service.jar') $entries
$it2=Save-TestResult IT2 -OmitBodies
$missingBody=Test-ArchiveComparison 'missing-body' 2
$missingBodyRow=Get-ReportRows $missingBody | Where-Object B -CEQ 'app/release.zip'
if($missingBodyRow.Decision -cne '比較不可' -or -not $missingBodyRow.Element.InnerText.Contains('再収集してください')){
    throw 'An archive with no collected body must show the recollection message.'
}
$it2=Save-TestResult IT2
Write-Host 'PASS: archive timestamps do not affect entry hashes; missing archive bodies require recollection'

foreach($case in @(@{Name='invalid-path';Entries=@(@{Name='../escape.txt';Value='bad'})},@{Name='duplicate-entry';Entries=@(@{Name='same.txt';Value='a'},@{Name='same.txt';Value='b'})},@{Name='symlink-entry';Entries=@(@{Name='link';Value='target';Attributes=-1610612736})})){
    Write-TestArchive (Join-Path $targets.IT2.Files 'service.jar') $case.Entries;$it2=Save-TestResult IT2
    $invalidReport=Test-ArchiveComparison $case.Name 2
    $invalidRows=@(Get-ReportRows $invalidReport)
    if(-not ($invalidRows|Where-Object{$_.B -ceq 'app/service.jar' -and $_.Decision -ceq '比較不可'}) -or
        ($invalidRows|Where-Object{$_.B -ceq 'app/service.jar!/same.txt' -or ($_.B.StartsWith('app/service.jar!/') -and $_.F -cne '比較不可')})){
        throw 'Unreadable archives must not publish partial entries or show their entries as missing.'
    }
}
[IO.File]::WriteAllText((Join-Path $targets.IT2.Files 'service.jar'),'not a zip');$it2=Save-TestResult IT2
$corruptReport=Test-ArchiveComparison 'corrupt-archive' 2
$corruptRow=Get-ReportRows $corruptReport | Where-Object B -CEQ 'app/service.jar'
if($corruptRow.Decision -cne '比較不可' -or -not $corruptRow.Element.SelectSingleNode('./td[@data-environment="IT2"]/span[@class="archive-error"]') -or
    @(Get-ReportDifferencePages $corruptReport).Count){throw 'A corrupt archive must report its read error without creating content differences.'}
Write-TestArchive (Join-Path $targets.IT2.Files 'service.jar') $entries;$it2=Save-TestResult IT2
$original=$local.ArchiveFiles;$local.ArchiveFiles=@($original|Where-Object{$_.Path -ne 'release.zip'});Save-TestConfig $local
[void](Test-ArchiveComparison 'changed-collection-plan' 2)
$local.ArchiveFiles=$original;Save-TestConfig $local
Write-Host 'PASS: invalid paths, duplicate entries, links, corruption and stale collection plans cannot report success'

if(Test-Path -LiteralPath $Bash){
    $bin=Join-Path $output 'bin';[void][IO.Directory]::CreateDirectory($bin)
    Write-Utf8 (Join-Path $bin 'hostname') @('#!/usr/bin/env bash','printf "hostname must not be called\n" >&2','exit 99')
    Write-Utf8 (Join-Path $bin 'sqlcmd') @('#!/usr/bin/env bash','exit 0')
    Write-Utf8 (Join-Path $bin 'aws') @('#!/usr/bin/env bash','set -e','if [[ $* == *length* ]]; then printf "0\n"; elif [[ $2 == list-objects-v2 ]]; then printf "assets/remote.zip\tetag\t%s\n" "$(wc -c < "$TEST_ARCHIVE_S3" | tr -d " ")"; elif [[ $1 == s3 && $2 == cp && $5 == --recursive ]]; then cp -- "$TEST_ARCHIVE_S3" "$4/remote.zip"; else exit 2; fi')
    $unixBin=(& $Bash -c 'cygpath -u "$1"' -- $bin).Trim()
    $unixFiles=(& $Bash -c 'cygpath -u "$1"' -- $targets.IT1.Files).Trim()
    $env:TEST_ARCHIVE_S3=(& $Bash -c 'cygpath -u "$1"' -- (Join-Path $targets.IT1.S3 'remote.zip')).Trim()
    $context=Get-CollectionContext IT1 $configs (Join-Path $output 'linux-payload')
    $payload=New-LinuxPayload $context (Get-CollectionSql $context.Plan) @('ddl','data','files','s3') (Get-InputMetadata $context.Config $context.Plan @('ddl','data','files','s3'))
    try{
        $cfgFile=Join-Path $payload.Payload 'config/IT1.env';Write-Utf8 $cfgFile @([IO.File]::ReadAllText($cfgFile),('FILE_app='+(Quote-Sh $unixFiles)));[void](Write-PackageChecksums $payload.Payload)
        & tar.exe -czf $payload.Archive -C $payload.Payload .;if($LASTEXITCODE){throw 'Archive test payload creation failed.'}
        $driver=Join-Path $PSScriptRoot 'linux-cleanup.sh';$session=Join-Path $root '4_環境情報の収集/scripts/5_共通処理/linux-session.sh'
        function Invoke-LinuxArchiveFixture([string]$Name){
            $fixture=Join-Path $output $Name
            $log=Join-Path $output ($Name+'.stderr')
            $old=$ErrorActionPreference
            try{
                $ErrorActionPreference='Continue'
                $wire=@(& $Bash -c 'export PATH="$1:$PATH"; bash "$2" "$3" "$4" collect "$5"' -- $unixBin $driver.Replace('\','/') $session.Replace('\','/') $fixture.Replace('\','/') $payload.Archive.Replace('\','/') 2> $log)
                $rc=$LASTEXITCODE
            }finally{$ErrorActionPreference=$old}
            if($rc -ne 0 -or $wire[-1] -cne 'MC_DONE: IT1'){throw "Linux archive collection failed. See $log"}
            return (Join-Path $fixture 'result.tar.gz')
        }
        $archive=Invoke-LinuxArchiveFixture 'linux-session'
        $document=Read-SnapshotDocument (Read-ArchiveSnapshot $archive)
        $snapshot=Read-SnapshotRecords $document.RecordLines -Metadata $document.Metadata
        $expanded=Get-SnapshotAssets (Expand-SnapshotArchives $snapshot $specs -TextExtensions $local.TextExtensions)
        if(@($expanded.Values|Where-Object{$_.Name -like '*!*'}).Count -ne 9){throw 'Linux FILE/S3 archive bodies were not captured.'}
        [void](Test-ArchiveComparison 'linux-collection' 0 -Files @($archive,$it2))
        Write-Host 'PASS: Linux collects selected FILE/S3 archive bodies using only existing tools and cleans up'

        foreach($files in @($targets.IT1.Files,$targets.IT2.Files)){
            Write-Utf8 (Join-Path $files 'denied.txt') 'unreadable fixture'
            Write-Utf8 (Join-Path $files 'zz-after.txt') 'collected after denied assets'
        }
        Write-Utf8 (Join-Path $bin 'chmod') @'
#!/usr/bin/env bash
set -eu
/usr/bin/chmod "$@"
if [[ $# == 3 && $1 == 777 && $3 == */work/asset ]]; then
    : > "$3.mode-set"
fi
'@
        Write-Utf8 (Join-Path $bin 'cp') @'
#!/usr/bin/env bash
set -eu
if [[ $# == 3 && $1 == -- && $3 == */work/asset ]]; then
    if [[ ! -f $3 || ! -f $3.mode-set ]]; then
        printf 'The temporary file must be created and chmod run before copying.\n' >&2
        exit 99
    fi
    rm -- "$3.mode-set"
    case "$2" in
        */denied.txt|*/service.jar)
            printf '%s' 'incomplete copy' > "$3"
            printf "cp: cannot open '%s' for reading: Permission denied\n" "$2" >&2
            exit 1
            ;;
    esac
fi
exec /usr/bin/cp "$@"
'@
        $permissionArchive=Invoke-LinuxArchiveFixture 'linux-permissions'
        $permissionCapture=Read-SnapshotDocument (Read-ArchiveSnapshot $permissionArchive)
        $permissionRecords=Read-SnapshotRecords $permissionCapture.RecordLines -Metadata $permissionCapture.Metadata
        $failed=@($permissionRecords.Records | Where-Object {$_.PSObject.Properties['CollectionError']})
        $later=$permissionRecords.Records | Where-Object Name -CEQ 'app/zz-after.txt'
        if(($failed.Name -join ',') -cne 'app/denied.txt,app/service.jar' -or
           -not $later -or [Text.Encoding]::UTF8.GetString($later.Body).TrimEnd() -cne 'collected after denied assets' -or
           (Get-Content -LiteralPath (Join-Path $output 'linux-permissions/wire.txt') -Encoding UTF8 -Raw) -notmatch '権限がありません: app/denied.txt'){
            throw 'FILE permission failures were not recorded or interrupted collection of a later file.'
        }
        $it2=Save-TestResult IT2
        $permissionReport=Test-ArchiveComparison 'linux-file-permissions' 1 -Files @($permissionArchive,$it2) -NoLocal
        $permissionRows=Get-ReportRows $permissionReport
        foreach($name in @('app/denied.txt','app/service.jar')){
            $row=$permissionRows | Where-Object B -CEQ $name
            if($row.Decision -cne '不一致' -or
               -not $row.Element.SelectSingleNode('./td[@data-environment="IT1"]/span[@class="asset-state" and .="取得失敗"]') -or
               -not $row.Element.SelectSingleNode('./td[@class="comparison-summary"]/ul/li[@data-env="IT1" and @data-type="collection-error"]')){
                throw "The report did not show the FILE permission failure as a mismatch: $name"
            }
        }
        $entry=$permissionRows | Where-Object B -CEQ 'app/service.jar!/conf/app.json'
        $laterRow=$permissionRows | Where-Object B -CEQ 'app/zz-after.txt'
        if($entry.E -cne '比較不可' -or $laterRow.Decision -cne '一致'){
            throw 'The report treated unreadable archive entries as missing or failed to compare a later file.'
        }
        [void](Test-ArchiveComparison 'linux-file-permissions-alone' 1 -Files @($permissionArchive) -NoLocal)
        $originalReference=$reference
        $reference=Join-Path $output 'permissions-reference'
        Write-Utf8 (Join-Path $localFiles 'denied.txt') 'reference file'
        $local.AllowedDifferences=@(@{Type='FILE';Id='app';Path='denied.txt';AllowedText=@{LOCAL='reference file';IT2='unreadable fixture'};Reason='許容差分と取得失敗の混在'})
        Save-TestConfig $local
        [void](Collect-LocalInputs $configs $reference)
        $mixedReport=Test-ArchiveComparison 'linux-file-permissions-with-allowed' 1 -Files @($permissionArchive,$it2)
        $mixedRow=Get-ReportRows $mixedReport | Where-Object B -CEQ 'app/denied.txt'
        if($mixedRow.Decision -cne '不一致' -or
           -not $mixedRow.Element.SelectSingleNode('./td[@class="comparison-summary"]/ul/li[@data-env="IT1" and @data-type="collection-error"]') -or
           -not $mixedRow.Element.SelectSingleNode('./td[@class="comparison-summary"]/ul/li[@data-env="IT2" and @data-type="allowed"]')){
            throw 'An allowed difference masked a FILE collection failure.'
        }
        $reference=$originalReference
        $local.Remove('AllowedDifferences')
        Save-TestConfig $local
        Write-Host 'PASS: FILE copy permissions are set before copying and failures remain visible in reports'
    }finally{Remove-LinuxRuntime $payload.Runtime $context.OutputDirectory;$env:TEST_ARCHIVE_S3=$null}
}

# Leave one representative report showing reference-free text/binary differences.
Write-TestArchive (Join-Path $targets.IT2.Files 'service.jar') $changed
Write-TestArchive (Join-Path $targets.IT2.S3 'remote.zip') $changed
$it2=Save-TestResult IT2
$final=Test-ArchiveComparison 'final' 1
Copy-Item -LiteralPath (Join-Path $localS3 'remote.zip') -Destination $targets.IT2.S3 -Force
$local.ArchiveFiles[0].Exclude=@('META-INF/MANIFEST.MF')
$local.AllowedDifferences=@(
    @{Type='FILE';Id='app';Path='service.jar!/conf/app.conf';AllowedText=@{IT1='api-it1';IT2='api-it2'};Reason='接続先が異なる'}
    @{Type='S3';Id='assets';Path='ordinary.txt';AllowedText=@{IT1='only-it1';IT2='only-it2'};Reason='環境名が異なる'}
)
Save-TestConfig $local
Write-TestArchive (Join-Path $targets.IT1.Files 'service.jar') @(
    @{Name='conf/app.conf';Value='host=api-it1/v1'}
    @{Name='META-INF/MANIFEST.MF';Value='IT1'}
)
Write-Utf8 (Join-Path $targets.IT1.S3 'ordinary.txt') 'only-it1'
Write-Utf8 (Join-Path $targets.IT2.S3 'ordinary.txt') 'only-it2'
$it1=Save-TestResult IT1
foreach($case in @(
    @{Name='allowed';Value='host=api-it2/v1';Code=0;Decision='許容差分';Mark=$true}
    @{Name='mixed';Value='host=api-it2/v2';Code=1;Decision='不一致';Mark=$true}
    @{Name='ambiguous';Value='host=api-it2/api-it2';Code=1;Decision='不一致';Mark=$false}
)){
    Write-TestArchive (Join-Path $targets.IT2.Files 'service.jar') @(@{Name='conf/app.conf';Value=$case.Value})
    $it2=Save-TestResult IT2
    $report=Test-ArchiveComparison $case.Name $case.Code -NoLocal
    $rows=Get-ReportRows $report
    $entry=$rows | Where-Object B -CEQ 'app/service.jar!/conf/app.conf'
    $ordinary=$rows | Where-Object B -CEQ 'assets/ordinary.txt'
    $detail=Get-ReportDifferencePages $report | Where-Object Name -CEQ $entry.B
    if($entry.Decision -cne $case.Decision -or $ordinary.Decision -cne '許容差分' -or
       ($rows | Where-Object B -Match 'MANIFEST\.MF') -or
       ([bool]$detail.Html.SelectSingleNode('.//mark[@class="allowed-text"]') -ne $case.Mark)){
        throw "Archive exclusion or allowance failed: $($case.Name)"
    }
}
Write-Host 'PASS: exact archive exclusions, FILE/S3 partial allowances, mixed and ambiguous changes'

$local.AllowedDifferences+=@(
    @{Type='FILE';Id='app';Path='service.jar!/conf/app.conf';AllowedText=@{IT1='timeout=30';IT2=''};Reason='IT1のタイムアウト行'}
    @{Type='FILE';Id='app';Path='service.jar!/conf/app.conf';AllowedText=@{IT1='debug=on';IT2=''};Reason='IT1のデバッグ行'}
    @{Type='S3';Id='assets';Path='ordinary.txt';AllowedText=@{IT1='';IT2='flag=on'};Reason='IT2の追加行'}
)
Save-TestConfig $local
[IO.File]::WriteAllText((Join-Path $targets.IT1.S3 'ordinary.txt'),'keep=1')
[IO.File]::WriteAllText((Join-Path $targets.IT2.S3 'ordinary.txt'),"keep=1`nflag=on")

foreach($case in @(
    @{Name='whole-and-partial';Left="timeout=30`ndebug=on`nhost=api-it1/v1`n";Right="host=api-it2/v1`n";Code=0;Lines=2;Partial=$true}
    @{Name='whole-and-unallowed';Left="timeout=30`nhost=api-it1/v1`n";Right="host=api-it2/v2`n";Code=1;Lines=1;Partial=$true}
    @{Name='whole-line-replaced';Left="timeout=30`nkeep=1`n";Right="timeout=60`nkeep=1`n";Code=1;Lines=0;Partial=$false}
    @{Name='whole-line-repeated';Left="timeout=30`ntimeout=30`nkeep=1`n";Right="keep=1`n";Code=1;Lines=0;Partial=$false}
    @{Name='whole-line-partial-match';Left="timeout=300`nkeep=1`n";Right="keep=1`n";Code=1;Lines=0;Partial=$false}
    @{Name='whole-line-last';Left="keep=1`ntimeout=30";Right='keep=1';Code=0;Lines=1;Partial=$false}
    @{Name='whole-line-only';Left='timeout=30';Right='';Code=0;Lines=1;Partial=$false}
    @{Name='whole-line-blank-neighbor';Left="`ntimeout=30";Right='';Code=1;Lines=1;Partial=$false}
    @{Name='whole-line-newline-style';Left="timeout=30`r`nkeep=1`r`n";Right="keep=1`n";Code=1;Lines=1;Partial=$false}
)){
    Write-TestArchive (Join-Path $targets.IT1.Files 'service.jar') @(@{Name='conf/app.conf';Value=$case.Left})
    Write-TestArchive (Join-Path $targets.IT2.Files 'service.jar') @(@{Name='conf/app.conf';Value=$case.Right})
    $it1=Save-TestResult IT1;$it2=Save-TestResult IT2
    $report=Test-ArchiveComparison $case.Name $case.Code -NoLocal
    $rows=Get-ReportRows $report
    $entry=$rows | Where-Object B -CEQ 'app/service.jar!/conf/app.conf'
    $ordinary=$rows | Where-Object B -CEQ 'assets/ordinary.txt'
    $detail=Get-ReportDifferencePages $report | Where-Object Name -CEQ $entry.B
    $wholeMarks=$detail.Html.SelectNodes('.//tr[td[4]/@class="diff-blank"]/td[2]//mark')
    $partialMark=$detail.Html.SelectSingleNode('.//tr[td[4]/@class="diff-added"]/td[2]//mark[.="api-it1"]')
    $ordinaryDetail=Get-ReportDifferencePages $report | Where-Object Name -CEQ $ordinary.B
    $expected=if($case.Code -eq 0){'許容差分'}else{'不一致'}
    if($entry.Decision -cne $expected -or $wholeMarks.Count -ne $case.Lines -or [bool]$partialMark -ne $case.Partial -or
       $ordinary.Decision -cne '許容差分' -or
       -not $ordinaryDetail.Html.SelectSingleNode('.//tr[td[2]/@class="diff-blank"]/td[4]//mark[.="flag=on"]')){
        throw "Whole-line allowance or diff alignment failed: $($case.Name)"
    }
}
Write-Host 'PASS: whole-line additions/deletions, separate permission per line, mixed text changes, ambiguity and newline preservation'

$local.AllowedDifferences[-1].AllowedText.IT2=''
Save-TestConfig $local
[void](Test-ArchiveComparison 'both-empty-allowed-text' 2 -NoLocal)
if((Get-Content -LiteralPath (Join-Path $output 'reports/both-empty-allowed-text/test.log') -Raw) -notmatch '両環境に空文字'){
    throw 'AllowedText accepted an empty string for both environments.'
}
Write-Host "All archive checks passed. Report: $final"
