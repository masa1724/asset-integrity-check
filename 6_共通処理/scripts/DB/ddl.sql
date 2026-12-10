SET NOCOUNT ON;
SET XACT_ABORT ON;
DECLARE @snapshot TABLE (kind char(1), object_key nvarchar(1024), body nvarchar(max));
IF CONVERT(int, SERVERPROPERTY('ProductMajorVersion')) < 13
    THROW 51000, N'SQL Server 2016 以降が必要です。', 1;
IF ISNULL(HAS_PERMS_BY_NAME(DB_NAME(), 'DATABASE', 'VIEW DEFINITION'), 0) <> 1
    THROW 51000, N'定義を収集するにはDBの VIEW DEFINITION 権限が必要です。', 1;

DECLARE @schemas TABLE (name sysname PRIMARY KEY);
INSERT INTO @schemas VALUES __SCHEMAS__;
__DDL_TABLE_SELECTION__
DECLARE @ddlObjects TABLE (object_id int PRIMARY KEY);
INSERT INTO @ddlObjects
SELECT t.object_id FROM sys.tables t JOIN sys.schemas s ON s.schema_id=t.schema_id
JOIN @schemas x ON x.name=s.name
WHERE @ddlAll=1 OR EXISTS (SELECT 1 FROM @ddlTargets d
    WHERE d.schema_name COLLATE Latin1_General_100_BIN2=s.name COLLATE Latin1_General_100_BIN2
      AND d.table_name COLLATE Latin1_General_100_BIN2=t.name COLLATE Latin1_General_100_BIN2);
-- Informational metadata is stored separately and never participates in DDL hashes.
INSERT INTO @snapshot(kind,object_key,body)
SELECT 'I', N'table-dates:'+QUOTENAME(s.name)+N'.'+QUOTENAME(t.name),
    (SELECT N'DbTable' AS Type, QUOTENAME(s.name)+N'.'+QUOTENAME(t.name) AS [Table],
      CONVERT(nvarchar(33),t.create_date,126) AS CreatedDate,
      CONVERT(nvarchar(33),t.modify_date,126) AS ModifiedDate,
      N'SQL Server local time' AS TimeBasis FOR JSON PATH,WITHOUT_ARRAY_WRAPPER)
FROM sys.tables t JOIN sys.schemas s ON s.schema_id=t.schema_id JOIN @ddlObjects x ON x.object_id=t.object_id;
IF EXISTS (SELECT 1 FROM @schemas x WHERE SCHEMA_ID(x.name) IS NULL)
    THROW 51000, N'設定したスキーマが見つかりません。', 1;
-- Refuse features which this version cannot fully describe.
IF EXISTS (SELECT 1 FROM sys.tables t JOIN sys.schemas s ON s.schema_id=t.schema_id
    JOIN @ddlObjects x ON x.object_id=t.object_id
    WHERE t.is_memory_optimized=1 OR t.temporal_type<>0 OR t.is_filetable=1)
    THROW 51000, N'メモリ最適化、テンポラル、FileTableのテーブルには対応していません。', 1;
IF EXISTS (SELECT 1 FROM sys.indexes i JOIN sys.tables t ON t.object_id=i.object_id
    JOIN sys.schemas s ON s.schema_id=t.schema_id JOIN @ddlObjects x ON x.object_id=t.object_id
    WHERE i.type NOT IN (0,1,2) OR i.is_hypothetical=1)
    THROW 51000, N'通常の行ストアインデックスを使用するテーブルが対象です。', 1;
IF EXISTS (SELECT 1 FROM sys.partitions p JOIN sys.tables t ON t.object_id=p.object_id
    JOIN sys.schemas s ON s.schema_id=t.schema_id JOIN @ddlObjects x ON x.object_id=t.object_id
    WHERE p.partition_number>1)
    THROW 51000, N'パーティション分割されたオブジェクトには対応していません。', 1;
IF EXISTS (SELECT 1 FROM sys.indexes i JOIN sys.tables t ON t.object_id=i.object_id
    JOIN sys.schemas s ON s.schema_id=t.schema_id JOIN @ddlObjects x ON x.object_id=t.object_id
    JOIN sys.data_spaces ds ON ds.data_space_id=i.data_space_id WHERE ds.type='PS')
    THROW 51000, N'パーティション構成を使用するオブジェクトには対応していません。', 1;
