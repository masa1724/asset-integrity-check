$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
. (Join-Path $root '6_共通処理/scripts/Common.ps1')
. (Join-Path $root '6_共通処理/scripts/DB/DbSnapshot.ps1')
. (Join-Path $root '4_環境情報の収集/scripts/5_共通処理/CollectionCommon.ps1')
. (Join-Path $root '4_環境情報の収集/scripts/5_共通処理/LinuxBridge.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/Collect-LocalInputs.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/1_共通処理/AssetPolicies.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/1_共通処理/SnapshotReader.ps1')
. (Join-Path $PSScriptRoot 'fixtures.ps1')
$output=Join-Path $root ('7_開発・検証/outputs/config-simplification-'+[Guid]::NewGuid().ToString('N'))
$configs=Join-Path $output '1_設定';$files=Join-Path $output 'files';$s3=Join-Path $output 's3'
foreach($path in @($configs,$files,$s3,(Join-Path $files 'nested'))){[void][IO.Directory]::CreateDirectory($path)}
Write-Utf8 (Join-Path $files 'app.txt') 'root'
Write-Utf8 (Join-Path $files 'nested/deep.txt') 'nested'
Write-Utf8 (Join-Path $s3 'asset.TXT') 's3'
function Save-Config([string]$Name,$Data){[IO.File]::WriteAllText((Join-Path $configs ($Name+'.psd1')),(Convert-ConfigLiteral $Data),(New-Object Text.UTF8Encoding $true))}
function Assert-Rejected([scriptblock]$Action,[string]$Message){$rejected=$false;try{& $Action|Out-Null}catch{$rejected=$true};if(-not $rejected){throw $Message}}
$local=@{Common_EnvironmentId='LOCAL';Common_Platform='Windows';Common_DBServer='localhost';Common_DBName='ReferenceOnly';Common_DBUser='';Common_DBPassword='';LocalDb_SqlGitRoot=$output;Collect_Schemas=@('dbo');Collect_DmlTables=@(@{Table='CodeMaster'});Compare_FileSets=@{app=@{Path=$files;Recursive=$false}};Compare_S3Sets=@{assets=@{Path=$s3;Markers=@('logs/')}}}
$target=@{Common_EnvironmentId='IT1';Common_Platform='Linux';Common_DBServer='sql';Common_DBName='db';Common_DBUser='u';Common_DBPassword='db-secret';Collect_SshHost='it1.example.internal';Collect_SshUser='operator';Collect_SshPassword='ssh-secret';Collect_FileRoots=@{app=@{Path='/opt/app';Recursive=$false}};Collect_S3Roots=@{assets='s3://bucket/prefix/'}}
$ci=@{Common_EnvironmentId='CICD';Common_Platform='Windows';Common_DBServer='sql';Common_DBName='db';Common_DBUser='';Common_DBPassword='';Collect_FileRoots=@{};Collect_S3Roots=@{}}
$local.LocalDb_SqlFiles=@{DML=@('database/dml/seed.sql')}
$local.LocalDb_Collation='Japanese_CI_AS'
$target.Common_DBTrustServerCertificate=$true
$ci.Common_DBTrustServerCertificate=$false
Save-Config LOCAL $local;Save-Config IT1 $target;Save-Config CICD $ci
$l=Read-EnvironmentConfig $configs LOCAL;$t=Read-EnvironmentConfig $configs IT1;$c=Read-EnvironmentConfig $configs CICD
Save-Config IT1 @{
    Common_Name='IT1'
    Common_Platform='Linux'
    Common_Server='sql'
    Common_Database='db'
    Common_User='u'
    Common_Password='db-secret'
}
$legacyTarget=Read-EnvironmentConfig $configs IT1
foreach($key in @('Name','Server','Database','User','Password')){
    if($legacyTarget[$key] -cne $t[$key]){throw ('Legacy common config changed '+$key)}
}
Save-Config IT1 $target
Assert-Rejected {ConvertFrom-EnvironmentConfig @{Common_DBServer='sql';Common_Server='sql'}} 'Old and new keys for the same setting were both accepted.'
if($l.Role -cne 'Reference' -or $t.Role -cne 'Target' -or $c.Role -cne 'Target'){throw 'Automatic roles are incorrect.'}
if($l.TrustServerCertificate -ne $false -or $legacyTarget.TrustServerCertificate -ne $false -or
   $t.TrustServerCertificate -ne $true -or $c.TrustServerCertificate -ne $false){
    throw 'TrustServerCertificate must be scoped to each config and default to false.'
}
if(($l.FileSets[0].Id -cne 'app') -or $l.FileSets[0].SourcePath -cne $files -or $l.DmlTables[0].Schema -cne 'dbo' -or @($l.DmlTables[0].ExcludeColumns).Count){throw 'Dictionary paths or DML defaults were not normalized.'}
if((@(Get-TargetScopes $t) -join ',') -cne 'ddl,data,files,s3' -or (@(Get-TargetScopes $c) -join ',') -cne 'ddl,data'){throw 'Root-based collection scopes are incorrect.'}
$plan=Get-InspectionPlan $l
$trustedLocal=$l.Clone();$trustedLocal.TrustServerCertificate=$true
if((Get-LocalPlanId $trustedLocal) -cne (Get-LocalPlanId $l) -or
   (Get-CollectionPlanId (Get-InspectionPlan $trustedLocal)) -cne (Get-CollectionPlanId $plan)){
    throw 'Changing an SQL connection option must not change the collection or DB-update identity.'
}
$legacy=$local.Clone();$legacy.Common_Role='Reference';$legacy.Collect_DmlTables=@(@{Schema='dbo';Table='CodeMaster';ExcludeColumns=@()});$legacy.Compare_FileSets=@(@{Id='app';SourcePath=$files;Recursive=$false});$legacy.Compare_S3Sets=@(@{Id='assets';SourcePath=$s3;Markers=@('logs/')})
$legacy.LocalDb_GitRoot=$legacy.LocalDb_SqlGitRoot
$legacy.LocalDb_UpdateScripts=$legacy.LocalDb_SqlFiles
$legacy.LocalDb_DatabaseCollation=$legacy.LocalDb_Collation
$legacy.Remove('LocalDb_SqlGitRoot')
$legacy.Remove('LocalDb_SqlFiles')
$legacy.Remove('LocalDb_Collation')
$old=Normalize-EnvironmentConfig (ConvertFrom-EnvironmentConfig $legacy)
if($old.GitRoot -cne $l.GitRoot){throw 'The old and new SQL Git root keys changed the repository path.'}
Assert-Rejected {ConvertFrom-EnvironmentConfig @{LocalDb_GitRoot='old';LocalDb_SqlGitRoot='new'}} 'Old and new SQL Git root keys were both accepted.'
Assert-Rejected {ConvertFrom-EnvironmentConfig @{LocalDb_UpdateScripts=@{};LocalDb_SqlFiles=@{}}} 'Old and new SQL file keys were both accepted.'
Assert-Rejected {ConvertFrom-EnvironmentConfig @{LocalDb_DatabaseCollation='';LocalDb_Collation=''}} 'Old and new collation keys were both accepted.'
if((Get-CollectionPlanId $plan) -cne (Get-CollectionPlanId (Get-InspectionPlan $old)) -or (Get-LocalPlanId $l) -cne (Get-LocalPlanId $old)){throw 'Equivalent old/new config changed collection or DB-update identity.'}
if((Get-CollectionSql $plan).data -cne (Get-CollectionSql (Get-InspectionPlan $old)).data){throw 'DML default resolution changed the SQL.'}
$ssh=Get-LinuxSshSettings $t
if($ssh.First.Port -ne 22 -or $ssh.First.Host -cne $t.SshHost -or $null -ne $ssh.Second){throw 'Omitted SSH defaults are incorrect.'}
$profiles=@(Get-TargetConfigs $configs)
if(($profiles.Name -join ',') -cne 'CICD,IT1' -or @($profiles|Where-Object{$_.ReportOrder -ne 0}).Count){throw 'Role discovery, environment names or report defaults changed.'}
$info=Get-InputMetadata $t $plan @(Get-TargetScopes $t)
if($info.Name -cne $t.Name -or $info.Contains('DisplayName')){throw 'Collected metadata retained a separate environment display name.'}
Write-Host 'PASS: common key compatibility, automatic roles, path dictionaries, DML/SSH/report defaults and old/new plan identity'

