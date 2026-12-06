function Get-UpdateScriptTree([string]$Root,[string]$Commit) {
    if($Commit -cnotmatch '^(?:[0-9a-fA-F]{40}|[0-9a-fA-F]{64})$'){throw '解決済みのGitコミットハッシュが必要です。'}
    $start=New-Object Diagnostics.ProcessStartInfo
    $start.FileName='git'
    $start.Arguments='-C "'+$Root.TrimEnd('\')+'" ls-tree -r -z --full-tree '+$Commit
    $start.UseShellExecute=$false;$start.RedirectStandardOutput=$true;$start.RedirectStandardError=$true
    $process=[Diagnostics.Process]::Start($start);$errors=$process.StandardError.ReadToEndAsync()
    $buffer=New-Object IO.MemoryStream
    try{
        $process.StandardOutput.BaseStream.CopyTo($buffer);$process.WaitForExit()
        if($process.ExitCode -ne 0){throw '選択したGitコミット内のSQLファイルを取得できませんでした。'}
        $utf8=New-Object Text.UTF8Encoding $false,$true
        $text=$utf8.GetString($buffer.ToArray())
        foreach($record in $text.Split([char]0)){
            if(-not $record){continue}
            if($record -cnotmatch '\A([0-7]{6}) (blob|commit|tree) ([0-9a-f]{40}|[0-9a-f]{64})\t([\s\S]+)\z'){throw 'Gitツリーの項目が無効です。'}
            $mode=$Matches[1];$type=$Matches[2];$path=$Matches[4];$slash=$path.LastIndexOf('/')
            [pscustomobject]@{Path=$path;Directory=$path.Substring(0,$slash+1);Name=$path.Substring($slash+1);Mode=$mode;Type=$type}
        }
    }finally{$buffer.Dispose();$process.Dispose()}
}
function Resolve-LocalDbUpdateScripts([string]$Root,[string]$Commit,$Definition) {
    if($Definition -isnot [Collections.IDictionary]){throw 'LocalDb_SqlFiles に DDL・DML の配列を指定してください。'}
    foreach($key in $Definition.Keys){if($key -cnotin @('DDL','DML')){throw "LocalDb_SqlFiles に不明な項目があります: $key"}}
    $byDirectory=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    foreach($entry in @(Get-UpdateScriptTree $Root $Commit)){
        if(-not $byDirectory.ContainsKey($entry.Directory)){$byDirectory[$entry.Directory]=New-Object 'Collections.Generic.List[object]'}
        $byDirectory[$entry.Directory].Add($entry)
    }
    $resolved=New-Object 'Collections.Generic.List[object]'
    $seen=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach($stage in @('DDL','DML')){
        $patterns=if($Definition.Contains($stage)){@($Definition[$stage])}else{@()}
        foreach($pattern in $patterns){
            if($pattern -isnot [string] -or [string]::IsNullOrWhiteSpace($pattern)){throw '最新化SQLのパターンは空でない文字列で指定してください。'}
            Assert-GitPath $pattern
            if(@($pattern.Split('/')|Where-Object{$_ -in @('','.','..')}).Count){throw "最新化SQLの相対パスが無効です: $pattern"}
            $slash=$pattern.LastIndexOf('/');$directory=$pattern.Substring(0,$slash+1);$name=$pattern.Substring($slash+1)
            if($directory.IndexOfAny([char[]]'*?') -ge 0){throw 'ワイルドカードはSQLファイル名の部分に指定してください。'}
            if(-not $name.EndsWith('.sql',[StringComparison]::OrdinalIgnoreCase)){throw '最新化SQLのファイル名パターンは .sql で終わる必要があります。'}
            # Match the file name only: * never crosses into child directories.
            # Brackets remain literal for compatibility with existing SQL paths.
            $expression='\A'+[regex]::Escape($name).Replace('\*','.*').Replace('\?','.')+'\z'
            $matcher=New-Object Text.RegularExpressions.Regex $expression,([Text.RegularExpressions.RegexOptions]::CultureInvariant -bor [Text.RegularExpressions.RegexOptions]::Singleline)
            $matchesByPath=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
            if($byDirectory.ContainsKey($directory)){foreach($entry in $byDirectory[$directory]){if($matcher.IsMatch($entry.Name)){$matchesByPath.Add($entry.Path,$entry)}}}
            if(-not $matchesByPath.Count){throw "$stage のパターンに一致する、コミット済みのSQLファイルがありません: $pattern"}
            $paths=[string[]]@($matchesByPath.Keys);[Array]::Sort($paths,[StringComparer]::Ordinal)
            foreach($path in $paths){
                Assert-GitPath $path
                $entry=$matchesByPath[$path]
                if($entry.Type -cne 'blob' -or $entry.Mode -notin @('100644','100755')){throw "最新化SQLはコミット済みの通常ファイルを指定してください: $path"}
                if(-not $seen.Add($path)){throw "ワイルドカードを展開すると最新化SQLのパスが重複します: $path"}
                $resolved.Add([pscustomobject]@{Stage=$stage;Pattern=$pattern;Path=$path})
            }
        }
    }
    if(-not $resolved.Count){throw 'LocalDb_SqlFiles.DDL または LocalDb_SqlFiles.DML にSQLパスかパターンを1つ以上指定してください。'}
    return $resolved.ToArray()
}