IF EXISTS (SELECT 1 FROM sys.columns c JOIN sys.tables t ON t.object_id=c.object_id
    JOIN sys.schemas s ON s.schema_id=t.schema_id JOIN @ddlObjects x ON x.object_id=t.object_id
    WHERE c.encryption_type IS NOT NULL OR c.generated_always_type<>0 OR c.is_hidden=1
        OR c.xml_collection_id<>0 OR c.rule_object_id<>0
        OR (c.default_object_id<>0 AND NOT EXISTS (SELECT 1 FROM sys.default_constraints d WHERE d.object_id=c.default_object_id)))
    THROW 51000, N'暗号化、自動生成、非表示、型付きXML、旧式のルールまたは既定値を使う列には対応していません。', 1;

INSERT INTO @snapshot
SELECT 'D', N'schema:' + QUOTENAME(s.name), (SELECT s.name AS name FOR JSON PATH, WITHOUT_ARRAY_WRAPPER)
FROM sys.schemas s JOIN @schemas x ON x.name=s.name;

-- Foreign keys belong to the table definition, so their changes affect its DDL hash.
INSERT INTO @snapshot
SELECT 'D', N'table:' + QUOTENAME(s.name)+N'.'+QUOTENAME(t.name), j.definition
FROM sys.tables t JOIN sys.schemas s ON s.schema_id=t.schema_id
JOIN @ddlObjects x ON x.object_id=t.object_id
CROSS APPLY (SELECT (
    SELECT t.uses_ansi_nulls, t.large_value_types_out_of_row, t.lock_escalation_desc,
        JSON_QUERY((SELECT c.name, c.column_id, ts.name AS type_schema, ty.name AS type_name,
            c.max_length, c.precision, c.scale, c.collation_name, c.is_nullable, c.is_ansi_padded,
            c.is_rowguidcol, c.is_identity, c.is_computed, c.is_sparse, c.is_column_set,
            c.is_filestream, c.xml_collection_id,
            CONVERT(nvarchar(100), ic.seed_value) AS identity_seed,
            CONVERT(nvarchar(100), ic.increment_value) AS identity_increment,
            ic.is_not_for_replication AS identity_not_for_replication,
            cc.definition AS computed_definition, cc.is_persisted,
            CASE WHEN dc.is_system_named=1 AND LEFT(dc.name,4) COLLATE Latin1_General_100_BIN2=N'DF__'
                    AND default_suffix.position>1 AND LEN(dc.name)>default_suffix.position+5
                    AND RIGHT(dc.name,CASE WHEN default_suffix.position>1 THEN default_suffix.position-1 ELSE 0 END)
                        COLLATE Latin1_General_100_BIN2 NOT LIKE N'%[^0-9A-Fa-f]%'
                THEN LEFT(dc.name,LEN(dc.name)-default_suffix.position-1)
                ELSE dc.name END AS default_name,
            dc.definition AS default_definition
            FROM sys.columns c JOIN sys.types ty ON ty.user_type_id=c.user_type_id
            JOIN sys.schemas ts ON ts.schema_id=ty.schema_id
            LEFT JOIN sys.identity_columns ic ON ic.object_id=c.object_id AND ic.column_id=c.column_id
            LEFT JOIN sys.computed_columns cc ON cc.object_id=c.object_id AND cc.column_id=c.column_id
            LEFT JOIN sys.default_constraints dc ON dc.object_id=c.default_object_id
            CROSS APPLY (SELECT CHARINDEX(N'__',REVERSE(dc.name)) AS position) default_suffix
            WHERE c.object_id=t.object_id ORDER BY c.column_id
            FOR JSON PATH, INCLUDE_NULL_VALUES)) AS columns,
        JSON_QUERY((SELECT ch.name, ch.definition, ch.is_disabled, ch.is_not_trusted,
            ch.is_not_for_replication, ch.uses_database_collation
            FROM sys.check_constraints ch WHERE ch.parent_object_id=t.object_id
            ORDER BY ch.name COLLATE Latin1_General_100_BIN2 FOR JSON PATH, INCLUDE_NULL_VALUES)) AS checks,
        JSON_QUERY((SELECT f.name, rs.name AS referenced_schema, rt.name AS referenced_table,
            f.delete_referential_action_desc, f.update_referential_action_desc,
            f.is_disabled, f.is_not_for_replication,
            JSON_QUERY((SELECT pc.name AS parent_column, rc.name AS referenced_column
                FROM sys.foreign_key_columns fc
                JOIN sys.columns pc ON pc.object_id=fc.parent_object_id AND pc.column_id=fc.parent_column_id
                JOIN sys.columns rc ON rc.object_id=fc.referenced_object_id AND rc.column_id=fc.referenced_column_id
                WHERE fc.constraint_object_id=f.object_id ORDER BY fc.constraint_column_id
                FOR JSON PATH, INCLUDE_NULL_VALUES)) AS columns
            FROM sys.foreign_keys f JOIN sys.tables rt ON rt.object_id=f.referenced_object_id
            JOIN sys.schemas rs ON rs.schema_id=rt.schema_id WHERE f.parent_object_id=t.object_id
            ORDER BY f.name COLLATE Latin1_General_100_BIN2 FOR JSON PATH, INCLUDE_NULL_VALUES)) AS foreign_keys,
        JSON_QUERY((SELECT normalized.name, i.type_desc, i.is_unique, i.is_primary_key, i.is_unique_constraint,
            i.fill_factor, i.is_padded, i.ignore_dup_key, i.allow_row_locks, i.allow_page_locks,
            i.has_filter, i.filter_definition, i.is_disabled, p.data_compression_desc,
            JSON_QUERY(index_columns.definition) AS columns
            FROM sys.indexes i JOIN sys.partitions p ON p.object_id=i.object_id AND p.index_id=i.index_id
            LEFT JOIN sys.key_constraints kc ON kc.parent_object_id=i.object_id AND kc.unique_index_id=i.index_id
            CROSS APPLY (SELECT (SELECT c.name, ix.key_ordinal, ix.is_descending_key, ix.is_included_column
                FROM sys.index_columns ix JOIN sys.columns c ON c.object_id=ix.object_id AND c.column_id=ix.column_id
                WHERE ix.object_id=i.object_id AND ix.index_id=i.index_id
                ORDER BY ix.index_column_id FOR JSON PATH, INCLUDE_NULL_VALUES) AS definition) index_columns
            CROSS APPLY (SELECT CHARINDEX(N'__',REVERSE(i.name)) AS suffix_position) generated
            CROSS APPLY (SELECT CASE
                -- Keep the constraint prefix and strip only the final generated hex ID.
                WHEN ((i.is_primary_key=1 AND LEFT(i.name,4) COLLATE Latin1_General_100_BIN2=N'PK__')
                   OR (i.is_unique_constraint=1 AND kc.is_system_named=1 AND LEFT(i.name,4) COLLATE Latin1_General_100_BIN2=N'UQ__'))
                    AND generated.suffix_position>1 AND LEN(i.name)>generated.suffix_position+5
                    AND RIGHT(i.name,CASE WHEN generated.suffix_position>1 THEN generated.suffix_position-1 ELSE 0 END)
                        COLLATE Latin1_General_100_BIN2 NOT LIKE N'%[^0-9A-Fa-f]%'
                THEN LEFT(i.name,LEN(i.name)-generated.suffix_position-1)
                ELSE i.name END AS name) normalized
            WHERE i.object_id=t.object_id
            -- Multiple generated UNIQUE constraints on one table can share the normalized name.
            ORDER BY normalized.name COLLATE Latin1_General_100_BIN2, index_columns.definition COLLATE Latin1_General_100_BIN2,
                i.type, i.is_unique, i.is_primary_key, i.is_unique_constraint, i.fill_factor, i.is_padded, i.ignore_dup_key,
                i.allow_row_locks, i.allow_page_locks, i.has_filter, i.filter_definition COLLATE Latin1_General_100_BIN2,
                i.is_disabled, p.data_compression_desc COLLATE Latin1_General_100_BIN2
            FOR JSON PATH, INCLUDE_NULL_VALUES)) AS indexes
    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES
) AS definition) j;

-- Each sequence is a separate DDL asset; runtime current values are excluded.
INSERT INTO @snapshot
SELECT 'D', N'sequence:' + QUOTENAME(s.name)+N'.'+QUOTENAME(q.name), j.definition
FROM sys.sequences q JOIN sys.schemas s ON s.schema_id=q.schema_id
JOIN @schemas x ON x.name=s.name
JOIN sys.types ty ON ty.user_type_id=q.user_type_id
JOIN sys.schemas ts ON ts.schema_id=ty.schema_id
CROSS APPLY (SELECT (SELECT ts.name AS type_schema, ty.name AS type_name, q.precision, q.scale,
    CONVERT(nvarchar(100), q.start_value) AS start_value,
    CONVERT(nvarchar(100), q.increment) AS increment_value,
    CONVERT(nvarchar(100), q.minimum_value) AS minimum_value,
    CONVERT(nvarchar(100), q.maximum_value) AS maximum_value,
    q.is_cycling, q.is_cached, q.cache_size
    FOR JSON PATH, WITHOUT_ARRAY_WRAPPER, INCLUDE_NULL_VALUES) AS definition) j;
