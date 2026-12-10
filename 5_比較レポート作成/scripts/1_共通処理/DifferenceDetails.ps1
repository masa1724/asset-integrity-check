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
        public bool Exact;
        public int CommonPrefix;
        public int CommonSuffix;
        public List<Edit> Edits=new List<Edit>();
    }
    public static class Engine {
        public static Result Compare(string[] left, string[] right) {
            var result=CompareWithinBudget(left,right,Int32.MaxValue);
            if (!result.Exact) AddAnchoredEdits(result,left,right);
            return result;
        }

        private static Result CompareWithinBudget(string[] left, string[] right, int limit) {
            if(left==null) left=new string[0];
            if(right==null) right=new string[0];
            var result=new Result();
            int prefix=0, suffix=0;
            while (prefix<left.Length && prefix<right.Length && String.Equals(left[prefix],right[prefix],StringComparison.Ordinal)) prefix++;
            result.CommonPrefix=prefix;
            while (suffix<left.Length-prefix && suffix<right.Length-prefix && String.Equals(left[left.Length-suffix-1],right[right.Length-suffix-1],StringComparison.Ordinal)) suffix++;
            result.CommonSuffix=suffix;
            int n=left.Length-prefix-suffix, m=right.Length-prefix-suffix;
            if (Math.Abs(n-m)>limit) return result;
            if (n==0 || m==0) {
                AddGap(result.Edits,left,right,prefix,prefix,prefix+n,prefix+m);
                result.Exact=true;
                return result;
            }
            const int workLimit=2000000;
            // The work budget bounds the number of diagonals needed by the exact search.
            int distanceLimit=(int)Math.Min(Math.Min((long)limit,(long)n+m),Math.Sqrt(2.0*workLimit));
            int offset=distanceLimit+1, work=0;
            var v=new int[2*distanceLimit+3];
            var trace=new List<int[]>();
            for (int d=0; d<=distanceLimit; d++) {
                // Save only the active diagonals, even when the configured limit is very large.
                var previousDiagonals=new int[2*d+3];
                Array.Copy(v,offset-d-1,previousDiagonals,0,previousDiagonals.Length);
                trace.Add(previousDiagonals);
                for (int k=-d; k<=d; k+=2) {
                    if (++work>workLimit) return result;
                    int x=(k==-d || (k!=d && v[offset+k-1]<v[offset+k+1])) ? v[offset+k+1] : v[offset+k-1]+1;
                    int y=x-k;
                    while (x<n && y<m && String.Equals(left[prefix+x],right[prefix+y],StringComparison.Ordinal)) {
                        x++; y++;
                        if (++work>workLimit) return result;
                    }
                    v[offset+k]=x;
                    if (x<n || y<m) continue;
                    x=n; y=m;
                    for (int depth=d; depth>=0; depth--) {
                        int[] previous=trace[depth];
                        int previousOffset=depth+1;
                        int diagonal=x-y;
                        int previousDiagonal=(diagonal==-depth || (diagonal!=depth && previous[previousOffset+diagonal-1]<previous[previousOffset+diagonal+1])) ? diagonal+1 : diagonal-1;
                        int px=previous[previousOffset+previousDiagonal], py=px-previousDiagonal;
                        while (x>px && y>py) { result.Edits.Add(new Edit(' ',prefix+x,prefix+y,left[prefix+x-1])); x--; y--; }
                        if (depth==0) break;
                        if (x==px) { result.Edits.Add(new Edit('+',0,prefix+y,right[prefix+y-1])); y--; }
                        else { result.Edits.Add(new Edit('-',prefix+x,0,left[prefix+x-1])); x--; }
                    }
                    result.Edits.Reverse();
                    result.Exact=true;
                    return result;
                }
            }
            return result;
        }

        private static Dictionary<string,int> UniqueLinePositions(string[] lines,int start,int end) {
            var positions=new Dictionary<string,int>(StringComparer.Ordinal);
            for (int i=start; i<end; i++) positions[lines[i]]=positions.ContainsKey(lines[i]) ? -1 : i;
            return positions;
        }

        private static void AddAnchoredEdits(Result result,string[] left,string[] right) {
            int start=result.CommonPrefix, leftEnd=left.Length-result.CommonSuffix, rightEnd=right.Length-result.CommonSuffix;
            var leftPositions=UniqueLinePositions(left,start,leftEnd);
            var rightPositions=UniqueLinePositions(right,start,rightEnd);
            var leftAnchors=new List<int>();
            var rightAnchors=new List<int>();
            for (int i=start; i<leftEnd; i++) {
                int rightIndex;
                if (leftPositions[left[i]]!=i || !rightPositions.TryGetValue(left[i],out rightIndex) || rightIndex<0) continue;
                leftAnchors.Add(i);
                rightAnchors.Add(rightIndex);
            }

            // Keep the longest increasing sequence of matching line positions as anchors.
            int count=rightAnchors.Count, length=0;
            var tails=new int[count];
            var tailIndices=new int[count];
            var prior=new int[count];
            for (int i=0; i<count; i++) {
                int slot=~Array.BinarySearch(tails,0,length,rightAnchors[i]);
                prior[i]=slot==0 ? -1 : tailIndices[slot-1];
                tails[slot]=rightAnchors[i];
                tailIndices[slot]=i;
                if (slot==length) length++;
            }
            var anchors=new Stack<int>();
            for (int i=length==0 ? -1 : tailIndices[length-1]; i>=0; i=prior[i]) anchors.Push(i);
            int leftStart=start, rightStart=start;
            foreach (int i in anchors) {
                int leftIndex=leftAnchors[i], rightIndex=rightAnchors[i];
                AddGap(result.Edits,left,right,leftStart,rightStart,leftIndex,rightIndex);
                result.Edits.Add(new Edit(' ',leftIndex+1,rightIndex+1,left[leftIndex]));
                leftStart=leftIndex+1;
                rightStart=rightIndex+1;
            }
            AddGap(result.Edits,left,right,leftStart,rightStart,leftEnd,rightEnd);
        }

        private static void AddGap(List<Edit> edits,string[] left,string[] right,int leftStart,int rightStart,int leftEnd,int rightEnd) {
            while (leftStart<leftEnd && rightStart<rightEnd && String.Equals(left[leftStart],right[rightStart],StringComparison.Ordinal)) {
                edits.Add(new Edit(' ',leftStart+1,rightStart+1,left[leftStart]));
                leftStart++; rightStart++;
            }
            int suffix=0;
            while (leftEnd-suffix>leftStart && rightEnd-suffix>rightStart && String.Equals(left[leftEnd-suffix-1],right[rightEnd-suffix-1],StringComparison.Ordinal)) suffix++;
            for (int i=leftStart; i<leftEnd-suffix; i++) edits.Add(new Edit('-',i+1,0,left[i]));
            for (int i=rightStart; i<rightEnd-suffix; i++) edits.Add(new Edit('+',0,i+1,right[i]));
            for (int i=suffix; i>0; i--) edits.Add(new Edit(' ',leftEnd-i+1,rightEnd-i+1,left[leftEnd-i]));
        }

        public static string[] HighlightLinePair(string left, string right) {
            var before = TextElements(left);
            var after = TextElements(right);
            var changes = CompareWithinBudget(before, after, (before.Length + after.Length) / 2);
            if (!changes.Exact && changes.CommonPrefix + changes.CommonSuffix == 0)
                return new[] { WebUtility.HtmlEncode(left), WebUtility.HtmlEncode(right) };

            var removed = new bool[before.Length];
            var added = new bool[after.Length];
            if (changes.Exact) {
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
        if(-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw '差分の出力先には通常のフォルダを指定してください。'}
    }
}

function Get-DifferenceSourceHint($Source,[string]$Kind,[string]$Name) {
    if($Kind -ceq 'G'){return $Source.DisplayName+' / '+$Name}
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
    if($text.IndexOf([char]0) -ge 0){throw 'テキストに NUL 文字が含まれています。'}
    $crlf=[regex]::Matches($text,"`r`n").Count;$lf=[regex]::Matches($text,'(?<!\r)\n').Count;$cr=[regex]::Matches($text,'\r(?!\n)').Count
    $note=$label+' / CRLF='+$crlf+' / LF='+$lf+' / CR='+$cr+' / 末尾改行='+$(if($text.EndsWith("`n") -or $text.EndsWith("`r")){'あり'}else{'なし'})
    return [pscustomobject]@{Text=$text;Note=$note;EncodingLabel=$label}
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
    $kind=$Key.Substring(0,1);$records=$Source.Groups[$Key];$text='';$note='';$canDiff=$true;$raw=$null;$decompiled=$false;$encodingLabel=''
    $fileKey=$Key
    if($kind -in @('F','S','A') -and $Name -cne $records[0].Name){$fileKey+='|'+$Name}
    $cacheKey=$Source.Name+'|'+$fileKey
    if($Details.Cache.ContainsKey($cacheKey)){return $Details.Cache[$cacheKey]}
    $hintKind=if($kind -eq 'A'){$records[0].ArchiveKind}else{$kind}
    $physicalName=Get-AssetPhysicalName $records[0]
    $extension='.txt';$hint=Get-DifferenceSourceHint $Source $hintKind $physicalName
    $showText=$kind -cnotin @('F','S') -or (Test-TextAsset $Name $Details.TextExtensions) -or
        (Test-TextAsset $records[0].Name $Details.TextExtensions) -or (Test-TextAsset $physicalName $Details.TextExtensions)
    if($kind -eq 'D') {
        $text=[AssetIntegrityDiff.Engine]::FormatJson([Text.Encoding]::Unicode.GetString($records[0].Body));$extension='.json';$note='DDLの構造化定義'
    } elseif($kind -ceq 'G') {
        $text=[AssetIntegrityDiff.Engine]::FormatJson($records[0].GlueDefinition.Json)
        $extension='.json'
        $note='Glueのジョブ定義'
    } elseif($kind -eq 'M') {
        $map=@($records|Where-Object{$_.Kind -eq 'L'})[0];$metadata=[Text.Encoding]::Unicode.GetString($map.Body)|ConvertFrom-Json
        $rows=New-Object 'Collections.Generic.List[string]'
        foreach($record in $records){
            if($record.Kind -ne 'M'){continue}
            $row=[Text.Encoding]::Unicode.GetString($record.Body);$tokens=@{}
            foreach($match in [regex]::Matches($row,'"(c[0-9]+)":("(?:[^"\\]|\\.)*"|-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?|true|false|null)')){$tokens[$match.Groups[1].Value]=$match.Groups[2].Value}
            $properties=@(foreach($column in $metadata.columns){if(-not $tokens.ContainsKey($column.alias)){throw 'DMLの列情報が行の内容と一致しません。'};([string]$column.name|ConvertTo-Json -Compress)+':'+$tokens[$column.alias]})
            $rows.Add('{'+($properties -join ',')+'}')
        }
        $sorted=[string[]]$rows.ToArray();[Array]::Sort($sorted,[StringComparer]::Ordinal)
        $columns=@($metadata.columns|ForEach-Object{[string]$_.name|ConvertTo-Json -Compress}) -join ','
        $lines=New-Object 'Collections.Generic.List[string]';$lines.Add('{"columns":['+$columns+'],"rows":[')
        for($i=0;$i -lt $sorted.Length;$i++){$lines.Add($sorted[$i]+$(if($i -lt $sorted.Length-1){','}else{''}))};$lines.Add(']}')
        $text=$lines -join "`n";$extension='.json';$note='DMLは行を文字列順に整列。行番号は整列後のJSON上の位置'
    } elseif($kind -eq 'Z') {
        if($records[0].PSObject.Properties['ExpectedMarker']){
            $text='LOCALの設定で、0byte・末尾 / オブジェクトの存在を期待しています。';$note='S3マーカーの存在（設定）'
        }else{$text='0byte・末尾 / オブジェクトが存在します。';$note='S3マーカーの存在'}
    } elseif($kind -eq 'R') {
        $text='フォルダが存在します。'+"`n"+'収集元: '+$hint;$note='フォルダの有無'
    } elseif($kind -in @('F','S') -and $SourceName -match '(?i)\.(jar|zip)\z' -and $null -ne $records[0].Body) {
        $text='アーカイブ本体が存在します。'+"`n"+'収集元: '+$hint
        $note='アーカイブ本体の有無'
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
    } elseif(-not $showText -or $null -eq $records[0].Body) {
        $text='本文は収集していません（ハッシュのみ）。元のファイルを直接参照してください。'+"`n"+'収集元: '+$hint+"`n"+'SHA-256: '+$Source.Assets[$Key].Hash
        $canDiff=$false;$note='本文未収集（ハッシュのみ）。「全文・参照情報」にある収集元を確認してください。'
    } else {
        # Keep the .txt suffix for view-only copies, including exported scripts.
        $raw=$records[0].Body
        if($raw.Length -gt 1048576){$canDiff=$false;$note='本文が1MiBを超えています。「全文・参照情報」から元のデータを保存できます。'}
        else{try{$decoded=Read-DifferenceText $raw;$text=$decoded.Text;$note=$decoded.Note;$encodingLabel=$decoded.EncodingLabel}catch{$canDiff=$false;$note='文字コードを判別できません。「全文・参照情報」から元のデータを保存し、適切な文字コードで開いてください。'}}
    }
    $file=Get-DifferenceFileName $fileKey $records[0].Name $extension 160
    $id='source-'+(Get-ContentHash ([Text.Encoding]::UTF8.GetBytes($cacheKey)))
    if($text.Length -gt 1048576){$canDiff=$false;$note='本文が1MiBを超えています。「全文・参照情報」から元のデータを保存できます。'}
    $lines=[string[]]@()
    if($canDiff -and $text.Length){$lines=[string[]][regex]::Split($text,"`r`n|`n|`r")}
    if($lines.Length -and ($text.EndsWith("`n") -or $text.EndsWith("`r"))){$lines=[string[]]@($lines|Select-Object -First ($lines.Length-1))}
    $result=[pscustomobject]@{
        Id=$id;File=$file;Text=$text;Raw=$raw;Lines=$lines;Note=$note;CanDiff=$canDiff;Missing=$false;Decompiled=$decompiled;EncodingLabel=$encodingLabel
    }
    $Details.Cache[$cacheKey]=$result
    return $result
}

function Get-DifferenceContext([string[]]$Lines,[int]$LeftStart,[int]$RightStart,[int]$Count,[int]$Leading,[int]$Trailing) {
    $head=[Math]::Min($Count,$Leading)
    $tail=[Math]::Min($Count-$head,$Trailing)
    $offset=0
    foreach($part in @(
        @{Count=$head;Near=$true},
        @{Count=($Count-$head-$tail);Near=$false},
        @{Count=$tail;Near=$true}
    )){
        if(-not $part.Count){continue}
        [pscustomobject]@{
            LeftStart=$LeftStart+$offset+1;RightStart=$RightStart+$offset+1
            Count=$part.Count;Near=$part.Near;Text=[string]::Join("`n",$Lines,($LeftStart+$offset),$part.Count)
        }
        $offset+=$part.Count
    }
}

function New-DifferenceReport([object[]]$Rows,[object[]]$Sources,[string]$ReportDirectory,$EclipseFolder,[string]$ConfigDirectory,$AllowedDifferences,[string[]]$TextExtensions) {
    $reportPath=[IO.Path]::GetFullPath($ReportDirectory)
    Assert-DifferenceDirectory $reportPath
    $details=[pscustomobject]@{
        Root=$reportPath;Rows=(New-Object 'Collections.Generic.List[object]')
        Cache=(New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal))
        EclipseFolder=$EclipseFolder;ConfigDirectory=$ConfigDirectory;Cfr=$null;CfrJar=$null;ClassInput=$null
        TextExtensions=$TextExtensions
        ClassArchives=(New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal))
    }
    try {
        $assetNumber=0;$detailProgress=@{}
        foreach($asset in $Rows){
            $assetNumber++
            Write-TaskProgress '差分詳細' ("変更箇所を確認しています: {0}" -f $asset.Name) $assetNumber $Rows.Count -Throttle $detailProgress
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
            $archiveBody=$asset.PSObject.Properties['ArchiveBody'] -and $asset.ArchiveBody
            $basisHash=if($plannedDirectory){$asset.Reference}elseif($basis.Assets.ContainsKey($basisKey)){$basis.Assets[$basisKey].Hash}else{'（なし）'}
            $rules=if($AllowedDifferences){$AllowedDifferences[$targetKey.Substring(0,1)+'|'+$asset.Category+'|'+$assetName]}
            $changedPairs=$allowedPairs=0
            foreach($target in @($available|Select-Object -Skip 1)){
                $targetHash=if($plannedDirectory){$asset.EnvironmentHashes[$target.Name]}elseif($target.Assets.ContainsKey($targetKey)){$target.Assets[$targetKey].Hash}else{'（なし）'}
                if($basisHash -ceq $targetHash -or ($archiveBody -and '（なし）' -cnotin @($basisHash,$targetHash))){continue}
                $changedPairs++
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
                    BlockIndex=-1;Position='';ShowLineNumbers=(-not $archiveBody -and $targetKey -cnotmatch '^[RZ]\|')
                }
                if($asset.Category -ceq 'Glue'){
                    $common.ChangeLabel=if($left.Missing){'ジョブ追加'}elseif($right.Missing){'ジョブ欠落'}else{'定義変更'}
                }
                $reason='';$edits=$null
                if(-not $left.CanDiff -or -not $right.CanDiff){
                    $reason=@($left,$right|Where-Object{-not $_.CanDiff}|ForEach-Object{$_.Note}|Select-Object -Unique) -join "`n"
                }else{
                    $edits=[AssetIntegrityDiff.Engine]::Compare([string[]]$left.Lines,[string[]]$right.Lines)
                }
                if($reason -or -not $edits.Edits.Count){
                    if(-not $reason){
                        $reason=if($left.Missing -or $right.Missing){'資材の有無が異なります。'}
                        elseif($left.Decompiled -and $right.Decompiled){'classのハッシュに差分があります。CFRの逆コンパイル結果は一致しています。'}
                        else{'改行コード・BOM等のバイト列が異なります。'}
                    }
                    $row=$common.Clone();$row.Position=$reason;$row.Left=$left.Note;$row.Right=$right.Note;$details.Rows.Add([pscustomobject]$row);continue
                }
                if(-not $edits.Exact){$common.Position='変更の多い区間は共通行で区切り、区間内をまとめて置換として表示しています。'}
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
                if($rules -and $type -eq 'modified' -and $edits.Exact){
                    $allowance=Get-PairAllowedChanges $rules $basis.Name $target.Name $left $right $blocks
                    if($allowance){
                        $common.Allowance=$allowance
                        if($allowance.Complete){$common.Type='allowed';$allowedPairs++}
                        elseif($allowance.ByteDifference){$common.Position='改行コード・BOM等のバイト列にも差分があります。'}
                    }
                }
                $leftEnd=$rightEnd=0
                for($i=0;$i -lt $blocks.Count;$i++){
                    $block=$blocks[$i]
                    $displayEdits=$block
                    if($common.ContainsKey('Allowance') -and ($allowance.WholeLines.Left.Count -or $allowance.WholeLines.Right.Count)){
                        $displayEdits=Get-WholeLineDisplayEdits $block $allowance.WholeLines
                    }
                    $count=[Math]::Max($displayEdits.Left.Count,$displayEdits.Right.Count)
                    $before=$after=$null
                    if($type -eq 'modified' -and $common.ShowLineNumbers){
                        $leading=if($i -gt 0){2}else{0}
                        $before=Get-DifferenceContext $left.Lines $leftEnd $rightEnd ($block.LeftStart-$leftEnd) $leading 2
                        $leftEnd=$block.LeftStart+$block.Left.Count
                        $rightEnd=$block.RightStart+$block.Right.Count
                        if($i+1 -eq $blocks.Count){$after=Get-DifferenceContext $left.Lines $leftEnd $rightEnd ($left.Lines.Length-$leftEnd) 2 0}
                    }
                    for($offset=0;$offset -lt $count;$offset+=3){
                        $row=$common.Clone()
                        $row.BlockIndex=$i
                        $row.StartBlock=$offset -eq 0
                        $row.Before=if($row.StartBlock){$before}
                        $row.After=if($offset+3 -ge $count){$after}
                        $row.LeftEdits=@(if($offset -lt $displayEdits.Left.Count){$displayEdits.Left.GetRange($offset,[Math]::Min(3,$displayEdits.Left.Count-$offset))})
                        $row.RightEdits=@(if($offset -lt $displayEdits.Right.Count){$displayEdits.Right.GetRange($offset,[Math]::Min(3,$displayEdits.Right.Count-$offset))})
                        $row.PairLines=$type -eq 'modified' -and $common.ShowLineNumbers -and $displayEdits.Left.Count -eq $displayEdits.Right.Count
                        $details.Rows.Add([pscustomobject]$row)
                    }
                }
            }
            if($changedPairs -gt 0 -and $changedPairs -eq $allowedPairs -and -not $asset.PSObject.Properties['CollectionErrors']){
                $asset.Status='許容差分'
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
        $Writer.WriteLine('<li class="index-item" data-env="'+$target+'" data-category="'+$category+'" data-type="'+$pair.Type+'" data-query="'+$entry.Title+' '+$entry.Comparison+'"><a href="#'+$entry.Anchor+'">'+$comparison+' <small>· '+$entry.TypeLabel+'</small><span class="index-arrow" aria-hidden="true">›</span></a></li>')
    }
}

