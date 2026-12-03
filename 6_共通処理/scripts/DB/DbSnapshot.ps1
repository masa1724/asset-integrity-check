$dbSnapshotRoot=$PSScriptRoot
. (Join-Path $dbSnapshotRoot '../Common.ps1')
. (Join-Path $dbSnapshotRoot 'New-DataSql.ps1')

function Get-CollectionSql($Plan) {
    $ddl=[IO.File]::ReadAllText((Join-Path $dbSnapshotRoot 'ddl.sql'))
    $schemas=@($Plan.Schemas|ForEach-Object{'('+(Literal-Sql $_)+')'}) -join ','
    $emitter=[IO.File]::ReadAllText((Join-Path $dbSnapshotRoot 'Emit-Snapshot.sql'))
    return @{ddl=($ddl.Replace('__SCHEMAS__',$schemas)+"`n"+$emitter);data=((New-DataSql $Plan.DmlTables)+"`n"+$emitter)}
}
