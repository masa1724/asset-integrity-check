function Get-ContentHash([byte[]]$Bytes) {
    $sha=[Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash($Bytes)).Replace('-','') } finally { $sha.Dispose() }
}
. (Join-Path $PSScriptRoot 'GlueJobs.ps1')

function Convert-HexBytes([string]$Hex) {
    if ($Hex.Length % 2 -or $Hex -cnotmatch '^[0-9A-F]*$') { throw '16進数のデータ形式が無効です。' }
    $bytes=New-Object byte[] ($Hex.Length/2)
    for ($i=0; $i -lt $bytes.Length; $i++) { $bytes[$i]=[Convert]::ToByte($Hex.Substring($i*2,2),16) }
    return ,$bytes
}
function Read-ExactBytes($Stream,[int]$Count) {
    $bytes=New-Object byte[] $Count
    $offset=0
    while ($offset -lt $Count) {
        $read=$Stream.Read($bytes,$offset,$Count-$offset)
        if (-not $read) { throw '収集結果アーカイブが途中で切れています。' }
        $offset+=$read
    }
    return ,$bytes
}
function Read-ArchiveSnapshot([string]$Path,[ref]$SnapshotBytes,[switch]$MetadataOnly) {
    $limit=536870912L
    $headerLimit=65536
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    if(-not (Test-Path -LiteralPath $Path -PathType Leaf)){throw "収集結果ファイルが見つかりません: $Path"}
    $full=(Resolve-Path -LiteralPath $Path).Path
    if ($full.EndsWith('.zip',[StringComparison]::OrdinalIgnoreCase)) {
        $zip=[IO.Compression.ZipFile]::OpenRead($full)
        try {
            if ($zip.Entries.Count -ne 1 -or $zip.Entries[0].FullName -cne 'snapshot.txt' -or $zip.Entries[0].Length -gt $limit) { throw 'ZIP形式の収集結果には、512 MiB 以下の snapshot.txt を1つ格納してください。' }
            $stream=$zip.Entries[0].Open()
            try {
                $length=[int]$zip.Entries[0].Length
                if($MetadataOnly){$length=[Math]::Min($length,$headerLimit)}
                $bytes=Read-ExactBytes $stream $length
                if (-not $MetadataOnly -and $stream.ReadByte() -ne -1) { throw 'ZIP内のファイルの長さが無効です。' }
            } finally { $stream.Dispose() }
        } finally { $zip.Dispose() }
    } elseif ($full.EndsWith('.tar.gz',[StringComparison]::OrdinalIgnoreCase)) {
        $file=[IO.File]::OpenRead($full)
        $gzip=New-Object IO.Compression.GZipStream $file,([IO.Compression.CompressionMode]::Decompress)
        try {
            $header=Read-ExactBytes $gzip 512
            $name=[Text.Encoding]::ASCII.GetString($header,0,100).TrimEnd([char]0)
            $prefix=[Text.Encoding]::ASCII.GetString($header,345,155).TrimEnd([char]0)
            if ($name -cne 'snapshot.txt' -or $prefix -or $header[156] -notin @(0,48)) { throw 'TAR内に想定外の項目があります。snapshot.txt を1つ格納してください。' }
            $sizeText=[Text.Encoding]::ASCII.GetString($header,124,12).Trim([char]0,' ')
            if ($sizeText -notmatch '^[0-7]+$') { throw 'TARのサイズ情報が無効です。' }
            $size=[Convert]::ToInt64($sizeText,8)
            if ($size -gt $limit) { throw 'snapshot.txt が 512 MiB を超えています。' }
            $checksumText=[Text.Encoding]::ASCII.GetString($header,148,8).Trim([char]0,' ')
            $sum=0
            for ($i=0; $i -lt 512; $i++) { if ($i -ge 148 -and $i -lt 156) { $sum+=32 } else { $sum+=$header[$i] } }
            if ($sum -ne [Convert]::ToInt64($checksumText,8)) { throw 'TARヘッダーのチェックサムが一致しません。' }
            if($MetadataOnly){
                $bytes=Read-ExactBytes $gzip ([int][Math]::Min($size,$headerLimit))
            }else{
                $bytes=Read-ExactBytes $gzip ([int]$size)
                $padding=[int]((512-($size%512))%512)
                if ($padding) { [void](Read-ExactBytes $gzip $padding) }
                $zeros=Read-ExactBytes $gzip 1024
                if (@($zeros | Where-Object { $_ -ne 0 }).Count) { throw 'TAR内に余分な項目があります。' }
                $buffer=New-Object byte[] 8192
                while (($n=$gzip.Read($buffer,0,$buffer.Length)) -gt 0) {
                    for ($i=0; $i -lt $n; $i++) { if ($buffer[$i] -ne 0) { throw 'TARの末尾に想定外のデータがあります。' } }
                }
            }
        } finally { $gzip.Dispose(); $file.Dispose() }
    } else { throw '収集結果は ZIP または tar.gz を指定してください。' }
    if($MetadataOnly){
        $header=[regex]::Match([Text.Encoding]::UTF8.GetString($bytes),'\A---\r?\n(?s:.*?)\r?\n---\r?\nV\|2(?=\r?\n|\z)')
        if($header.Success){return (Read-SnapshotDocument ($header.Value -split '\r?\n')).Metadata}
        return (Read-SnapshotDocument (Read-ArchiveSnapshot $Path)).Metadata
    }
    $utf8=New-Object Text.UTF8Encoding $false,$true
    $lines=@($utf8.GetString($bytes).Split("`n") | ForEach-Object { $_.TrimEnd("`r") } | Where-Object { $_ -ne '' })
    if($null -ne $SnapshotBytes){$SnapshotBytes.Value=$bytes}
    return ,$lines
}