function Write-DifferenceContextHtml($Writer,$Context) {
    foreach($part in $Context){
        $left=$part.LeftStart..($part.LeftStart+$part.Count-1) -join "`n"
        $right=$part.RightStart..($part.RightStart+$part.Count-1) -join "`n"
        $text=[Net.WebUtility]::HtmlEncode($part.Text)
        $near=if($part.Near){' data-context-near="true"'}else{''}
        $Writer.WriteLine('<tr class="context-line"'+$near+' hidden="hidden"><td class="diff-number"><pre>'+$left+'</pre></td><td><pre><span>'+$text+'</span></pre></td><td class="diff-number"><pre>'+$right+'</pre></td><td><pre><span>'+$text+'</span></pre></td></tr>')
    }
}

function Write-DifferenceHtmlRow($Writer,$Block) {
    if($Block.BlockIndex -lt 0){
        $summaryNotes=$Block.Position -split "`n"
        $left=if($Block.Left -cnotin $summaryNotes){[Net.WebUtility]::HtmlEncode($Block.Left)}
        $right=if($Block.Right -cnotin $summaryNotes){[Net.WebUtility]::HtmlEncode($Block.Right)}
        if($left -or $right){
            $Writer.WriteLine('<tr class="diff-info"><td colspan="2"><pre>'+$left+'</pre></td><td colspan="2"><pre>'+$right+'</pre></td></tr>')
        }
        return
    }

    Write-DifferenceContextHtml $Writer $Block.Before
    $count=[Math]::Max($Block.LeftEdits.Count,$Block.RightEdits.Count)
    for($i=0;$i -lt $count;$i++){
        $leftNumber='';$rightNumber='';$leftText='';$rightText=''
        $hasLeft=$i -lt $Block.LeftEdits.Count -and $null -ne $Block.LeftEdits[$i]
        $hasRight=$i -lt $Block.RightEdits.Count -and $null -ne $Block.RightEdits[$i]
        if($hasLeft){
            $left=$Block.LeftEdits[$i];$leftText=$left.Text
            if($Block.ShowLineNumbers){$leftNumber=$left.LeftLine}
        }
        if($hasRight){
            $right=$Block.RightEdits[$i];$rightText=$right.Text
            if($Block.ShowLineNumbers){$rightNumber=$right.RightLine}
        }
        if($Block.StartBlock -and $i -eq 0 -and $Block.Type -eq 'presence'){
            if(-not $Block.LeftEdits.Count){$leftText='（なし）'}
            if(-not $Block.RightEdits.Count){$rightText='（なし）'}
        }
        $allowance=if($Block.PSObject.Properties['Allowance']){$Block.Allowance}
        $leftMarks=if($allowance -and $hasLeft){$allowance.Left[$left.LeftLine]}
        $rightMarks=if($allowance -and $hasRight){$allowance.Right[$right.RightLine]}
        if($leftMarks -or $rightMarks){$leftHtml=Format-AllowedText $leftText $leftMarks;$rightHtml=Format-AllowedText $rightText $rightMarks}
        elseif($Block.PairLines -and $hasLeft -and $hasRight -and $leftText.Length -le 200 -and $rightText.Length -le 200){$leftHtml,$rightHtml=[AssetIntegrityDiff.Engine]::HighlightLinePair($leftText,$rightText)}
        else{$leftHtml=[Net.WebUtility]::HtmlEncode($leftText);$rightHtml=[Net.WebUtility]::HtmlEncode($rightText)}
        $leftStyle=if($hasLeft){'diff-removed'}else{'diff-blank'}
        $rightStyle=if($hasRight){'diff-added'}else{'diff-blank'}
        $rowStyle=if($i -eq 0 -and $Block.StartBlock -and -not $Block.Before){'change-line block-start'}else{'change-line'}
        $Writer.WriteLine('<tr class="'+$rowStyle+'"><td class="diff-number '+$leftStyle+'">'+$leftNumber+'</td><td class="'+$leftStyle+'"><pre>'+$leftHtml+'</pre></td><td class="diff-number '+$rightStyle+'">'+$rightNumber+'</td><td class="'+$rightStyle+'"><pre>'+$rightHtml+'</pre></td></tr>')
    }
    Write-DifferenceContextHtml $Writer $Block.After
}

. (Join-Path $PSScriptRoot 'AssetPolicies.ps1')
. (Join-Path $PSScriptRoot 'JavaClassDetails.ps1')
. (Join-Path $PSScriptRoot 'AllowedDifferences.ps1')
