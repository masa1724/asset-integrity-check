$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
. (Join-Path $root '6_共通処理/scripts/Common.ps1')
. (Join-Path $root '6_共通処理/scripts/DB/DbSnapshot.ps1')
. (Join-Path $root '4_環境情報の収集/scripts/5_共通処理/CollectionCommon.ps1')
. (Join-Path $root '4_環境情報の収集/scripts/5_共通処理/LinuxBridge.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/Collect-LocalInputs.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/1_共通処理/SnapshotReader.ps1')
. (Join-Path $PSScriptRoot 'fixtures.ps1')
$output=Join-Path $root ('7_開発・検証/outputs/ddl-selection-'+[Guid]::NewGuid().ToString('N'))
$repo=Join-Path $output 'repo';$configs=Join-Path $output '1_設定'
foreach($dir in @($repo,$configs,(Join-Path $repo 'ddl/sub'))){[void][IO.Directory]::CreateDirectory($dir)}
$source=@'
-- CREATE TABLE dbo.Commented (id int);
/* CREATE TABLE dbo.Hidden (id int); /* nested */ */
PRINT N'CREATE TABLE dbo.StringLiteral (id int)';
CREATE /* inline */ TABLE [dbo].[OtherMaster] (id int);
CREATE TABLE #temporary (id int);
CREATE TABLE [dbo].[Quote]]Name] (id int);
CREATE TABLE "dbo"."日本語" (id int);
CREATE TABLE DefaultSchema (id int);
EXEC sys.sp_addextendedproperty @name=N'MS_Description', @value=N'CREATE TABLE is text';
'@
Write-Utf8 (Join-Path $repo 'ddl/01_tables.sql') $source
Write-Utf8 (Join-Path $repo 'ddl/02_duplicate.sql') 'IF 1=0 CREATE TABLE dbo.OtherMaster (id int);'
Write-Utf8 (Join-Path $repo 'ddl/sub/03_nested.sql') 'CREATE TABLE dbo.Nested (id int);'
Write-Utf8 (Join-Path $repo 'ddl/not-selected.sql') 'CREATE TABLE dbo.CodeMaster (id int);'
& git -C $repo init --quiet
& git -C $repo config core.autocrlf false
& git -C $repo add .
& git -C $repo -c user.name=SelfTest -c user.email=selftest@example.invalid commit --quiet -m ddl-fixture
if($LASTEXITCODE){throw 'DDL Git fixture failed.'}
$cfg=Import-EnvironmentConfigData (Join-Path $root '1_設定/LOCAL.example.psd1')
$cfg.Remove('GitSources')
$cfg.GitRoot=$repo;$cfg.UpdateScripts=@{DDL=@('ddl/0*.sql');DML=@()}
$cfg.FileSets=@();$cfg.S3Sets=@();$cfg.ArchiveFiles=@()
function Write-Config($Config,[string]$Directory=$configs){[IO.File]::WriteAllText((Join-Path $Directory ($Config.Name+'.psd1')),(ConvertTo-EnvironmentConfigText $Config),(New-Object Text.UTF8Encoding $true))}
Write-Config $cfg
$target=Import-EnvironmentConfigData (Join-Path $root '1_設定/CICD.example.psd1');Write-Config $target
$gitEntry=Join-Path $root '2_Git資材の取得/scripts/Sync-GitSources.ps1'
& $gitEntry -ConfigDirectory $configs *> (Join-Path $output 'ddl-git-retrieval.log')
if($LASTEXITCODE){throw 'Git retrieval did not generate the DDL selection from the existing repository.'}
$selectionPath=Get-DdlTableSelectionPath $configs
$initialSelectionHash=Get-Sha $selectionPath
if(Test-Path -LiteralPath (Get-LocalMetadataPath $configs 'GitSync')){throw 'Preparing a DDL list without Git_Sources wrote a Git synchronization record.'}
$tables=@(Read-DdlTableSelection $configs $cfg)
$names=@($tables|ForEach-Object{$_.Table})
if($tables.Count -ne 4 -or 'OtherMaster' -cnotin $names -or 'Quote]Name' -cnotin $names -or '日本語' -cnotin $names -or 'DefaultSchema' -cnotin $names){throw 'DDL extraction included comments/strings/temporary/nested/unselected tables, or missed quoted names.'}
$firstPlan=Get-InspectionPlan $cfg $configs
if($firstPlan.DmlTables[0].Table -cne 'CodeMaster' -or @($firstPlan.DmlTables).Count -ne 1){throw 'DDL selection changed DML targets.'}
$dmlChange=$cfg.Clone();$dmlChange.UpdateScripts=@{DDL=@($cfg.UpdateScripts.DDL);DML=@('ddl/not-used-by-ddl-selection.sql')}
if(@(Read-DdlTableSelection $configs $dmlChange).Count -ne 4){throw 'Changing update DML invalidated the independent DDL selection.'}
$legacyRejected=$false;try{[void](ConvertFrom-EnvironmentConfig @{Collect_DdlScripts=@('ddl/*.sql')})}catch{$legacyRejected=$true}
if(-not $legacyRejected){throw 'The removed DDL selection config key was accepted.'}
$withoutList=Join-Path $output 'without-list/1_設定';[void][IO.Directory]::CreateDirectory($withoutList)
foreach($name in @('LOCAL','CICD')){Copy-Item -LiteralPath (Join-Path $configs ($name+'.psd1')) -Destination $withoutList}
$missingRejected=$false
try{[void](Get-CollectionContext CICD $withoutList (Join-Path $output 'unused'))}catch{$missingRejected=$true}
if(-not $missingRejected){throw 'Collection accepted config without the prepared DDL list.'}
$missingComparison=''
try{[void](Collect-LocalInputs $withoutList (Join-Path $output 'missing-selection-reference'))}catch{$missingComparison=$_.Exception.Message}
if(-not $missingComparison.Contains('Run Git retrieval') -or (Test-Path -LiteralPath (Get-DdlTableSelectionPath $withoutList))){
    throw 'Comparison regenerated a missing DDL list or did not direct the operator to Git retrieval.'
}
# A working-tree edit must not change the committed selection.
Write-Utf8 (Join-Path $repo 'ddl/01_tables.sql') 'CREATE TABLE dbo.WorkingOnly (id int);'
Update-DdlTableSelection $configs $cfg
if((Get-CollectionPlanId (Get-InspectionPlan $cfg $configs)) -cne (Get-CollectionPlanId $firstPlan)){throw 'Uncommitted SQL changed the DDL selection.'}
& git -C $repo checkout -- 'ddl/01_tables.sql'
$sql=Get-CollectionSql $firstPlan
if(-not $sql.ddl.Contains('DECLARE @ddlAll bit=0;') -or -not $sql.ddl.Contains("(N'dbo',N'OtherMaster')") -or $sql.ddl.Contains('__DDL_TABLE_SELECTION__') -or -not $sql.data.Contains('[dbo].[CodeMaster]') -or $sql.data.Contains('[dbo].[OtherMaster]')){throw 'DDL selection or independent DML SQL is incorrect.'}
if(-not $sql.ddl.Contains('FROM sys.sequences q JOIN sys.schemas s ON s.schema_id=q.schema_id') -or -not $sql.ddl.Contains('FROM sys.foreign_keys f')){throw 'Sequence or foreign-key collection disappeared.'}
Write-Host 'PASS: committed CREATE TABLE extraction, quoting, Unicode, default dbo, temporary/comment/string exclusion and independent DML targets'

