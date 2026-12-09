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
        if(-not (Test-TextAsset $textPath)){throw "差分許容には本文を比較するテキストファイルを指定してください: $id/$path"}
        if($text -isnot [Collections.IDictionary] -or $text.Count -ne 2 -or $reason -isnot [string] -or [string]::IsNullOrWhiteSpace($reason)){
            throw "差分許容には2環境の AllowedText と Reason を指定してください: $id/$path"
        }
        $texts=[Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
        foreach($environment in $text.Keys){
            if($environment -cne 'LOCAL' -and $environment -cnotin $Environments){throw "差分許容の環境IDが設定されていません: $environment"}
            $value=$text[$environment]
            if($value -isnot [string] -or $value.Length -eq 0 -or $value -match '[\r\n\x00]'){
                throw "AllowedText には改行を含まない文字列を指定してください: $id/$path / $environment"
            }
            $texts.Add($environment,$value)
        }
        $key=$kind+'|'+$type+'|'+$id+'/'+$path
        if(-not $rules.ContainsKey($key)){$rules.Add($key,[Collections.Generic.List[object]]::new())}
        $rules[$key].Add([pscustomobject]@{Text=$texts;Reason=$reason})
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

function Get-PairAllowedChanges($Rules,[string]$Basis,[string]$Target,$Left,$Right,$Blocks) {
    if(-not $Rules -or $null -eq $Left.Raw -or $null -eq $Right.Raw){return}
    $applied=[Collections.Generic.List[object]]::new()
    foreach($rule in $Rules){
        if(-not $rule.Text.ContainsKey($Basis) -or -not $rule.Text.ContainsKey($Target) -or $rule.Text[$Basis] -ceq $rule.Text[$Target]){continue}
        $before=Find-AllowedText $Left.Text $rule.Text[$Basis]
        $after=Find-AllowedText $Right.Text $rule.Text[$Target]
        if(-not $before -or -not $after){continue}
        foreach($block in $Blocks){
            $leftIndex=$before.Line-1-$block.LeftStart
            $rightIndex=$after.Line-1-$block.RightStart
            if($leftIndex -lt 0 -or $leftIndex -ge $block.Left.Count -or $rightIndex -lt 0 -or $rightIndex -ge $block.Right.Count){continue}
            $leftLine=$block.Left[$leftIndex].Text
            $rightLine=$block.Right[$rightIndex].Text
            $leftContext=$leftLine.Remove($before.Column,$before.Length).Insert($before.Column,[string][char]0)
            $rightContext=$rightLine.Remove($after.Column,$after.Length).Insert($after.Column,[string][char]0)
            if($leftContext -cne $rightContext -and ($block.Left.Count -ne $block.Right.Count -or $leftIndex -ne $rightIndex)){continue}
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
    if(-not $applied.Count){return}
    $normalizedLeft=$Left.Text;$normalizedRight=$Right.Text
    $leftMarks=@{};$rightMarks=@{}
    foreach($change in ($applied | Sort-Object {$_.Left.Offset} -Descending)){
        $span=$change.Left
        $normalizedLeft=$normalizedLeft.Remove($span.Offset,$span.Length).Insert($span.Offset,$change.Token)
        $leftMarks[$span.Line]=@($leftMarks[$span.Line] | Where-Object {$_})+@(@{Span=$span;Reason=$change.Reason})
    }
    foreach($change in ($applied | Sort-Object {$_.Right.Offset} -Descending)){
        $span=$change.Right
        $normalizedRight=$normalizedRight.Remove($span.Offset,$span.Length).Insert($span.Offset,$change.Token)
        $rightMarks[$span.Line]=@($rightMarks[$span.Line] | Where-Object {$_})+@(@{Span=$span;Reason=$change.Reason})
    }
    [pscustomobject]@{
        Complete=($normalizedLeft -ceq $normalizedRight -and $Left.Note -ceq $Right.Note)
        ByteDifference=($normalizedLeft -ceq $normalizedRight -and $Left.Note -cne $Right.Note)
        Reasons=@($applied.Reason | Select-Object -Unique)
        Left=$leftMarks;Right=$rightMarks
    }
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
