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
                    if($key -cnotin @('Path','Recursive','Markers','Include','Exclude','PathMapping','PathAliases') -or ($key -ceq 'Markers' -and $Setting -cne 'Compare_S3Sets')){throw "$Setting の比較ID ${id} に不明な項目があります: $key"}
                    if($key -ceq 'Path'){$set.SourcePath=$item[$key]}else{$set[$key]=$item[$key]}
                }
            }else{throw "$Setting の各項目にはパス文字列か Path を含むハッシュテーブルを指定してください。"}
            $sets.Add($set)
        }
    }else{
        # Existing Id/SourcePath arrays remain readable.
        if($Value -isnot [Array]){throw "$Setting は比較IDをキーとするハッシュテーブルで指定してください。"}
        foreach($item in $Value){
            if($item -isnot [Collections.IDictionary]){throw "$Setting の項目が無効です。"}
            $set=@{};foreach($key in $item.Keys){$set[$key]=$item[$key]};$sets.Add($set)
        }
    }
    $seen=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach($set in $sets){
        if(-not $set.ContainsKey('Id') -or $set.Id -isnot [string] -or $set.Id -cnotmatch '^[a-z][a-z0-9_]*$' -or -not $seen.Add($set.Id)){throw "$Setting の比較IDが無効か重複しています。"}
        [void](Get-AssetSetRecursive $set)
        if($set.ContainsKey('SourcePath')){
            if($set.ContainsKey('GitPath') -or $set.SourcePath -isnot [string] -or -not $set.SourcePath.Trim()){throw "$Setting の Path は空にできません。"}
        }elseif(-not $set.ContainsKey('GitPath')){
            if($Setting -cne 'Compare_S3Sets' -or -not @(Get-ScopedS3Markers $set).Count){throw "$Setting に Path を指定してください。"}
            foreach($key in @('PathAliases','PathMapping','Include','Exclude')){
                if($set.ContainsKey($key)){throw "$Setting.$($set.Id) で $key を指定する場合は Path が必要です。"}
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
        if($table -isnot [Collections.IDictionary]){throw 'Collect_DmlTables の各項目はハッシュテーブルで指定してください。'}
        foreach($key in $table.Keys){if($key -notin @('Schema','Table','IncludeColumns','ExcludeColumns')){throw "Collect_DmlTables に不明な項目があります: $key"}}
        $schema=if($table.Contains('Schema')){$table.Schema}elseif($schemas.Count -eq 1){$schemas[0]}else{throw 'Collect_Schemas のスキーマが1つに決まらない場合は、各DMLテーブルの Schema を指定してください。'}
        $name=$table['Table']
        foreach($identifier in @($schema,$name)){
            if($identifier -isnot [string] -or [string]::IsNullOrWhiteSpace($identifier) -or $identifier.Length -gt 128 -or $identifier -match '[\x00-\x1f]'){throw 'DMLの Schema と Table に、空でないSQL識別子を指定してください。'}
        }
        $normalized=@{Schema=$schema;Table=$name;ExcludeColumns=@()}
        foreach($option in @('IncludeColumns','ExcludeColumns')){
            if(-not $table.Contains($option)){continue}
            if($null -eq $table[$option] -or ($option -ceq 'IncludeColumns' -and $table[$option] -isnot [array])){
                throw "$option には列名の配列を指定してください。"
            }
            $columns=@($table[$option])
            $seen=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
            foreach($column in $columns){
                if($column -isnot [string] -or [string]::IsNullOrWhiteSpace($column) -or $column.Length -gt 128 -or $column -match '[\x00-\x1f]' -or -not $seen.Add($column)){throw "$option の項目が無効か重複しています。"}
            }
            if($columns.Count){$normalized[$option]=$columns}
        }
        $resolved.Add($normalized)
    }
    return $resolved.ToArray()
}
function Resolve-TextExtensions($Value,[string]$Setting='Collect_TextExtensions') {
    if($Value -isnot [array]){throw "$Setting は拡張子の配列で指定してください。"}
    $extensions=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach($item in $Value){
        if($item -isnot [string] -or $item -cnotmatch '\A\.?[a-zA-Z0-9][a-zA-Z0-9_-]*\z'){
            throw "$Setting に無効な拡張子があります。拡張子は properties または .properties の形式で指定してください。"
        }
        $extension=$item.TrimStart('.').ToLowerInvariant()
        if($extension -cin @('class','jar','zip')){throw "$Setting に $extension は指定できません。JAR・ZIPの内部を確認するには Compare_ArchiveFiles を使ってください。"}
        [void]$extensions.Add($extension)
    }
    $sorted=[string[]]@($extensions);[Array]::Sort($sorted,[StringComparer]::Ordinal)
    return $sorted
}
function Normalize-EnvironmentConfig([Collections.IDictionary]$Config) {
    if($Config.Contains('Name')){
        $role=if($Config.Name -ceq 'LOCAL'){'Reference'}else{'Target'}
        if($Config.Contains('Role') -and $Config.Role -cne $role){throw 'Common_Role が Common_EnvironmentId と矛盾しています。LOCAL は Reference、ほかは Target を指定してください。'}
        $Config.Role=$role
    }
    if($Config.Contains('Glue')){
        if($Config['Platform'] -ne 'Linux' -or $Config['Role'] -ne 'Target'){
            throw 'Collect_Glue は Linux の収集環境に指定してください。'
        }
        $glue=$Config.Glue
        if($glue -isnot [Collections.IDictionary] -or $glue['JobNamesCommand'] -isnot [string] -or
           [string]::IsNullOrWhiteSpace($glue['JobNamesCommand']) -or $glue['JobNamesCommand'].Contains([char]0)){
            throw 'Collect_Glue.JobNamesCommand にジョブ名一覧を取得するコマンドを指定してください。'
        }
        foreach($key in $glue.Keys){
            if($key -ne 'JobNamesCommand'){throw "Collect_Glue に不明な項目があります: $key"}
        }
    }
    foreach($pair in @(@{Key='FileSets';Public='Compare_FileSets'},@{Key='S3Sets';Public='Compare_S3Sets'})){
        $Config[$pair.Key]=@(ConvertTo-LocalAssetSets $Config[$pair.Key] $pair.Public)
    }
    foreach($key in @('FileRoots','S3Roots')){
        if(-not $Config.Contains($key)){$Config[$key]=@{}}
        if($Config[$key] -isnot [Collections.IDictionary]){throw "$((Get-ConfigKeyMap)[$key]) は比較IDをキーとするハッシュテーブルで指定してください。"}
        foreach($id in $Config[$key].Keys){
            if($id -isnot [string] -or $id -cnotmatch '^[a-z][a-z0-9_]*\z'){throw "$((Get-ConfigKeyMap)[$key]) の比較IDが無効です: $id"}
        }
    }
    if($Config.Contains('DmlTables')){$Config.DmlTables=@(Resolve-DmlTableSettings $Config.DmlTables $Config['Schemas'])}
    if($Config.Contains('TextExtensions')){
        if($Config['Name'] -cne 'LOCAL'){throw 'Collect_TextExtensions は LOCAL.psd1 に指定してください。'}
        $Config.TextExtensions=@(Resolve-TextExtensions $Config.TextExtensions)
    }
    if(-not $Config.Contains('DatabaseCollation')){$Config.DatabaseCollation=''}
    if(-not $Config.Contains('TrustServerCertificate')){$Config.TrustServerCertificate=$false}
    if($Config.TrustServerCertificate -isnot [bool]){throw 'Common_DBTrustServerCertificate は $true または $false を指定してください。'}
    return $Config
}
