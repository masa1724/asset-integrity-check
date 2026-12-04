function Get-UpdateScriptTree([string]$Root,[string]$Commit) {
    if($Commit -cnotmatch '^(?:[0-9a-fA-F]{40}|[0-9a-fA-F]{64})$'){throw 'A resolved Git commit hash is required.'}
    $start=New-Object Diagnostics.ProcessStartInfo
    $start.FileName='git'
    $start.Arguments='-C "'+$Root.TrimEnd('\')+'" ls-tree -r -z --full-tree '+$Commit
    $start.UseShellExecute=$false;$start.RedirectStandardOutput=$true;$start.RedirectStandardError=$true
    $process=[Diagnostics.Process]::Start($start);$errors=$process.StandardError.ReadToEndAsync()
    $buffer=New-Object IO.MemoryStream
    try{
        $process.StandardOutput.BaseStream.CopyTo($buffer);$process.WaitForExit()
        if($process.ExitCode -ne 0){throw 'Cannot enumerate SQL files in the selected Git commit.'}
        $utf8=New-Object Text.UTF8Encoding $false,$true
        $text=$utf8.GetString($buffer.ToArray())
        foreach($record in $text.Split([char]0)){
            if(-not $record){continue}
            if($record -cnotmatch '\A([0-7]{6}) (blob|commit|tree) ([0-9a-f]{40}|[0-9a-f]{64})\t([\s\S]+)\z'){throw 'Invalid Git tree entry.'}
            $mode=$Matches[1];$type=$Matches[2];$path=$Matches[4];$slash=$path.LastIndexOf('/')
            [pscustomobject]@{Path=$path;Directory=$path.Substring(0,$slash+1);Name=$path.Substring($slash+1);Mode=$mode;Type=$type}
        }
    }finally{$buffer.Dispose();$process.Dispose()}
}
function Resolve-LocalDbUpdateScripts([string]$Root,[string]$Commit,$Definition) {
    if($Definition -isnot [Collections.IDictionary]){throw 'LocalDb_UpdateScripts must contain DDL/DML arrays.'}
    foreach($key in $Definition.Keys){if($key -cnotin @('DDL','DML')){throw "Unknown LocalDb_UpdateScripts field: $key"}}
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
            if($pattern -isnot [string] -or [string]::IsNullOrWhiteSpace($pattern)){throw 'Update SQL patterns must be non-empty strings.'}
            Assert-GitPath $pattern
            if(@($pattern.Split('/')|Where-Object{$_ -in @('','.','..')}).Count){throw "Invalid update SQL relative path: $pattern"}
            $slash=$pattern.LastIndexOf('/');$directory=$pattern.Substring(0,$slash+1);$name=$pattern.Substring($slash+1)
            if($directory.IndexOfAny([char[]]'*?') -ge 0){throw 'Wildcards are supported only in SQL file names, not folder paths.'}
            if(-not $name.EndsWith('.sql',[StringComparison]::OrdinalIgnoreCase)){throw 'Update SQL file-name patterns must end with .sql.'}
            # Match the file name only: * never crosses into child directories.
            # Brackets remain literal for compatibility with existing SQL paths.
            $expression='\A'+[regex]::Escape($name).Replace('\*','.*').Replace('\?','.')+'\z'
            $matcher=New-Object Text.RegularExpressions.Regex $expression,([Text.RegularExpressions.RegexOptions]::CultureInvariant -bor [Text.RegularExpressions.RegexOptions]::Singleline)
            $matchesByPath=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
            if($byDirectory.ContainsKey($directory)){foreach($entry in $byDirectory[$directory]){if($matcher.IsMatch($entry.Name)){$matchesByPath.Add($entry.Path,$entry)}}}
            if(-not $matchesByPath.Count){throw "No committed SQL files match $stage pattern: $pattern"}
            $paths=[string[]]@($matchesByPath.Keys);[Array]::Sort($paths,[StringComparer]::Ordinal)
            foreach($path in $paths){
                Assert-GitPath $path
                $entry=$matchesByPath[$path]
                if($entry.Type -cne 'blob' -or $entry.Mode -notin @('100644','100755')){throw "Update SQL must be a regular committed file: $path"}
                if(-not $seen.Add($path)){throw "Duplicate update SQL path after wildcard expansion: $path"}
                $resolved.Add([pscustomobject]@{Stage=$stage;Pattern=$pattern;Path=$path})
            }
        }
    }
    if(-not $resolved.Count){throw 'Configure at least one LocalDb_UpdateScripts.DDL / DML SQL path or pattern.'}
    return $resolved.ToArray()
}
