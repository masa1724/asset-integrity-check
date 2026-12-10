function New-DataSql($Tables,[switch]$ShowProgress) {
    $tableCount = @($Tables).Count
    if (-not $tableCount) { throw 'Collect_DmlTables に1件以上を設定してください。' }
    $sql = @"
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET TRANSACTION ISOLATION LEVEL SERIALIZABLE;
BEGIN TRANSACTION;
DECLARE @snapshot TABLE (kind char(1), object_key nvarchar(1024), body nvarchar(max));
DECLARE @object int, @columns nvarchar(max), @query nvarchar(max);
DECLARE @completeKey bit;
DECLARE @excluded TABLE (name sysname COLLATE Latin1_General_100_BIN2 PRIMARY KEY);
DECLARE @included TABLE (name sysname COLLATE Latin1_General_100_BIN2 PRIMARY KEY);
"@
    $seen = @{}
    $tableNumber = 0
    foreach ($table in $Tables) {
        if (-not $table.ContainsKey('ExcludeColumns') -or $table.ContainsKey('Columns')) { throw 'ExcludeColumns を指定してください。全列を収集する場合は空の配列を指定します。' }
        $name = (Quote-Sql $table.Schema) + '.' + (Quote-Sql $table.Table)
        if ($seen.ContainsKey($name)) { throw "DMLのテーブルが重複しています: $name" }
        $seen[$name] = $true
        $literalName = Literal-Sql $name
        $key = Get-HexKey $name
        if ($ShowProgress) {
            $tableNumber++
            $sql += "`nRAISERROR(N'Collecting data table $tableNumber/$tableCount...', 0, 1) WITH NOWAIT;"
        }
        $sql += "`nDELETE FROM @excluded;`n"
        if (@($table.ExcludeColumns).Count) {
            $values = @($table.ExcludeColumns | ForEach-Object { '(' + (Literal-Sql $_) + ')' }) -join ','
            $sql += "INSERT INTO @excluded VALUES $values;`n"
        }
        $selectColumns=''
        if ($table.ContainsKey('IncludeColumns') -and @($table.IncludeColumns).Count) {
            $values = @($table.IncludeColumns | ForEach-Object { '(' + (Literal-Sql $_) + ')' }) -join ','
            $selectColumns = @"
DELETE FROM @included;
INSERT INTO @included VALUES $values;
IF EXISTS (SELECT 1 FROM @included i WHERE NOT EXISTS (
    SELECT 1 FROM sys.columns c WHERE c.object_id=@object AND c.name COLLATE Latin1_General_100_BIN2=i.name))
    THROW 51000, N'選択対象の列がありません。列名と大文字・小文字を確認してください。', 1;
INSERT INTO @excluded (name)
    SELECT c.name FROM sys.columns c
    WHERE c.object_id=@object
        AND NOT EXISTS (SELECT 1 FROM @included i WHERE i.name=c.name COLLATE Latin1_General_100_BIN2)
        AND NOT EXISTS (SELECT 1 FROM @excluded e WHERE e.name=c.name COLLATE Latin1_General_100_BIN2);
"@
        }
        $sql += @"
SET @object = OBJECT_ID($literalName, 'U');
IF @object IS NULL THROW 51000, N'DMLの対象テーブルが存在しないか、参照する権限がありません。', 1;
IF EXISTS (SELECT 1 FROM @excluded e WHERE NOT EXISTS (
    SELECT 1 FROM sys.columns c WHERE c.object_id=@object AND c.name COLLATE Latin1_General_100_BIN2=e.name COLLATE Latin1_General_100_BIN2))
    THROW 51000, N'除外対象の列がありません。列名と大文字・小文字を確認してください。', 1;
$selectColumns
SELECT @columns = STUFF((SELECT N', t.' + QUOTENAME(c.name) + N' AS ' + QUOTENAME(N'c' + CONVERT(nvarchar(10), ROW_NUMBER() OVER (ORDER BY c.column_id)))
    FROM sys.columns c WHERE c.object_id=@object AND NOT EXISTS (
        SELECT 1 FROM @excluded e WHERE e.name COLLATE Latin1_General_100_BIN2=c.name COLLATE Latin1_General_100_BIN2)
    ORDER BY c.column_id FOR XML PATH(''), TYPE).value('.', 'nvarchar(max)'), 1, 2, N'');
IF ISNULL(@columns, N'')=N'' THROW 51000, N'列の選択・除外設定の適用後にDMLの対象列がありません。', 1;
SET @completeKey=0;
IF EXISTS (SELECT 1 FROM sys.indexes WHERE object_id=@object AND is_primary_key=1)
    AND NOT EXISTS (SELECT 1 FROM sys.indexes i JOIN sys.index_columns ix ON ix.object_id=i.object_id AND ix.index_id=i.index_id
        JOIN sys.columns c ON c.object_id=ix.object_id AND c.column_id=ix.column_id
        JOIN @excluded e ON e.name COLLATE Latin1_General_100_BIN2=c.name COLLATE Latin1_General_100_BIN2
        WHERE i.object_id=@object AND i.is_primary_key=1 AND ix.key_ordinal>0)
    SET @completeKey=1;
INSERT INTO @snapshot SELECT 'L', $literalName, (SELECT @completeKey AS hasCompleteKey,
    JSON_QUERY((SELECT N'c'+CONVERT(nvarchar(10),ROW_NUMBER() OVER (ORDER BY c.column_id)) AS alias, c.name,
        ISNULL((SELECT ix.key_ordinal FROM sys.indexes i JOIN sys.index_columns ix ON ix.object_id=i.object_id AND ix.index_id=i.index_id
            WHERE i.object_id=c.object_id AND i.is_primary_key=1 AND ix.column_id=c.column_id AND ix.key_ordinal>0),0) AS keyOrdinal
        FROM sys.columns c WHERE c.object_id=@object AND NOT EXISTS (
            SELECT 1 FROM @excluded e WHERE e.name COLLATE Latin1_General_100_BIN2=c.name COLLATE Latin1_General_100_BIN2)
        ORDER BY c.column_id FOR JSON PATH)) AS columns
    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER);
INSERT INTO @snapshot SELECT 'T', $literalName, CONVERT(nvarchar(max),COUNT_BIG(*)) FROM $name;
-- Serialize original values directly: keep JSON null, string "null", and all spaces distinct.
SET @query = N'SELECT ''M'', ' + (N'N''' + REPLACE($literalName,N'''',N'''''') + N'''') + N', (SELECT '
    + @columns + N' FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES) FROM ' + $literalName + N' t;';
INSERT INTO @snapshot EXEC sys.sp_executesql @query;
"@
    }
    $sql += "`nCOMMIT;`n"
    if ($ShowProgress) {
        $sql += "RAISERROR(N'Data tables read; writing SQL result...', 0, 1) WITH NOWAIT;`n"
    }
    return $sql
}
