function Get-AllowedDifferenceRules($Config,[string[]]$Environments,[object[]]$Archives) {
    $rules=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    if(-not $Config -or -not $Config.ContainsKey('AllowedDifferences')){return ,$rules}
    if($Config.AllowedDifferences -isnot [array]){throw 'Compare_AllowedDifferences は配列で指定してください。'}
    foreach($item in $Config.AllowedDifferences){
        if($item -isnot [Collections.IDictionary]){throw 'Compare_AllowedDifferences の各項目はハッシュテーブルで指定してください。'}
        foreach($field in $item.Keys){
            if($field -cnotin @('Type','Id','Path','AllowedText','Reason')){throw "Compare_AllowedDifferences に不明な項目があります: $field"}
        }
        $type=$item['Type'];$id=$item['Id'];$path=$item['Path'];$reason=$item['Reason'];$text=$item['AllowedText']
        if($type -cnotin @('FILE','S3') -or $id -isnot [string] -or $id -cnotmatch '\A[a-z][a-z0-9_]*\z' -or
           $path -isnot [string] -or -not (Test-ComparisonRelativePath $path)){
            throw 'Compare_AllowedDifferences に有効な Type、Id、Path を指定してください。'
        }
        $kind=if($type -ceq 'FILE'){'F'}else{'S'}
        $separator=$path.IndexOf('!/',[StringComparison]::Ordinal)
        $textPath=$path
        if($separator -ge 0){
            $owner=$id+'/'+$path.Substring(0,$separator)
            $archive=$Archives.Where({$_.Type -ceq $type -and $_.Name -ceq $owner},'First')
            if(-not $archive.Count){throw "差分許容で指定したアーカイブが Compare_ArchiveFiles にありません: $owner"}
            $textPath=$path.Substring($separator+2)
            if(-not (Test-ComparisonRelativePath $textPath)){throw "差分許容の内部パスが無効です: $path"}
            if($archive[0].Exclude.Contains($textPath)){throw "同じ内部ファイルに除外と差分許容が設定されています: $id/$path"}
            $kind='A'
        }
        if(-not (Test-TextAsset $textPath $Config['TextExtensions'])){
            throw "差分許容の対象拡張子を Collect_TextExtensions に指定してください: $id/$path"
        }
        if($text -isnot [Collections.IDictionary] -or $text.Count -ne 2 -or $reason -isnot [string] -or [string]::IsNullOrWhiteSpace($reason)){
            throw "差分許容には2環境の AllowedText と Reason を指定してください: $id/$path"
        }
        $texts=[Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
        foreach($environment in $text.Keys){
            if($environment -cne 'LOCAL' -and $environment -cnotin $Environments){throw "差分許容の環境IDが設定されていません: $environment"}
            $value=$text[$environment]
            if($value -isnot [string] -or $value -match '[\r\n\x00]'){
                throw "AllowedText には改行を含まない文字列を指定してください: $id/$path / $environment"
            }
            $texts.Add($environment,$value)
        }
        $wholeLine=$texts.ContainsValue('')
        if($wholeLine -and -not @($texts.Values | Where-Object {$_.Length}).Count){
            throw "AllowedText の両環境に空文字は指定できません: $id/$path"
        }
        $key=$kind+'|'+$type+'|'+$id+'/'+$path
        if(-not $rules.ContainsKey($key)){$rules.Add($key,[Collections.Generic.List[object]]::new())}
        $rules[$key].Add([pscustomobject]@{Text=$texts;Reason=$reason;WholeLine=$wholeLine})
    }
    return ,$rules
}

function Find-AllowedText([string]$Text,[string]$Value) {
    $index=$Text.IndexOf($Value,[StringComparison]::Ordinal)
    if($index -lt 0 -or $index -ne $Text.LastIndexOf($Value,[StringComparison]::Ordinal)){return}
    $preceding=$Text.Substring(0,$index)
    $breaks=[regex]::Matches($preceding,'\r\n|\r|\n')
    $lineStart=if($breaks.Count){$last=$breaks[$breaks.Count-1];$last.Index+$last.Length}else{0}
    [pscustomobject]@{Offset=$index;Line=$breaks.Count+1;Column=$index-$lineStart;Length=$Value.Length}
}

function Get-AllowedWholeLines($Rules,[string]$Basis,[string]$Target,$Left,$Right,$Blocks) {
    $candidates=@{Left=@{};Right=@{}}
    foreach($rule in $Rules){
        if(-not $rule.WholeLine){continue}
        $side=if($rule.Text[$Basis].Length){'Left'}else{'Right'}
        $present,$absent,$text=if($side -ceq 'Left'){$Left,$Right,$rule.Text[$Basis]}else{$Right,$Left,$rule.Text[$Target]}
        $index=[Array]::IndexOf($present.Lines,$text)
        if($index -lt 0 -or $index -ne [Array]::LastIndexOf($present.Lines,$text) -or [Array]::IndexOf($absent.Lines,$text) -ge 0){continue}
        if(-not $candidates[$side].ContainsKey($index+1)){
            $candidates[$side][$index+1]=@{Span=@{Column=0;Length=$text.Length};Reason=$rule.Reason}
        }
    }

    $accepted=@{Left=@{};Right=@{}}
    if(-not ($candidates.Left.Count -or $candidates.Right.Count)){return $accepted}
    foreach($block in $Blocks){
        $removed=@($block.Left | Where-Object {$candidates.Left.ContainsKey($_.LeftLine)})
        $added=@($block.Right | Where-Object {$candidates.Right.ContainsKey($_.RightLine)})
        $imbalance=$block.Left.Count-$block.Right.Count
        $candidateImbalance=$removed.Count-$added.Count
        # Keep opposite edits available for replacement unless both lines are explicitly allowed.
        if($candidateImbalance -lt [Math]::Min(0,$imbalance) -or $candidateImbalance -gt [Math]::Max(0,$imbalance)){continue}
        foreach($edit in $removed){$accepted.Left[$edit.LeftLine]=$candidates.Left[$edit.LeftLine]}
        foreach($edit in $added){$accepted.Right[$edit.RightLine]=$candidates.Right[$edit.RightLine]}
    }
    return $accepted
}

function Get-NormalizedComparisonSide($Content,$Applied,[string]$Side,$WholeLines) {
    $marks=@{}
    $normalized=$Content.Text
    foreach($change in ($Applied | Sort-Object {$_.$Side.Offset} -Descending)){
        $span=$change.$Side
        $normalized=$normalized.Remove($span.Offset,$span.Length).Insert($span.Offset,$change.Token)
        $marks[$span.Line]=@($marks[$span.Line] | Where-Object {$_})+@(@{Span=$span;Reason=$change.Reason})
    }
    if($WholeLines.Count){
        $lines=[regex]::Matches($normalized,'[^\r\n]*(?:\r\n|\r|\n)|[^\r\n]+\z')
        $remaining=[Text.StringBuilder]::new()
        $lastBreakLength=0
        $lastLineHasText=$false
        for($i=0;$i -lt $lines.Count;$i++){
            $lineNumber=$i+1
            if($WholeLines.ContainsKey($lineNumber)){
                $marks[$lineNumber]=@($WholeLines[$lineNumber])
                continue
            }
            $line=$lines[$i].Value
            [void]$remaining.Append($line)
            $lastBreakLength=[regex]::Match($line,'(?:\r\n|\r|\n)\z').Length
            $lastLineHasText=$line.Length -gt $lastBreakLength
        }
        if($lastLineHasText -and $WholeLines.ContainsKey($lines.Count) -and $normalized -notmatch '[\r\n]\z'){
            $remaining.Length-=$lastBreakLength
        }
        $normalized=$remaining.ToString()
    }
    return @{Text=$normalized;Marks=$marks}
}

function Get-PairAllowedChanges($Rules,[string]$Basis,[string]$Target,$Left,$Right,$Blocks) {
    if(-not $Rules -or $null -eq $Left.Raw -or $null -eq $Right.Raw){return}
    $matching=@($Rules | Where-Object {$_.Text.ContainsKey($Basis) -and $_.Text.ContainsKey($Target) -and $_.Text[$Basis] -cne $_.Text[$Target]})
    if(-not $matching.Count){return}
    $whole=Get-AllowedWholeLines $matching $Basis $Target $Left $Right $Blocks
    $applied=[Collections.Generic.List[object]]::new()
    foreach($rule in $matching){
        if($rule.WholeLine){continue}
        $before=Find-AllowedText $Left.Text $rule.Text[$Basis]
        $after=Find-AllowedText $Right.Text $rule.Text[$Target]
        if(-not $before -or -not $after -or $whole.Left.ContainsKey($before.Line) -or $whole.Right.ContainsKey($after.Line)){continue}
        foreach($block in $Blocks){
            $leftIndex=$before.Line-1-$block.LeftStart
            $rightIndex=$after.Line-1-$block.RightStart
            if($leftIndex -lt 0 -or $leftIndex -ge $block.Left.Count -or $rightIndex -lt 0 -or $rightIndex -ge $block.Right.Count){continue}
            $leftLine=$block.Left[$leftIndex].Text
            $rightLine=$block.Right[$rightIndex].Text
            $leftContext=$leftLine.Remove($before.Column,$before.Length).Insert($before.Column,[string][char]0)
            $rightContext=$rightLine.Remove($after.Column,$after.Length).Insert($after.Column,[string][char]0)
            if($leftContext -cne $rightContext){
                $pairedLeft=@($block.Left | Where-Object {-not $whole.Left.ContainsKey($_.LeftLine)})
                $pairedRight=@($block.Right | Where-Object {-not $whole.Right.ContainsKey($_.RightLine)})
                if($pairedLeft.Count -ne $pairedRight.Count -or [Array]::IndexOf($pairedLeft,$block.Left[$leftIndex]) -ne [Array]::IndexOf($pairedRight,$block.Right[$rightIndex])){continue}
            }
            $overlap=$applied.Where({
                ($before.Offset -lt $_.Left.Offset+$_.Left.Length -and $_.Left.Offset -lt $before.Offset+$before.Length) -or
                ($after.Offset -lt $_.Right.Offset+$_.Right.Length -and $_.Right.Offset -lt $after.Offset+$after.Length)
            },'First')
            if(-not $overlap.Count){
                $token=([string][char]0)+$applied.Count+([string][char]0)
                $applied.Add([pscustomobject]@{Left=$before;Right=$after;Reason=$rule.Reason;Token=$token})
            }
            break
        }
    }
    if(-not ($applied.Count -or $whole.Left.Count -or $whole.Right.Count)){return}
    $leftResult=Get-NormalizedComparisonSide $Left $applied 'Left' $whole.Left
    $rightResult=Get-NormalizedComparisonSide $Right $applied 'Right' $whole.Right
    $sameText=$leftResult.Text -ceq $rightResult.Text
    $sameEncoding=$Left.EncodingLabel -ceq $Right.EncodingLabel
    $reasons=@($applied | ForEach-Object {$_.Reason})+@($whole.Left.Values | ForEach-Object {$_.Reason})+@($whole.Right.Values | ForEach-Object {$_.Reason})
    [pscustomobject]@{
        Complete=($sameText -and $sameEncoding)
        ByteDifference=($sameText -and -not $sameEncoding)
        Reasons=@($reasons | Select-Object -Unique)
        Left=$leftResult.Marks;Right=$rightResult.Marks;WholeLines=$whole
    }
}

function Get-WholeLineDisplayEdits($Block,$WholeLines) {
    $left=[Collections.Generic.List[object]]::new()
    $right=[Collections.Generic.List[object]]::new()
    $i=$j=0
    while($i -lt $Block.Left.Count -or $j -lt $Block.Right.Count){
        $leftEdit=if($i -lt $Block.Left.Count){$Block.Left[$i]}
        $rightEdit=if($j -lt $Block.Right.Count){$Block.Right[$j]}
        if($leftEdit -and $WholeLines.Left.ContainsKey($leftEdit.LeftLine)){
            $left.Add($leftEdit);$right.Add($null);$i++
        }elseif($rightEdit -and $WholeLines.Right.ContainsKey($rightEdit.RightLine)){
            $left.Add($null);$right.Add($rightEdit);$j++
        }else{
            $left.Add($leftEdit);$right.Add($rightEdit);$i++;$j++
        }
    }
    return @{Left=$left;Right=$right}
}

function Format-AllowedText([string]$Line,$Marks) {
    $start=0
    $html=[Text.StringBuilder]::new()
    foreach($mark in ($Marks | Sort-Object {$_.Span.Column})){
        $span=$mark.Span
        [void]$html.Append([Net.WebUtility]::HtmlEncode($Line.Substring($start,$span.Column-$start)))
        [void]$html.Append('<mark class="allowed-text" title="'+[Net.WebUtility]::HtmlEncode($mark.Reason)+'">'+
            [Net.WebUtility]::HtmlEncode($Line.Substring($span.Column,$span.Length))+'</mark><span class="allowed-label">許容</span>')
        $start=$span.Column+$span.Length
    }
    [void]$html.Append([Net.WebUtility]::HtmlEncode($Line.Substring($start)))
    $html.ToString()
}
