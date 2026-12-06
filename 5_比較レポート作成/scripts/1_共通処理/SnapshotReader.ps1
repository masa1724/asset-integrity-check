function Get-ContentHash([byte[]]$Bytes) {
    $sha=[Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash($Bytes)).Replace('-','') } finally { $sha.Dispose() }
}
function Convert-HexBytes([string]$Hex) {
    if ($Hex.Length % 2 -or $Hex -cnotmatch '^[0-9A-F]*$') { throw 'Invalid hexadecimal content.' }
    $bytes=New-Object byte[] ($Hex.Length/2)
    for ($i=0; $i -lt $bytes.Length; $i++) { $bytes[$i]=[Convert]::ToByte($Hex.Substring($i*2,2),16) }
    return ,$bytes
}
function Read-ExactBytes($Stream,[int]$Count) {
    $bytes=New-Object byte[] $Count
    $offset=0
    while ($offset -lt $Count) {
        $read=$Stream.Read($bytes,$offset,$Count-$offset)
        if (-not $read) { throw 'Truncated result archive.' }
        $offset+=$read
    }
    return ,$bytes
}
function Read-ArchiveSnapshot([string]$Path,[ref]$SnapshotBytes) {
    $limit=536870912L
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $full=(Resolve-Path -LiteralPath $Path).Path
    if ($full.EndsWith('.zip',[StringComparison]::OrdinalIgnoreCase)) {
        $zip=[IO.Compression.ZipFile]::OpenRead($full)
        try {
            if ($zip.Entries.Count -ne 1 -or $zip.Entries[0].FullName -cne 'snapshot.txt' -or $zip.Entries[0].Length -gt $limit) { throw 'A result ZIP must contain only snapshot.txt (at most 512 MiB).' }
            $stream=$zip.Entries[0].Open()
            try { $bytes=Read-ExactBytes $stream ([int]$zip.Entries[0].Length); if ($stream.ReadByte() -ne -1) { throw 'Invalid ZIP entry length.' } } finally { $stream.Dispose() }
        } finally { $zip.Dispose() }
    } elseif ($full.EndsWith('.tar.gz',[StringComparison]::OrdinalIgnoreCase)) {
        $file=[IO.File]::OpenRead($full)
        $gzip=New-Object IO.Compression.GZipStream $file,([IO.Compression.CompressionMode]::Decompress)
        try {
            $header=Read-ExactBytes $gzip 512
            $name=[Text.Encoding]::ASCII.GetString($header,0,100).TrimEnd([char]0)
            $prefix=[Text.Encoding]::ASCII.GetString($header,345,155).TrimEnd([char]0)
            if ($name -cne 'snapshot.txt' -or $prefix -or $header[156] -notin @(0,48)) { throw 'Unexpected TAR member. Only snapshot.txt is accepted.' }
            $sizeText=[Text.Encoding]::ASCII.GetString($header,124,12).Trim([char]0,' ')
            if ($sizeText -notmatch '^[0-7]+$') { throw 'Invalid TAR size.' }
            $size=[Convert]::ToInt64($sizeText,8)
            if ($size -gt $limit) { throw 'snapshot.txt exceeds 512 MiB.' }
            $checksumText=[Text.Encoding]::ASCII.GetString($header,148,8).Trim([char]0,' ')
            $sum=0
            for ($i=0; $i -lt 512; $i++) { if ($i -ge 148 -and $i -lt 156) { $sum+=32 } else { $sum+=$header[$i] } }
            if ($sum -ne [Convert]::ToInt64($checksumText,8)) { throw 'Invalid TAR header checksum.' }
            $bytes=Read-ExactBytes $gzip ([int]$size)
            $padding=[int]((512-($size%512))%512)
            if ($padding) { [void](Read-ExactBytes $gzip $padding) }
            $zeros=Read-ExactBytes $gzip 1024
            if (@($zeros | Where-Object { $_ -ne 0 }).Count) { throw 'Unexpected extra TAR member.' }
            $buffer=New-Object byte[] 8192
            while (($n=$gzip.Read($buffer,0,$buffer.Length)) -gt 0) {
                for ($i=0; $i -lt $n; $i++) { if ($buffer[$i] -ne 0) { throw 'Unexpected trailing TAR data.' } }
            }
        } finally { $gzip.Dispose(); $file.Dispose() }
    } else { throw 'Return one .zip or .tar.gz archive per environment; plain txt is not accepted.' }
    $utf8=New-Object Text.UTF8Encoding $false,$true
    $lines=@($utf8.GetString($bytes).Split("`n") | ForEach-Object { $_.TrimEnd("`r") } | Where-Object { $_ -ne '' })
    if($null -ne $SnapshotBytes){$SnapshotBytes.Value=$bytes}
    return ,$lines
}
function Read-SnapshotDocument([string[]]$Lines) {
    if ($Lines.Count -lt 4 -or $Lines[0] -cne '---') {
        throw 'Snapshot must begin with JSON front matter. Recollect with the current tool version.'
    }
    $end = [Array]::IndexOf($Lines,'---',1)
    if ($end -lt 2 -or $end + 1 -ge $Lines.Count -or $Lines[$end + 1] -cne 'V|2') {
        throw 'Invalid snapshot front matter or record version.'
    }
    $json = ($Lines[1..($end - 1)] -join "`n").Trim()
    if (-not $json.StartsWith('{')) { throw 'Snapshot front matter must be a JSON object.' }
    $metadata = ConvertFrom-Json -InputObject $json -ErrorAction Stop
    if ($metadata.Environment -isnot [string] -or $metadata.Environment -cnotmatch '^[A-Za-z][A-Za-z0-9_-]*\z' -or
        $metadata.PlanId -isnot [string] -or $metadata.PlanId -cnotmatch '^[0-9A-F]{64}\z') {
        throw 'Invalid snapshot environment or collection plan ID.'
    }
    if ($metadata.Scopes -isnot [array] -or @($metadata.Scopes | Where-Object { $_ -cnotin @('ddl','data','files','s3') }).Count) {
        throw 'Invalid snapshot collection scopes.'
    }
    $scopePattern = if ($metadata.Environment -ceq 'LOCAL') { '^(?:ddl,data(?:,files)?(?:,s3)?|files(?:,s3)?|s3)$' } else { '^ddl,data(?:,files)?(?:,s3)?$' }
    if (($metadata.Scopes -join ',') -cnotmatch $scopePattern) { throw 'Invalid snapshot collection scopes.' }
    if ($metadata.PSObject.Properties['FileDirectoriesCollected']) {
        if ($metadata.FileDirectoriesCollected -isnot [bool] -or ($metadata.FileDirectoriesCollected -and ($metadata.Environment -ceq 'LOCAL' -or 'files' -notin $metadata.Scopes))) {
            throw 'Invalid directory collection metadata.'
        }
    }
    if ($metadata.CollectedUTC -isnot [DateTime]) {
        if ($metadata.CollectedUTC -isnot [string] -or -not $metadata.CollectedUTC.Trim()) { throw 'Missing snapshot collection timestamp.' }
        [void][DateTimeOffset]::Parse($metadata.CollectedUTC,[Globalization.CultureInfo]::InvariantCulture)
    }
    $recordStart = $end + 2
    $records = New-Object string[] ($Lines.Count - $recordStart)
    [Array]::Copy($Lines,$recordStart,$records,0,$records.Length)
    return [pscustomobject]@{Metadata=$metadata;RecordLines=$records}
}
function Read-SnapshotRecords([string[]]$Lines,$AdditionalBodySources,$AssetPolicies) {
    $records=New-Object 'Collections.Generic.List[object]'
    $byIdentity=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    $unique=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $chunks=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    $modifiedTimes=New-Object 'Collections.Generic.Dictionary[string,long]' ([StringComparer]::Ordinal)
    $unicode=New-Object Text.UnicodeEncoding $false,$false,$true
    foreach ($line in $Lines) {
        if ($line.StartsWith('U|',[StringComparison]::Ordinal)) {
            if ($line -cnotmatch '\AU\|([FSZ]\|(?:[0-9A-F]{4})+)\|(-?[0-9]{1,12})\z') { throw 'Malformed asset timestamp record.' }
            $modifiedTimes.Add($Matches[1],[long]$Matches[2])
            continue
        }
        if ($line.StartsWith('B|')) {
            if ($line -cnotmatch '^B\|[DMTLFSI]\|(?:[0-9A-F]{4})+\|[0-9A-F]{64}\|[1-9][0-9]*\|(?:[0-9A-F]{2})*$') { throw 'Malformed body chunk.' }
            $p=$line.Split('|'); $id=$p[1]+'|'+$p[2]+'|'+$p[3]; $sequence=[int]::Parse($p[4])
            if (-not $chunks.ContainsKey($id)) { $chunks[$id]=New-Object 'Collections.Generic.SortedDictionary[int,string]' }
            if ($chunks[$id].ContainsKey($sequence)) {
                if ($chunks[$id][$sequence] -cne $p[5]) { throw 'Conflicting duplicate body chunks.' }
            } else { $chunks[$id].Add($sequence,$p[5]) }
            continue
        }
        if ($line -cnotmatch '^[DMTLFRSZI]\|(?:[0-9A-F]{4})+\|[0-9A-F]{64}$') { throw 'Malformed snapshot record.' }
        $p=$line.Split('|'); $id=$line
        $name=$unicode.GetString((Convert-HexBytes $p[1]))
        if ($p[0] -ne 'M') {
            $uid=if ($p[0] -in @('S','Z')) { 'S3|'+$p[1] } else { $p[0]+'|'+$p[1] }
            if (-not $unique.Add($uid)) { throw "Duplicate object record: $name" }
        }
        $r=[pscustomobject]@{ Kind=$p[0]; Key=$p[1]; Name=$name; Hash=$p[2]; Identity=$id; Body=$null }
        $records.Add($r)
        if (-not $byIdentity.ContainsKey($id)) { $byIdentity[$id]=$r }
    }
    foreach ($id in $chunks.Keys) {
        if (-not $byIdentity.ContainsKey($id)) { throw 'Body without a manifest record.' }
        $text=New-Object Text.StringBuilder
        $expected=1
        foreach ($part in $chunks[$id].GetEnumerator()) {
            if ($part.Key -ne $expected) { throw 'Missing body chunk.' }
            [void]$text.Append($part.Value); $expected++
        }
        $body=Convert-HexBytes $text.ToString()
        if ((Get-ContentHash $body) -cne $byIdentity[$id].Hash) { throw "Body checksum mismatch: $($byIdentity[$id].Name)" }
        $byIdentity[$id].Body=$body
    }
    $matchedTimes=0
    $emptyHash=Get-ContentHash ([byte[]]@())
    foreach ($r in $records) {
        if ($r.Kind -in @('F','S','Z') -and $modifiedTimes.ContainsKey($r.Kind+'|'+$r.Key)) { $matchedTimes++ }
        $logical=$r.Name
        if($AssetPolicies -and $r.Kind -cin @('F','S')){
            $scope=if($r.Kind -ceq 'F'){'files'}else{'s3'}
            $logical=Get-AssetLogicalName $AssetPolicies $scope $r.Name
        }
        $textAsset=(Test-TextAsset $r.Name) -or (Test-TextAsset $logical)
        $required=$r.Kind -in @('D','M','T','L','I') -or ($r.Kind -in @('F','S') -and $textAsset)
        $body=$byIdentity[$r.Identity].Body
        if ($required -and $null -eq $body) { throw "Required body is missing: $($r.Name)" }
        $archive=$r.Kind -in @('F','S') -and ($r.Name -match '(?i)\.(jar|zip)\z' -or $logical -match '(?i)\.(jar|zip)\z')
        $renamedBody=$AdditionalBodySources -and $AdditionalBodySources.Contains($r.Kind+'|'+$r.Name)
        if (-not $required -and -not $archive -and -not $renamedBody -and $null -ne $body) { throw "Unexpected body for a hash-only asset: $($r.Name)" }
        $r.Body=$body
        if ($r.Kind -in @('D','M','L','I')) { [void]($unicode.GetString($body) | ConvertFrom-Json -ErrorAction Stop) }
        if ($r.Kind -eq 'Z' -and (-not $r.Name.EndsWith('/') -or $r.Hash -cne $emptyHash)) { throw 'Invalid 0-byte S3 marker.' }
        if ($r.Kind -eq 'R' -and ($r.Name -cnotmatch '\A[a-z][a-z0-9_]*/[\s\S]+/\z' -or $r.Hash -cne $emptyHash)) { throw 'Invalid FILE directory record.' }
    }
    if ($matchedTimes -ne $modifiedTimes.Count) { throw 'Asset timestamp without a matching file or object.' }
    $tables=@($records | Where-Object { $_.Kind -in @('M','T','L') } | Select-Object -ExpandProperty Key -Unique)
    foreach ($key in $tables) {
        $counts=@($records | Where-Object { $_.Key -ceq $key -and $_.Kind -eq 'T' })
        $metadata=@($records | Where-Object { $_.Key -ceq $key -and $_.Kind -eq 'L' })
        $rows=@($records | Where-Object { $_.Key -ceq $key -and $_.Kind -eq 'M' })
        if ($counts.Count -ne 1 -or $metadata.Count -ne 1) { throw 'A DML table needs exactly one row count and column map.' }
        $countText=$unicode.GetString($counts[0].Body)
        if ($countText -notmatch '^[0-9]+$' -or [long]::Parse($countText) -ne $rows.Count) { throw 'DML row count does not match collected rows.' }
    }
    return [pscustomobject]@{ Records=$records.ToArray(); ByIdentity=$byIdentity; ModifiedTimes=$modifiedTimes }
}
function Get-ExpectedS3Markers($Config) {
    $records=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    if($Config){
        $hash=Get-ContentHash ([byte[]]@())
        foreach($set in $Config.S3Sets){
            if($null -eq $set){continue}
            foreach($marker in @(Get-ScopedS3Markers $set)){
                $name=$set.Id+'/'+$marker;$key=Get-HexKey $name;$assetKey='Z|'+$key
                $records.Add($assetKey,[pscustomobject]@{Kind='Z';Key=$key;Name=$name;Hash=$hash;Identity=($assetKey+'|'+$hash);Body=$null;ExpectedMarker=$true})
            }
        }
    }
    return ,$records
}