# Only the existing three folders are needed on a machine without Git/source files.
$deployed=Join-Path $output 'deployed';$deployedConfig=Join-Path $deployed '1_設定'
[void][IO.Directory]::CreateDirectory($deployed)
Copy-Item -LiteralPath $configs -Destination $deployedConfig -Recurse
foreach($feature in @('4_環境情報の収集','6_共通処理')){
    $dest=Join-Path $deployed $feature;[void][IO.Directory]::CreateDirectory($dest)
    Copy-Item -LiteralPath (Join-Path $root ($feature+'/scripts')) -Destination (Join-Path $dest 'scripts') -Recurse
}
$global:ddlSelectionSql=New-Object 'Collections.Generic.List[string]'
function global:sqlcmd {
    $inputPath=$args[[Array]::IndexOf($args,'-i')+1];$query=[IO.File]::ReadAllText($inputPath)
    $global:ddlSelectionSql.Add($query)
    if('-o' -in $args){
        $out=$args[[Array]::IndexOf($args,'-o')+1]
        $records=if($query.Contains('SERVERPROPERTY')){@(New-DbRecord D 'table:[dbo].[OtherMaster]' '{"columns":[]}')}else{@(New-DataFixture)}
        Write-Utf8 $out $records
    }
    $global:LASTEXITCODE=0
}
function global:git {throw 'Git must not run during deployed environment collection.'}
try{
    & (Join-Path $deployed '4_環境情報の収集/scripts/Collect.ps1') -Environment CICD -ConfigDirectory $deployedConfig *> (Join-Path $output 'offline-collection.log')
    if($LASTEXITCODE){throw 'Offline collection failed.'}
}finally{Remove-Item Function:\git}
$archive=@(Get-ChildItem -LiteralPath (Join-Path $deployed '4_環境情報の収集/outputs/CICD') -Filter '*.zip')[0].FullName
$document=Read-SnapshotDocument (Read-ArchiveSnapshot $archive)
if($document.Metadata.PlanId -cne (Get-CollectionPlanId $firstPlan) -or -not $global:ddlSelectionSql[0].Contains('DECLARE @ddlAll bit=0;')){throw 'The copied collector did not use the prepared DDL selection.'}
$linux=Import-EnvironmentConfigData (Join-Path $root '1_設定/IT1.example.psd1');$linux.CollectFILE=$false;$linux.CollectS3=$false
$linuxInfo=Get-InputMetadata $linux $firstPlan @('ddl','data')
if(@($linuxInfo.DdlTables).Count -ne 4){throw 'Linux collection metadata lost the table selection.'}
$transfer=Join-Path $output 'linux-transfer';New-Item -ItemType Directory -Path $transfer|Out-Null
$runtime=New-LinuxPayload @{Config=$linux;Plan=$firstPlan;PlanId=(Get-CollectionPlanId $firstPlan);OutputDirectory=$transfer} $sql @('ddl','data') $linuxInfo
if([IO.File]::ReadAllText((Join-Path $runtime.Payload 'scripts/common/ddl.sql')) -cne $sql.ddl){throw 'Linux SQL differs from the Windows selection.'}
Write-Host 'PASS: copied config/collection/common work without Git; Windows and Linux receive identical filtered DDL SQL'

