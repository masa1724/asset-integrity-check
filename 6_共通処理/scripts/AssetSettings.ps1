function Get-AssetSetRecursive($Set) {
    if($Set -isnot [Collections.IDictionary]){throw 'FILE・S3の比較起点はハッシュテーブルで指定してください。'}
    foreach($key in $Set.Keys){if($key -cnotin @('Id','SourcePath','GitPath','Markers','Recursive','Include','Exclude','PathMapping','PathAliases')){throw "FILE・S3の比較起点に不明な項目があります: $key"}}
    if(-not $Set.Contains('Recursive')){return $true}
    if($Set.Recursive -isnot [bool]){throw 'FILE・S3の比較起点の Recursive は $true または $false を指定してください。'}
    return $Set.Recursive
}

function Assert-AssetRelativeFilePath($Path,[string]$Setting) {
    if($Path -isnot [string] -or [string]::IsNullOrWhiteSpace($Path) -or $Path.Length -gt 32700 -or $Path -match '[\\:*?\x00-\x1f\x7f]' -or @($Path.Split('/')|Where-Object{ -not $_ -or $_ -in @('.','..') }).Count){
        throw "$Setting には、ワイルドカード・.・.. を含まない / 区切りのファイルの相対パスを指定してください。"
    }
}

function Assert-AssetReleaseSettings($Set,[string]$Setting,[bool]$AllowDirectoryExclusions) {
    foreach($selection in @('Include','Exclude')){
        if(-not $Set.Contains($selection)){continue}
        if($Set[$selection] -isnot [array]){throw "$Setting.$selection は相対パスの配列で指定してください。"}
        $seen=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        foreach($path in $Set[$selection]){
            $relative=$path
            if($AllowDirectoryExclusions -and $path -is [string] -and $path.EndsWith('/')){
                $relative=$path.Substring(0,$path.Length-1)
            }
            Assert-AssetRelativeFilePath $relative "$Setting.$selection"
            if(-not $seen.Add($path)){throw "$Setting.$selection のパスが重複しています: $path"}
        }
    }
    if(-not $Set.Contains('PathMapping')){return}
    if($Set.PathMapping -isnot [Collections.IDictionary]){throw "$Setting.PathMapping は環境IDをキーとするハッシュテーブルで指定してください。"}
    foreach($environment in $Set.PathMapping.Keys){
        $paths=$Set.PathMapping[$environment]
        if($environment -isnot [string] -or $environment -cnotmatch '\A[A-Za-z][A-Za-z0-9_-]*\z' -or $environment -ieq 'LOCAL' -or $paths -isnot [Collections.IDictionary]){throw "$Setting.PathMapping には対象の環境IDと、元パス・配置先パスの対応を指定してください。"}
        $destinations=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        foreach($source in $paths.Keys){
            $destination=$paths[$source]
            Assert-AssetRelativeFilePath $source "$Setting.PathMapping.$environment source"
            Assert-AssetRelativeFilePath $destination "$Setting.PathMapping.$environment destination"
            if(-not $destinations.Add($destination)){throw "$Setting.PathMapping で環境 ${environment} の配置先が重複しています: $destination"}
        }
    }
}
function Get-AssetPathAliases($Set,[string]$Setting) {
    $aliases=New-Object 'Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    if(-not $Set.Contains('PathAliases')){return ,$aliases}
    if($Set.PathAliases -isnot [Collections.IDictionary]){throw "$Setting.PathAliases には相対パスまたはパターンと、照合名の相対パスの対応を指定してください。"}
    foreach($pattern in $Set.PathAliases.Keys){
        if($pattern -isnot [string]){throw "$Setting.PathAliases のキーは文字列で指定してください。"}
        $slash=$pattern.LastIndexOf('/')
        if($slash -ge 0 -and $pattern.Substring(0,$slash).Contains('*')){throw "$Setting.PathAliases の * はファイル名の部分に指定してください。"}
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
            throw "PathAliases で '$Path' に複数の照合名が設定されています: '$destination'、'$($rule.Value)'"
        }
        $destination=$rule.Value
    }
    if($null -eq $destination){return $Path}
    return $destination
}

