function Expand-SnapshotArchives($Snapshot,[object[]]$Specs,[bool]$ReferenceSource=$false) {
    if(-not $Specs.Count){return $Snapshot}
    Add-Type -AssemblyName System.IO.Compression
    $records=New-Object 'Collections.Generic.List[object]'
    $records.AddRange([object[]]$Snapshot.Records)
    $identities=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    foreach($key in $Snapshot.ByIdentity.Keys){$identities.Add($key,$Snapshot.ByIdentity[$key])}
    foreach($spec in $Specs){
        if($ReferenceSource -and -not $spec.UseReference){continue}
        $owners=@($Snapshot.Records|Where-Object{$_.Kind -ceq $spec.Kind -and $_.Name -ceq $spec.Name})
        if(-not $owners.Count){continue}
        $owner=$owners[0]
        Write-TaskProgress 'JAR・ZIP解析' ("内部ファイルを確認しています: {0}" -f $spec.Name)
        $physicalName=if($owner.PSObject.Properties['PhysicalName']){$owner.PhysicalName}else{$owner.Name}
        if($null -eq $owner.Body){throw "Archive body is missing: $($spec.Name). Recollect with the same Compare_ArchiveFiles settings."}
        $memory=[IO.MemoryStream]::new([byte[]]$owner.Body,$false)
        $archive=$null
        try{
            $archive=[IO.Compression.ZipArchive]::new($memory,[IO.Compression.ZipArchiveMode]::Read,$false)
            if($archive.Entries.Count -gt 50000){throw 'An archive exceeds 50,000 entries.'}
            $seen=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
            $total=0L;$entryNumber=0;$entryProgress=@{}
            foreach($entry in $archive.Entries){
                $entryNumber++
                Write-TaskProgress 'JAR・ZIP解析' ($spec.Name+'!/'+$entry.FullName) $entryNumber $archive.Entries.Count -Throttle $entryProgress
                $name=[string]$entry.FullName;$plain=$name.TrimEnd('/')
                if($spec.Name.Length+2+$name.Length -gt 32767){throw 'Archive entry path is too long for the Excel report.'}
                if(-not $plain -or $name.StartsWith('/') -or $name -match '[\\:\x00-\x1f\x7f]' -or @($plain.Split('/')|Where-Object{$_ -in @('','.','..')}).Count){throw 'Archive contains an invalid entry path.'}
                $unixKind=($entry.ExternalAttributes -shr 16) -band 61440
                if($unixKind -notin @(0,32768,16384)){throw 'Archive symbolic links and special entries are unsupported.'}
                if(-not $seen.Add($name)){throw 'Archive contains duplicate entry names.'}
                if($name.EndsWith('/')){if($entry.Length -ne 0){throw 'Archive directory contains data.'};continue}
                if($entry.Length -gt 134217728L){throw 'An archive entry exceeds 128 MiB.'}
                $total+=$entry.Length
                if($total -gt 536870912L){throw 'Archive uncompressed contents exceed 512 MiB.'}
                $input=$entry.Open();$sha=[Security.Cryptography.SHA256]::Create();$bodyStream=$null
                $text=Test-TextAsset $name
                if($text){$bodyStream=New-Object IO.MemoryStream}
                try{
                    $buffer=New-Object byte[] 65536;$length=0L
                    while(($read=$input.Read($buffer,0,$buffer.Length)) -gt 0){
                        $length+=$read
                        if($length -gt $entry.Length -or $length -gt 134217728L){throw 'Archive entry exceeds its declared or supported size.'}
                        [void]$sha.TransformBlock($buffer,0,$read,$buffer,0)
                        if($text){$bodyStream.Write($buffer,0,$read)}
                    }
                    if($length -ne $entry.Length){throw 'Archive entry length does not match its directory record.'}
                    [void]$sha.TransformFinalBlock([byte[]]@(),0,0)
                    $hash=[BitConverter]::ToString($sha.Hash).Replace('-','')
                    $body=if($text){,$bodyStream.ToArray()}else{$null}
                }finally{if($bodyStream){$bodyStream.Dispose()};$sha.Dispose();$input.Dispose()}
                # A distinct key space prevents collisions with real files named *.jar!/*.
                $key=$spec.Kind+'|'+$owner.Key+'|'+(Get-HexKey $name)
                $record=[pscustomobject]@{Kind='A';Key=$key;Identity=('A|'+$key+'|'+$hash);Name=($spec.Name+'!/'+$name);PhysicalName=$physicalName;Hash=$hash;Body=$body;ArchiveType=$spec.Type;ArchiveKind=$spec.Kind;ArchiveOwner=($spec.Kind+'|'+$owner.Key);ArchiveName=$spec.Name;UseReference=$spec.UseReference}
                $records.Add($record);$identities.Add($record.Identity,$record)
            }
        }catch{throw "Cannot inspect archive $($spec.Name): $($_.Exception.Message)"}
        finally{if($archive){$archive.Dispose()};$memory.Dispose()}
    }
    return [pscustomobject]@{Records=$records.ToArray();ByIdentity=$identities}
}