$update=Join-Path $root '3_ローカルDB最新化/scripts/Update-LocalDb.ps1'
& $update -ConfigDirectory $withoutList *> (Join-Path $output 'db-update-without-selection.log')
if($LASTEXITCODE -or (Test-Path -LiteralPath (Get-DdlTableSelectionPath $withoutList))){
    throw 'DB update failed without a DDL list or unexpectedly created one.'
}
[IO.File]::SetLastWriteTimeUtc($selectionPath,[DateTime]::UtcNow.AddDays(-1))
$selectionWriteTime=[IO.File]::GetLastWriteTimeUtc($selectionPath)
& $update -ConfigDirectory $configs *> (Join-Path $output 'db-update.log')
if($LASTEXITCODE){throw 'DB updater failed.'}
$reference=Join-Path $output 'reference';[void](Collect-LocalInputs $configs $reference)
if((Get-Sha $selectionPath) -cne $initialSelectionHash -or [IO.File]::GetLastWriteTimeUtc($selectionPath) -ne $selectionWriteTime){
    throw 'DB update or local comparison rewrote the DDL selection.'
}
$report=Join-Path $output 'report'
& (Join-Path $root '5_比較レポート作成/scripts/Compare-Results.ps1') -ConfigDirectory $configs -Environment CICD -Results @($archive) -ReferenceDirectory $reference -ReportDirectory $report *> (Join-Path $output 'comparison.log')
if($LASTEXITCODE){throw 'Filtered DDL comparison failed.'}
$rows=@(Get-ReportRows (Get-TestComparisonReport $report))
if(-not @($rows|Where-Object{$_.A -eq 'DB(DDL)' -and $_.B -eq 'table:[dbo].[OtherMaster]'}).Count -or @($rows|Where-Object{$_.A -eq 'DB(DDL)' -and $_.B -eq 'table:[dbo].[CodeMaster]'}).Count -or -not @($rows|Where-Object{$_.A -eq 'DB(DML)' -and $_.B.StartsWith('[dbo].[CodeMaster]')}).Count){throw 'DDL/DML separation was not retained in the Excel report.'}
Write-Host 'PASS: local DB update and comparison preserve the prepared DDL selection and separate DDL/DML targets'

$second=$target.Clone();$second.Name='CICD2';Write-Config $second
$secondArchive=Invoke-EnvironmentCollection CICD2 $configs (Join-Path $output 'second')
$cfg.CollectLocal=$false;Write-Config $cfg
$before=$global:ddlSelectionSql.Count
function global:git {throw 'Environment-only comparison must not require Git.'}
try{
    & (Join-Path $root '5_比較レポート作成/scripts/Run-Comparison.ps1') -ConfigDirectory $configs -Environment CICD,CICD2 -Results @($archive,$secondArchive) -ReportDirectory (Join-Path $output 'environment-only') *> (Join-Path $output 'environment-only.log')
    if($LASTEXITCODE){throw 'Environment-only comparison failed without Git.'}
}finally{Remove-Item Function:\git}
if($global:ddlSelectionSql.Count -ne $before){throw 'Environment-only comparison executed local DB queries.'}
Write-Host 'PASS: environment-only comparison uses the copied table list without Git or local DB access'

