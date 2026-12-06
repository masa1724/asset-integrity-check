. (Join-Path $PSScriptRoot 'Paths.ps1')
. (Join-Path $PSScriptRoot 'Git.ps1')
. (Join-Path $PSScriptRoot 'SqlFiles.ps1')

function Get-DdlSqlTokens([string]$Text) {
    $expression='\G(?:(?<space>\s+|--[^\r\n]*)|(?<comment>/\*)|(?<string>N?''(?:''''|[^''])*'')|(?<identifier>\[(?:\]\]|[^\]])*\]|"(?:""|[^"])*")|(?<word>[\p{L}_#@][\p{L}\p{N}\p{M}_$#@]*)|(?<symbol>[^''"\[]))'
    $regex=New-Object Text.RegularExpressions.Regex $expression,([Text.RegularExpressions.RegexOptions]::Singleline -bor [Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [Text.RegularExpressions.RegexOptions]::CultureInvariant)
    $offset=0
    while($offset -lt $Text.Length){
        $match=$regex.Match($Text,$offset)
        if(-not $match.Success){throw "SQLの文字列または引用符付きの名前が閉じられていません。位置: $offset"}
        $offset+=$match.Length
        if($match.Groups['space'].Success){continue}
        if($match.Groups['comment'].Success){
            $depth=1
            while($depth -gt 0){
                $open=$Text.IndexOf('/*',$offset,[StringComparison]::Ordinal);$close=$Text.IndexOf('*/',$offset,[StringComparison]::Ordinal)
                if($close -lt 0){throw 'SQLのブロックコメントが閉じられていません。'}
                if($open -ge 0 -and $open -lt $close){$depth++;$offset=$open+2}else{$depth--;$offset=$close+2}
            }
            continue
        }
        if($match.Groups['string'].Success){[pscustomobject]@{Kind='String';Value=''};continue}
        if($match.Groups['identifier'].Success){
            $value=$match.Value.Substring(1,$match.Length-2)
            $value=if($match.Value[0] -eq '['){$value.Replace(']]',']')}else{$value.Replace('""','"')}
            [pscustomobject]@{Kind='Identifier';Value=$value};continue
        }
        [pscustomobject]@{Kind=$(if($match.Groups['word'].Success){'Word'}else{'Symbol'});Value=$match.Value}
    }
}
function Get-DdlCreateTables([string]$Text,[string]$Path) {
    $tokens=@(Get-DdlSqlTokens $Text)+@([pscustomobject]@{Kind='End';Value=''},[pscustomobject]@{Kind='End';Value=''},[pscustomobject]@{Kind='End';Value=''})
    $tables=New-Object 'Collections.Generic.List[object]';$routine=$false;$quotedOff=$false
    for($i=0;$i -lt $tokens.Count-3;$i++){
        $token=$tokens[$i]
        if($token.Kind -ne 'Word'){continue}
        if($token.Value -in @('EXEC','EXECUTE')){
            $j=$i+1;$procedure=$tokens[$j].Value
            if($tokens[$j+1].Value -eq '.'){$procedure+='.'+$tokens[$j+2].Value}
            if($procedure -notmatch '^(?:sys\.)?sp_(?:add|update|drop)extendedproperty$'){throw "動的SQLやプロシージャの実行からDDL対象表を特定できません: $Path"}
        }
        if($token.Value -eq 'SET' -and $tokens[$i+1].Value -eq 'QUOTED_IDENTIFIER' -and $tokens[$i+2].Value -eq 'OFF'){$quotedOff=$true}
        if($token.Value -eq 'ALTER' -and $tokens[$i+1].Kind -eq 'Word' -and $tokens[$i+1].Value -in @('PROC','PROCEDURE','FUNCTION','TRIGGER')){$routine=$true}
        if($token.Value -eq 'CREATE' -and $tokens[$i+1].Value -eq 'OR' -and $tokens[$i+2].Value -eq 'ALTER'){$routine=$true}
        if($token.Value -ne 'CREATE'){continue}
        if($tokens[$i+1].Kind -eq 'Word' -and $tokens[$i+1].Value -in @('PROC','PROCEDURE','FUNCTION','TRIGGER')){$routine=$true}
        if($tokens[$i+1].Kind -ne 'Word' -or $tokens[$i+1].Value -ne 'TABLE'){continue}
        $j=$i+2;$parts=New-Object 'Collections.Generic.List[string]'
        while($true){
            if($tokens[$j].Kind -notin @('Word','Identifier') -or -not $tokens[$j].Value -or $tokens[$j].Value.StartsWith('@')){throw "CREATE TABLE のテーブル名の形式に対応していません: $Path"}
            $parts.Add([string]$tokens[$j].Value);$j++
            if($tokens[$j].Value -ne '.'){break};$j++
            if($parts.Count -ge 2){throw "DDL対象のSQLにはDB名を含めず、schema.table と指定してください: $Path"}
        }
        if($parts[$parts.Count-1].StartsWith('#')){continue}
        if($tokens[$j].Value -ne '('){throw "CREATE TABLE の構文に対応していません: $Path"}
        $schema=if($parts.Count -eq 1){'dbo'}else{$parts[0]};$name=$parts[$parts.Count-1]
        if($schema.Length -gt 128 -or $name.Length -gt 128 -or ($schema+$name) -match '[\x00-\x1f]'){throw "CREATE TABLE の名前が無効です: $Path"}
        $tables.Add(@{Schema=$schema;Table=$name})
    }
    if($tables.Count -and ($routine -or $quotedOff)){throw "DDL対象のSQLには QUOTED_IDENTIFIER が ON の状態で直接実行する CREATE TABLE を記述してください: $Path"}
    return $tables.ToArray()
}
function Test-DdlTableSelectionEnabled($Config) {
    if(-not $Config.ContainsKey('UpdateScripts') -or $null -eq $Config.UpdateScripts){return $false}
    if($Config.UpdateScripts -isnot [Collections.IDictionary]){throw 'LocalDb_SqlFiles に DDL・DML の配列を指定してください。'}
    return ($Config.UpdateScripts.Contains('DDL') -and @($Config.UpdateScripts.DDL).Count -gt 0)
}
function Get-DdlTableSelectionPath([string]$ConfigDirectory) { return Join-Path $ConfigDirectory 'ddl-targets.json' }
function Get-DdlTableSelectionSignature($Config) {
    # Keep this tag stable so existing ddl-targets.json signatures stay valid.
    Get-CollectionPlanId @{Source='LocalDb_UpdateScripts.DDL';GitRoot=$Config.GitRoot;Scripts=@($Config.UpdateScripts.DDL);Schemas=@($Config.Schemas)}
}
function Read-DdlTableSelection([string]$ConfigDirectory,$Config,[string]$ExpectedCommit) {
    $path=Get-DdlTableSelectionPath $ConfigDirectory
    if(-not (Test-Path -LiteralPath $path -PathType Leaf)){throw 'DDL比較対象テーブル一覧が見つかりません。比較実行PCでGit資材の取得を実行し、ddl-targets.json を LOCAL.psd1 と同じ設定フォルダに配置してください。'}
    $data=Read-LocalMetadata $path
    if($data.Version -ne 2 -or $data.Signature -cne (Get-DdlTableSelectionSignature $Config)){throw 'DDL対象の設定が変更されています。比較実行PCでGit資材の取得を実行して ddl-targets.json を更新し、設定とともに配布してください。'}
    $tables=@();$seen=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach($item in $data.Tables){
        $schema=[string]$item.Schema;$name=[string]$item.Table
        if(-not $schema -or -not $name -or $schema.Length -gt 128 -or $name.Length -gt 128 -or ($schema+$name) -match '[\x00-\x1f]' -or $schema -cnotin @($Config.Schemas)){throw 'DDL比較対象テーブル一覧が無効です。'}
        if(-not $seen.Add((Quote-Sql $schema)+'.'+(Quote-Sql $name))){throw 'DDL比較対象テーブル一覧に重複があります。'}
        $tables+=@{Schema=$schema;Table=$name}
    }
    if(-not $tables.Count -or $data.Commit -cnotmatch '^[0-9a-fA-F]{40}(?:[0-9a-fA-F]{24})?$'){throw 'DDL比較対象テーブルの抽出元が無効です。'}
    $payload=@{Signature=[string]$data.Signature;Commit=[string]$data.Commit;Files=[string[]]@($data.Files);Tables=$tables}
    if($data.ContentSHA256 -cne (Get-CollectionPlanId $payload)){throw 'DDL比較対象テーブル一覧のチェックサムが一致しません。'}
    if($ExpectedCommit -and $data.Commit -cne $ExpectedCommit){
        throw 'DDL比較対象のコミットがLOCAL DB最新化の記録と一致しません。Git資材の取得を実行し、ddl-targets.json を更新してください。'
    }
    return $tables
}
function Update-DdlTableSelection([string]$ConfigDirectory,$Config) {
    if(-not (Test-DdlTableSelectionEnabled $Config)){return}
    $root=Resolve-ConfigPath $ConfigDirectory $Config.GitRoot
    if(-not (Test-Path -LiteralPath $root -PathType Container)){throw 'DDLの抽出元Gitリポジトリが見つかりません。'}
    $git=Get-GitContext $root -AllowWorkingTreeChanges
    $scripts=@(Resolve-LocalDbUpdateScripts $git.Root $git.Commit @{DDL=@($Config.UpdateScripts.DDL);DML=@()})
    $tables=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::OrdinalIgnoreCase)
    foreach($script in $scripts){
        $bytes=Get-GitBlobBytes $git.Root $git.Commit $script.Path
        $reader=New-Object IO.StreamReader (New-Object IO.MemoryStream (,$bytes)),(New-Object Text.UTF8Encoding $false,$true),$true
        try{$text=$reader.ReadToEnd()}finally{$reader.Dispose()}
        foreach($table in @(Get-DdlCreateTables $text $script.Path)){
            if($table.Schema -cnotin @($Config.Schemas)){throw "DDL対象のスキーマが Collect_Schemas に含まれていません: $($table.Schema)"}
            $key=(Quote-Sql $table.Schema)+'.'+(Quote-Sql $table.Table)
            if(-not $tables.ContainsKey($key)){$tables.Add($key,$table)}
        }
    }
    if(-not $tables.Count){throw 'LocalDb_SqlFiles.DDL に直接実行する CREATE TABLE が見つかりません。'}
    if((Get-GitContext $git.Root -AllowWorkingTreeChanges).Commit -cne $git.Commit){throw 'DDL対象表の抽出中にGitのコミットが変更されました。'}
    $keys=[string[]]@($tables.Keys);[Array]::Sort($keys,[StringComparer]::Ordinal)
    $payload=@{Signature=(Get-DdlTableSelectionSignature $Config);Commit=$git.Commit;Files=[string[]]@($scripts|ForEach-Object{$_.Path});Tables=@(foreach($key in $keys){$tables[$key]})}
    $data=@{Version=2;Signature=$payload.Signature;Commit=$payload.Commit;Files=$payload.Files;Tables=$payload.Tables;ContentSHA256=(Get-CollectionPlanId $payload)}
    Write-LocalMetadata (Get-DdlTableSelectionPath $ConfigDirectory) $data
}
