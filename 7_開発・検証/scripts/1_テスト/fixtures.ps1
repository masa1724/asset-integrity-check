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
function Read-XlsxXml([string]$Path,[string]$Entry) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip=[IO.Compression.ZipFile]::OpenRead($Path)
    try { $reader=New-Object IO.StreamReader ($zip.GetEntry($Entry).Open()); try { $doc=New-Object Xml.XmlDocument; $doc.LoadXml($reader.ReadToEnd()); return ,$doc } finally { $reader.Dispose() } } finally { $zip.Dispose() }
}
function Get-TestComparisonReport([string]$OutputDirectory) {
    foreach($run in Get-ChildItem -LiteralPath $OutputDirectory -Directory | Sort-Object CreationTimeUtc -Descending){
        if($run.Name -cnotmatch '^[0-9]{8}-[0-9]{6}-[0-9]{3}(-[0-9]+)?$'){continue}
        $path=Join-Path $run.FullName 'comparison.xlsm'
        if(Test-Path -LiteralPath $path -PathType Leaf){return $path}
    }
}
function Get-ReportRows([string]$Path) {
    $doc=Read-XlsxXml $Path 'xl/worksheets/sheet1.xml'
    $columns=@{}
    foreach($cell in $doc.SelectNodes("//*[local-name()='row' and @r='6']/*[local-name()='c']")){
        if($cell.InnerText){$columns[$cell.InnerText]=$cell.GetAttribute('r') -replace '\d',''}
    }
    $fullHashColumns=@{}
    foreach($cell in $doc.SelectNodes("//*[local-name()='row' and @r='7']/*[local-name()='c']")){
        if($columns.ContainsKey($cell.InnerText)){$fullHashColumns[$cell.InnerText]=$cell.GetAttribute('r') -replace '\d',''}
    }
    $status=@{対象外='（点検対象外）';なし='（なし）';あり='（あり）';比較元なし='（比較元なし）'}
    foreach ($row in $doc.SelectNodes("//*[local-name()='row' and number(@r)>7]")) {
        $values=@{}
        foreach ($cell in $row.SelectNodes("*[local-name()='c']")) {
            $column=$cell.GetAttribute('r') -replace '[0-9]',''
            $values[$column]=$cell.InnerText
        }
        $hashes=@{}
        foreach($env in @('LOCAL','CICD','IT1','IT2')){
            $value=if($columns.ContainsKey($env)){($values[$columns[$env]] -split "`n",2)[0]}else{'未収集'}
            if($value -cmatch '^[A-F0-9]{12}$'){
                $fullHash=if($fullHashColumns.ContainsKey($env)){$values[$fullHashColumns[$env]]}
                if($fullHash -cnotmatch '^[A-F0-9]{64}$' -or -not $fullHash.StartsWith($value,[StringComparison]::Ordinal)){
                    throw "The shortened hash does not match the full hash for $env in row $($row.GetAttribute('r'))."
                }
                $value=$fullHash
            }
            $hashes[$env]=if($status.ContainsKey($value)){$status[$value]}else{$value}
        }
        [pscustomobject]@{Index=[int]$row.GetAttribute('r');A=$values['A'];B=$values['B'];C=$hashes.LOCAL;D=$hashes.CICD;E=$hashes.IT1;F=$hashes.IT2;Decision=$values['C'];ComparisonDetail=$values['D']}
    }
}

function Get-ReportDifferencePages([string]$Path) {
    $sheet=Read-XlsxXml $Path 'xl/worksheets/sheet1.xml'
    $nodes=$sheet.SelectNodes("//*[local-name()='hyperlink' and @tooltip]")
    [xml]$html=[IO.File]::ReadAllText((Join-Path (Split-Path $Path -Parent) 'diff.html'))
    $sections=@{}
    foreach($section in $html.SelectNodes('//article')){$sections.Add($section.GetAttribute('id'),$section)}
    if($sections.Count -ne $nodes.Count){throw 'Excel and diff.html contain different numbers of differences.'}
    $cells=@{}
    foreach($cell in $sheet.SelectNodes("//*[local-name()='c']")){$cells[$cell.GetAttribute('r')]=$cell.InnerText}
    $seen=New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach($link in $nodes){
        $cell=$link.GetAttribute('ref')
        if($cell -cnotmatch '^[A-Z]+[0-9]+$' -or -not $cells[$cell].EndsWith("`n差分を開く") -or
            $link.GetAttribute('location') -cne ("'比較結果'!"+$cell) -or
            $link.GetAttribute('tooltip') -cnotmatch '\[(diff-[0-9a-f]{16})\]$'){throw "Invalid macro difference hyperlink in $cell."}
        $anchor=$Matches[1];$section=$sections[$anchor]
        if(-not $section -or -not $seen.Add($anchor)){throw "Missing or repeated HTML difference in $cell."}
        $row=$cell -replace '^[A-Z]+',''
        $column=$cell -replace '[0-9]+$',''
        $name=$cells['B'+$row];$environment=$cells[$column+'6']
        if($section.GetAttribute('data-env') -cne $environment -or $section.SelectSingleNode('header/h2').InnerText -cne $name){
            throw 'The hyperlink points to the wrong asset or environment.'
        }
        [pscustomobject]@{Category=$cells['A'+$row];Name=$name;Environment=$environment;Anchor=$anchor;Html=$section;Text=$section.InnerText}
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
        foreach($link in $page.Html.SelectNodes(".//details[@data-ref]")){
            $id=$link.GetAttribute('data-ref');$reference=$references[$id]
            if(-not $reference -or -not $link.SelectSingleNode(".//button[@data-download='$id']")){throw "Missing embedded reference: $id"}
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
        @{Prefix='Collect_';Title='4_環境情報の収集';Help=@('Collect_FileRoots / Collect_S3Rootsに起点があれば収集し、空なら点検対象外です。','Collect_FileRootsは比較IDごとのLinux絶対パス。Collect_S3Rootsはs3://bucket/prefix/（末尾/必須）。','Collect_SshHostは必須のSSH接続先。Collect_TeraTermPathはttermpro.exe。AWS認証は収集先のAWS CLI標準設定を使用します。')},
        @{Prefix='Compare_';Title='5_比較レポート作成';Help=@('Excelの環境名はCommon_EnvironmentId、列順はCompare_ReportOrderで指定します。','Compare_FileSets / Compare_S3Setsの比較IDで環境側の起点と対応付けます。')}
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
