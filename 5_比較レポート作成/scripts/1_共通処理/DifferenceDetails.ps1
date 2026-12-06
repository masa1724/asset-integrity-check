# Difference calculation uses only the .NET runtime supplied with PowerShell.
if (-not ('AssetIntegrityDiff.Engine' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Net;
using System.Text;
namespace AssetIntegrityDiff {
    public sealed class Edit {
        public char Kind;
        public int LeftLine, RightLine;
        public string Text;
        public Edit(char kind, int left, int right, string text) { Kind=kind; LeftLine=left; RightLine=right; Text=text; }
    }
    public sealed class Result {
        public string Reason="";
        public int CommonPrefix;
        public int CommonSuffix;
        public List<Edit> Edits=new List<Edit>();
    }
    public static class Engine {
        public static Result Compare(string[] left, string[] right, int limit) {
            if(left==null) left=new string[0];
            if(right==null) right=new string[0];
            var result=new Result();
            if (left.Length>20000 || right.Length>20000) { result.Reason="総行数が20,000行を超えるため省略。参照ファイルを確認してください。"; return result; }
            int prefix=0, suffix=0;
            while (prefix<left.Length && prefix<right.Length && String.Equals(left[prefix],right[prefix],StringComparison.Ordinal)) prefix++;
            result.CommonPrefix=prefix;
            while (suffix<left.Length-prefix && suffix<right.Length-prefix && String.Equals(left[left.Length-suffix-1],right[right.Length-suffix-1],StringComparison.Ordinal)) suffix++;
            result.CommonSuffix=suffix;
            int n=left.Length-prefix-suffix, m=right.Length-prefix-suffix;
            if (Math.Abs(n-m)>limit) { result.Reason="差分行数が上限の"+limit+"行を超えるため省略。参照ファイルを確認してください。"; return result; }
            int offset=limit+1, work=0;
            var v=new int[2*limit+3];
            var trace=new List<int[]>();
            for (int d=0; d<=limit; d++) {
                trace.Add((int[])v.Clone());
                for (int k=-d; k<=d; k+=2) {
                    if (++work>2000000) { result.Reason="差分計算量が上限を超えるため省略。参照ファイルを確認してください。"; return result; }
                    int x=(k==-d || (k!=d && v[offset+k-1]<v[offset+k+1])) ? v[offset+k+1] : v[offset+k-1]+1;
                    int y=x-k;
                    while (x<n && y<m && String.Equals(left[prefix+x],right[prefix+y],StringComparison.Ordinal)) {
                        x++; y++;
                        if (++work>2000000) { result.Reason="差分計算量が上限を超えるため省略。参照ファイルを確認してください。"; return result; }
                    }
                    v[offset+k]=x;
                    if (x<n || y<m) continue;
                    x=n; y=m;
                    for (int depth=d; depth>=0; depth--) {
                        int[] previous=trace[depth];
                        int diagonal=x-y;
                        int previousDiagonal=(diagonal==-depth || (diagonal!=depth && previous[offset+diagonal-1]<previous[offset+diagonal+1])) ? diagonal+1 : diagonal-1;
                        int px=previous[offset+previousDiagonal], py=px-previousDiagonal;
                        while (x>px && y>py) { result.Edits.Add(new Edit(' ',prefix+x,prefix+y,left[prefix+x-1])); x--; y--; }
                        if (depth==0) break;
                        if (x==px) { result.Edits.Add(new Edit('+',0,prefix+y,right[prefix+y-1])); y--; }
                        else { result.Edits.Add(new Edit('-',prefix+x,0,left[prefix+x-1])); x--; }
                    }
                    result.Edits.Reverse();
                    return result;
                }
            }
            result.Reason="差分行数が上限の"+limit+"行を超えるため省略。参照ファイルを確認してください。";
            return result;
        }
        public static string[] HighlightLinePair(string left, string right) {
            var before = TextElements(left);
            var after = TextElements(right);
            var changes = Compare(before, after, (before.Length + after.Length) / 2);
            if (changes.Reason.Length != 0 && changes.CommonPrefix + changes.CommonSuffix == 0)
                return new[] { WebUtility.HtmlEncode(left), WebUtility.HtmlEncode(right) };

            var removed = new bool[before.Length];
            var added = new bool[after.Length];
            if (changes.Reason.Length == 0) {
                foreach (var edit in changes.Edits) {
                    if (edit.Kind == '-') removed[edit.LeftLine - 1] = true;
                    if (edit.Kind == '+') added[edit.RightLine - 1] = true;
                }
            } else {
                // Preserve the shared edges when a fine-grained diff exceeds its limit.
                for (int i = changes.CommonPrefix; i < removed.Length - changes.CommonSuffix; i++)
                    removed[i] = true;
                for (int i = changes.CommonPrefix; i < added.Length - changes.CommonSuffix; i++)
                    added[i] = true;
            }
            return new[] { HighlightRuns(before, removed, "del"), HighlightRuns(after, added, "ins") };
        }

        private static string[] TextElements(string text) {
            var elements = new List<string>();
            var iterator = StringInfo.GetTextElementEnumerator(text);
            while (iterator.MoveNext()) elements.Add(iterator.GetTextElement());
            return elements.ToArray();
        }

        private static string HighlightRuns(string[] elements, bool[] changed, string tag) {
            var output = new StringBuilder();
            for (int start = 0; start < elements.Length;) {
                int end = start + 1;
                while (end < elements.Length && changed[end] == changed[start]) end++;
                if (changed[start]) output.Append('<').Append(tag).Append('>');
                output.Append(WebUtility.HtmlEncode(String.Join("", elements, start, end - start)));
                if (changed[start]) output.Append("</").Append(tag).Append('>');
                start = end;
            }
            return output.ToString();
        }

        // Format JSON without parsing/re-serializing numbers or changing string escapes.
        public static string FormatJson(string text) {
            var output=new StringBuilder();
            bool quoted=false, escaped=false;
            int depth=0;
            for (int i=0; i<text.Length; i++) {
                char c=text[i];
                if (quoted) { output.Append(c); if (escaped) escaped=false; else if(c=='\\') escaped=true; else if(c=='"') quoted=false; continue; }
                if (Char.IsWhiteSpace(c)) continue;
                if (c=='"') { quoted=true; output.Append(c); continue; }
                if (c=='{' || c=='[') {
                    output.Append(c); depth++;
                    int next=i+1; while(next<text.Length && Char.IsWhiteSpace(text[next])) next++;
                    if(next<text.Length && ((c=='{' && text[next]=='}') || (c=='[' && text[next]==']'))) { output.Append(text[next]); i=next; depth--; }
                    else output.Append('\n').Append(' ',depth*2);
                } else if(c=='}' || c==']') { depth--; output.Append('\n').Append(' ',depth*2).Append(c); }
                else if(c==',') output.Append(',').Append('\n').Append(' ',depth*2);
                else if(c==':') output.Append(": ");
                else output.Append(c);
            }
            return output.ToString();
        }
    }
}
'@
}

function New-DifferenceSource([string]$Name,[string]$DisplayName,$Snapshot,$Assets,[string[]]$Scopes,[bool]$FileDirectoriesCollected=$false) {
    $groups=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    $metadata=New-Object 'Collections.Generic.List[object]'
    foreach($record in $Snapshot.Records) {
        if($record.Kind -eq 'I'){$metadata.Add(([Text.Encoding]::Unicode.GetString($record.Body)|ConvertFrom-Json));continue}
        $kind=if($record.Kind -in @('M','T','L')){'M'}else{$record.Kind}
        $key=$kind+'|'+$record.Key
        if(-not $groups.ContainsKey($key)){$groups[$key]=New-Object 'Collections.Generic.List[object]'}
        $groups[$key].Add($record)
    }
    return [pscustomobject]@{Name=$Name;DisplayName=$DisplayName;Snapshot=$Snapshot;Assets=$Assets;Scopes=$Scopes;Groups=$groups;Metadata=$metadata.ToArray();Policies=(Get-SnapshotAssetPolicies $Snapshot);FileDirectoriesCollected=$FileDirectoriesCollected}
}

function Assert-DifferenceDirectory([string]$Path) {
    if(Test-Path -LiteralPath $Path) {
        $item=Get-Item -LiteralPath $Path -Force
        if(-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'Difference output must be a regular directory.'}
    }
}

function Get-DifferenceSourceHint($Source,[string]$Kind,[string]$Name) {
    $slash=$Name.IndexOf('/');$id=if($slash -ge 0){$Name.Substring(0,$slash)}else{''};$within=if($slash -ge 0){$Name.Substring($slash+1)}else{$Name}
    foreach($info in $Source.Metadata) {
        if($info.Type -eq 'LocalSource' -and $info.Id -ceq $id -and (($Kind -eq 'F' -and $info.Scope -eq 'files') -or ($Kind -in @('S','Z') -and $info.Scope -eq 's3'))){return ([string]$info.SourcePath).TrimEnd('\','/')+'/'+$within}
        if($info.Type -eq 'Environment'){
            if($Kind -in @('D','M')){return ([string]$info.Server)+' / '+$info.Database+' / '+$Name}
            $roots=if($Kind -in @('F','R')){$info.FileRoots}else{$info.S3Roots}
            if($roots -and $roots.PSObject.Properties[$id]){return ([string]$roots.$id).TrimEnd('/')+'/'+$within}
        }
    }
    return $Source.DisplayName+' / '+$Name
}

function Read-DifferenceText([byte[]]$Bytes) {
    $encoding=New-Object Text.UTF8Encoding $false,$true;$offset=0;$label='UTF-8 / BOMなし'
    if($Bytes.Length -ge 4 -and $Bytes[0] -eq 255 -and $Bytes[1] -eq 254 -and $Bytes[2] -eq 0 -and $Bytes[3] -eq 0){$encoding=New-Object Text.UTF32Encoding $false,$false,$true;$offset=4;$label='UTF-32LE / BOMあり'}
    elseif($Bytes.Length -ge 4 -and $Bytes[0] -eq 0 -and $Bytes[1] -eq 0 -and $Bytes[2] -eq 254 -and $Bytes[3] -eq 255){$encoding=New-Object Text.UTF32Encoding $true,$false,$true;$offset=4;$label='UTF-32BE / BOMあり'}
    elseif($Bytes.Length -ge 3 -and $Bytes[0] -eq 239 -and $Bytes[1] -eq 187 -and $Bytes[2] -eq 191){$offset=3;$label='UTF-8 / BOMあり'}
    elseif($Bytes.Length -ge 2 -and $Bytes[0] -eq 255 -and $Bytes[1] -eq 254){$encoding=New-Object Text.UnicodeEncoding $false,$false,$true;$offset=2;$label='UTF-16LE / BOMあり'}
    elseif($Bytes.Length -ge 2 -and $Bytes[0] -eq 254 -and $Bytes[1] -eq 255){$encoding=New-Object Text.UnicodeEncoding $true,$false,$true;$offset=2;$label='UTF-16BE / BOMあり'}
    $text=$encoding.GetString($Bytes,$offset,$Bytes.Length-$offset)
    if($text.IndexOf([char]0) -ge 0){throw 'NUL character in text.'}
    $crlf=[regex]::Matches($text,"`r`n").Count;$lf=[regex]::Matches($text,'(?<!\r)\n').Count;$cr=[regex]::Matches($text,'\r(?!\n)').Count
    $note=$label+' / CRLF='+$crlf+' / LF='+$lf+' / CR='+$cr+' / 末尾改行='+$(if($text.EndsWith("`n") -or $text.EndsWith("`r")){'あり'}else{'なし'})
    return [pscustomobject]@{Text=$text;Note=$note}
}

function Get-DifferenceFileName([string]$Key,[string]$Name,[string]$Extension,[int]$MaxLength) {
    $kind=$Key.Substring(0,1)
    $hash=Get-ContentHash ([Text.Encoding]::UTF8.GetBytes($Key))
    $suffix='-'+$hash+$Extension
    $nameLength=$MaxLength-$suffix.Length-2
    if($nameLength -le 0){return $kind+$suffix}

    if($kind -in @('D','M')){
        if($Name -cmatch '\A(?:table:|sequence:)?\[((?:[^\]]|\]\])*)\]\.\[((?:[^\]]|\]\])*)\]\z'){
            $label=$Matches[1].Replace(']]',']')+'.'+$Matches[2].Replace(']]',']')
        }else{
            $label=$Name -creplace '\A(?:table:|sequence:)',''
        }
    }else{
        $label=$Name.TrimEnd('/').Split('/')[-1]
    }
    $label=($label -replace '[<>:"/\\|?*\x00-\x1F]','_').Trim(' ','.')
    if($label.Length -gt $nameLength){
        if([char]::IsHighSurrogate($label[$nameLength-1])){$nameLength--}
        $label=$label.Substring(0,$nameLength).TrimEnd(' ','.')
    }
    if(-not $label){return $kind+$suffix}
    return $kind+'-'+$label+$suffix
}

function Get-DifferenceContent($Details,$Source,[string]$Key,[string]$Name,[string]$SourceName) {
    if(-not $Source.Assets.ContainsKey($Key)){return [pscustomobject]@{Id='';Lines=[string[]]@();Note='（なし）';CanDiff=$true;Missing=$true;Decompiled=$false}}
    $kind=$Key.Substring(0,1);$records=$Source.Groups[$Key];$text='';$note='';$canDiff=$true;$raw=$null;$decompiled=$false
    $fileKey=$Key
    if($kind -in @('F','S','A') -and $Name -cne $records[0].Name){$fileKey+='|'+$Name}
    $cacheKey=$Source.Name+'|'+$fileKey
    if($Details.Cache.ContainsKey($cacheKey)){return $Details.Cache[$cacheKey]}
    $hintKind=if($kind -eq 'A'){$records[0].ArchiveKind}else{$kind}
    $extension='.txt';$hint=Get-DifferenceSourceHint $Source $hintKind $records[0].Name
    if($kind -eq 'D') {
        $text=[AssetIntegrityDiff.Engine]::FormatJson([Text.Encoding]::Unicode.GetString($records[0].Body));$extension='.json';$note='DDLの構造化定義'
    } elseif($kind -eq 'M') {
        $map=@($records|Where-Object{$_.Kind -eq 'L'})[0];$metadata=[Text.Encoding]::Unicode.GetString($map.Body)|ConvertFrom-Json
        $rows=New-Object 'Collections.Generic.List[string]'
        foreach($record in $records){
            if($record.Kind -ne 'M'){continue}
            $row=[Text.Encoding]::Unicode.GetString($record.Body);$tokens=@{}
            foreach($match in [regex]::Matches($row,'"(c[0-9]+)":("(?:[^"\\]|\\.)*"|-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?|true|false|null)')){$tokens[$match.Groups[1].Value]=$match.Groups[2].Value}
            $properties=@(foreach($column in $metadata.columns){if(-not $tokens.ContainsKey($column.alias)){throw 'DML column map does not match row content.'};([string]$column.name|ConvertTo-Json -Compress)+':'+$tokens[$column.alias]})
            $rows.Add('{'+($properties -join ',')+'}')
        }
        $sorted=[string[]]$rows.ToArray();[Array]::Sort($sorted,[StringComparer]::Ordinal)
        $columns=@($metadata.columns|ForEach-Object{[string]$_.name|ConvertTo-Json -Compress}) -join ','
        $lines=New-Object 'Collections.Generic.List[string]';$lines.Add('{"columns":['+$columns+'],"rows":[')
        for($i=0;$i -lt $sorted.Length;$i++){$lines.Add($sorted[$i]+$(if($i -lt $sorted.Length-1){','}else{''}))};$lines.Add(']}')
        $text=$lines -join "`n";$extension='.json';$note='DMLは行を文字列順に整列。行番号は整列後のJSON上の位置'
    } elseif($kind -eq 'Z') {
        $text='0byte・末尾 / オブジェクトが存在します。';$note='S3マーカーの存在'
    } elseif($kind -eq 'R') {
        $text='フォルダが存在します。'+"`n"+'収集元: '+$hint;$note='フォルダの有無'
    } elseif($kind -in @('F','S') -and $SourceName -match '(?i)\.(jar|zip)\z' -and $null -ne $records[0].Body) {
        $text='アーカイブ本体のハッシュに差分があります。内部ファイルの比較結果を確認してください。'+"`n"+'収集元: '+$hint
        $canDiff=$false;$note='アーカイブ本体のバイト列差分。内部ファイルは !/ を含む行で比較します。'
    } elseif($kind -ceq 'A' -and $SourceName -match '(?i)\.jar\z' -and $Name.EndsWith('.class',[StringComparison]::OrdinalIgnoreCase)) {
        try{
            $text=Get-JavaClassDecompilation $Details $Source $records[0]
            $note='Eclipseプラグイン同梱のCFRで復元したJavaコード'
            $decompiled=$true
        }catch{
            $note=$_.Exception.Message
            $canDiff=$false
            $text=$note+"`n"+'収集元: '+$hint+"`n"+'SHA-256: '+$Source.Assets[$Key].Hash
        }
    } elseif($null -eq $records[0].Body) {
        $text='本文は収集していません（ハッシュのみ）。元のファイルを直接参照してください。'+"`n"+'収集元: '+$hint+"`n"+'SHA-256: '+$Source.Assets[$Key].Hash
        $canDiff=$false;$note='本文未収集（ハッシュのみ）。参照ファイルの案内に従って原本を確認してください。'
    } else {
        # Keep the .txt suffix for view-only copies, including exported scripts.
        $raw=$records[0].Body
        if($raw.Length -gt 1048576){$canDiff=$false;$note='本文が1MiBを超えるため省略。参照ファイルを確認してください。'}
        else{try{$decoded=Read-DifferenceText $raw;$text=$decoded.Text;$note=$decoded.Note}catch{$canDiff=$false;$note='文字コードを判別できないため省略。参照ファイルを適切な文字コードで開いてください。'}}
    }
    $file=Get-DifferenceFileName $fileKey $records[0].Name $extension 160
    $id='source-'+(Get-ContentHash ([Text.Encoding]::UTF8.GetBytes($cacheKey)))
    if($text.Length -gt 1048576){$canDiff=$false;$note='本文が1MiBを超えるため省略。参照ファイルを確認してください。'}
    $lines=[string[]]@()
    if($canDiff -and $text.Length){$lines=[string[]][regex]::Split($text,"`r`n|`n|`r")}
    if($lines.Length -and ($text.EndsWith("`n") -or $text.EndsWith("`r"))){$lines=[string[]]@($lines|Select-Object -First ($lines.Length-1))}
    $result=[pscustomobject]@{
        Id=$id;File=$file;Text=$text;Raw=$raw;Lines=$lines;Note=$note;CanDiff=$canDiff;Missing=$false;Decompiled=$decompiled
    }
    $Details.Cache[$cacheKey]=$result
    return $result
}

function Get-DifferenceContext([string[]]$Lines,[int]$LeftStart,[int]$RightStart,[int]$Count) {
    for($i=0;$i -lt $Count;$i++){
        $line=$Lines[$LeftStart+$i]
        if($line.Length -gt 200){
            $length=if([char]::IsHighSurrogate($line[199])){199}else{200}
            $line=$line.Substring(0,$length)+'…'
        }
        [pscustomobject]@{LeftLine=$LeftStart+$i+1;RightLine=$RightStart+$i+1;Text=$line}
    }
}

function New-DifferenceReport([object[]]$Rows,[object[]]$Sources,[string]$ReportDirectory,[int]$MaxLines=200,$EclipseFolder,[string]$ConfigDirectory) {
    if($MaxLines -lt 1 -or $MaxLines -gt 2000){throw 'Compare_DiffMaxLines must be an integer from 1 to 2000.'}
    $reportPath=[IO.Path]::GetFullPath($ReportDirectory)
    Assert-DifferenceDirectory $reportPath
    $details=[pscustomobject]@{
        Root=$reportPath;Rows=(New-Object 'Collections.Generic.List[object]')
        Cache=(New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal))
        EclipseFolder=$EclipseFolder;ConfigDirectory=$ConfigDirectory;Cfr=$null;CfrJar=$null;ClassInput=$null
        ClassArchives=(New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal))
    }
    try {
        foreach($asset in $Rows){
            $sourceName=if($asset.PSObject.Properties['SourceName']){$asset.SourceName}else{$asset.Name}
            $assetName=if($asset.PSObject.Properties['AssetName']){$asset.AssetName}else{$asset.Name}
            if($asset.PSObject.Properties['Participants']){
                if($asset.Status -ne '不一致'){continue}
                $available=@($Sources|Where-Object{$_.Name -cin $asset.Participants})
                $targetKey=$asset.TargetKey;$referenceKey=$asset.ReferenceKey
            }else{
                $skipReference=$asset.PSObject.Properties['UseReference'] -and -not $asset.UseReference
                $directoryRow=$asset.Key.StartsWith('R|',[StringComparison]::Ordinal)
                $available=@($Sources|Where-Object{$asset.Scope -in $_.Scopes -and (-not $skipReference -or $_.Name -cne 'LOCAL') -and (-not $directoryRow -or $_.FileDirectoriesCollected) -and (Test-AssetInCollectionScope $_.Policies $asset.Scope $sourceName)})
                $targetKey=$asset.Key;$referenceKey=$asset.Key
            }
            if($available.Count -lt 2){continue}
            $ownerKey=if($asset.PSObject.Properties['OwnerKey']){$asset.OwnerKey}else{$targetKey}
            $basis=$available[0]
            $basisKey=if($basis.Name -ceq 'LOCAL'){$referenceKey}else{$targetKey}
            $plannedDirectory=$basis.Name -ceq 'LOCAL' -and $targetKey.StartsWith('R|',[StringComparison]::Ordinal) -and $asset.PSObject.Properties['Participants']
            $basisHash=if($plannedDirectory){$asset.Reference}elseif($basis.Assets.ContainsKey($basisKey)){$basis.Assets[$basisKey].Hash}else{'（なし）'}
            foreach($target in @($available|Select-Object -Skip 1)){
                $targetHash=if($plannedDirectory){$asset.EnvironmentHashes[$target.Name]}elseif($target.Assets.ContainsKey($targetKey)){$target.Assets[$targetKey].Hash}else{'（なし）'}
                if($basisHash -ceq $targetHash){continue}
                $left=if($plannedDirectory){
                    $text=if($basisHash -ceq '（あり）'){'配布予定のフォルダです。'}else{'配布予定にないフォルダです。'}
                    [pscustomobject]@{Id='';Lines=[string[]]@($text);Note=$text;CanDiff=$true;Missing=$false;Decompiled=$false}
                }else{
                    Get-DifferenceContent $details $basis $basisKey $assetName $sourceName
                }
                $right=Get-DifferenceContent $details $target $targetKey $assetName $sourceName
                $type=if('（なし）' -cin @($basisHash,$targetHash)){'presence'}else{'modified'}
                $common=@{
                    Key=$asset.Key;TargetKey=$targetKey;OwnerKey=$ownerKey;AssetName=$assetName;OwnerName=$sourceName
                    Category=$asset.Category;Name=$asset.Name;Type=$type;Basis=$basis.DisplayName;Target=$target.DisplayName
                    BasisId=$basis.Name;TargetId=$target.Name;LeftReference=$left.Id;RightReference=$right.Id
                    BlockIndex=-1;ShowLineNumbers=$targetKey -cnotmatch '^[RZ]\|'
                }
                $reason='';$edits=$null
                if(-not $left.CanDiff -or -not $right.CanDiff){$reason=@($left,$right|Where-Object{-not $_.CanDiff}|ForEach-Object{$_.Note}|Select-Object -Unique) -join "`n"}
                else{$edits=[AssetIntegrityDiff.Engine]::Compare([string[]]$left.Lines,[string[]]$right.Lines,$MaxLines);$reason=$edits.Reason;if(-not $reason -and @($edits.Edits|Where-Object{$_.Kind -ne ' ' -and $_.Text.Length -gt 200}).Count){$reason='変更行が200文字を超えるため省略。参照ファイルを確認してください。'}}
                if($details.Rows.Count -ge 2000){$reason='この回の詳細表示が2,000行に達したため省略。参照ファイルを確認してください。'}
                if($reason -or -not @($edits.Edits|Where-Object{$_.Kind -ne ' '}).Count){
                    if(-not $reason){
                        $reason=if($left.Missing -or $right.Missing){'資材の有無の差分。存在する側の参照ファイルを確認してください。'}
                        elseif($left.Decompiled -and $right.Decompiled){'classのハッシュに差分があります。CFRの逆コンパイル結果は一致しています。'}
                        else{'改行コード・BOM等のバイト列の差分。参照ファイルを確認してください。'}
                    }
                    $row=$common.Clone();$row.Position=$reason;$row.Left=$left.Note;$row.Right=$right.Note;$details.Rows.Add([pscustomobject]$row);continue
                }
                $blocks=New-Object 'Collections.Generic.List[object]';$current=$null
                $leftLine=$rightLine=$edits.CommonPrefix
                foreach($edit in $edits.Edits){
                    if($edit.Kind -eq ' '){$current=$null;$leftLine++;$rightLine++;continue}
                    if($null -eq $current){
                        $current=@{Left=(New-Object 'Collections.Generic.List[object]');Right=(New-Object 'Collections.Generic.List[object]');LeftStart=$leftLine;RightStart=$rightLine}
                        $blocks.Add($current)
                    }
                    if($edit.Kind -eq '-'){$current.Left.Add($edit);$leftLine++}else{$current.Right.Add($edit);$rightLine++}
                }
                :detailBlocks for($i=0;$i -lt $blocks.Count;$i++){
                    $block=$blocks[$i]
                    $count=[Math]::Max($block.Left.Count,$block.Right.Count)
                    $beforeLines=@();$afterLines=@()
                    if($type -eq 'modified' -and $common.ShowLineNumbers){
                        $leftEnd=$block.LeftStart+$block.Left.Count
                        $rightEnd=$block.RightStart+$block.Right.Count
                        $previousEnd=if($i -gt 0){$blocks[$i-1].LeftStart+$blocks[$i-1].Left.Count}else{0}
                        $nextStart=if($i+1 -lt $blocks.Count){$blocks[$i+1].LeftStart}else{$left.Lines.Length}
                        $beforeCount=[Math]::Min(3,$block.LeftStart-$previousEnd)
                        $afterCount=[Math]::Min(3,$nextStart-$leftEnd)
                        $beforeLines=@(Get-DifferenceContext $left.Lines ($block.LeftStart-$beforeCount) ($block.RightStart-$beforeCount) $beforeCount)
                        $afterLines=@(Get-DifferenceContext $left.Lines $leftEnd $rightEnd $afterCount)
                    }
                    for($offset=0;$offset -lt $count;$offset+=3){
                        if($details.Rows.Count -ge 2000){$row=$common.Clone();$row.Position='この回の詳細表示が2,000行に達したため省略。参照ファイルを確認してください。';$row.Left=$left.Note;$row.Right=$right.Note;$details.Rows.Add([pscustomobject]$row);break detailBlocks}
                        $row=$common.Clone()
                        $row.BlockIndex=$i
                        $row.StartBlock=$offset -eq 0
                        $row.HasContext=$beforeLines.Count -gt 0 -or $afterLines.Count -gt 0
                        $row.Before=@(if($row.StartBlock){$beforeLines})
                        $row.After=@(if($offset+3 -ge $count){$afterLines})
                        $row.LeftEdits=@($block.Left | Select-Object -Skip $offset -First 3)
                        $row.RightEdits=@($block.Right | Select-Object -Skip $offset -First 3)
                        $row.PairLines=$type -eq 'modified' -and $common.ShowLineNumbers -and $block.Left.Count -eq $block.Right.Count
                        $details.Rows.Add([pscustomobject]$row)
                    }
                }
            }
        }
        return $details
    }finally{
        foreach($archive in $details.ClassArchives.Values){$archive.Dispose()}
        if($details.ClassInput){[IO.File]::Delete($details.ClassInput)}
        if($details.CfrJar){[IO.File]::Delete($details.CfrJar)}
    }
}

function Write-DifferenceIndexLinks($Writer,$Entries) {
    foreach($entry in $Entries){
        $pair=$entry.Pair
        $target=[Net.WebUtility]::HtmlEncode($pair.TargetId)
        $category=[Net.WebUtility]::HtmlEncode($pair.Category)
        $comparison=[Net.WebUtility]::HtmlEncode($pair.Basis+' → '+$pair.Target)
        $Writer.WriteLine('<li class="index-item" data-env="'+$target+'" data-category="'+$category+'" data-type="'+$pair.Type+'" data-query="'+$entry.Title+' '+$entry.Comparison+'"><a href="#'+$entry.Anchor+'">'+$comparison+'<small>'+$category+' · '+$entry.TypeLabel+'</small></a></li>')
    }
}

function Write-DifferenceContextHtml($Writer,$Lines,[string]$ContextId) {
    foreach($line in $Lines){
        $text=[Net.WebUtility]::HtmlEncode($line.Text)
        $Writer.WriteLine('<tr class="context-line" data-context="'+$ContextId+'" hidden="hidden"><td class="diff-number">'+$line.LeftLine+'</td><td><pre>'+$text+'</pre></td><td class="diff-number">'+$line.RightLine+'</td><td><pre>'+$text+'</pre></td></tr>')
    }
}

function Write-DifferenceHtmlRow($Writer,$Block,[string]$Anchor) {
    if($Block.BlockIndex -lt 0){
        $message=[Net.WebUtility]::HtmlEncode($Block.Position)
        $Writer.WriteLine('<tr class="diff-note"><td colspan="4"><pre>'+$message+'</pre></td></tr>')
        if($Block.Left -or $Block.Right){
            $left=[Net.WebUtility]::HtmlEncode($Block.Left)
            $right=[Net.WebUtility]::HtmlEncode($Block.Right)
            $Writer.WriteLine('<tr class="diff-info"><td colspan="2"><pre>'+$left+'</pre></td><td colspan="2"><pre>'+$right+'</pre></td></tr>')
        }
        return
    }

    $contextId=$Anchor+'-context-'+$Block.BlockIndex
    if($Block.StartBlock -and $Block.HasContext){
        $Writer.WriteLine('<tr class="context-control"><td colspan="4"><button type="button" data-context-toggle="'+$contextId+'" aria-expanded="false">前後の行を表示</button></td></tr>')
    }
    Write-DifferenceContextHtml $Writer $Block.Before $contextId
    $count=[Math]::Max($Block.LeftEdits.Count,$Block.RightEdits.Count)
    for($i=0;$i -lt $count;$i++){
        $leftNumber='';$rightNumber='';$leftText='';$rightText=''
        if($i -lt $Block.LeftEdits.Count){
            $left=$Block.LeftEdits[$i];$leftText=$left.Text
            if($Block.ShowLineNumbers){$leftNumber=$left.LeftLine}
        }
        if($i -lt $Block.RightEdits.Count){
            $right=$Block.RightEdits[$i];$rightText=$right.Text
            if($Block.ShowLineNumbers){$rightNumber=$right.RightLine}
        }
        if($Block.StartBlock -and $i -eq 0 -and $Block.Type -eq 'presence'){
            if(-not $Block.LeftEdits.Count){$leftText='（なし）'}
            if(-not $Block.RightEdits.Count){$rightText='（なし）'}
        }
        if($Block.PairLines){$leftHtml,$rightHtml=[AssetIntegrityDiff.Engine]::HighlightLinePair($leftText,$rightText)}
        else{$leftHtml=[Net.WebUtility]::HtmlEncode($leftText);$rightHtml=[Net.WebUtility]::HtmlEncode($rightText)}
        $leftStyle=if($i -lt $Block.LeftEdits.Count){'diff-removed'}else{'diff-blank'}
        $rightStyle=if($i -lt $Block.RightEdits.Count){'diff-added'}else{'diff-blank'}
        $rowStyle=if($i -eq 0 -and $Block.StartBlock -and -not $Block.HasContext){'change-line block-start'}else{'change-line'}
        $Writer.WriteLine('<tr class="'+$rowStyle+'"><td class="diff-number '+$leftStyle+'">'+$leftNumber+'</td><td class="'+$leftStyle+'"><pre>'+$leftHtml+'</pre></td><td class="diff-number '+$rightStyle+'">'+$rightNumber+'</td><td class="'+$rightStyle+'"><pre>'+$rightHtml+'</pre></td></tr>')
    }
    Write-DifferenceContextHtml $Writer $Block.After $contextId
}

function Write-DifferenceHtml($Details) {
    $links=New-Object 'Collections.Generic.Dictionary[string,string]' ([StringComparer]::Ordinal)
    $anchors=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $entries=@(foreach($group in ($Details.Rows | Group-Object -CaseSensitive -Property { $_.Key+'|'+$_.TargetId })){
        $pair=$group.Group[0]
        $anchor='diff-'+(Get-ContentHash ([Text.Encoding]::UTF8.GetBytes($group.Name))).Substring(0,16).ToLowerInvariant()
        if(-not $anchors.Add($anchor)){throw 'Duplicate HTML difference anchor.'}
        $links.Add($group.Name,$anchor)
        [pscustomobject]@{
            Anchor=$anchor;Pair=$pair;Rows=$group.Group;Title=[Net.WebUtility]::HtmlEncode($pair.Name)
            Comparison=[Net.WebUtility]::HtmlEncode($pair.Category+' '+$pair.Basis+' → '+$pair.Target)
            TypeLabel=if($pair.Type -eq 'presence'){'片側のみ'}else{'内容変更'}
        }
    })
    $template=[IO.File]::ReadAllText((Join-Path $PSScriptRoot 'DifferenceReport.html'))
    $sections=[regex]::Split($template,'<!-- (?:ENVIRONMENTS|CATEGORIES|INDEX|DIFFERENCES|REFERENCES) -->')
    $templateMarker='<main data-report="template">'
    if($sections.Count -ne 6 -or -not $sections[0].Contains($templateMarker)){throw 'The difference HTML template is invalid.'}
    $reportState=if($entries.Count){'generated'}else{'empty'}

    $file=Join-Path $Details.Root 'diff.html'
    $stream=[IO.File]::Open($file,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    $writer=New-Object IO.StreamWriter ($stream,(New-Object Text.UTF8Encoding $false))
    try{
        $writer.Write($sections[0].Replace($templateMarker,('<main data-report="'+$reportState+'">')))
        foreach($id in @($entries | ForEach-Object {$_.Pair.TargetId} | Sort-Object -Unique)){
            $writer.WriteLine('<option>'+[Net.WebUtility]::HtmlEncode($id)+'</option>')
        }
        $writer.Write($sections[1])
        foreach($category in @($entries | ForEach-Object {$_.Pair.Category} | Sort-Object -Unique)){
            $writer.WriteLine('<option>'+[Net.WebUtility]::HtmlEncode($category)+'</option>')
        }
        $writer.Write($sections[2])
        foreach($owner in ($entries | Group-Object -CaseSensitive -Property {$_.Pair.OwnerKey})){
            $pair=$owner.Group[0].Pair
            $archive=$owner.Group.Where({$_.Pair.TargetKey -cne $_.Pair.OwnerKey},'First').Count -gt 0
            $groupName=if($archive){$pair.OwnerName}else{$pair.AssetName}
            $writer.WriteLine('<li class="index-group"><details open="open"><summary>'+[Net.WebUtility]::HtmlEncode($groupName)+'</summary><ul>')
            if($archive){
                $assets=@($owner.Group | Group-Object -CaseSensitive -Property {$_.Pair.TargetKey})
                foreach($asset in $assets | Sort-Object @{Expression={$_.Name -cne $owner.Name}},@{Expression={$_.Group[0].Pair.AssetName}}){
                    $label=if($asset.Name -ceq $owner.Name){'本体'}else{$asset.Group[0].Pair.AssetName.Substring($groupName.Length+2)}
                    $writer.WriteLine('<li class="index-group"><details open="open"><summary>'+[Net.WebUtility]::HtmlEncode($label)+'</summary><ul>')
                    Write-DifferenceIndexLinks $writer $asset.Group
                    $writer.WriteLine('</ul></details></li>')
                }
            }else{Write-DifferenceIndexLinks $writer $owner.Group}
            $writer.WriteLine('</ul></details></li>')
        }
        $writer.Write($sections[3])
        foreach($entry in $entries){
            $pair=$entry.Pair
            $target=[Net.WebUtility]::HtmlEncode($pair.TargetId)
            $writer.WriteLine('<article class="entry" id="'+$entry.Anchor+'" data-env="'+$target+'" data-case="'+$entry.Title+' · '+$target+'"><header><h2>'+$entry.Title+'</h2><p>'+$entry.Comparison+' · '+$entry.TypeLabel+'</p></header>')
            $writer.WriteLine('<table class="diff-table"><colgroup><col class="line-column"/><col/></colgroup><colgroup><col class="line-column"/><col/></colgroup><thead><tr><th colspan="2" scope="colgroup">比較基準 <span>'+[Net.WebUtility]::HtmlEncode($pair.Basis)+'</span></th><th colspan="2" scope="colgroup">比較先 <span>'+[Net.WebUtility]::HtmlEncode($pair.Target)+'</span></th></tr></thead><tbody>')
            foreach($block in $entry.Rows){
                Write-DifferenceHtmlRow $writer $block $entry.Anchor
            }
            $writer.WriteLine('</tbody></table><div class="sources">')
            foreach($side in @(@('比較基準',$pair.BasisId,$pair.LeftReference),@('比較先',$pair.TargetId,$pair.RightReference))){
                if(-not $side[2]){continue}
                $environment=[Net.WebUtility]::HtmlEncode($side[1])
                $writer.WriteLine('<details class="source" data-ref="'+$side[2]+'" data-environment="'+$environment+'"><summary>'+$side[0]+'の全文・参照情報（'+$environment+'）</summary><div class="preview"></div><button type="button" data-download="'+$side[2]+'">参照ファイルを保存</button></details>')
            }
            $writer.WriteLine('</div><a class="return" href="#index">差分一覧へ戻る</a></article>')
        }
        $writer.Write($sections[4])
        foreach($attachment in $Details.Cache.Values){
            $name=[Net.WebUtility]::HtmlEncode($attachment.File)
            $writer.Write('<script type="application/octet-stream" id="'+$attachment.Id+'" data-filename="'+$name+'">')
            [byte[]]$bytes=if($null -ne $attachment.Raw){,$attachment.Raw}else{,([Text.Encoding]::UTF8.GetBytes($attachment.Text))}
            for($offset=0;$offset -lt $bytes.Length;$offset+=49152){
                $writer.Write([Convert]::ToBase64String($bytes,$offset,[Math]::Min(49152,$bytes.Length-$offset)))
            }
            $writer.WriteLine('</script>')
            $preview=if($attachment.Text.Length -le 1048576 -and ($attachment.CanDiff -or $attachment.Text.Length)){
                $encodedText=[Net.WebUtility]::HtmlEncode($attachment.Text)
                if($attachment.CanDiff){'<pre data-line-count="'+$attachment.Lines.Length+'"><span>'+$encodedText+'</span></pre>'}
                else{'<pre>'+$encodedText+'</pre>'}
            }else{'<p>'+[Net.WebUtility]::HtmlEncode($attachment.Note)+'</p>'}
            $writer.WriteLine('<template id="preview-'+$attachment.Id+'">'+$preview+'</template>')
        }
        $writer.Write($sections[5])
    }finally{$writer.Dispose()}
    return ,$links
}
. (Join-Path $PSScriptRoot 'AssetPolicies.ps1')
. (Join-Path $PSScriptRoot 'JavaClassDetails.ps1')
