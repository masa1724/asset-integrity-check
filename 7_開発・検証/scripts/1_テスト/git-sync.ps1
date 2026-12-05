param()
$ErrorActionPreference='Stop'
$toolRoot=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
. (Join-Path $toolRoot '6_共通処理/scripts/Common.ps1')
. (Join-Path $toolRoot '2_Git資材の取得/scripts/GitSync.ps1')
$fixture=Join-Path $toolRoot ('7_開発・検証/outputs/git-sync-'+[Guid]::NewGuid().ToString('N'))
$origin=Join-Path $fixture 'origin.git'
$producer=Join-Path $fixture 'producer'
$consumer=Join-Path $fixture 'consumer'
New-Item -ItemType Directory -Path $fixture,$producer,$consumer | Out-Null
[void](Invoke-SourceGit @('init','--bare','--initial-branch=main',$origin))
[void](Invoke-SourceGit @('-C',$producer,'init','--initial-branch=main'))
[void](Invoke-SourceGit @('-C',$producer,'config','core.autocrlf','false'))
Write-Utf8 (Join-Path $producer 'asset.txt') 'first'
Write-Utf8 (Join-Path $producer '.gitignore') 'cache/'
[void](Invoke-SourceGit @('-C',$producer,'add','.'))
[void](Invoke-SourceGit @('-C',$producer,'-c','user.name=SelfTest','-c','user.email=selftest@example.invalid','commit','-m','first'))
[void](Invoke-SourceGit @('-C',$producer,'remote','add','origin',$origin))
[void](Invoke-SourceGit @('-C',$producer,'push','-u','origin','main'))
$first=@(Invoke-SourceGit @('-C',$producer,'rev-parse','HEAD'))[-1]
$source=@{Folder='shell';Url=$origin;Branch='main'}
$config=@{GitSources=@($source)}
$result=@(Sync-ManagedGitSources $config $consumer)
$clone=Join-Path $consumer '2_Git資材の取得/outputs/shell'
if ($result.Count -ne 1 -or $result[0].ActualCommit -cne $first -or -not (Test-Path (Join-Path $clone 'asset.txt'))) { throw 'Clone/default HEAD failed.' }
Write-Utf8 (Join-Path $clone 'asset.txt') 'local modification'
Write-Utf8 (Join-Path $clone 'untracked.txt') 'untracked modification'
New-Item -ItemType Directory -Path (Join-Path $clone 'cache') | Out-Null
Write-Utf8 (Join-Path $clone 'cache/ignored.txt') 'ignored local file'
Write-Utf8 (Join-Path $producer 'asset.txt') 'second'
[void](Invoke-SourceGit @('-C',$producer,'add','.'))
[void](Invoke-SourceGit @('-C',$producer,'-c','user.name=SelfTest','-c','user.email=selftest@example.invalid','commit','-m','second'))
[void](Invoke-SourceGit @('-C',$producer,'push','origin','main'))
$second=@(Invoke-SourceGit @('-C',$producer,'rev-parse','HEAD'))[-1]
$result=@(Sync-ManagedGitSources $config $consumer)
if ($result[0].ActualCommit -cne $second -or (Test-Path (Join-Path $clone 'untracked.txt')) -or (Test-Path (Join-Path $clone 'cache/ignored.txt')) -or ([IO.File]::ReadAllText((Join-Path $clone 'asset.txt'))).Trim() -cne 'second') { throw 'Pull or authorized local-change discard failed.' }
$source.Commit=$first
$result=@(Sync-ManagedGitSources $config $consumer)
if ($result[0].ActualCommit -cne $first -or ([IO.File]::ReadAllText((Join-Path $clone 'asset.txt'))).Trim() -cne 'first') { throw 'Pinned commit checkout failed.' }
$source.Remove('Commit')
$result=@(Sync-ManagedGitSources $config $consumer)
if ($result[0].ActualCommit -cne $second) { throw 'Returning from a pinned commit to branch HEAD failed.' }
[void](Invoke-SourceGit @('-C',$producer,'checkout','-b','release'))
Write-Utf8 (Join-Path $producer 'asset.txt') 'release'
[void](Invoke-SourceGit @('-C',$producer,'add','.'))
[void](Invoke-SourceGit @('-C',$producer,'-c','user.name=SelfTest','-c','user.email=selftest@example.invalid','commit','-m','release'))
[void](Invoke-SourceGit @('-C',$producer,'push','-u','origin','release'))
$source.Branch='release'
[void](Sync-ManagedGitSources $config $consumer)
if (([IO.File]::ReadAllText((Join-Path $clone 'asset.txt'))).Trim() -cne 'release') { throw 'Configured branch switch failed.' }
Write-Utf8 (Join-Path $clone 'asset.txt') 'preserve when validation fails'
foreach ($bad in @(@{Folder='../outside';Url=$origin;Branch='main'},@{Folder='shell';Url=($origin+'-wrong');Branch='release'},@{Folder='shell';Url=$origin;Branch='release';Commit=('0'*40)},@{Folder='shell';Url=$origin;Branch='missing-branch'})) {
    $rejected=$false
    try { [void](Sync-ManagedGitSources @{GitSources=@($bad)} $consumer) } catch { $rejected=$true }
    if (-not $rejected -or ([IO.File]::ReadAllText((Join-Path $clone 'asset.txt'))).Trim() -cne 'preserve when validation fails') { throw 'Unsafe destination, wrong origin or invalid reference was not rejected before discarding changes.' }
}
$checkIgnore=@(& git -C $toolRoot check-ignore --no-index -- '2_Git資材の取得/outputs/example/asset.txt')
if ($LASTEXITCODE -ne 0 -or -not $checkIgnore.Count) { throw 'Managed clones are not excluded by .gitignore.' }
$ddlOutputPaths=@('1_設定/ddl-targets.json','1_設定/ddl-targets.json.partial')
$ignoredDdlOutputs=@(& git -C $toolRoot -c core.quotepath=false check-ignore --no-index -- $ddlOutputPaths)
if($LASTEXITCODE -ne 0 -or (Compare-Object $ddlOutputPaths $ignoredDdlOutputs -CaseSensitive)){throw 'DDL selection output files are not excluded by .gitignore.'}
$harnessScripts=Join-Path $consumer '2_Git資材の取得/scripts'
$harnessCommon=Join-Path $consumer '6_共通処理/scripts'
New-Item -ItemType Directory -Force -Path $harnessScripts,$harnessCommon,(Join-Path $consumer '1_設定') | Out-Null
foreach($file in @('Sync-GitSources.ps1','GitSync.ps1')){Copy-Item -LiteralPath (Join-Path $toolRoot ('2_Git資材の取得/scripts/'+$file)) -Destination $harnessScripts}
Get-ChildItem -LiteralPath (Join-Path $toolRoot '6_共通処理/scripts') -Filter '*.ps1' -File | Copy-Item -Destination $harnessCommon
$configText="@{ Common_EnvironmentId='LOCAL'; Common_Role='Reference'; Common_Platform='Windows'; Common_DBServer='localhost'; Common_DBName='unused'; Common_DBUser=''; Common_DBPassword=''; Git_Sources=@(@{Folder='wrapped';Url='"+$origin.Replace("'","''")+"';Branch='release';Commit=''}) }"
[IO.File]::WriteAllText((Join-Path $consumer '1_設定/LOCAL.psd1'),$configText,(New-Object Text.UTF8Encoding $true))
$engine=(Get-Process -Id $PID).Path
& $engine -NoProfile -ExecutionPolicy Bypass -File (Join-Path $harnessScripts 'Sync-GitSources.ps1') *> (Join-Path $fixture 'wrapper.log')
if ($LASTEXITCODE -ne 0) { throw 'SyncSources entry point failed.' }
$metadata=[IO.File]::ReadAllText((Join-Path $consumer '2_Git資材の取得/outputs/git-sync.json')) | ConvertFrom-Json
$manifest=$metadata.GitSync
if (@($manifest).Count -ne 1 -or $manifest.Folder -cne 'wrapped' -or -not $manifest.ActualCommit) { throw 'SyncSources success manifest is missing.' }
if(Test-Path -LiteralPath (Join-Path $consumer '5_比較レポート作成/outputs/2_ツール管理情報')){throw 'Git sync created a management folder.'}
Write-Utf8 (Join-Path $producer 'table-fixture.sql') 'CREATE TABLE dbo.FromGitSync (id int);'
[void](Invoke-SourceGit @('-C',$producer,'add','table-fixture.sql'))
[void](Invoke-SourceGit @('-C',$producer,'-c','user.name=SelfTest','-c','user.email=selftest@example.invalid','commit','-m','ddl-selection'))
[void](Invoke-SourceGit @('-C',$producer,'push','origin','release'))
$configText=$configText.Substring(0,$configText.LastIndexOf('}'))+"; LocalDb_SqlGitRoot='../2_Git資材の取得/outputs/wrapped'; Collect_Schemas=@('dbo'); LocalDb_SqlFiles=@{DDL=@('table-*.sql');DML=@()} }"
[IO.File]::WriteAllText((Join-Path $consumer '1_設定/LOCAL.psd1'),$configText,(New-Object Text.UTF8Encoding $true))
& $engine -NoProfile -ExecutionPolicy Bypass -File (Join-Path $harnessScripts 'Sync-GitSources.ps1') *> (Join-Path $fixture 'wrapper-ddl.log')
if($LASTEXITCODE){throw 'Git sync with DDL target extraction failed.'}
$selection=Read-LocalMetadata (Join-Path $consumer '1_設定/ddl-targets.json')
if(@($selection.Tables).Count -ne 1 -or $selection.Tables[0].Table -cne 'FromGitSync'){throw 'Git retrieval did not prepare the offline DDL table selection.'}
Write-Host 'PASS: Git retrieval prepares DDL targets without connecting to the local database'
Write-Host "PASS: clone, pull, omitted HEAD, commit pin/repeat, branch switch, authorized discard, managed path/origin guards and gitignore. Fixtures: $fixture"
