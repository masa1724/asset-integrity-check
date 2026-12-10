param([string]$Server)
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
. (Join-Path $root '6_共通処理/scripts/Common.ps1')
. (Join-Path $root '6_共通処理/scripts/DB/DbSnapshot.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/1_共通処理/SnapshotReader.ps1')
. (Join-Path $root '5_比較レポート作成/scripts/1_共通処理/DifferenceDetails.ps1')
. (Join-Path $PSScriptRoot 'fixtures.ps1')
$output=Join-Path $root ('7_開発・検証/outputs/db-export-'+[Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($output)
$values=@('null','"null"','""','"  padded  "','"   "','"padded"','" \tline\r\n "','" 日本語\"\\ "')

function New-ValueRecords([string]$Name,[string[]]$Values) {
    New-DbRecord L $Name '{"hasCompleteKey":true,"columns":[{"alias":"c1","name":"Id","keyOrdinal":1},{"alias":"c2","name":"Value","keyOrdinal":0}]}'
    New-DbRecord T $Name ([string]$Values.Count)
    for($i=0;$i -lt $Values.Count;$i++){New-DbRecord M $Name ('{"c1":'+($i+1)+',"c2":'+$Values[$i]+'}')}
}
function Assert-ExportValues([string]$Name,$Snapshot,[string[]]$Values) {
    $records=@($Snapshot.Records|Where-Object{$_.Kind -ceq 'M' -and $_.Name -ceq $Name})
    if($records.Count -ne $Values.Count){throw 'DML row count changed.'}
    $details=New-DifferenceReport @() @() $output
    $source=New-DifferenceSource TEST TEST $Snapshot (Get-SnapshotAssets $Snapshot) @('data')
    $content=Get-DifferenceContent $details $source ('M|'+(Get-HexKey $Name)) $Name $Name
    $display=$content.Text|ConvertFrom-Json
    for($i=0;$i -lt $Values.Count;$i++){
        $expected=ConvertFrom-Json -InputObject $Values[$i]
        $record=@($records|Where-Object{([Text.Encoding]::Unicode.GetString($_.Body)|ConvertFrom-Json).c1 -eq ($i+1)})[0]
        $raw=[Text.Encoding]::Unicode.GetString($record.Body)
        $actual=($raw|ConvertFrom-Json).c2
        $shown=@($display.rows|Where-Object{$_.Id -eq ($i+1)})[0].Value
        if($null -eq $expected){
            if($null -ne $actual -or $null -ne $shown -or $raw -notmatch '"c2":null(?:,|})'){throw 'SQL NULL was quoted, omitted or changed.'}
        }elseif($actual -isnot [string] -or $shown -isnot [string] -or
                 -not [string]::Equals($actual,$expected,[StringComparison]::Ordinal) -or
                 -not [string]::Equals($shown,$expected,[StringComparison]::Ordinal)){
            throw ('DML string or whitespace changed at row '+($i+1))
        }
    }
}

$name='[dbo].[ExportValues]'
$records=@(New-ValueRecords $name $values)
$archive=Join-Path $output 'values.zip'
$header=New-SnapshotHeader @{Environment='TEST';PlanId=('A'*64);Scopes=@('ddl','data');CollectedUTC=[DateTime]::UtcNow.ToString('o')}
Write-SnapshotZip $archive ($header+$records)
$document=Read-SnapshotDocument (Read-ArchiveSnapshot $archive)
Assert-ExportValues $name (Read-SnapshotRecords $document.RecordLines) $values
$hashes=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
foreach($value in $values){
    $snapshot=Read-SnapshotRecords @(New-ValueRecords $name @($value))
    $asset=(Get-SnapshotAssets $snapshot)['M|'+(Get-HexKey $name)]
    if(-not $hashes.Add($asset.Hash)){throw 'Distinct NULL, empty or whitespace values compared equal.'}
}
Write-Host 'PASS: NULL, string null, empty strings, surrounding spaces, whitespace-only strings and escaped text survive archive import, hashing and detail display'

$tableName='AIC_Export_'+[Guid]::NewGuid().ToString('N')
$plan=@{Schemas=@('dbo');DdlTables=@(@{Schema='dbo';Table=$tableName});DmlTables=@(@{Schema='dbo';Table=$tableName;ExcludeColumns=@()})}
$sql=Get-CollectionSql $plan
if($sql.data -notmatch 'FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES' -or $sql.data -match '\b(?:LTRIM|RTRIM|TRIM)\s*\('){
    throw 'The generated DML SQL omitted NULL values or trims column values.'
}
Write-Host 'PASS: generated DML SQL serializes original columns with INCLUDE_NULL_VALUES and no value trimming'
if($sql.ddl -notmatch 'dc\.is_system_named=1' -or $sql.ddl -notmatch 'END AS default_name' -or
    $sql.ddl -match '\bf\.is_not_trusted\b' -or $sql.ddl -notmatch '\bch\.is_not_trusted\b'){
    throw 'Generated defaults or foreign-key trust are exported incorrectly.'
}
if(-not $Server){Write-Host 'SKIP: real SQL Server checks; pass -Server to test isolated objects in tempdb.';return}

$normalization=[regex]::Match($sql.ddl,"(?ms)^[ \t]*CROSS APPLY \(SELECT CHARINDEX\(N'__',REVERSE\(i\.name\)\).*?\) normalized\r?$").Value
if(-not $normalization){throw 'The production key-name normalization expression was not found.'}
$cases=@(
    @{Name='PK__Orders__0123456789ABCDEF';Pk=1;Expected='PK__Orders'}
    @{Name='PK__Orders__FEDCBA9876543210';Pk=1;Expected='PK__Orders'}
    @{Name='PK__Order__Lines__abcdef12';Pk=1;Expected='PK__Order__Lines'}
    @{Name='PK__日本語__0123456789ABCDEF';Pk=1;Expected='PK__日本語'}
    @{Name='PK_Orders';Pk=1;Expected='PK_Orders'}
    @{Name='PK__Orders__0123456789ABCDEF';Pk=0;Expected='PK__Orders__0123456789ABCDEF'}
    @{Name='PK__Orders__ManualName';Pk=1;Expected='PK__Orders__ManualName'}
    @{Name='PK____ABCDEF12';Pk=1;Expected='PK____ABCDEF12'}
    @{Name='PK__Orders__';Pk=1;Expected='PK__Orders__'}
    @{Name='UQ__Orders__01234567';Uq=1;SystemNamed=1;Expected='UQ__Orders'}
    @{Name='UQ__注文明細__履歴__abcdef12';Uq=1;SystemNamed=1;Expected='UQ__注文明細__履歴'}
    @{Name='UQ__Orders__01234567';Uq=1;SystemNamed=0;Expected='UQ__Orders__01234567'}
    @{Name='UQ__Orders__01234567';Uq=0;Expected='UQ__Orders__01234567'}
    @{Name='UQ__Orders__NotHex';Uq=1;SystemNamed=1;Expected='UQ__Orders__NotHex'}
    @{Name='IX_Orders';Pk=0;Expected='IX_Orders'}
    @{Name=$null;Pk=0;Expected=$null}
)
$caseRows=@(foreach($case in $cases){
    $before=if($null -eq $case.Name){'NULL'}else{Literal-Sql $case.Name}
    $after=if($null -eq $case.Expected){'NULL'}else{Literal-Sql $case.Expected}
    '('+$before+','+([int]$case['Pk'])+','+([int]$case['Uq'])+','+([int]$case['SystemNamed'])+','+$after+')'
}) -join ','
$caseSql="SET NOCOUNT ON; DECLARE @cases TABLE(name sysname NULL,is_primary_key bit,is_unique_constraint bit,is_system_named bit,expected sysname NULL); INSERT INTO @cases VALUES $caseRows;`n"+
    "IF EXISTS (SELECT 1 FROM @cases i CROSS APPLY (SELECT i.is_system_named) kc $normalization WHERE (normalized.name IS NULL AND i.expected IS NOT NULL) OR (normalized.name IS NOT NULL AND i.expected IS NULL) OR normalized.name COLLATE Latin1_General_100_BIN2<>i.expected COLLATE Latin1_General_100_BIN2) THROW 51000, 'Key-name normalization produced an unexpected name.', 1;"
[void](Invoke-CheckSql $caseSql $Server tempdb '' '' -TrustServerCertificate $true)
Write-Host 'PASS: real SQL evaluates PK and UNIQUE name normalization, including manual names and embedded delimiters'

$qualified=(Quote-Sql 'dbo')+'.'+(Quote-Sql $tableName)
$parent=(Quote-Sql 'dbo')+'.'+(Quote-Sql ($tableName+'_Parent'))
$foreignKey=Quote-Sql ($tableName+'_FK')
$namedDefault=Quote-Sql ('DF__'+$tableName+'__AB12CD34')
$namedUnique=Quote-Sql ('UQ__'+$tableName+'__AB12CD34')
$uniqueIndex='UQ__manual_index__ABCDEF12'
$valueRows=@(for($i=0;$i -lt $values.Count;$i++){
    $value=ConvertFrom-Json -InputObject $values[$i]
    $literal=if($null -eq $value){'NULL'}else{Literal-Sql $value}
    '('+($i+1)+','+$literal+','+($i+10)+','+($i+20)+','+($i+30)+')'
}) -join ','
# Each command rolls back its own unique tempdb table, including on export failure.
$setup="SET NOCOUNT ON; SET XACT_ABORT ON; BEGIN TRANSACTION; BEGIN TRY;`n"+
    "CREATE TABLE $parent (Id int NOT NULL PRIMARY KEY);`n"+
    "CREATE TABLE $qualified (Id int NOT NULL PRIMARY KEY,Value nvarchar(max) NULL,ParentId int NULL,AutoDefault int NOT NULL DEFAULT (42),NamedDefault int NOT NULL CONSTRAINT $namedDefault DEFAULT (5),UniqueA int NOT NULL,UniqueB int NOT NULL,UniqueNamed int NOT NULL CONSTRAINT $namedUnique UNIQUE);`n"+
    "CREATE INDEX [PK__manual__ABCDEF01] ON $qualified (Id);`nCREATE UNIQUE INDEX [$uniqueIndex] ON $qualified (UniqueA,UniqueB);`n"+
    "INSERT INTO $qualified (Id,Value,UniqueA,UniqueB,UniqueNamed) VALUES $valueRows;`n"+
    "ALTER TABLE $qualified WITH NOCHECK ADD CONSTRAINT $foreignKey FOREIGN KEY (ParentId) REFERENCES $parent(Id);`n"
$finish="`nIF @@TRANCOUNT>0 ROLLBACK TRANSACTION; END TRY BEGIN CATCH IF @@TRANCOUNT>0 ROLLBACK TRANSACTION; THROW; END CATCH;"
$objectId='OBJECT_ID('+(Literal-Sql $qualified)+')'
$probe="INSERT INTO @snapshot SELECT 'I',N'test:raw-ddl',(SELECT "+
    "(SELECT i.name FROM sys.indexes i WHERE i.object_id=$objectId AND i.is_primary_key=1) AS pk_name, "+
    "(SELECT dc.name FROM sys.default_constraints dc WHERE dc.parent_object_id=$objectId AND dc.is_system_named=1) AS default_name, "+
    "JSON_QUERY((SELECT kc.name, COL_NAME(ix.object_id,ix.column_id) AS column_name FROM sys.key_constraints kc "+
    "JOIN sys.index_columns ix ON ix.object_id=kc.parent_object_id AND ix.index_id=kc.unique_index_id AND ix.key_ordinal=1 "+
    "WHERE kc.parent_object_id=$objectId AND kc.type='UQ' AND kc.is_system_named=1 ORDER BY ix.column_id FOR JSON PATH)) AS unique_constraints, "+
    "(SELECT fk.is_not_trusted FROM sys.foreign_keys fk WHERE fk.parent_object_id=$objectId) AS untrusted FOR JSON PATH,WITHOUT_ARRAY_WRAPPER);`n"
$ddlSql=$sql.ddl.Replace('-- All output is ASCII.',$probe+'-- All output is ASCII.')
$uniqueA="ALTER TABLE $qualified ADD UNIQUE (UniqueA);`n"
$uniqueB="ALTER TABLE $qualified ADD UNIQUE (UniqueB);`n"
$previousHash='';$previousPk='';$previousDefault='';$previousUnique=@{}
foreach($attempt in 1..2){
    $check=if($attempt -eq 2){"ALTER TABLE $qualified WITH CHECK CHECK CONSTRAINT $foreignKey;`n"}else{''}
    $uniqueSql=if($attempt -eq 1){$uniqueA+$uniqueB}else{$uniqueB+$uniqueA}
    $snapshot=Read-SnapshotRecords @(Invoke-CheckSql ($setup+$uniqueSql+$check+$ddlSql+$finish) $Server tempdb '' '' -TrustServerCertificate $true)
    $record=@($snapshot.Records|Where-Object{$_.Kind -ceq 'D' -and $_.Name -ceq ('table:'+$qualified)})[0]
    $definition=[Text.Encoding]::Unicode.GetString($record.Body)|ConvertFrom-Json
    $rawRecord=@($snapshot.Records|Where-Object{$_.Kind -ceq 'I' -and $_.Name -ceq 'test:raw-ddl'})[0]
    $raw=[Text.Encoding]::Unicode.GetString($rawRecord.Body)|ConvertFrom-Json
    $rawPk=$raw.pk_name
    $expectedPk=$rawPk.Substring(0,$rawPk.LastIndexOf('__',[StringComparison]::Ordinal))
    $primary=@($definition.indexes|Where-Object{$_.is_primary_key})[0]
    if($primary.name -cne $expectedPk -or -not @($definition.indexes|Where-Object{$_.name -ceq 'PK__manual__ABCDEF01'}).Count){throw 'The exported DDL did not normalize the primary key correctly.'}
    $unique=@($definition.indexes | Where-Object is_unique_constraint)
    if(@($raw.unique_constraints).Count -ne 2 -or $unique.Count -ne 3 -or
        -not @($unique | Where-Object { (Quote-Sql $_.name) -ceq $namedUnique }).Count -or
        -not @($definition.indexes | Where-Object { $_.name -ceq $uniqueIndex -and $_.is_unique -and -not $_.is_unique_constraint }).Count){
        throw 'UNIQUE normalization must retain a named constraint and a standalone unique index.'
    }
    foreach($constraint in $raw.unique_constraints){
        $expected=$constraint.name.Substring(0,$constraint.name.LastIndexOf('__',[StringComparison]::Ordinal))
        $index=$unique | Where-Object { $_.columns[0].name -ceq $constraint.column_name }
        if($index.name -cne $expected -or ($attempt -gt 1 -and $constraint.name -ceq $previousUnique[$constraint.column_name])){
            throw 'A system-generated UNIQUE ID was not regenerated or normalized correctly.'
        }
        $previousUnique[$constraint.column_name]=$constraint.name
    }
    $autoDefault=@($definition.columns | Where-Object name -ceq 'AutoDefault')[0]
    $manualDefault=@($definition.columns | Where-Object name -ceq 'NamedDefault')[0]
    $expectedDefault=$raw.default_name.Substring(0,$raw.default_name.LastIndexOf('__',[StringComparison]::Ordinal))
    if($autoDefault.default_name -cne $expectedDefault -or $autoDefault.default_definition -cnotmatch '42' -or
        (Quote-Sql $manualDefault.default_name) -cne $namedDefault){throw 'Default constraint normalization changed user-provided names or default values.'}
    if($raw.untrusted -ne ($attempt -eq 1) -or @($definition.foreign_keys).Count -ne 1 -or
        $definition.foreign_keys[0].PSObject.Properties['is_not_trusted']){throw 'Foreign-key trust leaked into the DDL or was not exercised.'}
    if($attempt -gt 1 -and ($record.Hash -cne $previousHash -or $rawPk -ceq $previousPk -or $raw.default_name -ceq $previousDefault)){
        throw 'DDL hashes changed across generated PK/UNIQUE/default IDs, UNIQUE creation order or FK trust changes.'
    }
    $previousHash=$record.Hash;$previousPk=$rawPk;$previousDefault=$raw.default_name
}
Write-Host 'PASS: real DDL hashes ignore generated PK/UNIQUE/default IDs and foreign-key trust while retaining explicit names'
$dataSnapshot=Read-SnapshotRecords @(Invoke-CheckSql ($setup+$sql.data+$finish) $Server tempdb '' '' -TrustServerCertificate $true)
Assert-ExportValues $qualified $dataSnapshot $values
Write-Host 'PASS: real DML export through sqlcmd, snapshot import and detail display preserves NULL, quotes and all string whitespace'
$plan.DmlTables=@(Resolve-DmlTableSettings @(@{
    Table=$tableName;IncludeColumns=@('Id','Value');ExcludeColumns=@('Id')
}) $plan.Schemas)
$selectedSql=(Get-CollectionSql $plan).data
$selected=Read-SnapshotRecords @(Invoke-CheckSql ($setup+$selectedSql+$finish) $Server tempdb '' '' -TrustServerCertificate $true)
$projection=$selected.Records | Where-Object Kind -CEQ 'L'
$columns=[Text.Encoding]::Unicode.GetString($projection.Body) | ConvertFrom-Json
if($columns.hasCompleteKey -or @($columns.columns).Count -ne 1 -or $columns.columns[0].name -cne 'Value'){
    throw 'DML column inclusion or exclusion precedence produced the wrong projection.'
}
Write-Host 'PASS: real DML IncludeColumns selects only the listed columns and ExcludeColumns takes precedence'
Write-Host ('All DB export checks passed. Fixtures: '+$output)
