function Get-AssetSetRecursive($Set) {
    if($Set -isnot [Collections.IDictionary]){throw 'FILE/S3 comparison sets must be dictionaries.'}
    foreach($key in $Set.Keys){if($key -cnotin @('Id','SourcePath','GitPath','Markers','Recursive')){throw "Unknown FILE/S3 set field: $key"}}
    if(-not $Set.Contains('Recursive')){return $true}
    if($Set.Recursive -isnot [bool]){throw 'Recursive must be $true or $false in the FILE/S3 comparison set.'}
    return $Set.Recursive
}
function Get-RootCollectionSetting($Value) {
    if($Value -is [string]){return @{Path=$Value;Recursive=$true}}
    if($Value -isnot [Collections.IDictionary] -or -not $Value.Contains('Path') -or $Value.Path -isnot [string]){throw 'Collect_FileRoots/Collect_S3Roots values must be a path string or @{ Path=...; Recursive=... }.'}
    foreach($key in $Value.Keys){if($key -cnotin @('Path','Recursive')){throw "Unknown collection root field: $key"}}
    $recursive=$true
    if($Value.Contains('Recursive')){if($Value.Recursive -isnot [bool]){throw 'Root Recursive must be $true or $false.'};$recursive=$Value.Recursive}
    return @{Path=$Value.Path;Recursive=$recursive}
}
function Get-ScopedS3Markers($Set) {
    $recursive=Get-AssetSetRecursive $Set
    if(-not $Set.Contains('Markers')){return @()}
    $seen=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach($marker in @($Set.Markers)){
        if($marker -isnot [string] -or ($marker -and -not $marker.EndsWith('/')) -or -not $seen.Add($marker)){throw 'Invalid or duplicate S3 marker.'}
        if(-not $recursive -and $marker -and $marker.Substring(0,$marker.Length-1).Contains('/')){throw 'A nested S3 marker is outside Recursive=false scope. Use a separate set rooted at its parent prefix.'}
        $marker
    }
}
