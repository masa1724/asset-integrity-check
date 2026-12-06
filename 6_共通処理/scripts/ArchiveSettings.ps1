function Get-ArchiveFileSpecs($Config) {
    $items=if($Config.ContainsKey('ArchiveFiles')){@($Config.ArchiveFiles)}else{@()}
    $specs=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    foreach($item in $items){
        if($item -isnot [Collections.IDictionary]){throw 'Compare_ArchiveFiles の各項目はハッシュテーブルで指定してください。'}
        foreach($key in $item.Keys){if($key -cnotin @('Type','Id','Path','UseReference')){throw "Compare_ArchiveFiles に不明な項目があります: $key"}}
        $type=[string]$item.Type;$id=[string]$item.Id;$path=[string]$item.Path
        if($type -cnotin @('FILE','S3')){throw 'アーカイブの Type には FILE または S3 を指定してください。'}
        $sets=if($type -eq 'FILE'){@($Config.FileSets)}else{@($Config.S3Sets)}
        if($id -cnotmatch '^[a-z][a-z0-9_]*\z'){throw 'アーカイブの比較IDが無効です。'}
        if(-not $path -or $path -match '[\\:*?\x00-\x1f\x7f]' -or $path.StartsWith('/') -or $path -notmatch '(?i)\.(jar|zip)$' -or @($path.Split('/')|Where-Object{$_ -in @('','.','..')}).Count){throw 'アーカイブの Path には、ワイルドカードを含まない / 区切りの .jar または .zip の相対パスを指定してください。'}
        $reference=$true
        if($item.Contains('UseReference')){if($item.UseReference -isnot [bool]){throw 'アーカイブの UseReference は真偽値で指定してください。'};$reference=$item.UseReference}
        if($reference -and $id -cnotin @($sets|Where-Object{$_ -and ($_.Contains('SourcePath') -or $_.Contains('GitPath'))}|ForEach-Object{$_.Id})){
            throw 'UseReference が有効なアーカイブの Id は、LOCALのFILEまたはS3の設定と一致させてください。'
        }
        $name=$id+'/'+$path;$key=$type+'|'+$name
        if($specs.ContainsKey($key)){throw 'アーカイブの指定が重複しています。'}
        $specs.Add($key,[pscustomobject]@{Type=$type;Kind=$(if($type -eq 'FILE'){'F'}else{'S'});Id=$id;Path=$path;Name=$name;UseReference=$reference})
    }
    $keys=[string[]]@($specs.Keys);[Array]::Sort($keys,[StringComparer]::Ordinal)
    return @(foreach($key in $keys){$specs[$key]})
}
function Get-InspectionPlan($Config,[string]$ConfigDirectory,[string]$ExpectedDdlCommit) {
    $plan=@{Schemas=@($Config.Schemas);DmlTables=@(Resolve-DmlTableSettings $Config.DmlTables $Config.Schemas);FileSetIds=@($Config.FileSets|ForEach-Object{$_.Id});S3SetIds=@($Config.S3Sets|Where-Object{$_ -and ($_.Contains('SourcePath') -or $_.Contains('GitPath'))}|ForEach-Object{$_.Id})}
    if(Test-DdlTableSelectionEnabled $Config){
        if(-not $ConfigDirectory){throw 'LocalDb_SqlFiles.DDL から作成した対象表を読むには ConfigDirectory の指定が必要です。'}
        $plan.DdlTables=@(Read-DdlTableSelection $ConfigDirectory $Config -ExpectedCommit $ExpectedDdlCommit)
    }
    $archives=@(Get-ArchiveFileSpecs $Config)
    # Keep the original plan identity unchanged when archive comparison is unused.
    # UseReference controls comparison only; it does not require target recollection.
    if($archives.Count){$plan.ArchiveFiles=@(foreach($item in $archives){@{Type=$item.Type;Id=$item.Id;Path=$item.Path}})}
    return $plan
}
