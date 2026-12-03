-- All output is ASCII. Chunking avoids sqlcmd/PRINT truncation of large definitions or rows.
DECLARE @mc_kind char(1), @mc_key nvarchar(1024), @mc_body nvarchar(max);
DECLARE @mc_hexkey varchar(max), @mc_hash varchar(64), @mc_bytes varbinary(max);
DECLARE @mc_offset bigint, @mc_sequence bigint;
DECLARE mc_cursor CURSOR LOCAL FAST_FORWARD FOR SELECT kind, object_key, body FROM @snapshot;
OPEN mc_cursor;
FETCH NEXT FROM mc_cursor INTO @mc_kind, @mc_key, @mc_body;
WHILE @@FETCH_STATUS=0
BEGIN
    SET @mc_hexkey=CONVERT(varchar(max), CONVERT(varbinary(max), @mc_key), 2);
    SET @mc_bytes=CONVERT(varbinary(max), @mc_body);
    SET @mc_hash=CONVERT(varchar(64), HASHBYTES('SHA2_256', @mc_bytes), 2);
    SELECT CONVERT(varchar(max), @mc_kind + '|' + @mc_hexkey + '|' + @mc_hash);
    SET @mc_offset=1; SET @mc_sequence=1;
    WHILE @mc_offset<=DATALENGTH(@mc_bytes)
    BEGIN
        SELECT CONVERT(varchar(max), 'B|' + @mc_kind + '|' + @mc_hexkey + '|' + @mc_hash + '|'
            + CONVERT(varchar(20), @mc_sequence) + '|' + CONVERT(varchar(max), SUBSTRING(@mc_bytes,@mc_offset,1000),2));
        SET @mc_offset+=1000; SET @mc_sequence+=1;
    END;
    FETCH NEXT FROM mc_cursor INTO @mc_kind, @mc_key, @mc_body;
END;
CLOSE mc_cursor;
DEALLOCATE mc_cursor;
