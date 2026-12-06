function ConvertTo-LocalAssetSets($Value,[string]$Setting) {
    $sets=New-Object 'Collections.Generic.List[object]'
    if($null -eq $Value){return $sets.ToArray()}
    if($Value -is [Collections.IDictionary]){
        $ids=[string[]]@($Value.Keys);[Array]::Sort($ids,[StringComparer]::Ordinal)
        foreach($id in $ids){
            $item=$Value[$id];$set=@{Id=$id}
            if($item -is [string]){$set.SourcePath=$item}
            elseif($item -is [Collections.IDictionary]){
                foreach($key in $item.Keys){
                    if($key -cnotin @('Path','Recursive','Markers','Exclude','PathMapping','PathAliases') -or ($key -ceq 'Markers' -and $Setting -cne 'Compare_S3Sets')){throw "Unknown $Setting field for ${id}: $key"}
                    if($key -ceq 'Path'){$set.SourcePath=$item[$key]}else{$set[$key]=$item[$key]}
                }
            }else{throw "$Setting entries must be path strings or dictionaries with Path."}
            $sets.Add($set)
        }
    }else{
        # Existing Id/SourcePath arrays remain readable.
        if($Value -isnot [Array]){throw "$Setting must be a dictionary keyed by comparison ID."}
        foreach($item in $Value){
            if($item -isnot [Collections.IDictionary]){throw "Invalid $Setting entry."}
            $set=@{};foreach($key in $item.Keys){$set[$key]=$item[$key]};$sets.Add($set)
        }
    }
    $seen=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach($set in $sets){
        if(-not $set.ContainsKey('Id') -or $set.Id -isnot [string] -or $set.Id -cnotmatch '^[a-z][a-z0-9_]*$' -or -not $seen.Add($set.Id)){throw "Invalid or duplicate comparison ID in $Setting."}
        [void](Get-AssetSetRecursive $set)
        if($set.ContainsKey('SourcePath')){
            if($set.ContainsKey('GitPath') -or $set.SourcePath -isnot [string] -or -not $set.SourcePath.Trim()){throw "$Setting requires a non-empty Path."}
        }elseif(-not $set.ContainsKey('GitPath')){
            if($Setting -cne 'Compare_S3Sets' -or -not @(Get-ScopedS3Markers $set).Count){throw "$Setting requires Path."}
            foreach($key in @('PathAliases','PathMapping','Exclude')){
                if($set.ContainsKey($key)){throw "$Setting.$($set.Id) requires Path when specifying $key."}
            }
        }
        Assert-AssetReleaseSettings $set ($Setting+'.'+$set.Id) ($Setting -ceq 'Compare_FileSets')
        [void](Get-AssetPathAliases $set ($Setting+'.'+$set.Id))
        if($Setting -ceq 'Compare_S3Sets'){[void]@(Get-ScopedS3Markers $set)}
    }
    return $sets.ToArray()
}
function Resolve-DmlTableSettings($Tables,$Schemas) {
    $resolved=New-Object 'Collections.Generic.List[object]'
    if($null -eq $Tables){return $resolved.ToArray()}
    $schemas=@($Schemas)
    foreach($table in @($Tables)){
        if($table -isnot [Collections.IDictionary]){throw 'Collect_DmlTables entries must be dictionaries.'}
        foreach($key in $table.Keys){if($key -notin @('Schema','Table','ExcludeColumns')){throw "Unknown Collect_DmlTables field: $key"}}
        $schema=if($table.Contains('Schema')){$table.Schema}elseif($schemas.Count -eq 1){$schemas[0]}else{throw 'Specify Schema in each DML table when Collect_Schemas does not contain exactly one schema.'}
        $name=$table['Table']
        foreach($identifier in @($schema,$name)){
            if($identifier -isnot [string] -or [string]::IsNullOrWhiteSpace($identifier) -or $identifier.Length -gt 128 -or $identifier -match '[\x00-\x1f]'){throw 'DML Schema and Table must be non-empty SQL identifiers.'}
        }
        $excluded=@()
        if($table.Contains('ExcludeColumns')){
            if($null -eq $table.ExcludeColumns){throw 'ExcludeColumns must be column names or an empty array.'}
            $excluded=@($table.ExcludeColumns)
            $seen=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
            foreach($column in $excluded){
                if($column -isnot [string] -or [string]::IsNullOrWhiteSpace($column) -or $column.Length -gt 128 -or $column -match '[\x00-\x1f]' -or -not $seen.Add($column)){throw 'Invalid or duplicate ExcludeColumns entry.'}
            }
        }
        $resolved.Add(@{Schema=$schema;Table=$name;ExcludeColumns=$excluded})
    }
    return $resolved.ToArray()
}
function Normalize-EnvironmentConfig([Collections.IDictionary]$Config) {
    if($Config.Contains('Name')){
        $role=if($Config.Name -ceq 'LOCAL'){'Reference'}else{'Target'}
        if($Config.Contains('Role') -and $Config.Role -cne $role){throw 'Common_Role conflicts with Common_EnvironmentId. LOCAL is Reference; other environments are Target.'}
        $Config.Role=$role
    }
    foreach($pair in @(@{Key='FileSets';Public='Compare_FileSets'},@{Key='S3Sets';Public='Compare_S3Sets'})){
        $Config[$pair.Key]=@(ConvertTo-LocalAssetSets $Config[$pair.Key] $pair.Public)
    }
    foreach($key in @('FileRoots','S3Roots')){
        if(-not $Config.Contains($key)){$Config[$key]=@{}}
        if($Config[$key] -isnot [Collections.IDictionary]){throw "$((Get-ConfigKeyMap)[$key]) must be a dictionary keyed by comparison ID."}
        foreach($id in $Config[$key].Keys){
            if($id -isnot [string] -or $id -cnotmatch '^[a-z][a-z0-9_]*\z'){throw "Invalid comparison ID in $((Get-ConfigKeyMap)[$key]): $id"}
        }
    }
    if($Config.Contains('DmlTables')){$Config.DmlTables=@(Resolve-DmlTableSettings $Config.DmlTables $Config['Schemas'])}
    if(-not $Config.Contains('DatabaseCollation')){$Config.DatabaseCollation=''}
    if(-not $Config.Contains('TrustServerCertificate')){$Config.TrustServerCertificate=$false}
    if($Config.TrustServerCertificate -isnot [bool]){throw 'Common_DBTrustServerCertificate must be $true or $false.'}
    return $Config
}
