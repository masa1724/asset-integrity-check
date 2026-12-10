function Resolve-AssetFolder($Set, [string]$ConfigDirectory, [string]$LegacyRoot) {
    if ($Set.ContainsKey('SourcePath')) {
        if ($Set.ContainsKey('GitPath')) { throw 'SourcePath と旧設定の GitPath はどちらか一方を指定してください。' }
        if ($Set.SourcePath -isnot [string] -or -not $Set.SourcePath.Trim()) { throw 'SourcePath にはフォルダのパスを指定してください。' }
        $folder=Resolve-ConfigPath $ConfigDirectory $Set.SourcePath
    } else {
        if (-not $Set.ContainsKey('GitPath')) { throw '資材フォルダには SourcePath の指定が必要です。' }
        Assert-GitPath ([string]$Set.GitPath)
        $folder=[IO.Path]::GetFullPath((Join-Path $LegacyRoot $Set.GitPath))
    }
    if (-not (Test-Path -LiteralPath $folder -PathType Container)) { throw "収集元フォルダが見つかりません: $folder" }
    return (Resolve-Path -LiteralPath $folder).Path
}
function Get-FolderAssetPaths([string]$Directory,[bool]$Recursive=$true,$Directories=$null) {
    $root=Get-Item -LiteralPath $Directory -Force
    if (($root.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'シンボリックリンクには対応していません。' }
    $pending=New-Object 'Collections.Generic.Stack[string]'
    $paths=New-Object 'Collections.Generic.List[string]'
    $pending.Push($Directory)
    while ($pending.Count) {
        foreach ($item in Get-ChildItem -LiteralPath ($pending.Pop()) -Force) {
            if ($item.Name -ieq '.git') { continue }
            if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'シンボリックリンクには対応していません。' }
            if ($item.PSIsContainer) {
                if($Recursive){
                    $pending.Push($item.FullName)
                    if($null -ne $Directories){[void]$Directories.Add($item.FullName)}
                }
            }
            else { $paths.Add($item.FullName) }
        }
    }
    $sorted=$paths.ToArray(); [Array]::Sort($sorted,[StringComparer]::Ordinal)
    return $sorted
}
function Get-FolderAssets([string]$Directory,[Alias('ArchivePaths')][string[]]$BodyPaths=@(),[bool]$Recursive=$true,[string[]]$ExplicitPaths=@(),[string[]]$Exclude=@(),$PathAliases=@{},[string[]]$Include=@(),$Directories=$null,[string[]]$TextExtensions) {
    Write-TaskProgress 'ファイル収集' ("ファイル一覧を取得しています: {0}" -f $Directory)
    $paths=@(Get-FolderAssetPaths $Directory $Recursive $Directories)
    $prefix=$Directory.TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar
    $includedNames=@($Include | ForEach-Object {Get-AliasedAssetPath $PathAliases $_})
    $excludedNames=@($Exclude | ForEach-Object {Get-AliasedAssetPath $PathAliases $_})
    $selected=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach($path in $paths){[void]$selected.Add($path)}
    foreach($relative in $ExplicitPaths){
        Assert-AssetRelativeFilePath $relative 'PathMapping source'
        $logical=Get-AliasedAssetPath $PathAliases $relative
        $candidates=if($logical -ceq $relative){@($relative)}else{@($relative,$logical)}
        foreach($candidate in $candidates){
            $path=$Directory;$item=$null
            foreach($part in $candidate.Split('/')){
                if($part -ieq '.git'){throw "PathMapping に Git の管理パスは指定できません: $candidate"}
                $path=Join-Path $path $part
                $item=Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
                if(-not $item -or $item.Name -cne $part){$item=$null;break}
                if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){throw "PathMapping の元ファイルにシンボリックリンクが含まれています: $candidate"}
            }
            if($item){break}
        }
        if(-not $item){throw "PathMapping の元ファイルが起点配下にありません: $relative"}
        if($item.PSIsContainer){throw "PathMapping の元パスはファイルを指定してください: $relative"}
        if($candidate -cne $relative){
            if($relative -cin $BodyPaths){$BodyPaths+=@($candidate)}
            $Exclude=@($Exclude | Where-Object {$_ -cne $candidate})
        }
        [void]$selected.Add($item.FullName)
    }
    $sorted=[string[]]@($selected);[Array]::Sort($sorted,[StringComparer]::Ordinal)
    $fileNumber=0;$fileProgress=@{}
    foreach ($path in $sorted) {
        $fileNumber++
        Write-TaskProgress 'ファイル収集' ("ファイルを確認しています: {0}" -f $path.Substring($prefix.Length)) $fileNumber $sorted.Count -Throttle $fileProgress
        $within=$path.Substring($prefix.Length).Replace('\','/')
        if($within -cin $Exclude){continue}
        $logical=Get-AliasedAssetPath $PathAliases $within
        if($Include.Count -and ($logical -cnotin $includedNames -or $logical -cin $excludedNames)){continue}
        $before=Get-Item -LiteralPath $path -Force
        $length=$before.Length; $modified=$before.LastWriteTimeUtc.Ticks
        $body=$null
        $stream=[IO.File]::Open($path,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
        try {
            if ((Test-TextAsset $within $TextExtensions) -or (Test-TextAsset $logical $TextExtensions) -or $within -cin $BodyPaths -or $logical -cin $BodyPaths) {
                $buffer=New-Object IO.MemoryStream
                try { $stream.CopyTo($buffer); $body=$buffer.ToArray() } finally { $buffer.Dispose() }
                $hash=Get-BytesSha $body
            } else {
                $sha=[Security.Cryptography.SHA256]::Create()
                try { $hash=[BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-','') } finally { $sha.Dispose() }
            }
        } finally { $stream.Dispose() }
        $after=Get-Item -LiteralPath $path -Force
        if ($after.Length -ne $length -or $after.LastWriteTimeUtc.Ticks -ne $modified) { throw "収集中にファイルが変更されました: $path" }
        [pscustomobject]@{Path=$path;Within=$within;SHA256=$hash;Body=$body}
    }
    Write-TaskProgress 'ファイル収集' '収集中にファイル一覧が変わっていないか確認しています'
    $afterPaths=@(Get-FolderAssetPaths $Directory $Recursive)
    if ($paths.Count -ne $afterPaths.Count) { throw '収集中に収集元フォルダの内容が変わりました。' }
    for ($i=0; $i -lt $paths.Count; $i++) { if ($paths[$i] -cne $afterPaths[$i]) { throw '収集中に収集元フォルダの内容が変わりました。' } }
    Write-TaskProgress 'ファイル収集' '完了しました'
}
