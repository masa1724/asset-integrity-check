$ErrorActionPreference='Stop'
Set-StrictMode -Version 2
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
. (Join-Path $root '6_共通処理/scripts/Common.ps1')
. (Join-Path $root '6_共通処理/scripts/Paths.ps1')
. (Join-Path $PSScriptRoot 'fixtures.ps1')

$output=Join-Path $root ('7_開発・検証/outputs/release-rules-'+[Guid]::NewGuid().ToString('N'))
$configs=Join-Path $output '1_設定'
$gitFiles=Join-Path $output 'source/files'
$gitS3=Join-Path $output 'source/s3'
foreach($folder in @($configs,(Join-Path $gitFiles 'variants'),(Join-Path $gitFiles 'conf'),(Join-Path $gitS3 'variants'))){
    [void][IO.Directory]::CreateDirectory($folder)
}
Write-Utf8 (Join-Path $gitFiles 'logging.conf') 'logging=on'
Write-Utf8 (Join-Path $gitFiles 'conf/app.conf') 'mode=default'
Write-Utf8 (Join-Path $gitFiles 'variants/app-it1.tmpl') 'mode=one'
Write-Utf8 (Join-Path $gitFiles 'variants/app-it2.tmpl') 'mode=two'
Write-Utf8 (Join-Path $gitFiles 'variants/unique.conf') 'environment-specific directory'
Write-Utf8 (Join-Path $gitFiles 'draft.txt') 'not part of the release'
Write-Utf8 (Join-Path $gitFiles 'it1-only.conf') 'keep the original file path in IT1'
Write-Utf8 (Join-Path $gitS3 'variants/it1.txt') 'first banner'
Write-Utf8 (Join-Path $gitS3 'variants/it2.txt') 'second banner'
Write-Utf8 (Join-Path $gitS3 'it2-only.txt') 'keep the original object key in IT2'
Write-SnapshotZip (Join-Path $gitFiles 'variants/it1.zip') @('archive entry one')
Write-SnapshotZip (Join-Path $gitFiles 'variants/it2.pkg') @('archive entry two')
$differentZip=Join-Path $output 'different.zip'
Write-SnapshotZip $differentZip @('unexpected archive entry')

