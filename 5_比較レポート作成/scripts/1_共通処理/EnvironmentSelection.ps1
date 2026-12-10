function Select-ComparisonEnvironments([string[]]$Known,[string[]]$Selection) {
    if(-not $Known){throw '対象環境の設定ファイルが見つかりません。'}
    if($null -eq $Selection -or $Selection.Length -eq 0){return $Known}
    $selected=@(foreach($value in $Selection){
        foreach($part in $value.Split(',')){
            $name=$part.Trim()
            if(-not $name){throw '比較対象の環境IDをカンマ区切りで指定してください。'}
            if($name -cnotin $Known){throw "比較対象の環境IDが設定されていません: $name"}
            $name
        }
    })
    return @($Known | Where-Object {$_ -cin $selected})
}

function Test-ComparisonLocalDefault($Config) {
    return $null -ne $Config -and (-not $Config.ContainsKey('CollectLocal') -or [bool]$Config.CollectLocal)
}

function Read-ComparisonLocal([bool]$Default) {
    $label=if($Default){'含める'}else{'含めない'}
    Write-Host "`n今回の比較にLOCALの比較元（Git正本・ローカルDB）を含めますか。"
    Write-Host '  1   含める'
    Write-Host '  2   含めない'
    Write-Host "Enterで初期値を使います（$label）。"
    while($true){
        Write-Host -NoNewline '> '
        $answer=Read-Host
        if([string]::IsNullOrWhiteSpace($answer)){return $Default}
        switch($answer.Trim()){
            '1' {return $true}
            '2' {return $false}
        }
        Write-Warning 'LOCALの選択には1または2を入力してください。'
    }
}

function Read-ComparisonEnvironments([string[]]$Known,$Available) {
    if(-not $Known){throw '対象環境の設定ファイルが見つかりません。'}
    $width=[Math]::Max(6,($Known | Measure-Object -Property Length -Maximum).Maximum)
    Write-Host "`n比較レポート作成`n"
    Write-Host ('番号  {0}  収集結果' -f '環境ID'.PadRight($width-2))
    for($i=0;$i -lt $Known.Count;$i++){
        $state=if($Available.Contains($Known[$i])){'収集済み'}else{'未収集'}
        Write-Host ('{0,3}   {1}  {2}' -f ($i+1),$Known[$i].PadRight($width),$state)
    }
    $example=if($Known.Count -ge 3){'2,3'}elseif($Known.Count -eq 2){'1,2'}else{'1'}
    Write-Host "`n比較する環境の番号をカンマ区切りで入力してください（例 $example）"
    Write-Host 'Enterだけで全環境を選択します。'
    while($true){
        Write-Host -NoNewline '> '
        $inputText=Read-Host
        if([string]::IsNullOrWhiteSpace($inputText)){return $Known}
        $selected=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $valid=$true
        foreach($part in $inputText.Split(',')){
            $number=0
            if($part.Trim() -notmatch '^[0-9]+$' -or -not [int]::TryParse($part.Trim(),[ref]$number) -or $number -lt 1 -or $number -gt $Known.Count){
                $valid=$false
                break
            }
            [void]$selected.Add($Known[$number-1])
        }
        if($valid){return @($Known | Where-Object {$selected.Contains($_)})}
        Write-Warning '一覧の番号をカンマ区切りで入力してください。'
    }
}
