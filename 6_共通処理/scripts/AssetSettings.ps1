function Get-AssetSetRecursive($Set) {
    if($Set -isnot [Collections.IDictionary]){throw 'FILE/S3 comparison sets must be dictionaries.'}
    foreach($key in $Set.Keys){if($key -cnotin @('Id','SourcePath','GitPath','Markers','Recursive','Exclude','PathMapping')){throw "Unknown FILE/S3 set field: $key"}}
    if(-not $Set.Contains('Recursive')){return $true}
    if($Set.Recursive -isnot [bool]){throw 'Recursive must be $true or $false in the FILE/S3 comparison set.'}
    return $Set.Recursive
}

function Assert-AssetRelativeFilePath($Path,[string]$Setting) {
    if($Path -isnot [string] -or [string]::IsNullOrWhiteSpace($Path) -or $Path.Length -gt 32700 -or $Path -match '[\\:*?\x00-\x1f\x7f]' -or @($Path.Split('/')|Where-Object{ -not $_ -or $_ -in @('.','..') }).Count){
        throw "$Setting must use a relative file path with / separators, without wildcards or . and .. segments."
    }
}

function Assert-AssetReleaseSettings($Set,[string]$Setting,[bool]$AllowDirectoryExclusions) {
    if($Set.Contains('Exclude')){
        if($Set.Exclude -isnot [array]){throw "$Setting.Exclude must be an array of relative paths."}
        $seen=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        foreach($path in $Set.Exclude){
            $relative=$path
            if($AllowDirectoryExclusions -and $path -is [string] -and $path.EndsWith('/')){
                $relative=$path.Substring(0,$path.Length-1)
            }
            Assert-AssetRelativeFilePath $relative "$Setting.Exclude"
            if(-not $seen.Add($path)){throw "Duplicate $Setting.Exclude path: $path"}
        }
    }
    if(-not $Set.Contains('PathMapping')){return}
    if($Set.PathMapping -isnot [Collections.IDictionary]){throw "$Setting.PathMapping must be a dictionary keyed by environment ID."}
    foreach($environment in $Set.PathMapping.Keys){
        $paths=$Set.PathMapping[$environment]
        if($environment -isnot [string] -or $environment -cnotmatch '\A[A-Za-z][A-Za-z0-9_-]*\z' -or $environment -ieq 'LOCAL' -or $paths -isnot [Collections.IDictionary]){throw "$Setting.PathMapping requires a target environment ID and a dictionary of source and destination paths."}
        $destinations=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        foreach($source in $paths.Keys){
            $destination=$paths[$source]
            Assert-AssetRelativeFilePath $source "$Setting.PathMapping.$environment source"
            Assert-AssetRelativeFilePath $destination "$Setting.PathMapping.$environment destination"
            if(-not $destinations.Add($destination)){throw "Duplicate $Setting.PathMapping destination for ${environment}: $destination"}
        }
    }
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