function Get-SnapshotCollectionTime($Metadata) {
    if($Metadata.CollectedUTC -is [DateTime]){
        $time=$Metadata.CollectedUTC
        if($time.Kind -eq [DateTimeKind]::Unspecified){$time=[DateTime]::SpecifyKind($time,[DateTimeKind]::Utc)}
        return [DateTimeOffset]::new($time)
    }
    return [DateTimeOffset]::Parse($Metadata.CollectedUTC,[Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::AssumeUniversal)
}

function Select-LatestEnvironmentResults([string[]]$Paths,[string[]]$Environments,[string[]]$KnownEnvironments=$Environments) {
    $selected=@{}
    foreach($path in $Paths){
        $metadata=Read-ArchiveSnapshot $path -MetadataOnly
        $name=$metadata.Environment
        if($name -cnotin $KnownEnvironments){throw "比較対象に指定されていない環境の収集結果です: $name / $path"}
        if($name -cnotin $Environments){continue}
        $time=Get-SnapshotCollectionTime $metadata
        $current=$selected[$name]
        if(-not $current -or $time -gt $current.Time -or
            ($time -eq $current.Time -and [string]::CompareOrdinal($path,$current.Path) -gt 0)){
            $selected[$name]=[pscustomobject]@{Environment=$name;Path=$path;Time=$time}
        }
    }
    foreach($name in ($Environments | Select-Object -Unique)){
        if($selected.ContainsKey($name)){ $selected[$name] }
    }
}
function Read-SnapshotDocument([string[]]$Lines) {
    if ($Lines.Count -lt 4 -or $Lines[0] -cne '---') {
        throw '収集結果の先頭にJSONヘッダーがありません。現在のツールで再収集してください。'
    }
    $end = [Array]::IndexOf($Lines,'---',1)
    if ($end -lt 2 -or $end + 1 -ge $Lines.Count -or $Lines[$end + 1] -cne 'V|2') {
        throw '収集結果のヘッダーまたはレコードの形式が無効です。'
    }
    $json = ($Lines[1..($end - 1)] -join "`n").Trim()
    if (-not $json.StartsWith('{')) { throw '収集結果のヘッダーにはJSONオブジェクトが必要です。' }
    $metadata = ConvertFrom-Json -InputObject $json -ErrorAction Stop
    if ($metadata.Environment -isnot [string] -or $metadata.Environment -cnotmatch '^[A-Za-z][A-Za-z0-9_-]*\z' -or
        $metadata.PlanId -isnot [string] -or $metadata.PlanId -cnotmatch '^[0-9A-F]{64}\z') {
        throw '収集結果の環境IDまたは収集条件IDが無効です。'
    }
    if ($metadata.Scopes -isnot [array] -or @($metadata.Scopes | Where-Object { $_ -cnotin @('ddl','data','files','s3','glue') }).Count) {
        throw '収集結果の対象範囲が無効です。'
    }
    $scopePattern = if ($metadata.Environment -ceq 'LOCAL') { '^(?:ddl,data(?:,files)?(?:,s3)?|files(?:,s3)?|s3)$' } else { '^ddl,data(?:,files)?(?:,s3)?(?:,glue)?$' }
    if (($metadata.Scopes -join ',') -cnotmatch $scopePattern) { throw '収集結果の対象範囲が無効です。' }
    if ($metadata.PSObject.Properties['FileDirectoriesCollected']) {
        if ($metadata.FileDirectoriesCollected -isnot [bool] -or ($metadata.FileDirectoriesCollected -and ($metadata.Environment -ceq 'LOCAL' -or 'files' -notin $metadata.Scopes))) {
            throw 'フォルダ収集の記録が無効です。'
        }
    }
    if ($metadata.CollectedUTC -isnot [DateTime]) {
        if ($metadata.CollectedUTC -isnot [string] -or -not $metadata.CollectedUTC.Trim()) { throw '収集日時の記録がありません。' }
        $time=[DateTimeOffset]::MinValue
        if(-not [DateTimeOffset]::TryParse($metadata.CollectedUTC,[Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::AssumeUniversal,[ref]$time)){throw '収集日時の形式が無効です。'}
    }
    $recordStart = $end + 2
    $records = New-Object string[] ($Lines.Count - $recordStart)
    [Array]::Copy($Lines,$recordStart,$records,0,$records.Length)
    return [pscustomobject]@{Metadata=$metadata;RecordLines=$records}
}
function Get-SnapshotTextExtensions($Metadata) {
    if($Metadata -and $Metadata.PSObject.Properties['TextExtensions']){
        return (Resolve-TextExtensions $Metadata.TextExtensions '収集結果の TextExtensions')
    }
    # Snapshots created before this setting always collected these extensions.
    return @('sh','json','py','txt','conf','env')
}
function Read-SnapshotRecords([string[]]$Lines,$AdditionalBodySources,$AssetPolicies,$Metadata) {
    $textExtensions=@(Get-SnapshotTextExtensions $Metadata)
    $records=New-Object 'Collections.Generic.List[object]'
    $byIdentity=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    $unique=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $chunks=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    $modifiedTimes=New-Object 'Collections.Generic.Dictionary[string,long]' ([StringComparer]::Ordinal)
    $glueNames=New-Object 'Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    $unicode=New-Object Text.UnicodeEncoding $false,$false,$true
    foreach ($line in $Lines) {
        if($line.StartsWith('N|',[StringComparison]::Ordinal)){
            if($line -cnotmatch '\AN\|G\|((?:[0-9A-F]{4})+)\|((?:[0-9A-F]{4})+)\z'){throw 'Glueの実ジョブ名のレコード形式が無効です。'}
            $key=$Matches[1]
            $job=$unicode.GetString((Convert-HexBytes $Matches[2]))
            if([string]::IsNullOrWhiteSpace($job) -or $job -match '[\x00-\x1f\x7f,]' -or $glueNames.ContainsKey($key)){throw 'Glueの実ジョブ名が無効か重複しています。'}
            $glueNames.Add($key,$job)
            continue
        }
        if ($line.StartsWith('U|',[StringComparison]::Ordinal)) {
            if ($line -cnotmatch '\AU\|([FSZ]\|(?:[0-9A-F]{4})+)\|(-?[0-9]{1,12})\z') { throw '資材日時のレコード形式が無効です。' }
            $modifiedTimes.Add($Matches[1],[long]$Matches[2])
            continue
        }
        if ($line.StartsWith('B|')) {
            if ($line -cnotmatch '^B\|[DMTLFSIG]\|(?:[0-9A-F]{4})+\|[0-9A-F]{64}\|[1-9][0-9]*\|(?:[0-9A-F]{2})*$') { throw '本文の分割データの形式が無効です。' }
            $p=$line.Split('|'); $id=$p[1]+'|'+$p[2]+'|'+$p[3]; $sequence=[int]::Parse($p[4])
            if (-not $chunks.ContainsKey($id)) { $chunks[$id]=New-Object 'Collections.Generic.SortedDictionary[int,string]' }
            if ($chunks[$id].ContainsKey($sequence)) {
                if ($chunks[$id][$sequence] -cne $p[5]) { throw '本文の分割データが重複し、内容が一致しません。' }
            } else { $chunks[$id].Add($sequence,$p[5]) }
            continue
        }
        if($line.StartsWith('E|',[StringComparison]::Ordinal)){
            if($line -cnotmatch '\AE\|F\|((?:[0-9A-F]{4})+)\z'){throw '資材の取得失敗レコードの形式が無効です。'}
            $key=$Matches[1]
            $name=$unicode.GetString((Convert-HexBytes $key))
            if(-not $unique.Add('F|'+$key)){throw "資材のレコードが重複しています: $name"}
            $record=[pscustomobject]@{Kind='F';Key=$key;Name=$name;Hash='';Identity=$line;Body=$null;CollectionError='ファイルの収集に必要な権限がありません。'}
            $records.Add($record)
            $byIdentity.Add($line,$record)
            continue
        }
        if ($line -cnotmatch '^[DMTLFRSZIG]\|(?:[0-9A-F]{4})+\|[0-9A-F]{64}$') { throw '収集結果のレコード形式が無効です。' }
        $p=$line.Split('|'); $id=$line
        $name=$unicode.GetString((Convert-HexBytes $p[1]))
        if ($p[0] -ne 'M') {
            $uid=if ($p[0] -in @('S','Z')) { 'S3|'+$p[1] } else { $p[0]+'|'+$p[1] }
            if (-not $unique.Add($uid)) { throw "資材のレコードが重複しています: $name" }
        }
        $r=[pscustomobject]@{ Kind=$p[0]; Key=$p[1]; Name=$name; Hash=$p[2]; Identity=$id; Body=$null }
        $records.Add($r)
        if (-not $byIdentity.ContainsKey($id)) { $byIdentity[$id]=$r }
    }
    foreach ($id in $chunks.Keys) {
        if (-not $byIdentity.ContainsKey($id)) { throw '本文に対応する資材のレコードがありません。' }
        $text=New-Object Text.StringBuilder
        $expected=1
        foreach ($part in $chunks[$id].GetEnumerator()) {
            if ($part.Key -ne $expected) { throw '本文の分割データの一部がありません。' }
            [void]$text.Append($part.Value); $expected++
        }
        $body=Convert-HexBytes $text.ToString()
        if ((Get-ContentHash $body) -cne $byIdentity[$id].Hash) { throw "本文のチェックサムが一致しません: $($byIdentity[$id].Name)" }
        $byIdentity[$id].Body=$body
    }
    $matchedTimes=0
    $emptyHash=Get-ContentHash ([byte[]]@())
    foreach ($r in $records) {
        if ($r.Kind -in @('F','S','Z') -and $modifiedTimes.ContainsKey($r.Kind+'|'+$r.Key)) { $matchedTimes++ }
        if($r.PSObject.Properties['CollectionError']){continue}
        $logical=$r.Name
        if($AssetPolicies -and $r.Kind -cin @('F','S')){
            $scope=if($r.Kind -ceq 'F'){'files'}else{'s3'}
            $logical=Get-AssetLogicalName $AssetPolicies $scope $r.Name
        }
        $textAsset=(Test-TextAsset $r.Name $textExtensions) -or (Test-TextAsset $logical $textExtensions)
        $required=$r.Kind -in @('D','M','T','L','I','G') -or ($r.Kind -in @('F','S') -and $textAsset)
        $body=$byIdentity[$r.Identity].Body
        if ($required -and $null -eq $body) { throw "必要な本文がありません: $($r.Name)" }
        $archive=$r.Kind -in @('F','S') -and ($r.Name -match '(?i)\.(jar|zip)\z' -or $logical -match '(?i)\.(jar|zip)\z')
        $renamedBody=$AdditionalBodySources -and $AdditionalBodySources.Contains($r.Kind+'|'+$r.Name)
        if (-not $required -and -not $archive -and -not $renamedBody -and $null -ne $body) { throw "ハッシュのみ収集する資材に本文が含まれています: $($r.Name)" }
        $r.Body=$body
        if($r.Kind -ceq 'G'){
            $job=$r.Name
            if($glueNames.ContainsKey($r.Key)){
                $job=$glueNames[$r.Key]
                [void]$glueNames.Remove($r.Key)
                $r | Add-Member -NotePropertyName PhysicalName -NotePropertyValue $job
            }
            $r | Add-Member -NotePropertyName GlueDefinition -NotePropertyValue (Read-GlueJobDefinition $body $job $r.Name)
        }
        if ($r.Kind -in @('D','M','L','I')) { [void]($unicode.GetString($body) | ConvertFrom-Json -ErrorAction Stop) }
        if ($r.Kind -eq 'Z' -and (-not $r.Name.EndsWith('/') -or $r.Hash -cne $emptyHash)) { throw '0バイトのS3マーカーの形式が無効です。' }
        if ($r.Kind -eq 'R' -and ($r.Name -cnotmatch '\A[a-z][a-z0-9_]*/[\s\S]+/\z' -or $r.Hash -cne $emptyHash)) { throw 'FILEのフォルダレコードが無効です。' }
    }
    if ($matchedTimes -ne $modifiedTimes.Count) { throw '資材日時に対応するファイルまたはオブジェクトがありません。' }
    if($glueNames.Count){throw 'Glueの実ジョブ名に対応するジョブのレコードがありません。'}
    $tables=@($records | Where-Object { $_.Kind -in @('M','T','L') } | Select-Object -ExpandProperty Key -Unique)
    foreach ($key in $tables) {
        $counts=@($records | Where-Object { $_.Key -ceq $key -and $_.Kind -eq 'T' })
        $metadata=@($records | Where-Object { $_.Key -ceq $key -and $_.Kind -eq 'L' })
        $rows=@($records | Where-Object { $_.Key -ceq $key -and $_.Kind -eq 'M' })
        if ($counts.Count -ne 1 -or $metadata.Count -ne 1) { throw 'DMLのテーブルには行数と列情報のレコードが1つずつ必要です。' }
        $countText=$unicode.GetString($counts[0].Body)
        if ($countText -notmatch '^[0-9]+$' -or [long]::Parse($countText) -ne $rows.Count) { throw 'DMLの行数が収集したレコード数と一致しません。' }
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
        $physical=if($r.PSObject.Properties['PhysicalName']){$r.PhysicalName}else{$r.Name}
        if($r.Kind -ceq 'G'){
            $hash=if(-not $r.GlueDefinition.Error){$r.GlueDefinition.Hash}else{''}
            $assets.Add(('G|'+$r.Key),[pscustomobject]@{
                Category='Glue';Name=$r.Name;Hash=$hash;Scope='glue';PhysicalName=$physical
                GlueDefinition=$r.GlueDefinition;CollectionError=$r.GlueDefinition.Error
            })
            continue
        }
        if($r.Kind -eq 'A'){
            $assets.Add(('A|'+$r.Key),[pscustomobject]@{Category=$r.ArchiveType;Name=$r.Name;SourceName=$r.ArchiveName;PhysicalName=$r.PhysicalName;Hash=$r.Hash;Scope=$(if($r.ArchiveKind -eq 'F'){'files'}else{'s3'});ArchiveOwner=$r.ArchiveOwner;UseReference=$r.UseReference})
            continue
        }
        $category=switch ($r.Kind) { 'D' {'DB(DDL)'} 'F' {'FILE'} 'R' {'FILE'} default {'S3'} }
        $name=$r.Name
        if ($r.Kind -eq 'Z') { $name+='（0byteマーカー）' }
        $asset=[pscustomobject]@{Category=$category;Name=$name;SourceName=$r.Name;PhysicalName=$physical;Hash=$r.Hash;Scope=$(switch($r.Kind){'D'{'ddl'}'F'{'files'}'R'{'files'}default{'s3'}})}
        if($r.PSObject.Properties['CollectionError']){$asset | Add-Member -NotePropertyName CollectionError -NotePropertyValue $r.CollectionError}
        $assets.Add(($r.Kind+'|'+$r.Key),$asset)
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