foreach($bad in @('CREATE TABLE db.dbo.Wrong (id int);',"EXEC(N'CREATE TABLE dbo.Dynamic (id int)');",'CREATE PROCEDURE dbo.p AS CREATE TABLE dbo.InRoutine (id int);','CREATE OR ALTER PROCEDURE dbo.p AS CREATE TABLE dbo.InRoutine (id int);',"CREATE TABLE dbo.Unclosed (name varchar(9) DEFAULT 'broken);")){
    $rejected=$false;try{[void](Get-DdlCreateTables $bad invalid.sql)}catch{$rejected=$true};if(-not $rejected){throw 'Unsupported/ambiguous SQL was silently accepted.'}
}
$changed=@{}+$cfg;$changed.UpdateScripts=@{DDL=@('ddl/not-selected.sql');DML=@()};$rejected=$false
try{[void](Read-DdlTableSelection $configs $changed)}catch{$rejected=$true};if(-not $rejected){throw 'Changed config accepted a stale selection.'}
Update-DdlTableSelection $configs $changed
if((Get-CollectionPlanId (Get-InspectionPlan $changed $configs)) -ceq (Get-CollectionPlanId $firstPlan)){throw 'Changing DDL targets did not change collection identity.'}
$rejected=$false
try{[void](Read-DdlTableSelection $configs $cfg)}catch{$rejected=$true};if(-not $rejected){throw 'Old config accepted a regenerated selection for different files.'}
Update-DdlTableSelection $configs $cfg
$data=Read-LocalMetadata (Get-DdlTableSelectionPath $configs);$data.Version=1;Write-LocalMetadata (Get-DdlTableSelectionPath $configs) $data
$rejected=$false;try{[void](Read-DdlTableSelection $configs $cfg)}catch{$rejected=$true};if(-not $rejected){throw 'The old standalone-source list format was accepted.'}
Update-DdlTableSelection $configs $cfg
$data=Read-LocalMetadata (Get-DdlTableSelectionPath $configs);$data.Tables[0].Table='Tampered';Write-LocalMetadata (Get-DdlTableSelectionPath $configs) $data
$rejected=$false;try{[void](Read-DdlTableSelection $configs $cfg)}catch{$rejected=$true};if(-not $rejected){throw 'A tampered selection passed checksum validation.'}
Write-Host 'PASS: ambiguous SQL, stale config, changed collection identity and tampered selection are rejected'

$cfg.CollectLocal=$true;Write-Config $cfg
& $gitEntry -ConfigDirectory $configs *> (Join-Path $output 'restore-selection.log')
if($LASTEXITCODE){throw 'Git retrieval failed to restore the DDL selection.'}
Write-Utf8 (Join-Path $repo 'ddl/04_new.sql') 'CREATE TABLE dbo.NewMaster (id int);'
& git -C $repo add -- 'ddl/04_new.sql'
if($LASTEXITCODE){throw 'Staging the changed DDL fixture failed.'}
& git -C $repo -c user.name=SelfTest -c user.email=selftest@example.invalid commit --quiet -m changed-ddl
if($LASTEXITCODE){throw 'Committing the changed DDL fixture failed.'}
& $update -ConfigDirectory $configs *> (Join-Path $output 'db-update-new-commit.log')
if($LASTEXITCODE){throw 'DB update failed after a DDL commit change.'}
$oldListHash=Get-Sha $selectionPath
$sqlCalls=$global:ddlSelectionSql.Count
$staleComparison=''
try{[void](Collect-LocalInputs $configs $reference)}catch{$staleComparison=$_.Exception.Message}
if(-not $staleComparison.Contains('selection commit does not match') -or (Get-Sha $selectionPath) -cne $oldListHash -or $global:ddlSelectionSql.Count -ne $sqlCalls){
    throw 'Local comparison accepted or rewrote a DDL selection from a different commit.'
}
& $gitEntry -ConfigDirectory $configs *> (Join-Path $output 'refresh-selection.log')
if($LASTEXITCODE){throw 'Git retrieval failed to refresh the DDL selection.'}
[void](Collect-LocalInputs $configs $reference)
if((Get-Sha $selectionPath) -ceq $oldListHash -or $global:ddlSelectionSql.Count -le $sqlCalls){
    throw 'The regenerated DDL selection was not used for comparison.'
}
Write-Host 'PASS: a changed LOCAL DB commit requires refreshing the selection through Git retrieval'
Write-Host "All DDL selection checks passed. Fixtures: $output"
