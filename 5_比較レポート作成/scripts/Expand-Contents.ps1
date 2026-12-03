param([Parameter(Mandatory)][string]$Archive,[Parameter(Mandatory)][string]$OutputDirectory)
. (Join-Path $PSScriptRoot '1_共通処理/ReportCommon.ps1')
. (Join-Path $PSScriptRoot '1_共通処理/SnapshotReader.ps1')
try {
    if (Test-Path -LiteralPath $OutputDirectory) { throw 'OutputDirectory must be a new directory.' }
    $lines=Read-ArchiveSnapshot $Archive
    if ($lines[0] -cne 'V|2') { throw 'A v2 result archive is required.' }
    $snapshot=Read-SnapshotRecords @($lines | Select-Object -Skip 5)
    New-Item -ItemType Directory -Path $OutputDirectory | Out-Null
    $index=New-Object 'Collections.Generic.List[object]'
    foreach ($r in $snapshot.Records) {
        if ($r.Kind -notin @('D','F','S') -or $null -eq $r.Body) { continue }
        $id=Get-ContentHash ([Text.Encoding]::UTF8.GetBytes($r.Kind+'|'+$r.Key))
        if ($r.Kind -eq 'D') { $file='DDL-'+$id+'.json'; $bytes=[Text.Encoding]::UTF8.GetBytes([Text.Encoding]::Unicode.GetString($r.Body)) }
        else { $extension=[regex]::Match($r.Name,'(?i)\.(sh|json|py|txt|conf|env)\z').Value; $file=$r.Kind+'-'+$id+$extension; $bytes=$r.Body }
        [IO.File]::WriteAllBytes((Join-Path $OutputDirectory $file),$bytes)
        $index.Add([pscustomobject]@{Kind=$r.Kind;Name=$r.Name;File=$file})
    }
    foreach ($map in @($snapshot.Records | Where-Object { $_.Kind -eq 'L' })) {
        $metadata=[Text.Encoding]::Unicode.GetString($map.Body) | ConvertFrom-Json
        $id=Get-ContentHash ([Text.Encoding]::UTF8.GetBytes($map.Key))
        $file='DML-'+$id+'.jsonl'
        $rows=New-Object 'Collections.Generic.List[string]'
        foreach ($r in @($snapshot.Records | Where-Object { $_.Kind -eq 'M' -and $_.Key -ceq $map.Key })) {
            $json=[Text.Encoding]::Unicode.GetString($r.Body)
            $tokens=@{}
            $pattern='"(c[0-9]+)":("(?:[^"\\]|\\.)*"|-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?|true|false|null)'
            foreach ($match in [regex]::Matches($json,$pattern)) { $tokens[$match.Groups[1].Value]=$match.Groups[2].Value }
            $properties=@(foreach ($column in $metadata.columns) {
                if (-not $tokens.ContainsKey($column.alias)) { throw 'DML column map does not match row content.' }
                ([string]$column.name | ConvertTo-Json -Compress)+':'+$tokens[$column.alias]
            })
            $rows.Add('{'+($properties -join ',')+'}')
        }
        if ($rows.Count) { Write-Utf8 (Join-Path $OutputDirectory $file) $rows.ToArray() }
        else { [IO.File]::WriteAllText((Join-Path $OutputDirectory $file),'',(New-Object Text.UTF8Encoding $false)) }
        $index.Add([pscustomobject]@{Kind='M';Name=$map.Name;File=$file})
    }
    [IO.File]::WriteAllLines((Join-Path $OutputDirectory 'index.csv'),[string[]]@($index | ConvertTo-Csv -NoTypeInformation),(New-Object Text.UTF8Encoding $true))
    Write-Host "Contents exported: $OutputDirectory"
    exit 0
} catch { Write-Error $_ -ErrorAction Continue; exit 2 }