function Save-Config($Data) {
    $text=ConvertTo-EnvironmentConfigText $Data
    [IO.File]::WriteAllText((Join-Path $configs ($Data.Common_EnvironmentId+'.psd1')),$text,(New-Object Text.UTF8Encoding $true))
}
$local=@{
    Common_EnvironmentId='LOCAL';Common_Platform='Windows';Common_DBServer='localhost';Common_DBName='ReferenceOnly'
    Common_DBUser='';Common_DBPassword='';LocalDb_SqlGitRoot=$output
    Collect_Schemas=@('dbo');Collect_DmlTables=@(@{Table='CodeMaster'})
    Compare_FileSets=@{app=@{Path=$gitFiles}}
    Compare_S3Sets=@{assets=@{Path=$gitS3}}
    Compare_ArchiveFiles=@(
        @{Type='FILE';Id='app';Path='release/app.zip';UseReference=$true}
        @{Type='FILE';Id='app';Path='variants/it1.zip';UseReference=$true}
    )
}
Save-Config $local
$planId=Get-CollectionPlanId (Get-InspectionPlan (Read-EnvironmentConfig $configs LOCAL) $configs)
foreach($name in @('IT1','IT2','IT3')){
    Save-Config @{
        Common_EnvironmentId=$name;Common_Platform='Linux';Common_DBServer='sql';Common_DBName='app'
        Common_DBUser='';Common_DBPassword='';Collect_SshHost='linux.example.invalid'
        Collect_FileRoots=@{app='/srv/app'};Collect_S3Roots=@{assets='s3://sample-bucket/releases/'}
    }
}
function Add-SnapshotFile($Records,[string]$Kind,[string]$Path,[byte[]]$Bytes){
    $records.AddRange([string[]]@(Replace-FileRecord @() $Kind $Path $Bytes))
}
function Save-Target([string]$Name,[switch]$Changed) {
    $records=New-Object 'Collections.Generic.List[string]'
    Add-SnapshotFile $records F 'app/logging.conf' ([IO.File]::ReadAllBytes((Join-Path $gitFiles 'logging.conf')))
    $settingsFile=switch($Name){IT1{'variants/app-it1.tmpl'} IT2{'variants/app-it2.tmpl'} default{'conf/app.conf'}}
    if(-not ($Name -eq 'IT1' -and $Changed)){
        Add-SnapshotFile $records F 'app/conf/app.conf' ([IO.File]::ReadAllBytes((Join-Path $gitFiles $settingsFile)))
        $records.Add('U|F|'+(Get-HexKey 'app/conf/app.conf')+'|1760000000')
    }
    if($Name -in @('IT1','IT2')){
        $variant=$Name.ToLowerInvariant()
        $archive=if($Name -eq 'IT2' -and $Changed){$differentZip}else{
            $sourcePath=if($Name -eq 'IT1'){'variants/it1.zip'}else{'variants/it2.pkg'}
            Join-Path $gitFiles $sourcePath
        }
        Add-SnapshotFile $records F 'app/release/app.zip' ([IO.File]::ReadAllBytes($archive))
        $banner=if($Name -eq 'IT2' -and $Changed){[Text.Encoding]::UTF8.GetBytes("different banner`n")}else{[IO.File]::ReadAllBytes((Join-Path $gitS3 ('variants/'+$variant+'.txt')))}
        Add-SnapshotFile $records S 'assets/live/header.txt' $banner
    }
    if($Changed -and $Name -eq 'IT1'){
        # A non-text original is collected hash-only at an unintended destination.
        $hash=Get-BytesSha ([IO.File]::ReadAllBytes((Join-Path $gitFiles 'variants/app-it2.tmpl')))
        $records.Add('F|'+(Get-HexKey 'app/variants/app-it2.tmpl')+'|'+$hash)
        Add-SnapshotFile $records F 'app/draft.txt' ([IO.File]::ReadAllBytes((Join-Path $gitFiles 'draft.txt')))
    }
    if($Changed -and $Name -eq 'IT3'){Add-SnapshotFile $records S 'assets/live/header.txt' ([Text.Encoding]::UTF8.GetBytes('unexpected'))}
    if($Name -eq 'IT1'){
        Add-SnapshotFile $records F 'app/it1-only/unique.conf' ([IO.File]::ReadAllBytes((Join-Path $gitFiles 'variants/unique.conf')))
        $records.Add('R|'+(Get-HexKey 'app/it1-only/')+'|'+(Get-BytesSha ([byte[]]@())))
    }
    if($Name -eq 'IT1' -or ($Name -eq 'IT2' -and $Changed)){
        Add-SnapshotFile $records F 'app/it1-only.conf' ([IO.File]::ReadAllBytes((Join-Path $gitFiles 'it1-only.conf')))
    }
    if($Name -eq 'IT2'){
        Add-SnapshotFile $records S 'assets/it2-only.txt' ([IO.File]::ReadAllBytes((Join-Path $gitS3 'it2-only.txt')))
    }
    $info=@{Type='Environment';Name=$Name;Server='sql';Database='app';Schemas=@('dbo');FileRoots=@{app='/srv/app'};S3Roots=@{assets='s3://sample-bucket/releases/'}}
    $records.AddRange([string[]]@(New-InfoRecords ('input:'+$Name) $info))
    $header=New-SnapshotHeader ([ordered]@{Environment=$Name;PlanId=$planId;Scopes=@('ddl','data','files','s3');CollectedUTC=[DateTime]::UtcNow.ToString('o');FileDirectoriesCollected=$true})
    $archive=Join-Path $output ($Name+$(if($Changed){'-changed'})+'.zip')
    Write-SnapshotZip $archive ($header+$records.ToArray())
    return $archive
}
$equal=@(foreach($name in @('IT1','IT2','IT3')){Save-Target $name})
$changed=@(foreach($name in @('IT1','IT2','IT3')){Save-Target $name -Changed})

