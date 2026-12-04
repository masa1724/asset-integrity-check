# Difference calculation uses only the .NET runtime supplied with PowerShell.
if (-not ('AssetIntegrityDiff.Engine' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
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
            while (suffix<left.Length-prefix && suffix<right.Length-prefix && String.Equals(left[left.Length-suffix-1],right[right.Length-suffix-1],StringComparison.Ordinal)) suffix++;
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

function New-DifferenceSource([string]$Name,[string]$DisplayName,$Snapshot,$Assets,[string[]]$Scopes) {
    $groups=New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    $metadata=New-Object 'Collections.Generic.List[object]'
    foreach($record in $Snapshot.Records) {
        if($record.Kind -eq 'I'){$metadata.Add(([Text.Encoding]::Unicode.GetString($record.Body)|ConvertFrom-Json));continue}
        $kind=if($record.Kind -in @('M','T','L')){'M'}else{$record.Kind}
        $key=$kind+'|'+$record.Key
        if(-not $groups.ContainsKey($key)){$groups[$key]=New-Object 'Collections.Generic.List[object]'}
        $groups[$key].Add($record)
    }
    return [pscustomobject]@{Name=$Name;DisplayName=$DisplayName;Snapshot=$Snapshot;Assets=$Assets;Scopes=$Scopes;Groups=$groups;Metadata=$metadata.ToArray();Policies=(Get-SnapshotAssetPolicies $Snapshot)}
}

function Assert-DifferenceDirectory([string]$Path) {
    if(Test-Path -LiteralPath $Path) {
        $item=Get-Item -LiteralPath $Path -Force
        if(-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'Difference output must be a regular directory.'}
    }
}

function Remove-DifferenceRun([string]$Root,[string]$Path) {
    $rootPath=[IO.Path]::GetFullPath($Root).TrimEnd('\','/')
    $runPath=[IO.Path]::GetFullPath($Path).TrimEnd('\','/')
    if(-not [StringComparer]::OrdinalIgnoreCase.Equals([IO.Path]::GetDirectoryName($runPath),$rootPath) -or [IO.Path]::GetFileName($runPath) -cnotmatch '^[0-9a-f]{32}$'){throw 'Invalid difference cleanup path.'}
    Assert-DifferenceDirectory $rootPath;Assert-DifferenceDirectory $runPath
    $marker=Join-Path $runPath '.difference-run'
    if(-not (Test-Path -LiteralPath $marker) -or [IO.File]::ReadAllText($marker) -cne 'asset-integrity-difference-v1'){return}
    # Inspect the bounded two-level generated tree before recursive deletion.
    foreach($item in Get-ChildItem -LiteralPath $runPath -Force) {
        if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Refusing to clean linked difference output.'}
        if($item.PSIsContainer){foreach($file in Get-ChildItem -LiteralPath $item.FullName -Force){if($file.PSIsContainer -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'Unexpected nested difference output.'}}}
    }
    Remove-Item -LiteralPath $runPath -Recurse -Force
}

function Complete-DifferenceReport($Details) {
    foreach($directory in Get-ChildItem -LiteralPath $Details.Root -Directory -Force) {
        if($directory.Name -cnotmatch '^[0-9a-f]{32}$' -or [StringComparer]::OrdinalIgnoreCase.Equals($directory.FullName,$Details.Run)){continue}
        try{Remove-DifferenceRun $Details.Root $directory.FullName}catch{Write-Warning ('Previous difference output could not be removed: '+$_.Exception.Message)}
    }
}

function Get-DifferenceSourceHint($Source,[string]$Kind,[string]$Name) {
    $slash=$Name.IndexOf('/');$id=if($slash -ge 0){$Name.Substring(0,$slash)}else{''};$within=if($slash -ge 0){$Name.Substring($slash+1)}else{$Name}
    foreach($info in $Source.Metadata) {
        if($info.Type -eq 'LocalSource' -and $info.Id -ceq $id -and (($Kind -eq 'F' -and $info.Scope -eq 'files') -or ($Kind -in @('S','Z') -and $info.Scope -eq 's3'))){return ([string]$info.SourcePath).TrimEnd('\','/')+'/'+$within}
        if($info.Type -eq 'Environment'){
            if($Kind -in @('D','M')){return ([string]$info.Server)+' / '+$info.Database+' / '+$Name}
            $roots=if($Kind -eq 'F'){$info.FileRoots}else{$info.S3Roots}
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

function Get-DifferenceContent($Details,$Source,[string]$Key,[string]$Name) {
    $cacheKey=$Source.Name+'|'+$Key
    if($Details.Cache.ContainsKey($cacheKey)){return $Details.Cache[$cacheKey]}
    if(-not $Source.Assets.ContainsKey($Key)){return [pscustomobject]@{Path='';Lines=[string[]]@();Note='（なし）';CanDiff=$true;Missing=$true}}
    $kind=$Key.Substring(0,1);$records=$Source.Groups[$Key];$text='';$note='';$canDiff=$true;$raw=$null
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
    } elseif($kind -in @('F','S') -and $Name -match '(?i)\.(jar|zip)\z' -and $null -ne $records[0].Body) {
        $text='アーカイブ本体のハッシュに差分があります。内部ファイルの比較結果を確認してください。'+"`n"+'収集元: '+$hint
        $canDiff=$false;$note='アーカイブ本体のバイト列差分。内部ファイルは !/ を含む行で比較します。'
    } elseif($null -eq $records[0].Body) {
        $text='本文は収集していません（ハッシュのみ）。元のファイルを直接参照してください。'+"`n"+'収集元: '+$hint+"`n"+'SHA-256: '+$Source.Assets[$Key].Hash
        $canDiff=$false;$note='本文未収集（ハッシュのみ）。参照ファイルの案内に従って原本を確認してください。'
    } else {
        $raw=$records[0].Body;$originalExtension=[regex]::Match($Name,'(?i)\.(sh|json|py|txt|conf|env)$').Value
        # References are for viewing: a .py or .sh link must not launch the script.
        $extension=if($originalExtension -ieq '.txt'){'.txt'}else{$originalExtension+'.txt'}
        if($raw.Length -gt 1048576){$canDiff=$false;$note='本文が1MiBを超えるため省略。参照ファイルを確認してください。'}
        else{try{$decoded=Read-DifferenceText $raw;$text=$decoded.Text;$note=$decoded.Note}catch{$canDiff=$false;$note='文字コードを判別できないため省略。参照ファイルを適切な文字コードで開いてください。'}}
    }
    $directory=Join-Path $Details.Run $Source.Name;Assert-DifferenceDirectory $directory;[void][IO.Directory]::CreateDirectory($directory)
    $file=$kind+'-'+(Get-ContentHash ([Text.Encoding]::UTF8.GetBytes($Key)))+$extension
    $path=Join-Path $directory $file
    if(Test-Path -LiteralPath $path){throw 'Unexpected existing difference content file.'}
    if($null -ne $raw){[IO.File]::WriteAllBytes($path,$raw)}else{[IO.File]::WriteAllText($path,$text,(New-Object Text.UTF8Encoding $false))}
    if($text.Length -gt 1048576){$canDiff=$false;$note='本文が1MiBを超えるため省略。参照ファイルを確認してください。'}
    $lines=[string[]]@()
    if($canDiff -and $text.Length){$lines=[string[]][regex]::Split($text,"`r`n|`n|`r")}
    if($lines.Length -and ($text.EndsWith("`n") -or $text.EndsWith("`r"))){$lines=[string[]]@($lines|Select-Object -First ($lines.Length-1))}
    $relative='2_差分詳細/'+[IO.Path]::GetFileName($Details.Run)+'/'+$Source.Name+'/'+$file
    $result=[pscustomobject]@{Path=$relative;Lines=$lines;Note=$note;CanDiff=$canDiff;Missing=$false}
    $Details.Cache[$cacheKey]=$result
    $Details.Index.Add([pscustomobject]@{Category=$Source.Assets[$Key].Category;Name=$Name;Environment=$Source.Name;File=$relative;Source=$hint;SHA256=$Source.Assets[$Key].Hash})
    return $result
}

function New-DifferenceReport([object[]]$Rows,[object[]]$Sources,[string]$ReportDirectory,[int]$MaxLines=200) {
    if($MaxLines -lt 1 -or $MaxLines -gt 2000){throw 'Compare_DiffMaxLines must be an integer from 1 to 2000.'}
    $root=Join-Path ([IO.Path]::GetFullPath($ReportDirectory)) '2_差分詳細'
    Assert-DifferenceDirectory ([IO.Path]::GetFullPath($ReportDirectory));Assert-DifferenceDirectory $root
    $run=Join-Path $root ([Guid]::NewGuid().ToString('N'));[void][IO.Directory]::CreateDirectory($run)
    [IO.File]::WriteAllText((Join-Path $run '.difference-run'),'asset-integrity-difference-v1')
    $details=[pscustomobject]@{Root=$root;Run=$run;Rows=(New-Object 'Collections.Generic.List[object]');Index=(New-Object 'Collections.Generic.List[object]');Cache=@{}}
    try {
        foreach($asset in $Rows){
            $skipReference=$asset.PSObject.Properties['UseReference'] -and -not $asset.UseReference
            $sourceName=if($asset.PSObject.Properties['SourceName']){$asset.SourceName}else{$asset.Name}
            $available=@($Sources|Where-Object{$asset.Scope -in $_.Scopes -and (-not $skipReference -or $_.Name -cne 'LOCAL') -and (Test-AssetDepthApplicable $_.Policies $asset.Scope $sourceName)})
            if($available.Count -lt 2){continue}
            $basis=$available[0];$basisHash=if($basis.Assets.ContainsKey($asset.Key)){$basis.Assets[$asset.Key].Hash}else{'（なし）'}
            foreach($target in @($available|Select-Object -Skip 1)){
                $targetHash=if($target.Assets.ContainsKey($asset.Key)){$target.Assets[$asset.Key].Hash}else{'（なし）'}
                if($basisHash -ceq $targetHash){continue}
                $left=Get-DifferenceContent $details $basis $asset.Key $asset.Name;$right=Get-DifferenceContent $details $target $asset.Key $asset.Name
                $common=@{Category=$asset.Category;Name=$asset.Name;Basis=$basis.DisplayName;Target=$target.DisplayName;LeftFile=$left.Path;RightFile=$right.Path}
                $reason='';$edits=$null
                if(-not $left.CanDiff -or -not $right.CanDiff){$reason=@($left,$right|Where-Object{-not $_.CanDiff}|ForEach-Object{$_.Note}|Select-Object -Unique) -join "`n"}
                else{$edits=[AssetIntegrityDiff.Engine]::Compare([string[]]$left.Lines,[string[]]$right.Lines,$MaxLines);$reason=$edits.Reason;if(-not $reason -and @($edits.Edits|Where-Object{$_.Kind -ne ' ' -and $_.Text.Length -gt 200}).Count){$reason='変更行が200文字を超えるため省略。参照ファイルを確認してください。'}}
                if($details.Rows.Count -ge 2000){$reason='シートの詳細表示が2,000行に達したため省略。参照ファイルを確認してください。'}
                if($reason -or -not @($edits.Edits|Where-Object{$_.Kind -ne ' '}).Count){
                    if(-not $reason){$reason=if($left.Missing -or $right.Missing){'資材の有無の差分。存在する側の参照ファイルを確認してください。'}else{'改行コード・BOM等のバイト列の差分。参照ファイルを確認してください。'}}
                    $row=$common.Clone();$row.Position=$reason;$row.Left=$left.Note;$row.Right=$right.Note;$details.Rows.Add([pscustomobject]$row);continue
                }
                $blocks=New-Object 'Collections.Generic.List[object]';$current=$null
                foreach($edit in $edits.Edits){
                    if($edit.Kind -eq ' '){$current=$null;continue}
                    if($null -eq $current){$current=@{Left=(New-Object 'Collections.Generic.List[object]');Right=(New-Object 'Collections.Generic.List[object]')};$blocks.Add($current)}
                    if($edit.Kind -eq '-'){$current.Left.Add($edit)}else{$current.Right.Add($edit)}
                }
                :detailBlocks foreach($block in $blocks){
                    $count=[Math]::Max($block.Left.Count,$block.Right.Count)
                    for($offset=0;$offset -lt $count;$offset+=3){
                        if($details.Rows.Count -ge 2000){$row=$common.Clone();$row.Position='シートの詳細表示が2,000行に達したため省略。参照ファイルを確認してください。';$row.Left=$left.Note;$row.Right=$right.Note;$details.Rows.Add([pscustomobject]$row);break detailBlocks}
                        $l=@($block.Left|Select-Object -Skip $offset -First 3);$r=@($block.Right|Select-Object -Skip $offset -First 3)
                        $leftRange=if($l.Count){([string]$l[0].LeftLine)+'–'+$l[-1].LeftLine}else{'なし'};$rightRange=if($r.Count){([string]$r[0].RightLine)+'–'+$r[-1].RightLine}else{'なし'}
                        $row=$common.Clone();$row.Position='基準行 '+$leftRange+"`n"+'比較先行 '+$rightRange
                        $row.Left=if($l.Count){@($l|ForEach-Object{$_.Text}) -join "`n"}else{'（なし）'};$row.Right=if($r.Count){@($r|ForEach-Object{$_.Text}) -join "`n"}else{'（なし）'}
                        $details.Rows.Add([pscustomobject]$row)
                    }
                }
            }
        }
        $index=if($details.Index.Count){[string[]]@($details.Index|ConvertTo-Csv -NoTypeInformation)}else{[string[]]@('"Category","Name","Environment","File","Source","SHA256"')}
        [IO.File]::WriteAllLines((Join-Path $run 'index.csv'),$index,(New-Object Text.UTF8Encoding $true))
        return $details
    }catch{$failure=$_;try{Remove-DifferenceRun $root $run}catch{Write-Warning $_.Exception.Message};throw $failure}
}
. (Join-Path $PSScriptRoot 'AssetPolicies.ps1')
