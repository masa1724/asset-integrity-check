function Get-AssetSetRecursive($Set) {
    if($Set -isnot [Collections.IDictionary]){throw 'FILE/S3 comparison sets must be dictionaries.'}
    foreach($key in $Set.Keys){if($key -cnotin @('Id','SourcePath','GitPath','Markers','Recursive','Exclude','PathMapping','PathAliases')){throw "Unknown FILE/S3 set field: $key"}}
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
function Get-AssetPathAliases($Set,[string]$Setting) {
    $aliases=New-Object 'Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    if(-not $Set.Contains('PathAliases')){return ,$aliases}
    if($Set.PathAliases -isnot [Collections.IDictionary]){throw "$Setting.PathAliases must map relative paths or patterns to relative comparison paths."}
    foreach($pattern in $Set.PathAliases.Keys){
        if($pattern -isnot [string]){throw "$Setting.PathAliases keys must be strings."}
        $slash=$pattern.LastIndexOf('/')
        if($slash -ge 0 -and $pattern.Substring(0,$slash).Contains('*')){throw "$Setting.PathAliases allows * in the file name only."}
        Assert-AssetRelativeFilePath ($pattern.Replace('*','x')) "$Setting.PathAliases pattern"
        $destination=$Set.PathAliases[$pattern]
        Assert-AssetRelativeFilePath $destination "$Setting.PathAliases destination"
        $aliases.Add($pattern,$destination)
    }
    return ,$aliases
}

function ConvertTo-AssetPathRegex([string]$Pattern) {
    return [regex]::Replace($Pattern,'[.\\+?^$(){}\[\]|]',{param($match) '\'+$match.Value}).Replace('*','[^/]*')
}

function Get-AliasedAssetPath($Aliases,[string]$Path) {
    if(-not $Path -or $Path.EndsWith('/')){return $Path}
    $destination=$null
    foreach($rule in $Aliases.GetEnumerator()){
        $pattern=$rule.Key
        $matchesPath=if($pattern.Contains('*')){
            $Path -cmatch ('\A'+(ConvertTo-AssetPathRegex $pattern)+'\z')
        }else{[string]::Equals($Path,$pattern,[StringComparison]::Ordinal)}
        if(-not $matchesPath){continue}
        if($null -ne $destination -and -not [string]::Equals($rule.Value,$destination,[StringComparison]::Ordinal)){
            throw "PathAliases assigns multiple comparison paths to '$Path': '$destination', '$($rule.Value)'."
        }
        $destination=$rule.Value
    }
    if($null -eq $destination){return $Path}
    return $destination
}

function Get-RootCollectionSetting($Value,[string]$Kind) {
    if($Value -is [string]){$Value=@{Path=$Value}}
    if($Value -isnot [Collections.IDictionary] -or -not $Value.Contains('Path') -or $Value.Path -isnot [string]){throw 'Collect_FileRoots/Collect_S3Roots values must be a path string or @{ Path=...; Recursive=... }.'}
    $exactKey=if($Kind -ceq 'FILE'){'ExcludeFiles'}else{'ExcludeObjects'}
    $treeKey=if($Kind -ceq 'FILE'){'ExcludeFolders'}else{'ExcludePrefixes'}
    foreach($key in $Value.Keys){if($key -cnotin @('Path','Recursive','PathAliases',$exactKey,$treeKey)){throw "Unknown $Kind collection root field: $key"}}
    $recursive=$true
    if($Value.Contains('Recursive')){if($Value.Recursive -isnot [bool]){throw 'Root Recursive must be $true or $false.'};$recursive=$Value.Recursive}
    $rules=@{}
    $excluded=@{}
    foreach($key in @($exactKey,$treeKey)){
        $seen=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        if($Value.Contains($key)){
            if($Value[$key] -isnot [array]){throw "$key must be an array of relative paths."}
            foreach($path in $Value[$key]){
                if($path -isnot [string]){throw "$key must contain relative paths."}
                $relative=$path
                if(($key -ceq $treeKey -or $Kind -ceq 'S3') -and $relative.EndsWith('/')){$relative=$relative.Substring(0,$relative.Length-1)}
                if($relative -or $Kind -cne 'S3' -or $key -cne $exactKey -or $path -cne ''){Assert-AssetRelativeFilePath $relative $key}
                $normalized=if($key -ceq $treeKey){$relative+'/'}else{$path}
                if(-not $seen.Add($normalized)){throw "Duplicate $key path: $path"}
            }
        }
        $paths=[string[]]@($seen);[Array]::Sort($paths,[StringComparer]::Ordinal)
        $excluded[$key]=$paths
        if($paths.Count){$rules[$key]=$paths}
    }
    $aliases=Get-AssetPathAliases $Value $Kind
    if($aliases.Count){
        $patterns=[string[]]@($aliases.Keys);[Array]::Sort($patterns,[StringComparer]::Ordinal)
        $rules.PathAliases=@(foreach($pattern in $patterns){@{Pattern=$pattern;Destination=$aliases[$pattern]}})
    }
    return @{
        Path=$Value.Path;Recursive=$recursive;Aliases=$aliases
        ExcludedPaths=$excluded[$exactKey];ExcludedTrees=$excluded[$treeKey]
        RulesHash=$(if($rules.Count){Get-CollectionPlanId $rules}else{''})
    }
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
