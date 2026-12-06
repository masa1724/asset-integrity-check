function Get-ArchiveFileSpecs($Config) {
    $items=if($Config.ContainsKey('ArchiveFiles')){@($Config.ArchiveFiles)}else{@()}
    $specs=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    foreach($item in $items){
        if($item -isnot [Collections.IDictionary]){throw 'Compare_ArchiveFiles entries must be dictionaries.'}
        foreach($key in $item.Keys){if($key -cnotin @('Type','Id','Path','UseReference')){throw "Unknown Compare_ArchiveFiles field: $key"}}
        $type=[string]$item.Type;$id=[string]$item.Id;$path=[string]$item.Path
        if($type -cnotin @('FILE','S3')){throw 'Archive Type must be FILE or S3.'}
        $sets=if($type -eq 'FILE'){@($Config.FileSets)}else{@($Config.S3Sets)}
        if($id -cnotmatch '^[a-z][a-z0-9_]*\z'){throw 'Invalid archive comparison ID.'}
        if(-not $path -or $path -match '[\\:*?\x00-\x1f\x7f]' -or $path.StartsWith('/') -or $path -notmatch '(?i)\.(jar|zip)$' -or @($path.Split('/')|Where-Object{$_ -in @('','.','..')}).Count){throw 'Archive Path must be a relative .jar/.zip file path using / separators, without wildcards.'}
        $reference=$true
        if($item.Contains('UseReference')){if($item.UseReference -isnot [bool]){throw 'Archive UseReference must be true or false.'};$reference=$item.UseReference}
        if($reference -and $id -cnotin @($sets|Where-Object{$_ -and ($_.Contains('SourcePath') -or $_.Contains('GitPath'))}|ForEach-Object{$_.Id})){
            throw 'Archive Id must match a configured local FILE/S3 path when UseReference is true.'
        }
        $name=$id+'/'+$path;$key=$type+'|'+$name
        if($name.Length -gt 32760){throw 'Archive path is too long for the Excel report.'}
        if($specs.ContainsKey($key)){throw 'Duplicate archive selection.'}
        $specs.Add($key,[pscustomobject]@{Type=$type;Kind=$(if($type -eq 'FILE'){'F'}else{'S'});Id=$id;Path=$path;Name=$name;UseReference=$reference})
    }
    $keys=[string[]]@($specs.Keys);[Array]::Sort($keys,[StringComparer]::Ordinal)
    return @(foreach($key in $keys){$specs[$key]})
}
function Get-InspectionPlan($Config,[string]$ConfigDirectory,[string]$ExpectedDdlCommit) {
    $plan=@{Schemas=@($Config.Schemas);DmlTables=@(Resolve-DmlTableSettings $Config.DmlTables $Config.Schemas);FileSetIds=@($Config.FileSets|ForEach-Object{$_.Id});S3SetIds=@($Config.S3Sets|Where-Object{$_ -and ($_.Contains('SourcePath') -or $_.Contains('GitPath'))}|ForEach-Object{$_.Id})}
    if(Test-DdlTableSelectionEnabled $Config){
        if(-not $ConfigDirectory){throw 'ConfigDirectory is required to read DDL targets derived from LocalDb_SqlFiles.DDL.'}
        $plan.DdlTables=@(Read-DdlTableSelection $ConfigDirectory $Config -ExpectedCommit $ExpectedDdlCommit)
    }
    $archives=@(Get-ArchiveFileSpecs $Config)
    # Keep the original plan identity unchanged when archive comparison is unused.
    # UseReference controls comparison only; it does not require target recollection.
    if($archives.Count){$plan.ArchiveFiles=@(foreach($item in $archives){@{Type=$item.Type;Id=$item.Id;Path=$item.Path}})}
    return $plan
}
