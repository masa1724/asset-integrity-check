$dbSnapshotRoot=$PSScriptRoot
. (Join-Path $dbSnapshotRoot '../Common.ps1')
. (Join-Path $dbSnapshotRoot 'New-DataSql.ps1')

function Get-CollectionSql($Plan,[switch]$ShowDataProgress) {
    # sqlcmd sessions can start with QUOTED_IDENTIFIER OFF, which prevents the DML XML value() call.
    $sessionOptions="SET QUOTED_IDENTIFIER ON;`n"
    $ddl=[IO.File]::ReadAllText((Join-Path $dbSnapshotRoot 'ddl.sql'))
    $schemas=@($Plan.Schemas|ForEach-Object{'('+(Literal-Sql $_)+')'}) -join ','
    $selection="DECLARE @ddlAll bit=1;`nDECLARE @ddlTargets TABLE (schema_name sysname, table_name sysname);"
    if($Plan.ContainsKey('DdlTables')){
        if(-not @($Plan.DdlTables).Count){throw 'DDL table selection must not be empty.'}
        $values=@($Plan.DdlTables|ForEach-Object{'('+(Literal-Sql $_.Schema)+','+(Literal-Sql $_.Table)+')'}) -join ','
        $selection="DECLARE @ddlAll bit=0;`nDECLARE @ddlTargets TABLE (schema_name sysname, table_name sysname);`nINSERT INTO @ddlTargets SELECT schema_name,table_name FROM (VALUES $values) AS selected(schema_name,table_name);"
    }
    $emitter=[IO.File]::ReadAllText((Join-Path $dbSnapshotRoot 'Emit-Snapshot.sql'))
    return @{
        ddl=($sessionOptions+$ddl.Replace('__SCHEMAS__',$schemas).Replace('__DDL_TABLE_SELECTION__',$selection)+"`n"+$emitter)
        data=($sessionOptions+(New-DataSql $Plan.DmlTables -ShowProgress:$ShowDataProgress)+"`n"+$emitter)
    }
}