$reference=Join-Path $output 'reference';[void](Collect-LocalInputs $configs $reference)
$document=Read-SnapshotDocument ([IO.File]::ReadAllLines((Join-Path $reference 'LOCAL_snapshot.txt')))
if(($document.Metadata.Scopes -join ',') -cne 'files,s3'){throw 'Local snapshot without DB lost its collection scopes.'}
$snapshot=Read-SnapshotRecords $document.RecordLines -Metadata $document.Metadata
$assets=Get-SnapshotAssets $snapshot
if(-not $assets.ContainsKey('F|'+(Get-HexKey 'app/app.txt')) -or $assets.ContainsKey('F|'+(Get-HexKey 'app/nested/deep.txt')) -or -not $assets.ContainsKey('Z|'+(Get-HexKey 'assets/logs/'))){throw 'Normalized paths lost shallow traversal or S3 markers.'}
$withText=$local.Clone()
$withText.Collect_TextExtensions=@('.txT')
Save-Config LOCAL $withText
[void](Collect-LocalInputs $configs $reference)
$withTextDocument=Read-SnapshotDocument ([IO.File]::ReadAllLines((Join-Path $reference 'LOCAL_snapshot.txt')))
$withTextSnapshot=Read-SnapshotRecords $withTextDocument.RecordLines -Metadata $withTextDocument.Metadata
foreach($name in @('app/app.txt','assets/asset.TXT')){
    $hashOnly=$snapshot.Records | Where-Object Name -CEQ $name
    $withBody=$withTextSnapshot.Records | Where-Object Name -CEQ $name
    if(-not $hashOnly -or -not $withBody -or $null -ne $hashOnly.Body -or -not $withBody.Body.Length -or $hashOnly.Hash -cne $withBody.Hash){
        throw "The configured extension did not control body collection independently of hashing: $name"
    }
}
Save-Config LOCAL $local
Write-Host 'PASS: TXT body collection is opt-in, case-insensitive and preserves the file hash'
$policies=Get-EnvironmentAssetPolicies $t
if($policies['files|app'].Recursive -or -not $policies['s3|assets'].Recursive){throw 'Comparison policies did not use root-derived scope and per-root recursion.'}
$onlyDb=$target.Clone();$onlyDb.Collect_FileRoots=@{};$onlyDb.Collect_S3Roots=@{};Save-Config IT1 $onlyDb
$db=Read-EnvironmentConfig $configs IT1
if((@(Get-TargetScopes $db) -join ',') -cne 'ddl,data' -or (Get-EnvironmentAssetPolicies $db).Count){throw 'Empty roots did not disable FILE/S3 consistently.'}
$oldTarget=$target.Clone();$oldTarget.Collect_FileEnabled=$false;$oldTarget.Collect_S3Enabled=$true;Save-Config IT1 $oldTarget
$oldT=Read-EnvironmentConfig $configs IT1
if((@(Get-TargetScopes $oldT) -join ',') -cne 'ddl,data,s3'){throw 'Explicit legacy flags lost their precedence.'}
$windows=$ci.Clone();$windows.Collect_FileRoots=@{app='/opt/app'};Save-Config CICD $windows
Assert-Rejected {Get-TargetScopes (Read-EnvironmentConfig $configs CICD)} 'Windows accepted Linux FILE collection.'
Save-Config CICD $ci
Write-Host 'PASS: actual local collection, empty/independent roots, per-environment recursion, legacy flags and Windows scope guard'

