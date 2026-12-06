function New-DbRecord([string]$Kind,[string]$Name,[string]$Text) {
    $key=Get-HexKey $Name; $bytes=[Text.Encoding]::Unicode.GetBytes($Text); $hash=Get-BytesSha $bytes
    return @("$Kind|$key|$hash")+@(Get-BodyRecords $Kind $key $hash $bytes)
}
function New-DataFixture([int]$Count=2,[string]$Value='ORIGINAL_VALUE') {
    $name='[dbo].[CodeMaster]'
    $metadata='{"hasCompleteKey":false,"columns":[{"alias":"c1","name":"Code","keyOrdinal":0},{"alias":"c2","name":"Name","keyOrdinal":0},{"alias":"c3","name":"Amount","keyOrdinal":0}]}'
    $records=@(New-DbRecord L $name $metadata)+@(New-DbRecord T $name ([string]$Count))
    $row='{"c1":1,"c2":'+($Value | ConvertTo-Json -Compress)+',"c3":12345678901234567890.123456789}'
    for ($i=0; $i -lt $Count; $i++) { $records+=@(New-DbRecord M $name $row) }
    return $records
}
function Replace-FileRecord([string[]]$Records,[string]$Kind,[string]$Name,[byte[]]$Bytes) {
    $key=Get-HexKey $Name
    $keep=@($Records | Where-Object { -not $_.StartsWith($Kind+'|'+$key+'|') -and -not $_.StartsWith('B|'+$Kind+'|'+$key+'|') })
    $hash=Get-BytesSha $Bytes
    return $keep+@("$Kind|$key|$hash")+@(Get-BodyRecords $Kind $key $hash $Bytes)
}
function Read-TestHtmlReport([string]$Path) {
    [xml]$report=[IO.File]::ReadAllText($Path)
    return ,$report
}
function Get-TestComparisonReport([string]$OutputDirectory) {
    foreach($run in Get-ChildItem -LiteralPath $OutputDirectory -Directory | Sort-Object CreationTimeUtc -Descending){
        if($run.Name -cnotmatch '^[0-9]{8}-[0-9]{6}-[0-9]{3}(-[0-9]+)?$'){continue}
        $path=Join-Path $run.FullName 'diff.html'
        if(Test-Path -LiteralPath $path -PathType Leaf){return $path}
    }
}
function Get-ReportRows([string]$Path) {
    $doc=Read-TestHtmlReport $Path
    $status=@{対象外='（点検対象外）';なし='（なし）';あり='（あり）';比較元なし='（比較元なし）'}
    $index=0
    foreach($row in $doc.SelectNodes('//table[@id="results"]/tbody/tr')){
        $index++
        $hashes=@{LOCAL='未収集';CICD='未収集';IT1='未収集';IT2='未収集'}
        $times=@{}
        foreach($cell in $row.SelectNodes('./td[@data-environment]')){
            $env=$cell.GetAttribute('data-environment')
            $full=$cell.SelectSingleNode('./code[@class="hash-full"]')
            if($full){
                $value=$full.InnerText
                $prefix=$cell.SelectSingleNode('./code[@class="hash-prefix"]').InnerText
                if($value -cnotmatch '^[A-F0-9]{64}$' -or $prefix -cne $value.Substring(0,12)){
                    throw "Invalid displayed hash for $env in row $index."
                }
            }else{$value=$cell.SelectSingleNode('./span[@class="asset-state"]').InnerText}
            $hashes[$env]=if($status.ContainsKey($value)){$status[$value]}else{$value}
            $times[$env]=$cell.SelectSingleNode('./span[@class="asset-date"]').InnerText
        }
        [pscustomobject]@{
            Index=$index;A=$row.GetAttribute('data-category');B=$row.GetAttribute('data-asset')
            C=$hashes.LOCAL;D=$hashes.CICD;E=$hashes.IT1;F=$hashes.IT2
            Decision=$row.GetAttribute('data-verdict'); ComparisonDetail=$row.SelectSingleNode('./td[@class="comparison-status"]').InnerText
            Timestamps=$times; Element=$row
        }
    }
}
function Get-ReportDifferencePages([string]$Path) {
    $html=Read-TestHtmlReport $Path
    $sections=@{}
    foreach($section in $html.SelectNodes('//article')){$sections.Add($section.GetAttribute('id'),$section)}
    $links=$html.SelectNodes('//table[@id="results"]//a[@class="open-diff"]')
    if($sections.Count -ne $links.Count){throw 'The report has a different number of anchors and difference links.'}
    $seen=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach($link in $links){
        $row=$link.ParentNode.ParentNode
        $anchor=$link.GetAttribute('href').TrimStart('#');$section=$sections[$anchor]
        $name=$row.GetAttribute('data-asset');$environment=$link.ParentNode.GetAttribute('data-environment')
        if(-not $section -or -not $seen.Add($anchor) -or $section.GetAttribute('data-env') -cne $environment -or
            $section.SelectSingleNode('./table/thead/tr/td/header/h2').InnerText -cne $name){
            throw "The difference link points to the wrong asset or environment: $name / $environment"
        }
        [pscustomobject]@{Category=$row.GetAttribute('data-category');Name=$name;Environment=$environment;Anchor=$anchor;Html=$section;Text=$section.InnerText}
    }
}
function Get-ReportDifferenceLinks([string]$Path) {
    $pages=@(Get-ReportDifferencePages $Path)
    if(-not $pages.Count){return}
    $references=@{}
    foreach($reference in $pages[0].Html.OwnerDocument.SelectNodes("//script[@type='application/octet-stream']")){
        $references.Add($reference.GetAttribute('id'),$reference)
    }
    foreach($page in $pages){
        foreach($link in $page.Html.SelectNodes('./table/thead/tr/th[@data-ref]')){
            $id=$link.GetAttribute('data-ref');$reference=$references[$id]
            if(-not $reference){throw "Missing embedded reference: $id"}
            $file=$reference.GetAttribute('data-filename')
            if($file -cnotmatch '^[^/\\:]+$'){throw "Unsafe filename in embedded reference: $file"}
            $bytes=[Convert]::FromBase64String($reference.InnerText)
            [pscustomobject]@{Category=$page.Category;Name=$page.Name;Environment=$link.GetAttribute('data-environment');File=$file;Bytes=$bytes}
        }
    }
}

