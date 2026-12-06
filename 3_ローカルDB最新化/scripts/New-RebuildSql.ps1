function New-RebuildSql($Config) {
    $name = [string]$Config.Database
    if ([string]::IsNullOrWhiteSpace($name) -or $name.Length -gt 128 -or $name -match '[\x00-\x1f]') { throw '比較専用DBの名前が無効です。' }
    if ($name -in @('master','model','msdb','tempdb','distribution','SSISDB')) { throw 'システムDBまたはサービス用DBは再作成できません。' }
    $collation = if ($Config.ContainsKey('DatabaseCollation')) { [string]$Config.DatabaseCollation } else { '' }
    if ($collation -and $collation -notmatch '^[A-Za-z0-9_]+$') { throw 'DatabaseCollation の値が無効です。' }
    $dbLiteral = Literal-Sql $name
    $collationLiteral = Literal-Sql $collation
    return @"
-- MATERIAL_CHECK_REBUILD: LOCAL reference database only. Run in master.
SET NOCOUNT ON;
SET XACT_ABORT ON;
DECLARE @database sysname = $dbLiteral;
DECLARE @sql nvarchar(max);
IF DB_ID(@database) BETWEEN 1 AND 4
    THROW 51000, N'システムDBは再作成できません。', 1;
IF EXISTS (SELECT 1 FROM sys.databases WHERE name=@database AND (source_database_id IS NOT NULL OR is_distributor=1))
    THROW 51000, N'スナップショットや配布DBは再作成できません。', 1;
DECLARE @collation sysname = NULLIF($collationLiteral, N'');
SET @collation = COALESCE(@collation, CONVERT(sysname, DATABASEPROPERTYEX(@database, 'Collation')), CONVERT(sysname, SERVERPROPERTY('Collation')));
IF NOT EXISTS (SELECT 1 FROM sys.fn_helpcollations() WHERE name=@collation)
    THROW 51000, N'比較専用DBに指定された照合順序が見つかりません。', 1;
IF DB_ID(@database) IS NOT NULL
BEGIN
    -- Keep ALTER/DROP in one batch so another client cannot claim the single-user slot between calls.
    SET @sql = N'ALTER DATABASE ' + QUOTENAME(@database) + N' SET AUTO_UPDATE_STATISTICS_ASYNC OFF; ALTER DATABASE '
        + QUOTENAME(@database) + N' SET SINGLE_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE ' + QUOTENAME(@database) + N';';
    EXEC sys.sp_executesql @sql;
END;
SET @sql = N'CREATE DATABASE ' + QUOTENAME(@database) + N' COLLATE ' + @collation + N';';
EXEC sys.sp_executesql @sql;
"@
}