function Set-ExpectedS3Markers($Snapshot,$Markers) {
    $retained=@(foreach($record in $Snapshot.Records){
        if($record.Kind -cne 'Z'){$record;continue}
        [void]$Snapshot.ByIdentity.Remove($record.Identity)
        [void]$Snapshot.ModifiedTimes.Remove('Z|'+$record.Key)
    })
    foreach($record in $Markers.Values){$Snapshot.ByIdentity.Add($record.Identity,$record)}
    $Snapshot.Records=$retained+@($Markers.Values)
}

function Get-SnapshotAssets($Snapshot) {
    $assets=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    foreach ($r in $Snapshot.Records) {
        if ($r.Kind -in @('M','T','L','I')) { continue }
        if($r.Kind -eq 'A'){
            $assets.Add(('A|'+$r.Key),[pscustomobject]@{Category=$r.ArchiveType;Name=$r.Name;SourceName=$r.ArchiveName;PhysicalName=$r.PhysicalName;Hash=$r.Hash;Scope=$(if($r.ArchiveKind -eq 'F'){'files'}else{'s3'});ArchiveOwner=$r.ArchiveOwner;UseReference=$r.UseReference})
            continue
        }
        $category=switch ($r.Kind) { 'D' {'DB(DDL)'} 'F' {'FILE'} 'R' {'FILE'} default {'S3'} }
        $name=$r.Name
        if ($r.Kind -eq 'Z') { $name+='（0byteマーカー）' }
        $physical=if($r.PSObject.Properties['PhysicalName']){$r.PhysicalName}else{$r.Name}
        $assets.Add(($r.Kind+'|'+$r.Key),[pscustomobject]@{Category=$category;Name=$name;SourceName=$r.Name;PhysicalName=$physical;Hash=$r.Hash;Scope=$(switch($r.Kind){'D'{'ddl'}'F'{'files'}'R'{'files'}default{'s3'}})})
    }
    $unicode=[Text.Encoding]::Unicode
    foreach ($table in @($Snapshot.Records | Where-Object { $_.Kind -eq 'T' })) {
        $map=@($Snapshot.Records | Where-Object { $_.Kind -eq 'L' -and $_.Key -ceq $table.Key })[0]
        $metadata=$unicode.GetString($map.Body) | ConvertFrom-Json
        $projection=@($metadata.columns | ForEach-Object { ([string]$_.name).Length.ToString()+':'+[string]$_.name }) -join '|'
        $rows=[string[]]@($Snapshot.Records | Where-Object { $_.Kind -eq 'M' -and $_.Key -ceq $table.Key } | ForEach-Object { $_.Hash })
        [Array]::Sort($rows,[StringComparer]::Ordinal)
        $value='columns:'+ $projection + "`nT|" + $table.Hash + "`n" + ($rows -join "`n")
        $hash=Get-ContentHash ([Text.Encoding]::UTF8.GetBytes($value))
        $assets.Add(('M|'+$table.Key),[pscustomobject]@{Category='DB(DML)';Name=$table.Name;Hash=$hash;Scope='data'})
    }
    return ,$assets
}