# Config serialization is used only to create test fixtures.
function Convert-ConfigLiteral($Value,[int]$Depth=0) {
    if($null -eq $Value){return '$null'}
    if($Value -is [bool]){return $(if($Value){'$true'}else{'$false'})}
    if($Value -is [Collections.IDictionary]){return '@{'+"`n"+(@(foreach($key in @($Value.Keys|Sort-Object)){(' '*($Depth+4))+"'"+([string]$key).Replace("'","''")+"' = "+(Convert-ConfigLiteral $Value[$key] ($Depth+4))}) -join "`n")+"`n"+(' '*$Depth)+'}'}
    if($Value -is [Array]){return '@('+(@(foreach($v in $Value){Convert-ConfigLiteral $v $Depth}) -join ', ')+')'}
    if($Value -is [int] -or $Value -is [long]){return [string]$Value}
    return "'"+([string]$Value).Replace("'","''")+"'"
}
function ConvertTo-EnvironmentConfigText([Collections.IDictionary]$Config) {
    $data=ConvertFrom-EnvironmentConfig $Config;$map=Get-ConfigKeyMap
    $sections=@(
        @{Prefix='Common_';Title='共通設定';Help=@('全機能で使用。環境IDはファイル名と一致。DB認証はここに一度だけ設定します。','SQL認証はCommon_DBUser / Common_DBPasswordを両方指定。統合認証は両方空文字。')},
        @{Prefix='Git_';Title='2_Git資材の取得';Help=@('Git_SourcesにURL・取得フォルダ・ブランチを指定。Commit未指定・空・HEADなら最新。')},
        @{Prefix='LocalDb_';Title='3_ローカルDB最新化';Help=@('SQL資材のGitルートと適用順。専用DBを削除・再作成しDDL→DMLの順に適用します。')},
        @{Prefix='Collect_';Title='4_環境情報の収集';Help=@('Collect_FileRoots / Collect_S3Rootsに起点があれば収集し、空なら点検対象外です。','Collect_FileRootsは比較IDごとのLinux絶対パス。Collect_S3Rootsはs3://bucket/prefix/（末尾/必須）。','Collect_SshHostは必須のSSH接続先。SSHパスワードは起動時に入力します。AWS認証は収集先のAWS CLI標準設定を使用します。')},
        @{Prefix='Compare_';Title='5_比較レポート作成';Help=@('レポートの環境名はCommon_EnvironmentId、列順はCompare_ReportOrderで指定します。','Compare_FileSets / Compare_S3Setsの比較IDで環境側の起点と対応付けます。')}
    )
    $lines=@('@{')
    foreach($section in $sections){
        $keys=@($map.Keys|Where-Object{$data.ContainsKey($_) -and $map[$_].StartsWith($section.Prefix)})
        if(-not $keys.Count){continue}
        $lines+='';$lines+='    # ===== '+$section.Title+'（'+$section.Prefix+'） ====='
        foreach($help in $section.Help){$lines+='    # '+$help}
        foreach($key in $keys){$lines+='    '+$map[$key]+' = '+(Convert-ConfigLiteral $data[$key] 4)}
    }
    $lines+='}';return ($lines -join "`n")+"`n"
}
