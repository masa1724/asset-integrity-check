function Expand-SnapshotArchives($Snapshot,[object[]]$Specs,[bool]$ReferenceSource=$false,[string[]]$TextExtensions) {
    $errors=New-Object 'Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    $Snapshot | Add-Member -NotePropertyName ArchiveErrors -NotePropertyValue $errors -Force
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
        $entrySelections=if($spec.PSObject.Properties['EntrySelections']){$spec.EntrySelections}else{$spec}
        $owner=$owners[0]
        $ownerKey=$spec.Kind+'|'+$owner.Key
        Write-TaskProgress 'JAR・ZIP解析' ("内部ファイルを確認しています: {0}" -f $spec.Name)
        $physicalName=if($owner.PSObject.Properties['PhysicalName']){$owner.PhysicalName}else{$owner.Name}
        if($null -eq $owner.Body){
            $message=if($owner.PSObject.Properties['CollectionError']){$owner.CollectionError}else{'内部比較に必要な本体が収集結果にありません。同じ Compare_ArchiveFiles の設定で再収集してください。'}
            $errors.Add($ownerKey,$message)
            continue
        }
        $expanded=New-Object 'Collections.Generic.List[object]'
        $memory=[IO.MemoryStream]::new([byte[]]$owner.Body,$false)
        $archive=$null
        try{
            $archive=[IO.Compression.ZipArchive]::new($memory,[IO.Compression.ZipArchiveMode]::Read,$false)
            if($archive.Entries.Count -gt 50000){throw 'アーカイブの項目数が5万件を超えています。'}
            $seen=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
            $total=0L;$entryNumber=0;$entryProgress=@{}
            foreach($entry in $archive.Entries){
                $entryNumber++
                Write-TaskProgress 'JAR・ZIP解析' ($spec.Name+'!/'+$entry.FullName) $entryNumber $archive.Entries.Count -Throttle $entryProgress
                $name=[string]$entry.FullName;$plain=$name.TrimEnd('/')
                if(-not $plain -or $name.StartsWith('/') -or $name -match '[\\:\x00-\x1f\x7f]' -or @($plain.Split('/')|Where-Object{$_ -in @('','.','..')}).Count){throw 'アーカイブ内に無効なパスがあります。'}
                $unixKind=($entry.ExternalAttributes -shr 16) -band 61440
                if($unixKind -notin @(0,32768,16384)){throw 'アーカイブ内のシンボリックリンクや特殊な項目には対応していません。'}
                if(-not $seen.Add($name)){throw 'アーカイブ内の項目名が重複しています。'}
                if($name.EndsWith('/')){if($entry.Length -ne 0){throw 'アーカイブ内のフォルダにデータが含まれています。'};continue}
                $selected=$false
                foreach($selection in $entrySelections){
                    if(Test-ArchiveEntrySelection $selection $name){$selected=$true;break}
                }
                if(-not $selected){continue}
                if($entry.Length -gt 134217728L){throw 'アーカイブ内の項目が 128 MiB を超えています。'}
                $total+=$entry.Length
                if($total -gt 536870912L){throw 'アーカイブの展開後の合計が 512 MiB を超えています。'}
                $input=$entry.Open();$sha=[Security.Cryptography.SHA256]::Create();$bodyStream=$null
                $text=Test-TextAsset $name $TextExtensions
                if($text){$bodyStream=New-Object IO.MemoryStream}
                try{
                    $buffer=New-Object byte[] 65536;$length=0L
                    while(($read=$input.Read($buffer,0,$buffer.Length)) -gt 0){
                        $length+=$read
                        if($length -gt $entry.Length -or $length -gt 134217728L){throw 'アーカイブ内の項目が宣言されたサイズまたは処理上限を超えています。'}
                        [void]$sha.TransformBlock($buffer,0,$read,$buffer,0)
                        if($text){$bodyStream.Write($buffer,0,$read)}
                    }
                    if($length -ne $entry.Length){throw 'アーカイブ内の項目の長さが管理情報と一致しません。'}
                    [void]$sha.TransformFinalBlock([byte[]]@(),0,0)
                    $hash=[BitConverter]::ToString($sha.Hash).Replace('-','')
                    $body=if($text){,$bodyStream.ToArray()}else{$null}
                }finally{if($bodyStream){$bodyStream.Dispose()};$sha.Dispose();$input.Dispose()}
                # A distinct key space prevents collisions with real files named *.jar!/*.
                $key=$spec.Kind+'|'+$owner.Key+'|'+(Get-HexKey $name)
                $record=[pscustomobject]@{Kind='A';Key=$key;Identity=('A|'+$key+'|'+$hash);Name=($spec.Name+'!/'+$name);PhysicalName=$physicalName;Hash=$hash;Body=$body;ArchiveType=$spec.Type;ArchiveKind=$spec.Kind;ArchiveOwner=$ownerKey;ArchiveName=$spec.Name;UseReference=$spec.UseReference}
                $expanded.Add($record)
            }
        }catch{
            $errors.Add($ownerKey,('内部ファイルを読み取れません。'+$_.Exception.Message))
            continue
        }
        finally{if($archive){$archive.Dispose()};$memory.Dispose()}
        $records.AddRange($expanded)
        foreach($record in $expanded){$identities.Add($record.Identity,$record)}
    }
    $Snapshot.Records=$records.ToArray()
    $Snapshot.ByIdentity=$identities
    return $Snapshot
}