$local.Compare_FileSets.app.Exclude=@('draft.txt')
$local.Compare_FileSets.app.PathMapping=@{
    IT1=@{'variants/app-it1.tmpl'='conf/app.conf';'variants/it1.zip'='release/app.zip';'variants/unique.conf'='it1-only/unique.conf';'it1-only.conf'='it1-only.conf'}
    IT2=@{'variants/app-it2.tmpl'='conf/app.conf';'variants/it2.pkg'='release/app.zip'}
}
$local.Compare_S3Sets.assets.PathMapping=@{
    IT1=@{'variants/it1.txt'='live/header.txt'}
    IT2=@{'variants/it2.txt'='live/header.txt';'it2-only.txt'='it2-only.txt'}
}
Save-Config $local
if((Get-CollectionPlanId (Get-InspectionPlan (Read-EnvironmentConfig $configs LOCAL) $configs)) -cne $planId){
    throw 'Exclude/PathMapping changed the collection plan of an already collected environment.'
}
function Compare-Case([string]$Name,[int]$Code,[string[]]$Files,[switch]$WithoutLocal,[string]$ReferenceDirectory) {
    $reports=Join-Path $output $Name
    [void][IO.Directory]::CreateDirectory($reports)
    $arguments=@{ConfigDirectory=$configs;Results=$Files;ReportDirectory=$reports;CollectReference=(-not ($WithoutLocal -or $ReferenceDirectory))}
    if($ReferenceDirectory){$arguments.ReferenceDirectory=$ReferenceDirectory}
    & (Join-Path $root '5_比較レポート作成/scripts/Compare-Results.ps1') @arguments *> (Join-Path $reports 'run.log')
    if($LASTEXITCODE -ne $Code){throw "Comparison $Name returned $LASTEXITCODE, expected $Code. See $reports/run.log"}
    Get-TestComparisonReport $reports
}
$report=Compare-Case 'equal' 0 $equal
$savedReference=Join-Path (Split-Path $report -Parent) 'snapshots'
[void](Compare-Case 'replay-local' 0 $equal -ReferenceDirectory $savedReference)
$rows=@(Get-ReportRows $report)
$expected=@('app/conf/app.conf（IT1）','app/conf/app.conf（IT2）','app/conf/app.conf（IT3）','app/release/app.zip!/snapshot.txt（IT1）','app/release/app.zip!/snapshot.txt（IT2）','assets/live/header.txt（IT2）')
foreach($name in $expected){
    if(-not @($rows|Where-Object{$_.B -ceq $name -and $_.Decision.StartsWith('一致')}).Count){throw "Expected a matched release row: $name"}
}
if($rows.B -match '^(app|assets)/variants/|^app/draft\.txt$'){throw 'Git-only paths appeared as missing release assets.'}
$identityFile=@($rows|Where-Object{$_.B -ceq 'app/it1-only.conf（IT1）'})[0]
$identityObject=@($rows|Where-Object{$_.B -ceq 'assets/it2-only.txt（IT2）'})[0]
if($identityFile.C -cne $identityFile.E -or $identityFile.F -cne '（点検対象外）' -or
    $identityObject.C -cne $identityObject.F -or $identityObject.E -cne '（点検対象外）'){
    throw 'Same-path mappings must apply only to their configured environments.'
}
$common=@($rows|Where-Object{$_.B -ceq 'app/logging.conf'})[0]
if($common.C -cne $common.E -or $common.C -cne $common.F){throw 'Shared files no longer use the common comparison.'}
$folder=@($rows|Where-Object{$_.B -ceq 'app/it1-only/'})[0]
if($folder.E -cne '（あり）' -or $folder.F -cne '（点検対象外）'){throw 'An intentional environment-specific folder was compared against other environments.'}
$it1=@($rows|Where-Object{$_.B -ceq 'app/conf/app.conf（IT1）'})[0]
$it2=@($rows|Where-Object{$_.B -ceq 'app/conf/app.conf（IT2）'})[0]
if($it1.C -ceq $it2.C -or $it1.F -cne '（点検対象外）' -or $it2.E -cne '（点検対象外）'){throw 'Different release expectations were not isolated by environment.'}
$sheet=Read-XlsxXml $report 'xl/worksheets/sheet1.xml'
$timestamp=$sheet.SelectSingleNode("//*[local-name()='c' and @r='F$($it1.Index)']")
$expectedDate=[DateTimeOffset]::FromUnixTimeSeconds(1760000000).UtcDateTime.AddHours(9)
if($timestamp.InnerText -notmatch '^[0-9]+([.][0-9]+)?$' -or [Math]::Abs(([DateTime]::FromOADate([double]$timestamp.InnerText)-$expectedDate).TotalSeconds) -gt 1){throw 'The mapped row lost the deployed file timestamp.'}
$inputs=Read-XlsxXml $report 'xl/worksheets/sheet2.xml'
if(-not $inputs.DocumentElement.InnerText.Contains('環境別の配置パス') -or -not $inputs.DocumentElement.InnerText.Contains('variants/app-it1.tmpl')){throw 'The report omitted the source-to-destination mapping.'}
$samePaths=@($inputs.SelectNodes("//*[local-name()='row']")|Where-Object{
    @($_.SelectNodes("*[local-name()='c']")|Where-Object{$_.InnerText -ceq 'it1-only.conf'}).Count -eq 2
})
if($samePaths.Count -ne 1){throw 'The input sheet omitted the same-path mapping.'}

