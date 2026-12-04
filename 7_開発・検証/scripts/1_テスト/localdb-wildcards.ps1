$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
. (Join-Path $root '6_共通処理/scripts/Common.ps1')
. (Join-Path $root '6_共通処理/scripts/Paths.ps1')
. (Join-Path $root '6_共通処理/scripts/Git.ps1')
. (Join-Path $root '6_共通処理/scripts/SqlFiles.ps1')
. (Join-Path $PSScriptRoot 'fixtures.ps1')
$output=Join-Path $root ('7_開発・検証/outputs/localdb-wildcards-'+[Guid]::NewGuid().ToString('N'))
$repo=Join-Path $output 'repo with spaces';$configs=Join-Path $output '1_設定'
foreach($folder in @($repo,$configs)){[void][IO.Directory]::CreateDirectory($folder)}
$expected=@('database/ddl/z_01.sql','database/ddl/z_10.sql','database/ddl/z_space name.sql','database/ddl/日本語 [literal].sql','database/ddl/middle.sql','database/ddl/a_table01.sql','database/ddl/a_table02.sql','database/dml/z_seed1.sql','database/dml/z_seed2.sql','database/dml/a_seed03.sql','database/dml/a_seed20.sql')
$all=$expected+@('database/ddl/nested/z_00.sql','database/dml/z_seed10.sql','database/invalid/bad.sql','database/ddl/link-target.txt')
foreach($relative in $all){
    $path=Join-Path $repo $relative;[void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    $text=if($relative -eq 'database/invalid/bad.sql'){"USE master;`nPRINT 'wrong database';"}else{"PRINT N'$relative';"}
    if($relative -eq 'database/ddl/z_01.sql'){$text+=' CREATE TABLE dbo.WildcardTable (id int);'}
    $encoding=if($relative -eq 'database/ddl/z_10.sql'){[Text.Encoding]::Unicode}else{New-Object Text.UTF8Encoding $false}
    [IO.File]::WriteAllText($path,$text,$encoding)
}
[IO.File]::WriteAllText((Join-Path $repo '.gitignore'),"*.ignored.sql`n",(New-Object Text.UTF8Encoding $false))
& git -C $repo init --quiet;if($LASTEXITCODE){throw 'Fixture Git init failed.'}
& git -C $repo config core.autocrlf false
& git -C $repo config core.symlinks false
& git -C $repo add .
& git -C $repo -c user.name=SelfTest -c user.email=selftest@example.invalid commit --quiet -m fixture
if($LASTEXITCODE){throw 'Fixture Git commit failed.'}
[IO.File]::WriteAllText((Join-Path $repo 'database/ddl/z_00.ignored.sql'),"PRINT 'must not execute';")
$cfg=Import-EnvironmentConfigData (Join-Path $root '1_設定/LOCAL.example.psd1')
$cfg.GitRoot=$repo
$definition=@{DDL=@('database/ddl/z_*.sql','database/ddl/日本語 [literal].sql','database/ddl/middle.sql','database/ddl/a_*.sql');DML=@('database/dml/z_seed?.sql','database/dml/a_seed*.sql')}
$cfg.UpdateScripts=$definition
$global:wildcardSqlCalls=New-Object 'Collections.Generic.List[object]'
function global:sqlcmd {
    $path=$args[[Array]::IndexOf($args,'-i')+1]
    $global:wildcardSqlCalls.Add([pscustomobject]@{Query=[IO.File]::ReadAllText($path);Bytes=[IO.File]::ReadAllBytes($path)})
    $global:LASTEXITCODE=0
}
$update=Join-Path $root '3_ローカルDB最新化/scripts/Update-LocalDb.ps1'
function Invoke-TestUpdate([string]$Case,[int]$Code){
    [IO.File]::WriteAllText((Join-Path $configs 'LOCAL.psd1'),(ConvertTo-EnvironmentConfigText $cfg),(New-Object Text.UTF8Encoding $true))
    $global:wildcardSqlCalls.Clear()
    & $update -ConfigDirectory $configs *> (Join-Path $output ($Case+'.log'))
    if($LASTEXITCODE -ne $Code){throw "Update case $Case returned $LASTEXITCODE, expected $Code. See $output/$Case.log"}
    if($Code -ne 0 -and $global:wildcardSqlCalls.Count){throw "Update case $Case wrote to the DB before preflight completed."}
}
1..2|ForEach-Object{
    Invoke-TestUpdate ('ordered-'+$_) 0
    if($global:wildcardSqlCalls.Count -ne $expected.Count+1 -or -not $global:wildcardSqlCalls[0].Query.Contains('MATERIAL_CHECK_REBUILD')){throw 'DB recreation or SQL count differs.'}
    for($i=0;$i -lt $expected.Count;$i++){
        $bytes=Get-GitBlobBytes $repo (Get-GitContext $repo).Commit $expected[$i]
        if((Get-BytesSha $global:wildcardSqlCalls[$i+1].Bytes) -cne (Get-BytesSha $bytes)){throw 'Applied SQL bytes/order differ from the committed selection.'}
    }
    $state=Read-LocalMetadata (Get-LocalMetadataPath $configs)
    if($state.DbUpdate.Status -ne 'Success' -or ($state.DbUpdate.AppliedScripts -join '|') -cne ($expected -join '|')){throw 'The final applied SQL order was not recorded.'}
}
Write-Host 'PASS: definition order, per-pattern ordinal order, DDL before DML, ? matching, committed bytes, repeated execution and final order recording'

$git=Get-GitContext $repo
$onlyRoot=@(Resolve-LocalDbUpdateScripts $repo $git.Commit @{DDL=@('database/ddl/*.sql');DML=@()})
if(@($onlyRoot|Where-Object{$_.Path.Contains('/nested/') -or $_.Path.EndsWith('.ignored.sql')}).Count){throw 'A wildcard matched descendants or an ignored/uncommitted file.'}
$literal=@(Resolve-LocalDbUpdateScripts $repo $git.Commit @{DDL=@('database/ddl/日本語 [literal].sql')})
if($literal.Count -ne 1 -or $literal[0].Path -cne 'database/ddl/日本語 [literal].sql'){throw 'Literal brackets or Unicode paths changed meaning.'}
Write-Host 'PASS: filename-only matching, literal brackets, Unicode/spaces and ignored working-file exclusion'

foreach($case in @(
    @{Name='unmatched';Definition=@{DDL=@('database/ddl/no-match*.sql');DML=@()}},
    @{Name='duplicate';Definition=@{DDL=@('database/ddl/z_*.sql','database/ddl/z_01.sql');DML=@()}},
    @{Name='cross-stage-duplicate';Definition=@{DDL=@('database/ddl/z_01.sql');DML=@('database/ddl/z_*.sql')}},
    @{Name='folder-wildcard';Definition=@{DDL=@('database/*/z_01.sql');DML=@()}},
    @{Name='ignored-only';Definition=@{DDL=@('database/ddl/z_00.ignored.sql');DML=@()}},
    @{Name='empty';Definition=@{DDL=@();DML=@()}},
    @{Name='invalid-type';Definition=@{DDL=@(123);DML=@()}},
    @{Name='unsafe-sql-late';Definition=@{DDL=@('database/ddl/z_*.sql');DML=@('database/invalid/*.sql')}},
    @{Name='invalid-extension';Definition=@{DDL=@('database/ddl/*');DML=@()}}
)){
    $cfg.UpdateScripts=$case.Definition;Invoke-TestUpdate $case.Name 2
}
Write-Host 'PASS: empty matches, overlapping patterns, invalid definitions and later unsafe SQL stop before the first DB write'

# Create a symlink-mode Git entry without creating an OS symlink.
[IO.File]::WriteAllText((Join-Path $repo 'database/ddl/link.sql'),'link-target.txt',(New-Object Text.UTF8Encoding $false))
$blob=@(& git -C $repo hash-object -w -- 'database/ddl/link.sql')[0]
& git -C $repo update-index --add --cacheinfo ('120000,'+$blob+',database/ddl/link.sql')
& git -C $repo -c user.name=SelfTest -c user.email=selftest@example.invalid commit --quiet -m link-fixture
if($LASTEXITCODE){throw 'Symlink-mode fixture creation failed.'}
$cfg.UpdateScripts=@{DDL=@('database/ddl/link.sql');DML=@()};Invoke-TestUpdate 'nonregular-sql' 2
Write-Host 'PASS: non-regular Git entries cannot be applied as SQL'
Write-Host "All SQL wildcard checks passed. Fixtures: $output"
