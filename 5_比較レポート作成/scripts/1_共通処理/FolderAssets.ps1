function Resolve-AssetFolder($Set, [string]$ConfigDirectory, [string]$LegacyRoot) {
    if ($Set.ContainsKey('SourcePath')) {
        if ($Set.ContainsKey('GitPath')) { throw 'Specify SourcePath or the legacy GitPath, not both.' }
        if ($Set.SourcePath -isnot [string] -or -not $Set.SourcePath.Trim()) { throw 'SourcePath must be a folder path.' }
        $folder=Resolve-ConfigPath $ConfigDirectory $Set.SourcePath
    } else {
        if (-not $Set.ContainsKey('GitPath')) { throw 'SourcePath is required for asset folders.' }
        Assert-GitPath ([string]$Set.GitPath)
        $folder=[IO.Path]::GetFullPath((Join-Path $LegacyRoot $Set.GitPath))
    }
    if (-not (Test-Path -LiteralPath $folder -PathType Container)) { throw "Source folder not found: $folder" }
    return (Resolve-Path -LiteralPath $folder).Path
}
function Get-FolderAssetPaths([string]$Directory,[bool]$Recursive=$true) {
    $root=Get-Item -LiteralPath $Directory -Force
    if (($root.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'Symbolic links are unsupported.' }
    $pending=New-Object 'Collections.Generic.Stack[string]'
    $paths=New-Object 'Collections.Generic.List[string]'
    $pending.Push($Directory)
    while ($pending.Count) {
        foreach ($item in Get-ChildItem -LiteralPath ($pending.Pop()) -Force) {
            if ($item.Name -ieq '.git') { continue }
            if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'Symbolic links are unsupported.' }
            if ($item.PSIsContainer) { if($Recursive){$pending.Push($item.FullName)} }
            else { $paths.Add($item.FullName) }
        }
    }
    $sorted=$paths.ToArray(); [Array]::Sort($sorted,[StringComparer]::Ordinal)
    return $sorted
}
function Get-FolderAssets([string]$Directory,[Alias('ArchivePaths')][string[]]$BodyPaths=@(),[bool]$Recursive=$true,[string[]]$ExplicitPaths=@(),[string[]]$Exclude=@(),$PathAliases=@{}) {
    Write-TaskProgress 'ファイル収集' ("ファイル一覧を取得しています: {0}" -f $Directory)
    $paths=@(Get-FolderAssetPaths $Directory $Recursive)
    $prefix=$Directory.TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar
    $selected=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach($path in $paths){[void]$selected.Add($path)}
    foreach($relative in $ExplicitPaths){
        Assert-AssetRelativeFilePath $relative 'PathMapping source'
        $path=$Directory
        foreach($part in $relative.Split('/')){
            if($part -ieq '.git'){throw "PathMapping cannot use a Git metadata path: $relative"}
            $path=Join-Path $path $part
            $item=Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
            if(-not $item -or $item.Name -cne $part){throw "PathMapping source not found under Path: $relative"}
            if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){throw "PathMapping source uses a symbolic link: $relative"}
        }
        if($item.PSIsContainer){throw "PathMapping source must be a file: $relative"}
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
        $before=Get-Item -LiteralPath $path -Force
        $length=$before.Length; $modified=$before.LastWriteTimeUtc.Ticks
        $body=$null
        $stream=[IO.File]::Open($path,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
        try {
            if ((Test-TextAsset $within) -or (Test-TextAsset $logical) -or $within -cin $BodyPaths -or $logical -cin $BodyPaths) {
                $buffer=New-Object IO.MemoryStream
                try { $stream.CopyTo($buffer); $body=$buffer.ToArray() } finally { $buffer.Dispose() }
                $hash=Get-BytesSha $body
            } else {
                $sha=[Security.Cryptography.SHA256]::Create()
                try { $hash=[BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-','') } finally { $sha.Dispose() }
            }
        } finally { $stream.Dispose() }
        $after=Get-Item -LiteralPath $path -Force
        if ($after.Length -ne $length -or $after.LastWriteTimeUtc.Ticks -ne $modified) { throw "Source file changed during collection: $path" }
        [pscustomobject]@{Path=$path;Within=$within;SHA256=$hash;Body=$body}
    }
    Write-TaskProgress 'ファイル収集' '収集中にファイル一覧が変わっていないか確認しています'
    $afterPaths=@(Get-FolderAssetPaths $Directory $Recursive)
    if ($paths.Count -ne $afterPaths.Count) { throw 'Source folder changed during collection.' }
    for ($i=0; $i -lt $paths.Count; $i++) { if ($paths[$i] -cne $afterPaths[$i]) { throw 'Source folder changed during collection.' } }
    Write-TaskProgress 'ファイル収集' '完了しました'
}