$report=Compare-Case 'changed' 1 $changed
$rows=@(Get-ReportRows $report)
foreach($name in @('app/conf/app.conf（IT1）','app/variants/app-it2.tmpl','app/draft.txt','app/it1-only.conf（IT2）','app/release/app.zip!/snapshot.txt（IT2）','assets/live/header.txt（IT2）','assets/live/header.txt（IT3）')){
    if(-not @($rows|Where-Object{$_.B -ceq $name -and $_.Decision.StartsWith('不一致')}).Count){throw "Expected a mismatched release row: $name"}
}
$pages=@(Get-ReportDifferencePages $report)
$banner=@($pages|Where-Object{$_.Name -ceq 'assets/live/header.txt（IT2）'})[0]
if(-not $banner.Text.Contains('second banner') -or -not $banner.Text.Contains('different banner')){throw 'The difference page did not compare the Git source and deployed file.'}
$archiveEntry=@($pages|Where-Object{$_.Name -ceq 'app/release/app.zip!/snapshot.txt（IT2）'})[0]
if(-not $archiveEntry.Text.Contains('archive entry two') -or -not $archiveEntry.Text.Contains('unexpected archive entry')){throw 'The archive entry linked the wrong source.'}
foreach($path in @('app/variants/app-it2.tmpl','app/draft.txt','app/it1-only.conf（IT2）')){
    $stray=@($rows|Where-Object{$_.B -ceq $path})[0]
    if($stray.C -cne '（なし）'){throw "A Git path was treated as an expected deployment in the wrong environment: $path"}
}

$report=Compare-Case 'without-local' 2 @($equal[0],$equal[1]) -WithoutLocal
$rows=@(Get-ReportRows $report)
if(@($rows|Where-Object{$_.B -like 'app/conf/app.conf（*' -and $_.Decision -like '比較不可*Git資材が未収集'}).Count -ne 2){
    throw 'The environment-only report compared intentional release variants directly.'
}
$local.Compare_FileSets.app.Recursive=$false
Save-Config $local
$report=Compare-Case 'explicit-subfolder' 0 @($equal[0],$equal[1])
if(-not @(Get-ReportRows $report|Where-Object{$_.B -ceq 'app/conf/app.conf（IT1）' -and $_.Decision.StartsWith('一致')}).Count){throw 'A nested explicit source was lost under Recursive=false.'}
$local.Compare_FileSets.app.Remove('Recursive')
$local.Compare_FileSets.app.Exclude+=@('another-draft.txt')
Save-Config $local
Compare-Case 'stale-local' 2 $equal -ReferenceDirectory $savedReference
if(-not ((Get-Content -Raw -LiteralPath (Join-Path $output 'stale-local/run.log')) -replace '\r?\n','').Contains('Exclude or PathMapping settings changed')){
    throw 'A snapshot captured with different release rules was accepted.'
}
foreach($invalid in @(
    @{Exclude=@('../secret.txt')},
    @{PathMapping=@{IT1=@{'variants/app-it1.tmpl'='/conf/app.conf'}}},
    @{PathMapping=@{IT1=@{'one.conf'='conf/app.conf';'two.conf'='conf/app.conf'}}},
    @{PathMapping=@{LOCAL=@{'one.conf'='app.conf'}}},
    @{Rename=@{IT1=@{'one.conf'='app.conf'}}}
)){
    $invalid.Path=$gitFiles
    $rejected=$false
    try{[void]@(ConvertTo-LocalAssetSets @{app=$invalid} 'Compare_FileSets')}catch{$rejected=$true}
    if(-not $rejected){throw 'An invalid release rule was accepted.'}
}
$local.Compare_FileSets.app.PathMapping.IT1['variants/app-it1.tmpl']='conf/renamed.conf'
$local.Compare_FileSets.app.PathMapping.IT1['variants/missing.conf']='conf/app.conf'
Save-Config $local
Compare-Case 'missing-source' 2 $equal
if(-not ((Get-Content -Raw -LiteralPath (Join-Path $output 'missing-source/run.log')) -replace '\r?\n','').Contains('PathMapping source not found')){
    throw 'A missing Git source was not diagnosed.'
}
Write-Host "PASS: Exclude, per-environment FILE/S3 PathMapping, same-path releases, shared defaults, archive entries, timestamps, reusable captures and invalid-rule rejection. Fixtures: $output"