function Get-RootCollectionSetting($Value,[string]$Kind) {
    if($Value -is [string]){$Value=@{Path=$Value}}
    if($Value -isnot [Collections.IDictionary] -or -not $Value.Contains('Path') -or $Value.Path -isnot [string]){throw 'Collect_FileRoots・Collect_S3Roots にはパス文字列または @{ Path=...; Recursive=... } を指定してください。'}
    $exactKind=if($Kind -ceq 'FILE'){'Files'}else{'Objects'}
    $treeKind=if($Kind -ceq 'FILE'){'Folders'}else{'Prefixes'}
    $exactKeys=@("Exclude$exactKind","Include$exactKind")
    $treeKeys=@("Exclude$treeKind","Include$treeKind")
    $pathKeys=$exactKeys+$treeKeys
    foreach($key in $Value.Keys){if($key -cnotin (@('Path','Recursive','PathAliases')+$pathKeys)){throw "$Kind の収集起点に不明な項目があります: $key"}}
    $recursive=$true
    if($Value.Contains('Recursive')){if($Value.Recursive -isnot [bool]){throw '収集起点の Recursive は $true または $false を指定してください。'};$recursive=$Value.Recursive}
    $rules=@{}
    $selection=@{}
    foreach($key in $pathKeys){
        $seen=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
        if($Value.Contains($key)){
            if($Value[$key] -isnot [array]){throw "$key は相対パスの配列で指定してください。"}
            foreach($path in $Value[$key]){
                if($path -isnot [string]){throw "$key には相対パスを指定してください。"}
                $relative=$path
                if(($key -cin $treeKeys -or $Kind -ceq 'S3') -and $relative.EndsWith('/')){$relative=$relative.Substring(0,$relative.Length-1)}
                if($relative -or $Kind -cne 'S3' -or $key -cnotin $exactKeys -or $path -cne ''){Assert-AssetRelativeFilePath $relative $key}
                $normalized=if($key -cin $treeKeys){$relative+'/'}else{$path}
                if(-not $seen.Add($normalized)){throw "$key のパスが重複しています: $path"}
            }
        }
        $paths=[string[]]@($seen);[Array]::Sort($paths,[StringComparer]::Ordinal)
        $selection[$key]=$paths
        if($paths.Count){$rules[$key]=$paths}
    }
    $aliases=Get-AssetPathAliases $Value $Kind
    if($aliases.Count){
        $patterns=[string[]]@($aliases.Keys);[Array]::Sort($patterns,[StringComparer]::Ordinal)
        $rules.PathAliases=@(foreach($pattern in $patterns){@{Pattern=$pattern;Destination=$aliases[$pattern]}})
    }
    return @{
        Path=$Value.Path;Recursive=$recursive;Aliases=$aliases
        ExcludedPaths=$selection[$exactKeys[0]];ExcludedTrees=$selection[$treeKeys[0]]
        IncludedPaths=$selection[$exactKeys[1]];IncludedTrees=$selection[$treeKeys[1]]
        RulesHash=$(if($rules.Count){Get-CollectionPlanId $rules}else{''})
    }
}
function Get-ScopedS3Markers($Set) {
    $recursive=Get-AssetSetRecursive $Set
    if(-not $Set.Contains('Markers')){return @()}
    $seen=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach($marker in @($Set.Markers)){
        if($marker -isnot [string] -or ($marker -and -not $marker.EndsWith('/')) -or -not $seen.Add($marker)){throw 'S3マーカーが無効か重複しています。'}
        if(-not $recursive -and $marker -and $marker.Substring(0,$marker.Length-1).Contains('/')){throw '階層の深いS3マーカーは Recursive=false の対象範囲外です。親プレフィックスを別の起点に指定してください。'}
        if($Set['Include'] -and $marker -cnotin $Set['Include']){continue}
        $marker
    }
}