foreach($case in @(
    @{Common_EnvironmentId='IT1';Common_Role='Reference'},
    @{Common_EnvironmentId='LOCAL';Common_Role='Target'},
    @{Common_DBTrustServerCertificate='false'},
    @{Common_DBTrustServerCertificate=$null},
    @{Compare_DisplayName='removed'},
    @{Compare_FileSets=@{app=@{Path='C:/src';Recusrive=$false}}},
    @{Compare_FileSets=@{App='C:/src'}},
    @{Collect_FileRoots=@{'bad-id'='/opt/app'}},
    @{Collect_S3Roots=@{Assets='s3://bucket/assets/'}},
    @{Compare_FileSets=@{app=@{Recursive=$false}}},
    @{Compare_S3Sets=@{assets=@{Path='C:/src';Recursive=$false;Markers=@('a/b/')}}},
    @{Compare_S3Sets=@{assets=@{Markers=@();PathAliases=@{}}}},
    @{Collect_FileRoots=@{app=@{Path='/opt/app';ExcludeObjects=@('a.txt')}}},
    @{Collect_S3Roots=@{assets=@{Path='s3://bucket/assets/';ExcludeFolders=@('logs')}}},
    @{Collect_FileRoots=@{app=@{Path='/opt/app';PathAliases=@{'lib-*/*.jar'='lib/app.jar'}}}},
    @{Compare_FileSets=@{app=@{Path='C:/src';PathAliases=@{'app-*.jar'='app-*.jar'}}}},
    @{Collect_Schemas=@('dbo','other');Collect_DmlTables=@(@{Table='CodeMaster'})},
    @{Collect_Schemas=@('dbo');Collect_DmlTables=@(@{Table='CodeMaster';ExludeColumns=@('changed')})},
    @{Collect_Schemas=@('dbo');Collect_DmlTables=@(@{Table='CodeMaster';ExcludeColumns=$null})}
)){
    Assert-Rejected {
        $normalized=Normalize-EnvironmentConfig (ConvertFrom-EnvironmentConfig $case)
        [void](Get-EnvironmentAssetPolicies $normalized)
    } 'Invalid/ambiguous simplified config was accepted.'
}
$multi=Normalize-EnvironmentConfig (ConvertFrom-EnvironmentConfig @{Collect_Schemas=@('dbo','other');Collect_DmlTables=@(@{Schema='other';Table='CodeMaster'})})
if($multi.DmlTables[0].Schema -cne 'other'){throw 'Explicit DML schema did not work with multiple schemas.'}
$badAuth=$ci.Clone();$badAuth.Common_DBUser='u';Save-Config CICD $badAuth
Assert-Rejected {Read-EnvironmentConfig $configs CICD} 'Omitted role bypassed the DB password requirement.'
$wrongName=$ci.Clone();$wrongName.Common_EnvironmentId='WRONG';Save-Config CICD $wrongName
Assert-Rejected {Read-EnvironmentConfig $configs CICD} 'Environment identity was inferred from the filename instead of validating config.'
Write-Host 'PASS: role conflicts, ambiguous DML schemas, typo fields, invalid markers and authentication/name guards'
Write-Host "All config simplification checks passed. Fixtures: $output"
